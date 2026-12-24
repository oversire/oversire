# Autopilot

Autopilot runs the queue of a project with no stops (OVERSIRE-1097). A switch in the header of the project turns it on. Then OverSire takes the ready items of the project in map order, in N slots. For each item it plans (only an item with no spec), ships, merges to the base branch on this Mac and sets Done. Then it takes the next item. It never pushes.

Each project has its own switch. A pause stops the new starts of one project until a time. **Pause all** stops the new starts of all projects until a time, and each switch stays as it is.

An agent cannot turn autopilot on alone: the app asks you, unless you let agents do it for that project. See "Agents".

## What autopilot does

```mermaid
stateDiagram-v2
    [*] --> Off
    Off --> On: switch on (an agent asks, you confirm)
    On --> Paused: Pause or Pause all (1 h to Monday 09:00)
    Paused --> On: Resume, Resume all, or the time comes
    On --> Off: switch off
    Paused --> Off: switch off
```

| Step of one item | What autopilot does | It stops this item for |
|---|---|---|
| Plan | Runs the Plan runbook of the project. Only for an item with no spec. | a decision, review gaps after the rounds, an account limit |
| Plan review | A plan that passes its review goes on to Ship (the default), or stops for you (a setting of the project). | "stops for me" |
| Ship | Runs the Ship runbook of the project. | a failed test, review gaps, a step that ends with no verdict |
| Merge and close | Merges locally with the review settings of the project, removes the group, sets Done. | a merge conflict |
| Next | Takes the next ready item of the map order. A merge unblocks items, so the order changes. | — |

- **The order** is the map order: the pins first, then the critical items, then the items with the least slack, then the items that unblock the most work. An item with a hold (an open blocker, a session that runs, a busy area) is not ready. It joins the order when the hold goes.
- **The slots** are the sessions of the project that run at one time (1 to 4). Your own sessions do not use a slot.
- **One item that needs you does not stop the others.** The slot of a stopped item is free at once.
- **A scope that is done turns autopilot off.** A scope is the items of one epic (`--epic`) or a list of keys (`--keys`). A project with no scope stays on.
- **Paused, paused in all projects or off:** no new item starts and no merge runs. The running steps finish. The order and the pins stay.

## Turn it on

You can turn autopilot on in three places:

- **The header switch.** The header of the project page has **Autopilot** on each tab (Plan, List, Board) and each Plan segment (Summary, Map, Timeline, Queue). The switch shows the state: `off`, `● on · 2 slots`, `‖ paused · until 16:45` or `‖ all paused · until Mon 09:00`. **Pause ▾** opens the pause menu.
- **Settings › Projects › <project> › Queue.** The same switch, with the switch **Let agents turn on autopilot**.
- **The command** `oversire autopilot on`, from a terminal or from an agent session.

```bash
oversire autopilot on [--project P] [--slots N] [--epic E | --keys K,K...] [--plans auto|review]
oversire autopilot on --dry-run
```

- With no `--project`, the command takes the project of the working folder.
- `--slots N` sets the slots of the project (1 to 4).
- `--epic E` takes the ready items of one epic. `--keys K,K` takes these items.
- `--plans auto` lets a plan that passes its review go on to Ship. `--plans review` stops it for you.
- `--dry-run` prints the order, the runbooks, the merge rule, the stop rules and the forecast. It changes nothing.

In an agent session, type `/oversire autopilot carromator`, or say "auto mode, work on this project". The skill shows the dry run, then turns autopilot on. See "Agents".

The Queue page (Plan › Queue) shows the state in a strip: what runs, how many slots are busy, how many items merged today, and what needs you. When autopilot is off, each row of **Up next** has a **Start** button. With autopilot on, the first row has the mark **next**.

The app refuses to turn on, and the text names the fix, when:

- the project reviews code in pull requests (Project settings › Review),
- the project has no Orca workspace (Settings › Projects),
- the project has no Ship runbook (Settings › Runbooks),
- no daemon answers on this Mac.

## Pause

**Pause ▾** in the header gives five times. **Pause all ▾** gives the same five.

| Menu | The pause ends |
|---|---|
| 1 hour | In one hour. |
| 4 hours | In four hours. |
| Until tomorrow 09:00 | Tomorrow at 09:00. |
| 1 day | In one day. |
| Until Monday 09:00 | The next Monday at 09:00. |

