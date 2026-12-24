# Review gate

An agent ends a task with commits in its worktree group. It does not merge. The `ship` command of the `oversire` skill is the one exception: it merges with `oversire review merge` after its own tests pass. The app also merges for autopilot (see "Autopilot merges"). You review the diff in OverSire from any of your Macs, comment in batches, and merge on the machine of the session (OVERSIRE-365). A plan gets the same gate before the code starts.

The daemon of the session machine does the work: it computes the diff, keeps the comments and the rounds, sends each round to the agent, and merges. The app reads it over `/v1` on loopback or Tailscale. The daemon never pushes. The routes and the commands are in the README of the CLI, section "Reviews". The wire bodies are in `Contract/schema/review.json`.

## The flow

1. The agent commits in `.wt/<KEY>/` and runs `oversire review ready --note "<one line>"`. For a plan, it runs `oversire review ready --key <KEY> --kind plan --plan .oversire/plans/<KEY>.md`.
2. The daemon sends `review.ready`. The group shows in Work › Review.
3. You open it. You add comments to a pending batch. Nothing goes to the agent yet.
4. You click **Submit review** and pick a verdict:
   - **Request changes** sends the batch as one prompt to the session of the key. This is one round.
   - **Approve** on code opens the Merge sheet. **Approve** on a plan sets the item and its sub-items to Todo.
5. The agent answers each comment with `oversire review reply <id>`, fixes the code or the plan, and runs `oversire review ready` again. The next round starts.

## Work › Review

The Review tab of the Work page has these groups:

| Group | What it holds |
|---|---|
| Plans to approve | Plans that wait for you. |
| Code to review | Groups that wait for you. |
| Waiting for the agent | Rounds that went to the agent and have no answer yet. |
| Conflict | Merges that stopped on a conflict. |
| Merged, not pushed | Base branches with local commits that the remote does not have. Push them yourself. |

The Status card of an item shows a base that is not pushed only when its commits name the item or a sub-item. A commit names an item in its message (`(OVERSIRE-383)` or the trailer `Item: KEY`), or the base reflog names a merged branch such as `oversire-383`.

Each row shows the key, the title, the machine, the round, the number of pending comments, the repositories with their `+added −removed`, and the merge mode. The glyph and the word tell the state, not only the color.

## Code review

The Changes page of an item shows the files of each repository of the group: added, modified, deleted and renamed files, and the files that are not committed yet.

- Click a line, or drag over lines, to add a comment. The comment goes to the pending batch.
- Mark a file as viewed. The mark stays until the file changes. See "Viewed files".
- A binary file and a very large diff show a note in place of the lines.

### Folds

The diff shows each change with 3 lines of context above and below. A fold row hides each other run of unchanged lines. The fold row shows `@@ −a,b +c,d @@ fn` of the lines below it and the number of hidden lines. `fn` is the last line above that starts with a letter, `_` or `$` (the default rule of git).

| Button | Lines that open | Line that stays in place |
|---|---|---|
| Show 20 lines below | The first 20 hidden lines | The line above the fold |
| Show 20 lines above | The last 20 hidden lines | The line below the fold |
| Show all N lines | All hidden lines | The line below the fold, or the line above the last fold |
| Unfold | All hidden lines of a fold of 20 lines or fewer | The line below the fold |

The top fold has no "below" button and the bottom fold has no "above" button. On a fold row, Return does the first button. The open lines stay open until the review changes. **Full file** in the header shows all lines. When you turn it off, the lines that you opened stay open.

An older daemon gives only the changed hunks. Then the fold rows have no buttons, Full file is off, and the hint tells you to update `oversire` on that machine.

### Large view and file switch

- ⇧⌘M or the arrows at the right of the header show the diff in a large view over the page. Esc, a click outside the card, or ⇧⌘M again closes it. The large view closes when you leave the page.
- In the large view the header shows `‹ path ▾ n / m ›`. ‹ › and ⌥⇧↑ / ⌥⇧↓ go to the previous or the next file, in the order of the file panel.
- ⌘P, or a click on the path, opens the file switch. Type to filter, ↑ ↓ to move, Return to open, Esc to close.
- In the large view the file panel shows at the left of the diff. The sidebar button at the left of the header, or ⌃⌘S, hides or shows it. The app keeps the choice. Outside the large view, ⌃⌘S toggles the app sidebar. With the panel, the header has no file buttons, file count or pending count: the tree shows them.
- In a comment field, the arrows and Esc go to the field.

### Steps through the changes

