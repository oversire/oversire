# Automations

When you use OverSire on two or more Macs of one group, only one app runs the automatic actions: the app on the home Mac. The other apps show the results. Thus two Macs do not start the same agent, write the same Plane comment or pay for the same AI job (OVERSIRE-319, OVERSIRE-1023).

## What is an automatic action

- **Autopilot** of each project (the header switch), and **Pause all** (the Work page). See [autopilot.md](autopilot.md).
- **Enhance vague items**: the auto start of Enhance on a new intake item. The home daemon does it.
- **Cleanup**: the automatic removal of done worktrees.
- **Plane write-back**: the status, the session comment and the PR links that OverSire writes to Plane.
- **Parent guard**: a Done parent with open sub-items goes back to its last open state, with one comment (Settings › General). The guard does this one time for each close. If you close the parent again, it stays Done.
- **Epic auto-close**: an open epic with all its items done goes to Done (Settings › Project › Epics, on by default). It does this one time for each change to "all items done". If you reopen the epic, it stays open until an item opens. An epic with no items never closes. The first run closes each epic that is ready to close. The next poll writes `epic.closed` with the actor `epic-auto-close`.
- **AI jobs**: the CI failure reason, the CI digest and the session status. The daemon of the home runs them, also when the app is closed.

An action that you start with a click runs on the Mac where you click. A click is never an automatic action.

## The lease

The home daemon of the group (Settings › Machines, the HOME chip) keeps the lease `automations`. The home daemon keeps it also when the group has a cloud.

1. Only the app on the home machine asks for the lease.
2. The other apps only read the holder.
3. When the home app quits or sleeps, it gives the lease back, and the automations pause.
4. To move them, make another machine the home.

The app on the home asks at the start and each 30 s, through its local link. The time limit of the lease is 90 s. The daemon refuses the lease to an app of another machine (403). That app then reads the holder.

Each automatic action asks the owner first. An app that is not the owner does nothing. The owner stops 10 s before the end of its lease, so that a late renew does not overlap a new owner. When the owner does not renew, the lease ends after 90 s. Then the automations pause. An action that started before the owner quit runs to its end.

The daemon routes are in the README of the CLI (section "Leases").

## The roles of a machine

Each machine of the group has one role. Settings › Machines shows it as a chip with its name.

| Chip | Machine | Shown on |
|---|---|---|
| HOME | The home of the group (`group.home`). Its daemon keeps the store and the lease. Only its app runs the automations. | The machine row |
| WORKER | Another member of the group. Its app shows the results of the automations, in Full mode or in Client mode. | The machine row |
| CLIENT | A machine with an `app` or `cli` device and no member daemon. Its devices get their data from the home. | The device row (APP or CLI) |

A machine that has a member is never a CLIENT, also when it has devices. A member can also show CLIENT with an eye: the home saw that its app read the data of the home in the last 10 min. That chip tells the Client mode of its app, not the role of the machine.

## Settings › Machines › Automations

The last row of the My machines card tells which Mac runs the automations. The row shows only when the group has two or more machines.

| Pill | Button | Meaning |
|---|---|---|
| Run on this Mac | | This app is on the home Mac and holds the lease. |
| Run on mbp, the home | | The app on mbp, the home Mac, runs the automations. This Mac shows the results. |
| Paused · OverSire is closed on mbp | | The app on the home Mac (mbp) is closed. No Mac runs the automations. Open OverSire on mbp. To move the automations, make another Mac the home. |
| Paused · home offline | Retry | The app cannot reach the home daemon. No app runs the automations, so that two Macs do not do the same work. They start again when the home is online. **Retry** asks the home daemon now. |

The app on the home Mac cannot be a client. Its Mode row is off and says why.

Only the app on the home Mac shows **Make home** in the row menu of a machine. A confirm tells that the store and the automations move. It also gives the command `oversire group home <machine>` for a terminal on any Mac.

When a project has **Autopilot** on and the app on the home runs the automations, Work › Queues tells it: **Autopilot runs on mbp, the home.** When the app on the home is closed, it tells **Autopilot waits for OverSire on mbp.** When the home daemon is offline, it tells **Autopilot waits for devbox.** with **Retry**. See [autopilot.md](autopilot.md).

Before the first read of the group, the automations also wait. A Mac with no group (one machine) is always the owner.

## Recover the home

Only the home can change the home. When the home machine is lost for good (a dead disk, a stolen Mac), no machine can take its place. Run one command on a WORKER:

```
oversire group recover-home --from <machine>
```

The command makes that Mac the home, but only when two conditions are true:

1. The old home does not answer `GET /v1/whoami` on any of its addresses.
2. Its `lastSeen` in the roster is 15 min ago or more. `--force` goes past this condition.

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

The other apps read the records. When the hash of the text agrees, they make no AI call. A dismiss of the digest stays on the Mac where you dismiss it.

## Start keys

The queue and the ▶ start send the start key `work:<KEY>`. Enhance sends `enhance:<KEY>`. Refine on an intake item sends `refine:<KEY>`. The daemon keeps at most one live session for each key. Thus two apps that start one item get one session, also during a change of the owner.

The Intake row of an Enhance run shows the machine of the session when it is not this Mac, for example **Enhancing on mbp · 2m**. Each app reads the same session from the daemon.