- During a pause, no new item starts and no merge runs. The running steps finish.
- The order and the pins stay. Autopilot comes back at the time by itself.
- **Resume** ends the pause now.
- The Queue page shows **‖ Paused until Mon 09:00. No new item starts.** The first row of **Up next** has the mark **after the pause**.

```bash
oversire autopilot pause 1h|4h|1d|until 09:00|until tomorrow|until mon [--project P]
oversire autopilot resume [--project P]
```

The command accepts more forms than the menu: `1h` to `72h`, `1d` to `7d`, `until HH:MM` (a time that passed is tomorrow), `until tomorrow` and `until mon` to `until sun` (each at 09:00).

## Pause all

**Pause all** stops the new starts of all projects until one time. It needs no confirm.

| Place | What you see |
|---|---|
| Work › Items, the header | **Pause all ▾** when a project has autopilot on. During the pause: **‖ All paused until Mon 09:00 · Resume all**. |
| The menu bar popover, above the buttons | **● Autopilot on in 2 projects · 3 running** with **Pause all ▾**, or **‖ All paused until Mon 09:00** with **Resume all**. |
| The Queue page of each project | **‖ All paused until Mon 09:00. No new item starts in any project.** with **Resume all**. |
| The header of each project that is on | **‖ all paused · until Mon 09:00** with **Resume all**. |

The line shows only when a project has autopilot on, or the global pause holds.

```bash
oversire autopilot pause --all 1h|4h|1d|until 09:00|until tomorrow|until mon
oversire autopilot resume --all
```

- The global pause wins over the state of each project: no new item starts in any project, and no merge runs.
- The switch of each project stays as it is, so autopilot comes back at the time by itself.
- **Resume all** ends the global pause now. A project with its own pause stays paused.

## Stops

Autopilot stops one item and goes on with the other slots. The item shows in **Needs you** on the Queue page, with its step, its note and the buttons **Open item** and **Skip item**. A stopped item takes a slot again when a run of the item runs. Autopilot closes the item when it is merged or Done.

| Stop | Why | What you do |
|---|---|---|
| ◆ decision | A gate of a step waits for you. | Approve the gate in Needs you. |
| ? question | A step asks a question. The slot is free while the item waits. | Answer the question. The item takes a slot again when the step goes on. |
| ▲ review gaps | The review still finds gaps after its fix rounds. | **One more round**, or **Mark pass**, on the runbook card. |
| ! blocked | The agent gave the verdict `blocked`, for example because a test fails. | Open the session. Fix the cause, then **Retry step**. |
| ! step ended | The session ended with no verdict. | **Mark done ▾**, or **Retry step**. |
| ■ plan review | The plan passed its review, and the project stops plans for you. | Read the plan in Work › Review › Plans to approve. |
| ! merge conflict | The code conflicts with the base branch. | **Fix with agent** in Work › Review, then merge the item there. |
| ■ account limit | An agent of a step is at its account limit. | Wait for the reset. The item runs again when its session continues. |
| ! failed start | The runbook of the step did not start. The note says why. | Fix the cause, then start the runbook of the item. Autopilot follows the item again. |

**Skip item** tells autopilot to no longer follow the item, until the next turn on. A running step of the item goes on. The command is `oversire autopilot skip KEY`.

An account limit also holds the new starts that use that agent. The Queue page shows one line for each: "■ claude-max is at its limit until 14:00. No new Ship starts until then." `oversire autopilot` prints the same fact as a note. Autopilot starts the items again at the reset.

## Agents

An agent turns autopilot on with `oversire autopilot on` or `/oversire autopilot`. The app asks you first, because autopilot starts sessions and merges code.

1. The agent runs `oversire autopilot on --dry-run` and shows you the plan: the order, the runbooks, the merge rule, the stop rules and the forecast.
2. The agent runs `oversire autopilot on`. The daemon keeps the question. The app opens the Queue page of the project and shows a sheet: **Turn on autopilot for <project>?**, the agent that asks, the plan in short form, and **Dry run…** for the lines of the dry run.
3. Click **Turn on** or **Cancel**. The sheet has the check box **Let agents turn on autopilot for this project with no question**. With no app, answer with `oversire autopilot answer yes|no|always [--project P]`. An agent cannot answer.