- ⌥↓ and ⌥↑, or the ˄ ˅ buttons in the header, go to the next or the previous change. A change is a run of added and removed lines.
- The counter between the buttons shows `2 / 4`. With no current change it shows the number of changes, or "No changes".
- Past the last change of a file, ⌥↓ opens the next file of the file panel at its first change. Before the first change, ⌥↑ opens the previous file at its last change. A file with no changes is a stop too.
- At the end of the review the app beeps, and the counter shows "Last change" or "First change". VoiceOver reads "This is the last change of the review."
- The current change has a 3 px blue bar at the left and a stronger fill. A new file has no current change.

### Viewed files

- **Next** in the header of the large view marks the file as viewed. Then it opens the next file of the file panel that is not viewed. It skips the viewed files and wraps at the end.
- ⌥V does the same in the normal view and in the large view. In a comment field, ⌥V types a letter.
- When all files are viewed, the large view shows "All viewed" in place of Next.
- The daemon keeps a hash of the file with the mark. When the file changes, the mark goes. The file then shows "Changed since viewed" in the header and an orange ↻ in the file panel. A new mark or an unmark clears it.
- The "Not viewed" and "Viewed" chips in the file panel hide or show each group. A file that changed since the mark counts as not viewed.
- The file panel shows "3 of 10 viewed".
- Each mark writes a `review.viewed` row. An unmark writes a `review.unviewed` row. When a change clears the mark, the actor of the `review.unviewed` row is `system`.
- In the normal view the header is narrow. It shows the change count as a number, the ↻ as an icon only, and no pending chip.

### Ruler

- A 12 pt bar at the right of the diff shows where each change is in the file. Green is an added change, orange is a removed change, and half and half is both. The current change has an outline.
- The gray thumb shows the part of the file that is on the screen.
- A click on a mark goes to its change. A click on other space scrolls the diff to that point.
- Each mark is a button for VoiceOver, with the label "Go to change 2: 1 added, 1 removed". The tooltip shows the same text.

## Plan review

The Plan page shows the plan in blocks, one block for each `##` heading, and the sub-items that the plan proposes. Comment on a block. Approve sets the item and its sub-items to Todo, so that the queue can take them.

## Rounds and delivery

A round goes to the session of the key:

| Session | Delivery |
|---|---|
| Idle | The prompt goes at once (`sent`). |
| Working | The prompt waits for the end of the turn (`queued`). |
| Ended, or none | A new session starts in the same place: the group for code, the project root for a plan (`newSession`). |

A second batch waits behind the first. When a delivery fails, the round shows the error, and the comments stay with the round. A round also repeats each comment of an earlier round that went to the agent and has no answer, for example when the session ended in the round.

The code session has the start key `work:<KEY>`. The plan session has the start key `plan:<KEY>`. Thus plan comments go to the Plan session and code comments go to the work session. One Plan session of many items has the start key `plan:<KEY>+<KEY>`: the plan comments of each item go to it (OVERSIRE-1087).

**Post to tracker** in the Submit sheet also posts the round as a comment on the item.

## Merge

The Merge sheet shows the merge mode of each repository:

| Mode | Meaning |
|---|---|
| Fast-forward | The base did not move. The daemon moves the base branch to the branch of the group. |
| Rebase | The base moved, and `git merge-tree` finds no conflict. The daemon rebases the branch, then fast-forwards. |
| Conflict | The rebase has conflicts. **Fix with agent** sends the conflict files to the session. The agent rebases and runs `oversire review ready` again. |

The merge is all or none: when one repository fails, the daemon merges none. The repositories merge in the order of `review.order` in the daemon config, for example `["agent-binder", "cli", "oversire", "cloud"]`. A repository that is not in the list merges after them, in alphabetic order. **Remove the group** removes the worktrees and the links of `.wt/<KEY>/` after the merge. A file that is not a link, for example `.wt/<KEY>/.claude/`, keeps the folder: the merge is done, and OverSire tells you that the group stays. After a merge from the app, OverSire sets the item to Done. The daemon never pushes: the base branch shows under "Merged, not pushed".

### Merge from the CLI

`oversire review merge <KEY>` uses the same engine. The merge order, the all-or-none rule, the rebase and the group removal are the same. The calling agent session names itself in `caller`. The merge check skips that session only. Another working session of the key still stops the merge. The rows `git.merge` and `item.shipped` have `actorType: agent`. OverSire does not set Done for this merge: the agent does. Nothing is pushed.

### Autopilot merges

When autopilot is on for a project, the app merges each item of the project whose code review passes (see [autopilot.md](autopilot.md)). It uses the same engine, the merge order, the all-or-none rule and the rebase, in local mode only. The daemon writes the same `git.merge` and `item.shipped` rows as for a merge from Work › Review. OverSire sets the item to Done. Nothing is pushed.

## After the merge

