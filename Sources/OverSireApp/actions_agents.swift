import Foundation
import OverSireCore
import OverSireAssistant

// The agent and account actions (OVERSIRE-887). The list, get, save and remove actions use AgentCatalog and AccountCatalog,
// which read and write the home daemon (OVERSIRE-937).
// The test, check and import actions call the daemon of this Mac. No action takes a secret value:
// a person sets the secrets of an account in Settings › Agents or with `oversire agent secret set`.
struct AgentActions {
    let link: ActionLink
    var daemon: @Sendable () async -> DaemonClient = { await MainActor.run { MachinesController.shared.local } }

    var specs: [ActionSpec] {
        [agentList, agentGet, agentSave, agentRemove, agentTest, accountList, accountGet, accountSave, accountRemove, accountCheck, importScan, accountImport]
    }

    private static let name = ("string", "The agent name.")
    private static let account = ("string", "The account id, for example claude:btd.")
    private static let scope = ("string", "shared (default) or local. A local agent is on this Mac only.")
    private static let machine = ("string", "The machine to run on. Empty: this Mac.")

    // MARK: Agents

    private var agentList: ActionSpec {
        ActionSpec(id: "agent.list", title: "Agents", help: "Lists the agents: harness, account, model, effort, mode, flags, machines and the start command.", kind: .read) { _ in
            await onMain { c, _ in
                let rows = c.agents.map { Self.row($0, c) }
                return .ok(summary: "\(rows.count) agent\(rows.count == 1 ? "" : "s").", data: .array(rows))
            }
        }
    }

    private var agentGet: ActionSpec {
        ActionSpec(id: "agent.get", title: "Agent", help: "Reads one agent with its start command and its account.", kind: .read,
                   input: ActionSpec.args(["name": Self.name, "scope": Self.scope], required: ["name"])) { a in
            await onMain { c, _ in
                guard let found = Self.find(a, c) else { return .notAllowed("No agent \(a.string("name") ?? "").") }
                return .ok(summary: "Agent \(found.name).", data: Self.row(found, c))
            }
        }
    }

    private var agentSave: ActionSpec {
        ActionSpec(id: "agent.save", title: "Save agent", help: "Makes or changes an agent. Only the fields that you give change. An empty text clears a field. The account, the mode and the flags need a home daemon with agent-defs. No secret value goes here.",
                   kind: .settings, input: ActionSpec.args([
                       "name": Self.name, "scope": Self.scope,
                       "cli": ("string", "The harness: claude, codex and so on. Empty: terminal only."),
                       "command": ("string", "A start command. Empty: the command derived from the harness, the mode and the flags."),
                       "account": ("string", "The account id of the harness. Empty: the login of the Mac."),
                       "model": ("string", "The model. Empty: Auto."), "effort": ("string", "The effort. Empty: Auto."),
                       "mode": ("string", "ask, plan, acceptEdits or skip. Empty: the default of the harness."),
                       "flags": ("array", "Extra flags of the derived command."),
                       "runsOn": ("array", "The machines. Empty: any machine."),
                       "env": ("object", "Plain env rows, key to value. It replaces the plain rows. Secret rows stay."),
                   ], required: ["name"])) { a in
            await catalogReady()
            return await onMainAsync { c, _ in
                guard let name = a.string("name"), !name.isEmpty, name != AgentDef.allAgents else { return .notAllowed("Give the name of the agent.") }
                let scope = Self.scope(a)
                let old = c.agent(name, scope: scope)
                var d = old ?? AgentDef(name: name)
                if let v = a.string("cli") { d.cli = v.isEmpty ? nil : v }
                if let v = a.string("command") { d.command = v.isEmpty ? nil : v }
                if let v = a.string("account") { d.account = v.isEmpty ? nil : v }
                if let v = a.string("model") { d.model = v.isEmpty ? nil : v }
                if let v = a.string("effort") { d.effort = v.isEmpty ? nil : v }
                if let v = a.string("mode") { d.mode = v.isEmpty ? nil : AgentMode(rawValue: v) }
                if a["flags"] != nil { d.flags = a.list("flags") }
                if a["runsOn"] != nil { d.runsOn = a.list("runsOn").isEmpty ? nil : a.list("runsOn") }
                if let env = a["env"]?.object {
                    d.env = d.env.filter(\.secret) + env.sorted { $0.key < $1.key }.compactMap { k, v in v.string.map { EnvVar(key: k, value: $0) } }
                }
                if let cli = d.cli, RuntimeConfig.baseCLI(cli) == nil { return .notAllowed("Unknown harness \(cli).") }
                do { try await c.save(d, scope: scope, by: a.caller.actor) } catch { return .notAllowed(error.localizedDescription) }
                let saved = c.agent(name, scope: scope) ?? d
                return .ok(summary: "Agent \(name) \(old == nil ? "created" : "saved").", data: Self.row(CatalogAgent(scope: scope, def: saved), c))
            }
        }
    }

