# Automations

The daemon of the home runs the automatic actions. The apps show the results. Thus two machines do not start the same agent, write the same Plane comment or pay for the same AI job (OVERSIRE-319, OVERSIRE-1023, OVERSIRE-1252).

## What is an automatic action

- **Autopilot** of each project (the header switch), and **Pause all** (the Work page). See [autopilot.md](autopilot.md).
- **Enhance vague items**: the auto start of Enhance on a new intake item. The home daemon does it.
- **Cleanup**: the automatic removal of what a finished item left behind. See [Cleanup](#cleanup).
- **Plane write-back** (Settings › Projects and repos › Linking and write-back): the links to pull requests and runs, the `session:*` label, the OverSire block in the item text, the move to review and the session summary comment. The home daemon does it, also when the app is closed. At the first write for an item, it reads the links, the labels and the block that are there.
- **Worktree binds**: the home daemon binds a new worktree to its item when the guess is sure.
- **Parent guard**: a Done parent with open sub-items goes back to its last open state, with one comment (Settings › General). The home daemon does this one time for each close. If you close the parent again, it stays Done. Only a close of the last 7 days counts.
- **Epic auto-close**: an open epic with all its items done goes to Done (Settings › Project › Epics, on by default). The home daemon does this one time for each change to "all items done". If you reopen the epic, it stays open until an item opens. An epic with no items never closes. The first run closes each epic that is ready to close. The next poll writes `epic.closed` with the actor `epic-auto-close`.
- **Flaky re-run**: a new failure of a flaky workflow gets one run of its failed jobs (Settings › AI). The home daemon does it, also when the app is closed. The app sends no alert for this failure. The next failure gives the alert.
- **AI jobs**: the CI failure reason, the CI digest and the session status. The daemon of the home runs them, also when the app is closed.

An action that you start with a click runs on the Mac where you click. A click is never an automatic action.

## Cleanup

With **Clean up automatically** on (off by default), the home daemon looks each minute. It removes the safe lines of each item that is finished for the wait time. It reads each folder again directly before it removes it. It removes only on its own machine.

| State of the folder | Result |
| --- | --- |
| Clean, merged, no agent | Goes away |
| A changed or a new file | Stays |
| A commit that is not in the base branch | Stays |
| An agent is open in the folder | Stays |
| A second item uses the same folder and is not finished | Stays |
| OverSire cannot read the state | Stays |

Git does not refuse to remove a folder with ignored files. An ignored file, for example `.env` or a local database, goes away with its worktree.

A worktree group also stays when it has a file that OverSire does not know. By hand, `oversire worktree rm KEY` leaves out the groups. Name the line of a group with `--line` to remove it.

Each removed worktree gives one `worktree.removed` row. The actor of an automatic removal is `cleanup`. The Activity page shows the rows.

## The lease

The daemon of the home (Settings › Machines, the HOME chip) holds the lease `automations`, also when the group has a cloud.

1. The daemon takes the lease after it has the state of the app. A new app on the home Mac gives this state one time at its start.
2. A home that never had an app takes the lease at once.
3. The apps only read the holder. An app does not ask for the lease.
4. An app of release 1 can still take the lease. Then the daemon waits for the next start of a new app.
5. To move the automations, make another machine the home.

The daemon routes are in the README of the CLI (sections "Leases" and "Automations").

## Memory

Each job of the daemon keeps what it did in a file of `<data>/automation`: `guard.json` (parent guard), `epics.json` (epic auto-close), `flaky.json` (flaky re-run) and `writeback.json` (write-back and session summary). A job writes its file before it writes to the tracker. Thus a restart does not make a second write.

The first run takes the marks of the files of the app (`parent-guard.json`, `epic-autoclose.json`, `ci-assist.json` and `writeback.json` in `~/.config/oversire`). The daemon never writes these files. A new home copies the memory of the old home.

A job uses only the data that the daemon read after its start. Before the first read of the tracker, it writes nothing.

## The roles of a machine

Each machine of the group has one role. Settings › Machines shows it as a chip with its name.

| Chip | Machine | Shown on |
|---|---|---|
| HOME | The home of the group (`group.home`). Its daemon keeps the store and the lease, and runs the automations. | The machine row |
| WORKER | Another member of the group. Its app shows the results of the automations, in Full mode or in Client mode. | The machine row |
| CLIENT | A machine with an `app` or `cli` device and no member daemon. Its devices get their data from the home. | The device row (APP or CLI) |

A machine that has a member is never a CLIENT, also when it has devices. A member can also show CLIENT with an eye: the home saw that its app read the data of the home in the last 10 min. That chip tells the Client mode of its app, not the role of the machine.

## Settings › Machines › Automations

The last row of the My machines card tells which Mac runs the automations. The row shows only when the group has two or more machines.

| Pill | Button | Meaning |
|---|---|---|
| Run on mbp, the home | | The daemon of mbp, the home, runs the automations. Each Mac shows this pill. |
| Paused · home offline | Retry | This Mac cannot reach the home daemon. **Retry** connects to the home again now. |

The app on the home Mac cannot be a client. Its Mode row is off and says why.

Only the app on the home Mac shows **Make home** in the row menu of a machine. A confirm tells that the store and the automations move. It also gives the command `oversire group home <machine>` for a terminal on any Mac.

When a project has **Autopilot** on, Work › Queues tells where it runs. See [autopilot.md](autopilot.md).

`oversire group show` tells who runs the automations: "automations: mbp". Before the daemon has the state of the app, it tells "automations: wait for the OverSire app on mbp".

## Recover the home

Only the home can change the home. When the home machine is lost for good (a dead disk, a stolen Mac), no machine can take its place. Run one command on a WORKER:

```
oversire group recover-home --from <machine>
```

The command makes that Mac the home, but only when two conditions are true:

1. The old home does not answer `GET /v1/whoami` on any of its addresses.
2. Its `lastSeen` in the roster is 15 min ago or more. `--force` goes past this condition.

A Windows machine cannot be the home. Thus it refuses `recover-home`, and it refuses a move with `oversire group home`.

The command prints the old home and asks you to type its name. `--yes` asks nothing and needs `--from`. The app has no button for a recovery, because a recovery is rare and can harm data. The apps push their stores to the new home. A recovery writes one `group.home_recovered` row.

When the old home comes back, its pull of the roster moves the home away from it: it is a WORKER now. The roster has `homeEpoch`, which goes up at each change of the home. A merge takes `home` from the side with the higher `homeEpoch`. Thus the old home cannot set its stale `home` again, also when it raised its own `version` while it was away.

Settings › Machines shows a banner one time for each `group.home_recovered` row. On a WORKER, the Automations row names the command when the home has been offline for 15 min or more.

## Shared results

The owner writes the AI results to the synced store, collection `ai-outputs` (`AIOutput` in `Contract/schema/store.json`). There is one record for each kind and subject:

| Kind | Subject | Body |
|---|---|---|
| `ci-explanation` | the run | the failure reason |
| `ci-digest` | `today` | the digest of the day |
| `session-status` | the item key | the status of its session |
| `ci-flaky` | the repo and the workflow (`repo\|workflow`) | empty; `at` is the last flaky run |

The other apps read the records. When the hash of the text agrees, they make no AI call. A dismiss of the digest stays on the Mac where you dismiss it.

## Start keys

The queue and the ▶ start send the start key `work:<KEY>`. Enhance sends `enhance:<KEY>`. Refine on an intake item sends `refine:<KEY>`. The daemon keeps at most one live session for each key. Thus two apps that start one item get one session, also during a change of the owner.

The Intake row of an Enhance run shows the machine of the session when it is not this Mac, for example **Enhancing on mbp · 2m**. Each app reads the same session from the daemon.
