# Add a provider

> The Swift app is frozen. Do not write a new Swift adapter. New vendors go into the daemon (OVERSIRE-1169). This guide stays for fixes of the adapters that exist. The guide for the daemon is `docs/adding-a-provider.md` in the oversire/cli repo.

A provider is an adapter for one vendor in one layer. The app has three provider layers:

| Layer | Protocol | Example | Template |
|---|---|---|---|
| Tracker | `Tracker` | Plane | `Sources/Providers/TrackerTemplate` |
| Code host | `CodeHost` | GitHub | `Sources/Providers/CodeHostTemplate` |
| CI | `CIProvider` | GitHub Actions | `Sources/Providers/CITemplate` |

The agent runtimes (Orca, later Conductor or Superset) are not app adapters. The OverSire daemon on each machine runs them. The app has one runtime adapter, `RuntimeDaemon`, with one `MachineRuntime` for each machine of the group. To add a runtime, add it to the daemon. See `docs/adding-a-runtime.md` in the `oversire/cli` repo.

The protocols are in `Sources/OverSireCore`. The app uses only the protocols. Only `Sources/OverSireApp/AppEnvironment.swift` names the concrete adapters.

This guide is for the adapter in the app. The cloud has its own guide for webhooks: `docs/adding-a-provider.md` in the private `oversire/cloud` repo.

## Rules

- An adapter target imports only `OverSireCore` (and `GitHubKit` for a GitHub adapter). It does not import AppKit.
- All calls are `async throws`. All types are `Sendable`.
- All HTTP goes through the `HTTPTransport` that you get. All child processes go through the `CommandRunner` that you get. Do not use `URLSession` or `Process` directly. The tests replace them.
- Map each vendor error to `ProviderError`. A refused token is `.unauthorized`. A 429 is `.rateLimited(retryAfter:)`. Do not sleep and try again in the adapter. The app sends Plane calls through a `GatedTransport`: one `RateGate` for each token, with a budget a minute and one shared pause after a 429.
- An adapter must poll. Webhooks are an option on top of the poll.
- Events are hints. An event tells the app what to read again. The app does not show the event data as the truth.

## 1. Make the target

1. Copy the template folder of your layer, for example `Sources/Providers/TrackerTemplate` to `Sources/Providers/TrackerLinear`.
2. Rename the types and the file: `TemplateTracker` to `LinearTracker`.
3. Rename the `ProviderID` extension constant (`trackerTemplate`) to the vendor name, for example `.linear`, and set its value to `"linear"`. The id goes into the config file and into the event ids. Do not change it after a release.
4. Add the target and its test target to `Package.swift`:

```swift
.target(name: "TrackerLinear", dependencies: ["OverSireCore"], path: "Sources/Providers/TrackerLinear"),
.testTarget(name: "TrackerLinearTests", dependencies: ["TrackerLinear", "OverSireTestKit"]),
```

5. Make the folder `Tests/TrackerLinearTests` with one test file. `swift build` fails when a test target has no folder.
6. Run `swift build`. The copy builds before you change a call.

## 2. Fill in the descriptor

The descriptor tells the Providers page how to show the vendor and how to make an adapter.

```swift
public static let descriptor = ProviderDescriptor(
    id: .linear, layer: .tracker, displayName: "Linear", symbol: "checklist",
    fields: [ConfigField(key: "team", label: "Team", kind: .text),
             ConfigField(key: "token", label: "API key", kind: .secret)],
    auth: [.token], docsURL: URL(string: "https://linear.app/developers")
) { config, env in
    guard let token = config.secretKeys.first.flatMap(env.secrets.secret), !token.isEmpty else {
        throw ProviderError.unauthorized
    }
    return LinearTracker(account: config.account, team: config.values["team"] ?? "", token: token, http: env.http)
}
```