    private var agentRemove: ActionSpec {
        ActionSpec(id: "agent.remove", title: "Remove agent", help: "Removes an agent. The sessions that run now go on.", kind: .settings,
                   input: ActionSpec.args(["name": Self.name, "scope": Self.scope], required: ["name"])) { a in
            await onMainAsync { c, _ in
                let name = a.string("name") ?? ""
                let scope = Self.scope(a)
                guard name != AgentDef.allAgents, c.agent(name, scope: scope) != nil else { return .notAllowed("No agent \(name).") }
                do { try await c.remove(name, scope: scope, by: a.caller.actor) } catch { return .notAllowed(error.localizedDescription) }
                return .ok(summary: "Agent \(name) removed.")
            }
        }
    }

    private var agentTest: ActionSpec {
        let daemon = daemon
        return ActionSpec(id: "agent.test", title: "Test agent", help: "Runs one short turn with the account of the agent on a machine, and tells if it answers.", kind: .change,
                          input: ActionSpec.args(["name": Self.name, "machine": Self.machine, "prompt": ("string", "A short prompt. Empty: the default.")],
                                                 required: ["name"])) { a in
            let req = AgentTestRequest(machine: a.string("machine").flatMap { $0.isEmpty ? nil : MachineName(rawValue: $0) },
                                       prompt: a.string("prompt").flatMap { $0.isEmpty ? nil : $0 })
            do {
                let r = try await daemon().testAgent(a.string("name") ?? "", req)
                guard r.ok else { return .failed("Agent \(r.agent) failed on \(r.machine.rawValue): \(r.error ?? "no answer").") }
                return .ok(summary: "Agent \(r.agent) answered on \(r.machine.rawValue) in \(r.ms) ms.", data: JSONValue(encoding: r))
            } catch { return .failed(Self.daemonText(error, "agent test")) }
        }
    }

    // MARK: Accounts

    private var accountList: ActionSpec {
        ActionSpec(id: "account.list", title: "Agent accounts", help: "Lists the defined accounts: harness, provider, login, base URL, the agents that use them and the secret keys on home.",
                   kind: .read) { _ in
            let keys = await secretKeys()
            return await onMain { c, _ in
                let rows = c.accounts.accounts.map { Self.view($0, c, keys) }
                return .ok(summary: "\(rows.count) account\(rows.count == 1 ? "" : "s").", data: .array(rows.compactMap { JSONValue(encoding: $0) }))
            }
        }
    }

    private var accountGet: ActionSpec {
        ActionSpec(id: "account.get", title: "Agent account", help: "Reads one account with its env preview. A secret shows only as a key.", kind: .read,
                   input: ActionSpec.args(["id": Self.account], required: ["id"])) { a in
            let keys = await secretKeys()
            return await onMain { c, _ in
                switch Self.resolve(a.string("id") ?? "", c) {
                case .failure(let f): return .notAllowed(f.text)
                case .success(let def): return .ok(summary: "Account \(def.id).", data: JSONValue(encoding: Self.view(def, c, keys)))
                }
            }
        }
    }

    private var accountSave: ActionSpec {
        ActionSpec(id: "account.save", title: "Save agent account", help: "Makes or changes an account. Only the fields that you give change. An empty text clears a field. The secret value is not an argument: a person sets it.",
                   kind: .settings, input: ActionSpec.args([
                       "id": Self.account, "label": ("string", "A display name."),
                       "provider": ("string", "anthropic, bedrock, vertex, openrouter, zai, openai or custom."),
                       "login": ("string", "subscription, oauth or api_key."),
                       "secretKey": ("string", "The env key of the secret, for example CLAUDE_CODE_OAUTH_TOKEN."),
                       "baseUrl": ("string", "The base URL of the calls."), "region": ("string", "The region of bedrock and vertex."),
                       "models": ("object", "The model map, alias to model id. Aliases: default, opus, sonnet, haiku, small."),
                       "env": ("object", "Plain env rows, key to value. It replaces the plain rows. Secret rows stay."),
                       "machines": ("array", "The machines that can use the account. Empty: all."),
                   ], required: ["id"])) { a in
            await catalogReady()
            return await onMainAsync { c, _ in
                guard let id = a.string("id"), AgentAccountDef.validID(id), let harness = id.split(separator: ":").first.map(String.init) else {
                    return .notAllowed(AgentAccountProblem.badID.description)
                }
                let old = c.accounts.account(id)
                var d = old ?? AgentAccountDef(id: id, harness: harness, provider: ["claude": .anthropic, "codex": .openai][harness] ?? .custom, login: .subscription)
                if let v = a.string("label") { d.label = v.isEmpty ? nil : v }
                if let v = a.string("provider"), !v.isEmpty { d.provider = AgentProvider(rawValue: v) }
                if let v = a.string("secretKey") { d.secretKey = v.isEmpty ? nil : v }
                if let v = a.string("login"), !v.isEmpty { d.login = AgentAccountLogin(rawValue: v) } else if old == nil, d.secretKey != nil { d.login = .apiKey }
                if let v = a.string("baseUrl") { d.baseUrl = v.isEmpty ? nil : v }
                if let v = a.string("region") { d.region = v.isEmpty ? nil : v }
                if let m = a["models"]?.object {
                    let map = m.compactMapValues { $0.string }.filter { !$0.value.isEmpty }
                    d.models = map.isEmpty ? nil : map
                }
                if let env = a["env"]?.object {
                    d.env = d.env.filter(\.secret) + env.sorted { $0.key < $1.key }.compactMap { k, v in v.string.map { EnvVar(key: k, value: $0) } }
                }
                if a["machines"] != nil { d.machines = a.list("machines").isEmpty ? nil : a.list("machines") }
                do { try await c.accounts.save(d, by: a.caller.actor) } catch { return .notAllowed(error.localizedDescription) }
                let saved = c.accounts.account(id) ?? d
                return .ok(summary: "Account \(id) \(old == nil ? "created" : "saved").", data: JSONValue(encoding: Self.view(saved, c, [])))
            }
        }
    }

