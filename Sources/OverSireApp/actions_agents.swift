import Foundation
import OverSireCore

// The agent and account actions (OVERSIRE-887). They have no body: the daemon runs them (OVERSIRE-1282).
enum AgentActions {
    private static let name = ("string", "The agent name.")
    private static let account = ("string", "The account id, for example claude:btd.")
    private static let machine = ("string", "The machine to run on. Empty: this Mac.")
    private static let importArgs: [String: (String, String)] = [
        "from": ("array", "The wrapper scripts to read. Empty: all scripts in ~/.local/bin that set agent env."),
        "agents": ("boolean", "Also make an agent for each script."),
        "names": ("object", "Script name to account id, to rename an account."),
        "agentNames": ("object", "Script name to agent name, to rename an agent."),
    ]

    static let specs: [ActionSpec] = [
        ActionSpec(id: "agent.list", title: "Agents", help: "Lists the agents: harness, account, model, effort, mode, flags, machines and the start command.", kind: .read),
        ActionSpec(id: "agent.get", title: "Agent", help: "Reads one agent with its start command and its account.", kind: .read,
            input: ActionSpec.args(["name": name], required: ["name"])),
        ActionSpec(id: "agent.save", title: "Save agent", help: "Makes or changes an agent. Only the fields that you give change. An empty text clears a field. The account, the mode and the flags need a home daemon with agent-defs. No secret value goes here.",
            kind: .settings, input: ActionSpec.args([
                "name": name,
                "cli": ("string", "The harness: claude, codex and so on. Empty: terminal only."),
                "command": ("string", "A start command. Empty: the command derived from the harness, the mode and the flags."),
                "account": ("string", "The account id of the harness. Empty: the login of the Mac."),
                "model": ("string", "The model. Empty: Auto."), "effort": ("string", "The effort. Empty: Auto."),
                "mode": ("string", "ask, plan, acceptEdits or skip. Empty: the default of the harness."),
                "flags": ("array", "Extra flags of the derived command."),
                "runsOn": ("array", "The machines. Empty: any machine."),
                "env": ("object", "Plain env rows, key to value. It replaces the plain rows. Secret rows stay."),
            ], required: ["name"])),
        ActionSpec(id: "agent.remove", title: "Remove agent", help: "Removes an agent. The sessions that run now go on.", kind: .settings,
            input: ActionSpec.args(["name": name], required: ["name"])),
        ActionSpec(id: "agent.test", title: "Test agent", help: "Runs one short turn with the account of the agent on a machine, and tells if it answers.", kind: .change,
            input: ActionSpec.args(
                ["name": name, "machine": machine, "prompt": ("string", "A short prompt. Empty: the default.")], required: ["name"])),
        ActionSpec(id: "account.list", title: "Agent accounts", help: "Lists the defined accounts: harness, provider, login, base URL, the agents that use them and the secret keys on home.",
            kind: .read),
        ActionSpec(id: "account.get", title: "Agent account", help: "Reads one account with its env preview. A secret shows only as a key.", kind: .read,
            input: ActionSpec.args(["id": account], required: ["id"])),
        ActionSpec(id: "account.save", title: "Save agent account", help: "Makes or changes an account. Only the fields that you give change. An empty text clears a field. The secret value is not an argument: a person sets it.",
            kind: .settings, input: ActionSpec.args([
                "id": account, "label": ("string", "A display name."),
                "provider": ("string", "anthropic, bedrock, vertex, openrouter, zai, openai or custom."),
                "login": ("string", "subscription, oauth or api_key."),
                "secretKey": ("string", "The env key of the secret, for example CLAUDE_CODE_OAUTH_TOKEN."),
                "baseUrl": ("string", "The base URL of the calls."), "region": ("string", "The region of bedrock and vertex."),
                "models": ("object", "The model map, alias to model id. Aliases: default, opus, sonnet, haiku, small."),
                "env": ("object", "Plain env rows, key to value. It replaces the plain rows. Secret rows stay."),
                "machines": ("array", "The machines that can use the account. Empty: all."),
            ], required: ["id"])),
        ActionSpec(id: "account.remove", title: "Remove agent account", help: "Removes an account and its secrets on home. An agent that uses the account blocks it.", kind: .settings,
            input: ActionSpec.args(["id": account], required: ["id"])),
        ActionSpec(id: "account.check", title: "Check agent account", help: "Reads the limits of an account with its env and secrets on a machine, and tells if the login works.", kind: .read,
            input: ActionSpec.args(["id": account, "machine": machine], required: ["id"])),
        ActionSpec(id: "account.importScan", title: "Scan wrapper scripts", help: "Reads the wrapper scripts and shows the accounts and agents that an import would make. It writes nothing and shows env keys, never a value.",
            kind: .read, input: ActionSpec.args(importArgs)),
        ActionSpec(id: "account.import", title: "Import wrapper scripts", help: "Reads the wrapper scripts and makes the accounts and the agents. The secrets go to the home daemon. The scripts stay as they are.",
            kind: .settings, input: ActionSpec.args(importArgs)),
    ]
}