- `fields` are the inputs on the Providers page. The page keeps a `.secret` field in the Keychain. `config.secretKeys` holds its key, and `env.secrets` reads it. The other fields are in `config.values`. `oversire vendor account add` uses the same fields: each other field is a `--field KEY=VALUE`, and the first `.secret` field gets the token on stdin. It supports the tracker layer only.
- `symbol` is an SF Symbol name.
- `auth` tells the user how to sign in: `.token`, `.cli("gh")`, `.localApp` or `.cloudApp`.
- The template init takes `token: String?` and does not check it. Change the init to match your `make`, as in the example.
- `ConfigField(key:label:kind:required:help:)`: `required` is `true` by default. `help` is the hint under the input. `docsURL` is optional.
- `make` must not do I/O. The app calls it on first use of the account.

### The vendor CLI (optional)

A vendor can have a command line tool. `oversire vendor run` then runs it for the agents. The app puts the token from its Keychain in an environment variable of the child process. The token never enters the shell of the agent. Set `cli:` in the descriptor, before `make`:

```swift
cli: VendorCLI(binary: "linear-cli", tokenEnv: "LINEAR_API_KEY", hostEnv: "LINEAR_HOST", hostField: "host",
               defaultHost: "https://api.linear.app", accountEnv: "LINEAR_TEAM", projectEnv: "LINEAR_PROJECT",
               managedEnv: "LINEAR_MANAGED_BY", lockedFlags: ["--api-key", "--host"],
               deniedCommands: [["auth", "login"], ["listen"]], minVersion: "1.4.0",
               projectFlags: ["--project", "-p"], skillCommand: ["skill"],
               release: .githubRelease(repo: "acme/linear-cli", tagPrefix: "v", asset: "linear-cli_{version}_darwin_{arch}.tar.gz"))
```

- `binary` is a name, never a path. The app looks in `~/.config/oversire/vendors/<vendor>/<version>/` first, then in `/opt/homebrew/bin`, `/usr/local/bin` and `/usr/bin`. A PATH copy wins only when the OverSire copy is older than `minVersion` and the PATH copy is not.
- `release` tells `oversire vendor install` where to get the CLI. `.trebiCatalog(entry:)` takes the newest version of the signed Trebi catalog. `.githubRelease(repo:tagPrefix:asset:)` takes the newest `<tagPrefix><version>` release that is not a draft or a prerelease, and checks the archive with its `checksums.txt`. `asset` has the slots `{version}` and `{arch}`. `.homebrew(formula:)` means that OverSire does not install it: the user runs `brew install`. Nil also means no install. The archive must hold `binary` at its top level.
- `minVersion` is the lowest version that the app runs. The app reads `<binary> --version` once for each file. `vendor run` refuses an older binary. Nil means no floor (`gh`).
- `tokenEnv` gets the token of the account. Nil means that the CLI keeps its own login (`gh`). The app removes the token value from stdout and stderr.
- `hostEnv` gets the value of the field `hostField`. An empty value gives `defaultHost`.
- `accountEnv` gets the workspace, else the account id. `projectEnv` gets the project key of `--project`.
- `managedEnv` gets `OverSire`. A CLI of ours then runs in its managed mode.
- `passEnv` names the variables that the app copies from its own environment. The child gets no other variable.
- `lockedFlags` are the flags that the app sets itself (the host and the token). The app refuses a call that has one of them. Only an argument that starts with `-` is compared.
- `deniedCommands` are the leading command words that the app refuses: login, config changes, and commands that never end.
- `projectFlags` are the flags that the app sets from `--project`. The app refuses them only in a call with `--project`. A call with `--account` can give them.
- `skillCommand` is the args that print the agent reference of the CLI, for example `["skill"]`. A `skill` command prints the embedded SKILL.md. With `managedEnv` set, it leaves out login, token and config. Nil means that the app does not run one (`gh skill` is a different command).
- `oversire vendor skill <provider id>` shows a header from the descriptor and that text. The app runs the skill command with the managed value only: no token, host or account. When the command fails, the text points to the help.
- The app refuses args that start with a flag, except `--help` and `-h`. The vendor command must come first. The args can also start with `help`.
- The app runs one call at a time for each account, with no TTY, a time limit of 45 s and an output limit of 1 MiB. It writes one `vendor.call` event for each run, with the command words and the exit code, never the args.