    private var accountRemove: ActionSpec {
        ActionSpec(id: "account.remove", title: "Remove agent account", help: "Removes an account and its secrets on home. An agent that uses the account blocks it.", kind: .settings,
                   input: ActionSpec.args(["id": Self.account], required: ["id"])) { a in
            let removed = await onMainAsync { c, _ in
                switch Self.resolve(a.string("id") ?? "", c) {
                case .failure(let f): return .notAllowed(f.text)
                case .success(let def):
                    do { try await c.accounts.remove(def.id, by: a.caller.actor) } catch { return .notAllowed(error.localizedDescription) }
                    return .ok(summary: def.id)
                }
            }
            guard case .ok(let id, _, _) = removed else { return removed }
            do { try await secrets()?.drop(account: id) } catch {
                return .ok(summary: "Account \(id) removed. Its secrets stay on home: \(error.localizedDescription)")
            }
            return .ok(summary: "Account \(id) removed.")
        }
    }

    private var accountCheck: ActionSpec {
        let daemon = daemon
        return ActionSpec(id: "account.check", title: "Check agent account", help: "Reads the limits of an account with its env and secrets on a machine, and tells if the login works.", kind: .read,
                          input: ActionSpec.args(["id": Self.account, "machine": Self.machine], required: ["id"])) { a in
            let machine = a.string("machine").flatMap { $0.isEmpty ? nil : MachineName(rawValue: $0) }
            let id = a.string("id") ?? ""
            do {
                let r = try await daemon().checkAgentAccount(id, machine: machine)
                guard r.ok else { return .failed("\(r.account) failed on \(r.machine.rawValue): \(r.error?.message ?? r.error?.code.rawValue ?? "no answer").") }
                return .ok(summary: "\(r.account) works on \(r.machine.rawValue).", data: JSONValue(encoding: r))
            } catch { return .failed(Self.daemonText(error, "account check")) }
        }
    }

    private static let importArgs: [String: (String, String)] = [
        "from": ("array", "The wrapper scripts to read. Empty: all scripts in ~/.local/bin that set agent env."),
        "agents": ("boolean", "Also make an agent for each script."),
        "names": ("object", "Script name to account id, to rename an account."),
        "agentNames": ("object", "Script name to agent name, to rename an agent."),
    ]

    private func importRequest(_ a: ActionArgs, dryRun: Bool) -> AgentAccountImportRequest {
        let map = { (k: String) in a[k]?.object?.compactMapValues(\.string) }
        let from = a.list("from")
        return AgentAccountImportRequest(from: from.isEmpty ? nil : from, dryRun: dryRun, agents: a.bool("agents"), names: map("names"), agentNames: map("agentNames"))
    }

    private var importScan: ActionSpec {
        let daemon = daemon
        return ActionSpec(id: "account.importScan", title: "Scan wrapper scripts", help: "Reads the wrapper scripts and shows the accounts and agents that an import would make. It writes nothing and shows env keys, never a value.",
                          kind: .read, input: ActionSpec.args(Self.importArgs)) { a in
            do {
                let r = try await daemon().importAgentAccounts(importRequest(a, dryRun: true))
                let n = r.plan.scripts.count
                return .ok(summary: "\(n) script\(n == 1 ? "" : "s") found.", data: JSONValue(encoding: r.plan))
            } catch { return .failed(Self.daemonText(error, "import")) }
        }
    }

