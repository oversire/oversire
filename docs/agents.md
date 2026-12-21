# Agents, accounts and the Agents page

OverSire has three levels for coding agents (OVERSIRE-881). The page Settings › Agents shows them in tabs.

## The levels

| Level   | What it is                                                                 | Example                  |
| ------- | -------------------------------------------------------------------------- | ------------------------ |
| Harness | The CLI that runs the session.                                             | `claude`, `codex`        |
| Account | Who pays and where the calls go: login, provider, base URL, model aliases. | `claude:btd`, `claude:zai` |
| Agent   | A named start setup: account, model, effort, mode, flags, machines.        | `claude-max`, `glm`      |

- An account id has the form `<harness>:<name>`. The harness is the part before the colon.
- An agent points at one account. Many agents can use one account.
- A login is `subscription` (the login of each Mac), `oauth` (a token) or `api_key`.
- A model alias (`default`, `opus`, `sonnet`, `haiku`, `small`) maps to a model name of the provider.

## Where the data lives

- The home daemon keeps the agents, the accounts and the secret values. Each Mac gets them from home.
- A secret value never leaves home except into the env of a session on an allowed machine. The app and the CLI show only the key and the day of the last change.
- A subscription login is not a secret of OverSire. Each Mac keeps its own login.
- An account has a `machines` list. A session on another machine is refused.

## The tabs

| Tab       | What it does                                                                                                |
| --------- | ----------------------------------------------------------------------------------------------------------- |
| Agents    | The table of agents, the editor, the import banner, the default agent, the env of all agents, the prompts. |
| Accounts  | One card for each account, the editor, the limit steps (Warn at and High at).                              |
| Queue     | The queue, worktrees, CI, pull requests, the intake agent and the planner.                                  |
| Approvals | The approval rules.                                                                                         |

The runbooks have their own page, Settings › Runbooks (OVERSIRE-1081). See [runbooks.md](runbooks.md).

The prices of the accounts come later (OVERSIRE-902). There is no Prices tab yet.

### Agents tab

- Each row shows the account, model, effort, mode, the machines and what uses the agent.
- A row with a name that is one letter from a harness name gets the mark "spelling?".
- A row with no secret value on home shows a warning with a text. A color alone never marks it.
- The editor shows the command that OverSire starts. A secret shows only as a key.
- Test session runs one short turn with the env of the agent and its account.
- When Orca does not list a base CLI of an agent, for example `codex`, the row shows "⚠ Orca on <machine> does not list codex." and the link "Show in Orca".
  The link opens Orca. Turn the agent on in Orca Settings › Agents. When Orca gives no list (Orca is off), the row shows no warning.

### Agents of Orca (OVERSIRE-1077)

- An agent kind that Orca detects on the sessions machine shows under "From Orca" when no agent of OverSire starts it with a model: `opencode (Orca)`, `omp (Orca)`.
  `claude` stays out: OverSire starts it with a model.
- The pickers are the session menu, "One session agent" on the card "Work" of the project settings (OVERSIRE-1082) and the agent of a runbook step.
- The name in the app is `orca:<id>`, for example `orca:opencode`. The runtime starts the kind itself, so the start sends no command.
- The card "Work" shows the Model popup under "One session agent", and the popup follows the agent. `oversire project sessions P --agent orca:opencode --model M` sets both.
- When Orca opens the agent in its own tab, because OverSire cannot give it the model or the effort, the toast of the start says why.

### Accounts tab

- A card shows the login, where the calls go, the models, the agents and the limit level.
- A dashed card is a script on this Mac that sets an account outside OverSire. Choose Import to move it.
- A card "Seen on ..., not defined" is a login that a Mac uses with no account record.
- Check login reads the limits with the env and the secrets of the account.
- An account that an agent uses cannot be removed.

### Import

A wrapper script is a short shell file with `export KEY='value'` lines and a last line `exec claude "$@"`. The import:

1. Reads the scripts of this Mac.
2. Shows the plan: the script, the account, the provider, the login and the env keys. It shows no value.
3. Makes the accounts. The secret values go to home.
4. Optionally makes an agent for each script.

The import does not change or delete a script. A script that still holds a secret stays on the list until you remove the secret from it.

## Commands

All commands are in the CLI. See the README of `cli/`.

| Command                                                  | Use                                       |
| -------------------------------------------------------- | ----------------------------------------- |
| `oversire agent ls`, `show`, `set`, `rm`, `test`         | The agents.                               |
| `oversire agent account ls`, `show`, `set`, `rm`, `check` | The accounts.                             |
| `oversire agent account import [--dry-run] [--agents]`   | Make accounts from the wrapper scripts.   |
| `oversire agent account limits [ack\|levels]`            | The limits, the acknowledges and the steps. |
| `oversire agent secret ls`, `set`, `rm`                  | The secrets. A value comes on stdin.      |
| `oversire agent usage`, `oversire agent account usage`   | The tokens.                               |

`oversire limits` and `oversire secrets` are old names. They print the new name and run it.

## Routes of the page

- `settings/agents` opens the Agents tab. `settings/agents/accounts` and `settings/agents/queue` open the other tabs.
- The old anchors `queue` and `planner` open the Queue tab. The old anchor `limits` opens the Accounts tab.