## 3. Implement the base protocol

The types are in `Sources/OverSireCore`:

| Types | File |
|---|---|
| `Provider`, `Capability`, `Identity`, `Cursor`, `EventPage`, `PollPolicy` | `Provider/Provider.swift` |
| `ProviderError` | `Provider/Errors.swift` |
| `HTTPTransport`, `CommandRunner`, `SecretReader` | `Provider/IO.swift` |
| `ProviderEvent`, `EventKind`, `SubjectRef` | `Events.swift` |
| `AccountID`, `PersonRef` | `Identity.swift` |
| `ProjectRef`, `ItemRef`, `RepoRef`, `RunRef` and the other refs | `Refs.swift` |
| `Item`, `ItemDetail`, `StatusOption`, `StatusCategory`, `KeyFormat` | `Tracker.swift` |
| `Repo`, `ChangeRequest` | `CodeHost.swift` |
| `Pipeline`, `Run`, `Job`, `Failure` | `CI.swift` |
| `Workspace`, `RuntimeSession`, `LaunchRequest` | `Runtime.swift` |

`parseISO` in `ISODate.swift` reads vendor dates.

Each adapter implements `Provider`:

- `id`, `account`: the account provider must be the `id`.
- `capabilities`: start with an empty set. See step 5.
- `pollPolicy`: the smallest poll interval and the vendor rate limit. For example, Plane allows 3,600 requests an hour.
- `probe()`: read the user of the token. Return `Identity(person:scopes:)`. Throw `.unauthorized` for a refused token.
- `poll(since:)`: return an `EventPage`.

Rules for `poll(since:)`:

- `since` is `nil` on the first poll. Then set a baseline. Give no events, or only recent events.
- The `Cursor` is yours. Put any string in it, for example a date, an ETag or a JSON object. The app stores it and gives it back.
- A `ProviderEvent` needs a `kind` and a `subject`, for example `kind: .item` and `subject: .item(ItemRef(...))`. The subject tells the app what to read again.
- Two polls must not give the same event again. Make each event id stable, for example `"linear-<account>-<item>-<updatedAt>"`.
- Use an ETag or an `updated_since` filter when the vendor has one. A poll with no change must cost little.
- Set `busy: true` when a subject is in progress, for example a running build. The app then polls at the active interval.
- Set `retryAfter` and `budget` from the rate headers when the vendor sends them.

`Sources/Providers/RuntimeDaemon/MachinePoll.swift` is a short example. `Sources/Providers/TrackerPlane/PlanePoll.swift` uses `updated_at` filters.

## 4. Implement the layer protocol

Replace each `throw ProviderError.unsupported(...)` in the template with a vendor call. Map the vendor JSON to the types in `OverSireCore`.

### Tracker

- `keyFormat`: the pattern of the item keys, for example `ENG-12`. `.projectDash` fits most trackers. The app finds keys in branch names and pull request titles with it.
- `projects`, `statuses`, `items`, `detail`, `comments`, `create`, `update`, `comment`.
- Map each vendor status to a `StatusCategory`. The suite needs at least one done status and one open status.
- `items` gives the newest activity first, up to the limit. An adapter that knows the state groups also gives each open item, over the limit.
- `TrackerConformance` uses the first project that is not closed. It checks these:
  - `create` returns a key that `keyFormat` finds in a title, and in lower case in a branch name.
  - `items` lists the new item, and `items(limit: 1)` gives one closed item or none.
  - `detail` shows the title from `update`.
  - `comments` contains the body of the new comment.
  - With `RelationManaging`, a new `blockedBy` relation shows on both items (the other item gets `blocks`), and the remove takes it away. `TrackerConformance.relations(_:item:project:)` runs it alone.
  - With `ItemSearching`, a search for the title of the new item finds it, and gives no more items than the limit.
  - With `ProjectSettingsReading`, `settings` gives a name and the statuses. With `ProjectSettingsEditing`, an empty patch works and a field that is not in `editableSettings` throws `.unsupported(.projectSettingsEdit)`. This part writes nothing. `TrackerConformance.settings(_:project:)` runs it alone.
