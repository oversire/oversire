# Runbooks

A runbook takes one item through fixed steps (OVERSIRE-349). Each runbook ends at a review gate in Work › Review (OVERSIRE-365). The agent of a runbook step does not merge. (Only the `ship` command of the `oversire` skill merges, and the app for autopilot. See [review.md](review.md).) You review the diff or the plan, and you merge from OverSire. Each step is a new agent session in the workspace of the item. The daemon of the sessions machine (Settings › Machines › Run sessions on) runs the steps. You answer the questions and approve the gates in Needs you.

The daemon side (routes, the engine, `oversire step done`) is in the README of the CLI, section "Runbooks". The wire bodies are in `Contract/schema/runbook.json`.

## A runbook

A runbook is a list of steps. Each step has:

- an id and a name, for example `review` and "Review Implementation",
- an agent: a name of the Start menu (Settings › Agents),
- a prompt with `{done}`: the agent runs `{done}` to end the step,
- `pauseBefore`: a gate. The run waits for your approval before the step,
- `review`: the step is a review. Its verdict is `pass` or `gaps`. `fix` names the fix step after it, and `rounds` is the fix round limit.

The prompt can use `{key}`, `{url}`, `{title}`, `{item}`, `{workspace}`, `{project}`, `{round}`, `{notes}`, `{group}`, `{worktree}` and `{done}`. `{notes}` holds the notes of the start and the note of each step before. `{group}` is the worktree group of the item, `.wt/<key>`. `{worktree}` is the old name of `{group}`.

## Plan and Ship

A new config has three runbooks (OVERSIRE-373, OVERSIRE-640). You can change them.

| Runbook | Steps | Ends with |
|---|---|---|
| Plan | Plan, Review Plan, Implement Plan Fixes | `oversire review ready --kind plan`: the plan waits in Work › Review › Plans to approve. |
| Ship | Implement, Review Implementation, Implement Fixes | `oversire review ready --kind code`: the group waits in Work › Review › Code to review. |
| Fix | Make the change, Review the change, Fix the gaps, Hand off | A PR, or `oversire review ready --kind code`, by the Review line of the project. |

A step that names an agent that does not exist is a warning, not an error (OVERSIRE-1080). The step runs the default agent of the app. The Runbooks page shows the warning with a Fix button.

- **Plan** writes no code. The agent writes the plan to `.oversire/plans/<KEY>.md`, with a `##` heading for each part, makes the sub-items and posts the plan as a comment. When you approve the plan, OverSire sets the item and its sub-items to Todo.
- **Ship** works in the group `.wt/<parent key>`. It does the sub-items one after the other, in the plan order, in the same group. Each commit has an `Item: <KEY>` line, so that the review shows the sub-item of each commit.
- **Fix** starts from Insights › Findings › Fix in a session. The item body holds the finding. The agent changes only the CI or setup files and runs `oversire verify` before each commit. An old config gets Fix one time. When you delete it, Restore defaults adds it again.
- The review step of Plan and Ship runs `oversire review ready` when it finds no gaps. The fix step runs it at its end.

The Plan button of an item or an intake item starts the same plan as a talk: one session with the start key `plan:<KEY>`. On an intake item, the agent accepts the item first, with the same ID. See [enhance.md](enhance.md) for the ladder Enhance, Plan, Ship.

Ship on an item in Backlog or Triage asks **Plan first, or ship as is?** Plan first opens the Plan session. Ship as is starts Ship. A start at a later step does not ask.

### Plan many items together

A chain of items that share decisions gets one plan (OVERSIRE-1088). On the Map, select the items and choose **Plan N together** in the right-click menu. A human can also run `oversire session plan CAR-165 CAR-166 CAR-167 CAR-168 --why "<one sentence>"`.

- It is one interactive session, not a runbook run. The agent of step 1 of the Plan runbook of the project plans each item, in the order that you give. It takes at most 20 items of one project.
- The session is the pane "Plan · CAR-165 +3" in the tab of the epic of the items. With no shared epic, it opens in its own tab of that name. A toast says where, with **Open**.
- The agent writes one plan file for each item, edits each item, and hands off each plan with `oversire review ready`. Each plan comes to Work › Review on its own. A plan comment goes back to this session.
- An item with a live session stays out. Stop that session first.

### The move from Full

A config from before OVERSIRE-373 has Full, Small and Plan only. The first start moves them:

- Full becomes Ship: the steps from Implement on. The gate before Implement goes, because the plan review is the gate now.
- Plan only becomes Plan.
- Small goes when it has the old default steps, because Ship is the same. An edited Small stays.
- A step prompt that is the old default gets the new default. An edited prompt stays.
- A queue entry or a project that names `full`, `small` or `plan-only` gets Ship or Plan.

Settings › Runbooks shows a note about the move until you close it.

## How a run goes