    private var accountImport: ActionSpec {
        let daemon = daemon
        return ActionSpec(id: "account.import", title: "Import wrapper scripts", help: "Reads the wrapper scripts and makes the accounts and the agents. The secrets go to the home daemon. The scripts stay as they are.",
                          kind: .settings, input: ActionSpec.args(Self.importArgs)) { a in
            do {
                let r = try await daemon().importAgentAccounts(importRequest(a, dryRun: false))
                var text = "Imported \(r.accounts.count) account\(r.accounts.count == 1 ? "" : "s"), \(r.agents.count) agent\(r.agents.count == 1 ? "" : "s") and \(r.secrets.count) secret\(r.secrets.count == 1 ? "" : "s")."
                if !r.failed.isEmpty { text += " Failed: " + r.failed.map { "\($0.script) (\($0.error))" }.joined(separator: ", ") + "." }
                return .ok(summary: text, data: JSONValue(encoding: r))
            } catch { return .failed(Self.daemonText(error, "import")) }
        }
    }

    // MARK: Private

    private func onMain(_ body: @escaping @MainActor (AgentCatalog, AgentSecrets) -> ActionResult) async -> ActionResult {
        await link.run { d, done in done(MainActor.assumeIsolated { body(d.agentCatalog, d.agentSecrets) }) }
    }

    /// Like `onMain`, for a body that waits for home.
    private func onMainAsync(_ body: @escaping @MainActor (AgentCatalog, AgentSecrets) async -> ActionResult) async -> ActionResult {
        await link.run { d, done in
            let (c, s) = (d.agentCatalog, d.agentSecrets)
            Task { @MainActor in done(await body(c, s)) }
        }
    }

    /// An action that saves asks the home daemon for its features first, when the app does not know them.
    private func catalogReady() async {
        let refresh: (() async -> Void)? = await link.main(nil) { d, done in done(d.agentCatalog.homeDefs() == .unknown ? d.agentCatalog.refreshHome : nil) }
        await refresh?()
    }

    private func secrets() async -> AgentSecrets? { await link.main(nil) { d, done in done(d.agentSecrets) } }

    /// The secret keys of the accounts on home. Home offline: none.
    private func secretKeys() async -> [AgentSecretKey] {
        guard let s = await secrets() else { return [] }
        return ((try? await s.list())?.keys ?? []).filter { $0.scope == AgentSecrets.accountScope }
    }

    static func scope(_ a: ActionArgs) -> CatalogAgent.Scope { a.string("scope") == "local" ? .local : .shared }

    /// The agent of the `name` arg. No scope: the agent of this Mac, else the shared agent.
    private static func find(_ a: ActionArgs, _ c: AgentCatalog) -> CatalogAgent? {
        guard let name = a.string("name") else { return nil }
        if let s = a.string("scope"), !s.isEmpty { return c.agent(name, scope: scope(a)).map { CatalogAgent(scope: scope(a), def: $0) } }
        return c.local.first { $0.name == name } ?? c.shared.first { $0.name == name }
    }

    private static func row(_ a: CatalogAgent, _ c: AgentCatalog) -> JSONValue {
        let label = a.def.account.flatMap { c.accounts.account($0)?.displayLabel }
        let view = AgentView(def: a.def, command: AgentCommand.derived(a.def).template, accountLabel: label)
        var o = JSONValue(encoding: view)?.object ?? [:]
        o["scope"] = .string(a.scope.rawValue)
        if a.shadowed { o["shadowed"] = .bool(true) }
        return .object(o)
    }

    private static func view(_ d: AgentAccountDef, _ c: AgentCatalog, _ keys: [AgentSecretKey]) -> AgentAccountView {
        AgentAccountView(def: d, agents: c.accounts.agents(of: d.id), secrets: keys.filter { $0.agent == d.id }, env: d.envPreview())
    }

    /// An account by id, or by its name when one account has it.
    static func resolve(_ id: String, _ c: AgentCatalog) -> Result<AgentAccountDef, ActionFailure> {
        if let d = c.accounts.account(id) { return .success(d) }
        let named = c.accounts.accounts.filter { $0.name == id }
        if named.count == 1 { return .success(named[0]) }
        if named.count > 1 { return .failure(ActionFailure("\(id) is not unique. Use one of \(named.map(\.id).joined(separator: ", ")).")) }
        return .failure(ActionFailure("No account \(id)."))
    }

    private static func daemonText(_ e: Error, _ what: String) -> String {
        if case ProviderError.notFound = e { return "The daemon has no \(what) yet. Update oversire." }
        return DaemonClient.reason(e)
    }
}

/// The text of a refused action.
struct ActionFailure: Error {
    let text: String
    init(_ text: String) { self.text = text }
}