- Relations (optional): map the vendor types to `blockedBy`, `blocks` and `relatesTo`. Drop the other types. `apply` adds before it removes. The Planner card, the lane board and the queue gate read the relations. Relations live only in the tracker.
- Project settings (optional): fill the fields of `ProjectSettings` that the vendor has. Leave the others empty. Put only the features that the vendor has in `features`. Put a feature that you can read but not switch in `readOnlyFeatures`. List the fields that you can write in `editableSettings`. The settings page shows "Edit in <vendor>" for the others. Also set `ProjectSummary.logo` in `projects` when the vendor has a project logo.

### Epics

An epic groups the items for one goal. Add `.epics` and conform to `EpicTracking` (`epics`, `createEpic`, `updateEpic`, `setEpic`).

- Map the vendor epic to `Epic`. Map its state to `EpicState` and keep the vendor value in `nativeState`. The goal is Markdown.
- Fill `Item.epicId`, `ItemStub.epicId` and `ItemStub.key`. An item is in one epic. If the vendor lets an item be in more, give the first as `epicId` and the others in `otherEpicIds`. `setEpic` adds the item to the new epic first, then removes it from the others.
- If the vendor makes an epic an item (Jira, GitHub), remove the epics from `items`. Split the parent chain: the nearest ancestor of the epic type becomes `epicId`, and the other parents stay `parentId`. Never give an epic as `parentId`.
- Declare `epicFields` (the fields that the vendor has) and `epicNoun` (the vendor name, for example "module") in the descriptor. The UI hides the other fields.
- When the project has no epics (the feature is off), throw `.unsupported(.epics)`. The UI then hides the epics of that project.
- `TrackerConformance.epics(_:item:project:)` makes or finds "Conformance epic", sets it active, moves an item in and out, then closes it.

Vendor map:

| Vendor | Epic | Membership |
|---|---|---|
| Plane | Module | `module_ids` of the work item |
| Linear | Project | `projectId` of the issue (one for each issue) |
| Jira | Issue of type Epic | `parent` of the issue |
| GitHub | Issue of type Epic | Sub-issues. Fallback: Milestone |

### Code host

- `repos`, `changes`, `commitMessage`.
- `perform(_:on:)` merges, closes or approves a change. Without the `changeActions` capability, throw `.unsupported(.changeActions)`.
- Open and update (optional): `ChangeOpening` opens a ready change, updates the title, the body and the base, gives the default branch and deletes a branch. Add the capability `.openChange`. Pull request mode needs it (see review.md).
- Search (optional): `ChangeSearching` finds the changes of the account by text. `CollaboratorListing` gives the people with access to a repo. `CodeHostConformance` checks that each gives a result.
- Files (optional): `ChangeFilesReading` gives all files of a change with the unified patch of each file (`ChangeFile`). Add the capability `.changeFiles`. The app shows the diff of a merged pull request from it, so no daemon is needed. Give a nil patch for a binary or a large file.

### CI

- `pipelines`, `runs` (newest first), `run`, `jobs`, `failures`.
- `perform(_:on:)` runs a rerun or a cancel. Throw `.unsupported(.rerun)` or `.unsupported(.cancel)` for an action that you do not support.
- To re-run one job, add `.rerunJob` and conform to `JobRerunning`. On the wire, this is the RunAction `rerun` on a `job` subject.
- To start a pipeline by hand, add `.dispatch` and conform to `Dispatching`. To approve a deployment gate that holds a run, add `.gates` and conform to `GateApproving`.

