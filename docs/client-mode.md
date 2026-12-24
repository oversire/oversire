# Client mode

Client mode lets a Mac show the data of another Mac. The other Mac is the home. This Mac needs no accounts and does not poll Plane, GitHub or CI.

## How to switch

1. Join a group. The home must run a daemon with the features `mirror` and `member-calls`.
2. Open Settings > Machines. Find the row "Mode".
3. Select "Client". Confirm the restart.
4. To go back, select "Full". A client can always go back.

## How it works

- The app on the home Mac holds the lease `automations`. It is the source. Only that app can hold the lease. It sends its data to the mirror feed on the home daemon.
- A client reads the feed. It pulls at the start, on each `mirror` frame, and each minute.
- A click that changes data goes to the source app as a member call. The source runs it. The client then pulls the new data.
- The client keeps the last data in a cache. It shows this data in each state.

## What is shared

- Projects, items, pull requests, CI runs, activity and the catalog.
- The settings of the sections Projects, Repos, CI, Linking, Agents, AI jobs and Sessions. A change goes to the home. See `ClientSettings`.

- The review setting of a project (Project settings › Review). The client asks the source app for it, because the workspace folder is on the source Mac. An agent on a client gets the same answer from the source app. The call `project.review` goes to the source app. An older source app shows "Update OverSire on <source> to use this."

Not shared: the accounts and the tokens of each Mac, the window state and the local preferences.

The app on the home Mac gives its vendor accounts and their tokens to the daemon of the same Mac, on loopback only. Thus `oversire vendor` also works with the app closed. A client Mac does not send its accounts.

## The states of the link

| State | Meaning | Changes |
| --- | --- | --- |
| Waiting | The home has no data yet. | Off |
| Live | The home answers and the source is open. | On |
| Update needed | The feed has a newer version than this app reads. | On |
| Home offline | The WebSocket is down and the pull fails for 30 s. | Off |
| App closed | The home answers, but the OverSire app of the source is not open. | Off |
| No source | The app on the home Mac is closed. Nobody holds the lease `automations`. | Off |
| Moving | The home moved. The client reads from the new home. | Off |

A short drop of the network does not change the state. The state "Home offline" starts only after 30 s.

In each state the client shows the last data and the time of that data ("data from 14:02"). A control that needs the source is off and has a tooltip with the reason. Reads, navigation and the switch to Full mode stay on. A page shows a banner with the button "Try again".

Shared settings pages show the same banner. Their shared rows are off until the home is back.

## Home move

When the home moves to another machine, the new home starts with an empty feed and a new epoch. The source sends all its docs again. The client keeps the old data until the new feed is ready. During the move, the state is "Moving".

## Clients on the Machines page

The home knows its readers. The page Settings > Machines shows the chiplet CLIENT MODE on each Mac that read the feed in the last 10 min. The chiplet CLIENT is the role of a machine that has an app or a CLI and no daemon. The page reads the head with `?peek=1`, so that the view of the page does not count as a reader.

## CLI in client mode

A Mac with no daemon can use the `oversire` CLI as a client of a daemon of the group (OVERSIRE-932). The CLI pairs as a device of kind `cli`. It needs no daemon and no service on its own Mac. It sends each command over Tailscale to the paired daemon, with its own credential.

1. Install the CLI:

   ```sh
   curl -fsSL https://raw.githubusercontent.com/oversire/cli/main/install.sh | sh
   ```

2. Pair the CLI with a daemon of the group: `oversire client pair <host>`. The CLI shows a code.
3. On the home, approve the request. The approve sheet names "the oversire CLI". Make sure that the code is the same.
4. Run `oversire client status` to see the paired daemon, the device and the link.
5. To stop, run `oversire client unpair`. It revokes the device and forgets the link.

What runs on the target:

- The item, epic, intake, CI, vendor and other commands of the daemon. The daemon treats the paired CLI as a caller on its own Mac.
- The app commands. The app of the target runs them. The rows show `cli@<machine>` and the agent.
- `vendor run`. The daemon runs the vendor CLI with no working folder. The CLI sends no folder, and the daemon ignores a folder of a paired CLI.
- The app refuses the actions that change the setup or the Keychain of its Mac (cloud login, logout and setEnabled, vendor account add and remove, the login item): "<action> runs only from a CLI on <Mac>." The daemon refuses vendor install and remove with the same text.

What stays local: `daemon`, `hooks` (also the hook ingest), `orca`, `join`, `update`, `ticket`, `digest` and `visor`.

A command that uses a folder of this Mac stops with: "This command uses a folder of this machine. <target> cannot read it. Run it on <target>."

Settings › Machines on the target lists the paired apps and CLIs under "Paired devices", with the pair date and the time of the last call. Revoke stops the credential of one device. The next call of that device fails. Revoke needs a daemon on the Mac where you click.

To send one command to the local daemon in place of the target, set `OVERSIRE_CLIENT=off`.

## Log

Each change of the state writes one log line: `client link homeOffline since=<time>`.