1. You start a run: item page › Start in Orca ▾ › Run <runbook>, or a queue entry with a runbook. The project default has a check mark.
2. The daemon starts the first step in the Orca workspace of the item key. Each step gets a new terminal.
3. The agent does the work and runs `oversire step done --verdict <verdict> --note "<one line>"`. The daemon starts the next step.
4. A review with `gaps` starts its fix step, and then the review again as round 2. A review with `pass` skips its fix step.
5. The run is done after the last step.

A run stops and asks for you in these cases:

| Card in Needs you | Why | Buttons |
|---|---|---|
| ◆ Approve | The next step has a gate. | **Approve** starts the step at once, also when no queue slot is free. **Open item**. |
| ▲ Review gaps | The review still finds gaps after `rounds` fix rounds. | **One more round** runs the fix step and the review again. **Mark pass** skips the review, and the run goes on after the fix step. |
| ! Step ended | The session ended with no verdict, or the start failed. | **Mark done ▾** gives the verdict for the agent. **Retry step** starts a new round. **Open session**. |
| ! Blocked | The agent gave the verdict `blocked`. | **Retry step**, **Open session**. |

A run that you pause has no card. The Runbook tab of the item shows it.

Each card has the item key and the step name. The glyph and the word tell the kind, not only the color. The menu bar dot lights for a run that waits, and the menu bar label says "N runbooks wait". One notification comes for each gate or pause, after the delay of the question notice (Settings › Agents).

A question of a step session shows the step name, for example "Review Implementation · round 2: Keep the rows?".

## The Runbook tab

The item page has a Runbook tab when the item has a run. It shows:

- the state of the run and Approve, Pause, Resume or Stop,
- each step with its rounds, its verdict and its note,
- the live terminal of the current step,
- for a step that did not start: Change prompt… and the agent,
- for the current step: Retry step, Skip step and Mark done ▾.

## The queue

Add to queue asks for the runbook: Run <runbook> or One session. The queue starts a run for an entry with a runbook.

The queue does not ship an item in the Plane state groups `backlog` or `triage`. It waits in its lane with **◇ Plan first · Backlog**. Approve its plan, or set it to Todo, and the queue takes it. An item in Todo or In Progress ships. An entry with the Plan runbook starts in each state.

A run holds a queue slot only while a step starts, works or asks. A run at a gate or paused frees its slot. The running card of the lane shows a step bar: a filled square for each done step, a ring on the current step, and "n/N · step name".

With autopilot on, the queue starts the next entry when a slot is free. An item with no spec gets Plan, then Ship. A plan that passes its review goes on to Ship (a setting of the project). With autopilot off, paused or all paused, a free slot stays free: you start an entry with **Start**. See [autopilot.md](autopilot.md).

## Settings › Runbooks

The page shows the runbooks as chips above the step table. A chip has "· plan" or "· ship" when a project uses the runbook in that role. The line **Used by** lists the projects and their roles, for example "carromator (to ship) · oversire (to ship)". The Fix runbook shows "Insights › Findings".

The step table has one row for each step: the number, the step, the agent, the model and the effort, the gate and the review.

- Change a step in place: the name, the agent, the gate, the review and the prompt. Each change saves at once.
- Move, add and remove steps. Duplicate, rename and delete a runbook.
- The agent popup shows "name ▲" when that agent does not exist. The column MODEL · EFFORT shows "→ claude · default": the step runs `claude`, the default agent, with the default model.
- The check line under the table lists the problems. "!" and **Problem** mark an error, for example a prompt with no `{done}` or a fix step before its review. "▲" and **Warning** mark a warning, for example an agent that does not exist. A runbook with an error saves, but it does not start. A runbook with a warning starts.
- Each fix of a warning is a button. "Use claude-sonnet" corrects a typo of an agent name. "Make claude-max (opus · max)" makes the strong agent, and "Use claude" sets the default agent. The buttons run the same action as `oversire runbook fix ID --step STEP [--pick N]`. `--all` applies the first fix of each problem. `oversire runbook check ID` lists the problems and their fixes.
- Undo reverts the last change of the editor or of the assistant.

### Plan with and Ship with

Each project has two runbooks. **Plan with** plans an item of the project. **Ship with** ships it. With no setting, a project uses Plan and Ship. The row of the project in Settings › Projects shows the two names, for example "Plan · Ship". Its button "Settings ›" opens the card **Work** of the project settings (OVERSIRE-1082). There, **Plan with** and **Ship with** are popups with the steps of each runbook, next to **One session agent** and **An item with no spec**. Each pick runs `project.setRunbooks`, so Undo on the Runbooks page reverts it. `oversire project runbooks P` shows the values. `oversire project runbooks P --plan ID --ship ID` sets them.

The old link `oversire://settings/agents/runbooks` opens the page.

## The assistant

The assistant can read, make, change, check and start runbooks. The actions are `runbook.list`, `get`, `validate`, `create`, `update`, `delete`, `setDefault`, `undo`, `start`, `status`, `approve`, `pause`, `resume`, `stop`, `retry`, `skip` and `markDone`. The assistant sees the open runbook and the open step of the editor.