- `oversire autopilot on` prints "Waits for your yes in OverSire…" and reads the state again for at most 10 min. The question stays after a restart: your answer applies when it comes.
- **Turn on** turns autopilot on and writes `autopilot.turned_on` with `asked: true` and `confirmed: true`. **Cancel** writes `autopilot.declined`, and the command ends with "You said no in OverSire."
- When you do not answer in 10 min, the command ends with "No answer yet". The question stays open in the app.
- With **Let agents turn on autopilot** on, no sheet comes and the command ends at once. The setting is in Settings › Projects › <project> › Queue, and in `oversire autopilot agents on|off [--project P]`. A change writes `project.settings_changed` with the field `autopilotAgents`.

Pause, resume, Pause all, Resume all and off need no confirm.

## Merge

The home daemon merges an item of autopilot when its code review passes. It uses the review settings of the project (Project settings › Review): the base branch, the local merge method (fast-forward or rebase) and **Remove the worktree after the merge**. Squash is for pull requests only. A project in pull request mode refuses to turn on.

- The merge is local, on the Mac that runs the sessions. Nothing is pushed. The base branch shows under "Merged, not pushed" in Work › Review. Push it yourself.
- After the merge, the daemon sets the item and its sub-items to Done. It writes `autopilot.item_merged`.
- A merge conflict stops the item. See "Stops".

## Which machine runs it

The daemon of the home runs autopilot (see [automations.md](automations.md)). It starts, approves, merges and sets Done, also with the app closed. The switch of each project and the global pause are synced records: a change on one Mac reaches the home.

- The Queue page of a project with autopilot on tells where autopilot runs: **Autopilot runs on mbp, the home.** When the home daemon is offline, it tells **Autopilot waits for mbp.** with **Retry**. Until the home daemon has the state of the app, it tells **Autopilot waits.**
- When the app quits, the running steps go on, and new items start too.
- A step can run on another machine of the group ("Run sessions on"). When that machine does not answer, the item waits. It keeps its slot, and it does not stop.

## The log

Each change of autopilot writes a row in the events table of the home daemon (see [events.md](events.md)).

| Kind | Domain | When |
|---|---|---|
| `autopilot.turned_on` | human | You or an agent turns autopilot on. The payload has `asked` and `confirmed` for an agent. |
| `autopilot.turned_off` | human | You or an agent turns it off, or a scope is done (`reason: scope-done`). |
| `autopilot.paused` | human | You or an agent pauses a project. |
| `autopilot.resumed` | human | You or an agent resumes a project, or the pause ends (`reason: pause-ended`). |
| `autopilot.declined` | human | You click Cancel on the sheet of an agent. |
| `autopilot.paused_all` | human | Pause all. |
| `autopilot.resumed_all` | human | Resume all, or the global pause ends. |
| `autopilot.item_started` | system | Autopilot starts the Plan or the Ship runbook of an item. |
| `autopilot.item_stopped` | system | Autopilot stops an item, with the reason and a short note. |
| `autopilot.item_merged` | system | Autopilot merges an item. |
| `autopilot.item_skipped` | human | You or an agent skips an item. |

```bash
oversire autopilot                     # the state of one project: what runs, what needs you, what is next
oversire autopilot --all               # all projects and the global pause
oversire autopilot log [--project P] [--since T]
```

`oversire autopilot log` shows the rows of a project and the rows of the global pause, oldest first. `--since T` is `today` (the default), `Nh`, `Nd` or `YYYY-MM-DD`. The command reads `GET /v1/events/rows?kinds=autopilot.*` and keeps the rows of the project. The **Log** section of the Queue page shows the last rows.

## Refusals

| Text of the app | Fix |
|---|---|
| `<project> reviews code in pull requests. Autopilot merges only on the home.` | Set the review of the project to In OverSire, or keep autopilot off. |
| `<project> has no Orca workspace. Set it in Settings › Projects.` | Set the workspace folder of the project. |
| `<project> has no Ship runbook. Set it in Settings › Runbooks.` | Give the project a Ship runbook. |
| `No daemon answers on this Mac.` | Start the daemon (`oversire daemon status`). |
| `Autopilot is off for <project>.` | A pause needs autopilot on. Turn it on first. |