A local merge keeps its changes in git. The daemon copies no diff. For each repo it saves the range of the merge: the path of the primary checkout, the base, the head of the base before the merge (`from`) and after it (`to`), the commit count, and the mode. A hidden ref `refs/oversire/landed/<key in lower case>/<repo>` points at `to`. The ref keeps the commits, also when the base moves or the branch goes.

- The Changes of a merged review come from `from..to` in the primary checkout. They work after the group is gone. If a commit is gone, the daemon says so, and the counts stay.
- `GET /v1/reviews?merged=1` lists the merged reviews. `pushed` is true when `to` is on `origin/<base>`. The daemon reads only the last known origin and does no fetch. A read of the detail refreshes the value.
- A merged review is read only. The daemon refuses a comment, a viewed mark and a submit.
- The `source` of a range tells how sure it is. `merge`: saved at the merge. `reflog`: found in the reflog of the base. The range is exact. `count`: an estimate from the commit count, checked with `git rev-list`. `none`: no range.

Each daemon backfills its own old merges at start, one time for each record. It reads the `git.merge` rows of the item and the reflogs. It also makes a small merged record for a `git.merge` row with an item and no record, when the row merges the branch `<key>`, `<key>/<slug>` or `<prefix>/<key>`. `oversire review backfill --dry-run` shows what it finds. The rows keep the commit and the base in their id, so the backfill works when the payload is gone after 90 days.

## Pull request mode

A project reviews its code in one of two modes (OVERSIRE-615). The setting is in Project settings › Review › Code review. It is stored on this Mac, not in the tracker.

| Setting | Meaning |
|---|---|
| Auto | OverSire reads the workspace folder. One git repo is pull request mode. A folder of many repos is review in OverSire. No folder is unknown. |
| In OverSire | The flow above. Work › Review merges locally. Nothing is pushed. |
| Pull request | Agents push the branch and open a pull request on GitHub. The team reviews and merges there. |

The extra settings of pull request mode are the base branch of each repo, the merge method (squash, merge commit or rebase), "Ship merges the PR when CI passes" and "Remove the worktree after the merge". An empty base uses the default branch on GitHub. "Review sub-items in the parent" has no effect in this mode: each item has one PR.

Autopilot refuses to turn on for a project in pull request mode, because it merges on this Mac only (see [autopilot.md](autopilot.md)).

The steps of an agent:

1. `oversire review ready` pushes the branch. The daemon opens the pull request with `review.openPR`, or it updates the open one. It adds the link to the item and sets the item to In review. The repo must be in Project settings › Links › GitHub, or add it with `oversire project links --add OWNER/REPO`.
2. CI runs on GitHub. Work › Review shows "Pull request #N" for each PR and opens it on GitHub. The Merge button does not show for a review in pull request mode. A merge from Work › Review fails with a message that tells you to merge on GitHub or with ship.
3. `ship` calls `review.mergePR` when "Ship merges the PR when CI passes" is on. The call checks that the head commit is the one that the review checked. A refusal of GitHub (for example a missing approval) returns `Refused: <reason>`. When the setting is off, an agent cannot merge: a person merges on GitHub.
4. A PR that merges, on GitHub or with `review.mergePR`, makes the daemon of home set the item to Done. A review with many PRs waits until all are merged. When one machine of the group does not answer, the daemon tries again each 5 minutes. The daemon then tells the daemon of the review, which removes the worktree group when "Remove the worktree after the merge" is on. The group stays when a session works in it, when it has changes that are not committed, or when a branch is not at the pull request head. A restart of the daemon does not lose a merge: it reads each open PR again.

The daemon of home sees a merge on GitHub only while it owns the automations. No app is necessary.

`oversire ticket skill` prints one line "Review: ..." in the section "This session". The line follows the setting:

- `- Review: pull request. Base: main. Merge: squash. Ship merges: yes.`
- `- Review: in OverSire. Ship merges locally. No push.`
- `- Review: unknown. Set the workspace folder in Project settings › Links, or run: oversire project links --root DIR.`

Project settings › Review shows the folder, the repos and the mode that the home daemon gives. On a client, a chip "On <source>" tells which Mac answered. A change on the page goes to the daemon. When the daemon does not answer, the page shows a note and a Retry button. The page reads the daemon again when you open the section, after a change and on Retry.

`oversire project review` gives the same line and changes the setting. `oversire project links` shows and changes the Links card: the GitHub links, the workspace folder and the branch template.

## Two Macs

The comments and the rounds live on the daemon of the session machine. Each Mac in "My machines" sees the same reviews, the same pending batch and the same rounds. A Mac with no access to the daemon (no Tailscale) sees no reviews of that machine.