## 5. Add the capabilities that you support

A capability is an optional feature. Some capabilities need a second protocol:

| Capability | Protocol |
|---|---|
| `.intake` | `IntakeTriaging` |
| `.timeline` | `TimelineReading` |
| `.labels` | `LabelManaging` |
| `.links` | `LinkManaging` |
| `.attachmentsRead` | `AttachmentReading` |
| `.assets` | `AssetResolving` |
| `.webhooks` | `WebhookManaging` |
| `.logs` | `LogReading` |
| `.rerunJob` | `JobRerunning` |
| `.dispatch` | `Dispatching` |
| `.gates` | `GateApproving` |
| `.sessionInput`, `.sessionTail` | `SessionIO` |
| `.reveal` | `Revealing` |
| `.sessionHistory` | `SessionHistoryReading` |
| `.relations` | `RelationManaging` |
| `.projectSettings` | `ProjectSettingsReading` |
| `.projectSettingsEdit` | `ProjectSettingsEditing` |
| `.itemSearch` | `ItemSearching` |
| `.itemKeys` | `ItemKeyResolving` |
| `.changeSearch` | `ChangeSearching` |
| `.openChange` | `ChangeOpening` |
| `.collaborators` | `CollaboratorListing` |
| `.changeFiles` | `ChangeFilesReading` |
| `.epics` | `EpicTracking` |
| `.liveFeed` | `LiveFeeding` |

Add the capability to `capabilities` and conform to the protocol. The suite fails when one is there without the other. The UI hides a feature that no account supports.

The runtime capabilities (`.sessionInput`, `.sessionTail`, `.reveal`, `.sessionHistory`) belong to `MachineRuntime`. The daemon reads the session data on its machine. Only the runtime of this Mac has `.reveal`.

## 6. Record fixtures

The tests do not call the vendor. They replay recorded answers from `Tests/<Target>Tests/Fixtures/<adapter>/`.

1. In the test, make the adapter with a `ReplayTransport`. The upstream is a small transport in the test target that calls `URLSession` (see `LiveHTTP` in `Tests/LiveTests/PlaneLiveTests.swift`):

```swift
let http = ReplayTransport(dir: fixtureDir("linear"), upstream: LiveHTTP())
let t = LinearTracker(account: AccountID(provider: .linear, id: "acme"), team: "ENG", token: token, http: http)
```

2. Record once against a test account: `OVERSIRE_RECORD=1 LINEAR_TOKEN=... swift test --filter TrackerLinearTests`.
3. Read the new fixture files. The recorder removes token-like values and JSON fields with a secret name. Make sure that no private data stays.
4. Run `swift test` again without `OVERSIRE_RECORD`. A call with no fixture fails with `no fixture`.

For a CLI, use `ReplayCommandRunner` in the same way. For a small test, `RecordedHTTP` gives answers that you write in the test.

With no test account, write a small `HTTPTransport` in the test target. It keeps the data in memory and answers the JSON calls of the adapter, and a 401 for a bad token. The suites then run against it.

## 7. Run the conformance suite

`OverSireTestKit` has one suite for the base protocol and one suite for each layer. A new adapter must pass both.

```swift
// The closures are @Sendable. Use a static or a free function, not a method of the test case.
static func makeTracker(_ fixtures: String) -> LinearTracker { ... }

func testConformance() async {
    let base = await ProviderConformance.run { scenario in
        // .unauthorized: give the adapter a fixture set with a 401 answer.
        Self.makeTracker(scenario == .normal ? "linear" : "linear-401")
    }
    XCTAssertTrue(base.passed, base.description)
    let layer = await TrackerConformance.run { Self.makeTracker("linear") }
    XCTAssertTrue(layer.passed, layer.description)
}
```

In the `.unauthorized` scenario, `probe()` must throw `ProviderError.unauthorized`. `poll` can throw any error.

- `ProviderConformance.run` checks the probe, two polls, the cursor, the event ids and the refused token.
- `ProviderConformance.capabilities(p)` checks only the capabilities. It does no I/O.
- `TrackerConformance.run`, `CodeHostConformance.run(sha:make:)`, `CIConformance.run(repo:make:)` and `RuntimeConformance.run(repo:make:)` (for `MachineRuntime`) check the layer. The tracker suite writes one item and one comment.
- The report lists each problem. Fix the problems one at a time.

`Tests/OverSireTestKitTests/FakeConformanceTests.swift` runs the suites on the fakes in `OverSireTestKit`. Use it as an example.

To run a suite against the real vendor, add a test to `Tests/LiveTests`. These tests run only with `OVERSIRE_LIVE=1` and the token in the environment.

## 8. Events

The app maps each poll to rows of the events table (see `docs/events.md`). The mappers work on the protocol, not on the vendor: `TrackerEvents`, `EpicEvents`, `ChangeEvents` and `CIEvents` in `Sources/OverSireSync/ProviderEvents.swift`. Thus an adapter that fills the protocol types needs no event code.

1. Give stable ids. The row id is `<provider>:<native id>`. The cloud webhook of the same change must give the same id.
2. Add a kind only for activity that the protocol does not cover. Add it to `contract/schema/event-kinds.json` in the `oversire/cli` repo first, with its fixture `contract/fixtures/event/<kind>.json`, then copy the contract. Map it in the mapper of the layer.
3. Put no token and no body text in a row. A row holds ids, states and a short title.
4. The layer suites (`TrackerConformance`, `CodeHostConformance`, `CIConformance`) check that each row follows the catalog.

## 9. Register the adapter

Add the descriptor to the list in `AppEnvironment.init` in `Sources/OverSireApp/AppEnvironment.swift`:

```swift
for d in [PlaneTracker.descriptor, LinearTracker.descriptor, GitHubCodeHost.descriptor, ActionsCI.descriptor] {
```

Then add the import of the target at the top of the file, and add the target to the `OverSireApp` dependencies in `Package.swift`. The vendor is now on the Providers page.

## 10. Check

1. `swift build` and `swift test`. For a fast loop, run `swift test --filter TrackerLinearTests`.
2. `.build/debug/oversire --selftest`.
3. This command must give no output. Only the app imports AppKit:

```bash
grep -rl "import Cocoa\|import AppKit" Sources/OverSireCore Sources/OverSireSync Sources/OverSireAI Sources/Providers Sources/OverSireTestKit Sources/GitHubKit
```

4. `./build.sh`, then add an account on the Providers page. The page shows the user from `probe()`.

## Webhooks

Polling is enough for a new adapter. For faster updates, the cloud can take the vendor webhooks and send them to the app. That part is in the private `oversire/cloud` repo. Its guide tells how to add a webhook adapter. On the app side, conform to `WebhookManaging` and add the `.webhooks` capability.

## Live feeds

A vendor can push its changes over a stream, with no cloud. Conform to `LiveFeeding` and add the `.liveFeed` capability. The protocol gives `liveFeed(lastEventID:)`, a stream of `LiveSignal` values (`alive`, `changed`, `resync`), and `liveFeedTimeout`.

The signals are hints. `LiveFeedSource` in `OverSireSync` keeps the stream open, connects again with a backoff, and pulls `poll(since:)` after each `changed`. A `resync` signal or an expired cursor makes `poll` give a page with `baseline: true`. The app then refreshes all projects of the account.

Give the adapter an `HTTPStreaming` transport through `ProviderEnvironment.streaming`. A 401 stops the feed until the next token edit or "Connect again". Add the vendor to `AppEnvironment.liveFeedProviders`. Test the adapter with `FakeLiveFeed` and the conformance suite.
