import Foundation
import OverSireCore

// The local agents of config.json move to the home store, one time (OVERSIRE-887).
// A local agent becomes an AgentDef with runsOn = this Mac. Its command becomes the fields account, mode, flags, model and effort.
// A command that the parse cannot read stays as `command`. A shared agent of the same name blocks the move.
enum AgentMigration {
    /// The harnesses with an account env: a local agent of one of them gets the subscription account of the Mac.
    static let personalHarnesses = ["claude", "codex"]

    /// What a start command says. `wrapper`: the program is a script that the import mapped to an account.
    struct Parsed: Equatable {
        var readable = false
        var harness: String?
        var account: String?
        var model: String?
        var effort: String?
        var mode: AgentMode?
        var flags: [String] = []
        /// The program is neither a harness nor a mapped wrapper.
        var unknownProgram = false
    }

    struct Plan: Equatable {
        var agents: [AgentDef] = []
        var accounts: [AgentAccountDef] = []
        /// Local names that a shared agent has: the local entry stays in config.json.
        var blocked: [String] = []
        /// Agent → the secret keys that need a value on home.
        var keys: [String: [String]] = [:]
        /// The agents whose command stays as `command`.
        var kept: [String] = []
        var isEmpty: Bool { agents.isEmpty && blocked.isEmpty }
    }

    struct Outcome: Equatable {
        var moved: [String] = []
        var blocked: [String] = []
        var failed: [String: String] = [:]
        var keys: [String: [String]] = [:]
        var accounts: [String] = []
    }

    /// `wrappers` maps the name of a wrapper script to its account (AgentAccountDef.importedFrom).
    static func parse(command: String, wrappers: [String: AgentAccountDef] = [:]) -> Parsed {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        var p = Parsed()
        guard !text.isEmpty, !text.contains("'"), !text.contains("\""), (try? LaunchCommand(text).validate()) != nil else { return p }
        var tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let program = (tokens.removeFirst() as NSString).lastPathComponent
        if let h = RuntimeConfig.baseCLI(program) {
            p.harness = h
        } else if let a = wrappers[program] {
            p.harness = a.harness
            p.account = a.id
        } else {
            p.unknownProgram = true
            return p
        }
        let harness = p.harness ?? ""
        // The derived command adds these words itself, for example `-n {name}`.
        let base = Array(LaunchCommand.defaultFor(AgentName(rawValue: harness)).template.split(separator: " ").map(String.init).dropFirst())
        if !base.isEmpty {
            guard let i = Self.find(base, in: tokens) else { return p }
            tokens.removeSubrange(i..<(i + base.count))
        }
        switch Self.take(["--model", "-m"], from: &tokens) {
        case .none: break
        case .value(let v): p.model = v
        case .broken: return p
        }
        switch Self.take(["--effort"], from: &tokens) {
        case .none: break
        case .value(let v): p.effort = v
        case .broken: return p
        }
        // A permission mode flag wins over a skip flag. The other flag stays in `flags`.
        for m in [AgentMode.plan, .acceptEdits, .ask, .skip] {
            if let f = AgentCommand.modeFlags(harness: harness, mode: m), let i = Self.find(f, in: tokens) {
                p.mode = m
                tokens.removeSubrange(i..<(i + f.count))
                break
            }
        }
        guard AgentCommand.flagProblems(tokens).isEmpty else { return p }
        p.flags = tokens
        p.readable = true
        return p
    }

    private static func find(_ sub: [String], in tokens: [String]) -> Int? {
        guard !sub.isEmpty, tokens.count >= sub.count else { return nil }
        return (0...(tokens.count - sub.count)).first { Array(tokens[$0..<($0 + sub.count)]) == sub }
    }

    private enum Take {
        case none
        case value(String)
        /// The flag is the last word: it has no value.
        case broken
    }

    /// Removes the first flag of `names` with its value from `tokens`.
    private static func take(_ names: [String], from tokens: inout [String]) -> Take {
        for (i, t) in tokens.enumerated() {
            for n in names {
                if t == n {
                    guard i + 1 < tokens.count else { return .broken }
                    let v = tokens[i + 1]
                    tokens.removeSubrange(i...(i + 1))
                    return .value(v)
                }
                if t.hasPrefix(n + "=") {
                    tokens.remove(at: i)
                    return .value(String(t.dropFirst(n.count + 1)))
                }
            }
        }
        return .none
    }

    static func plan(_ cfg: RuntimeConfig, shared: [AgentDef], accounts: [AgentAccountDef], machine: String) -> Plan {
        var wrappers: [String: AgentAccountDef] = [:]
        for a in accounts { if let s = a.importedFrom, wrappers[s] == nil { wrappers[s] = a } }
        let sharedNames = Set(shared.map(\.name))
        var plan = Plan()
        var made: [String: AgentAccountDef] = [:]
        let names = Set(cfg.commands.keys).union(cfg.profiles.keys).union(cfg.env.keys).union(cfg.runsOn.keys).sorted()
        for name in names {
            if sharedNames.contains(name) { plan.blocked.append(name); continue }
            let profile = cfg.profiles[name]
            var d = AgentDef(name: name, runsOn: cfg.runsOn[name] ?? [machine], env: cfg.env[name] ?? [])
            d.cli = profile?.cli
            d.model = profile.flatMap { $0.model.isEmpty ? nil : $0.model }
            d.effort = profile.flatMap { $0.effort.isEmpty ? nil : $0.effort }
            var unknownProgram = false
            if let command = cfg.commands[name] {
                let p = parse(command: command, wrappers: wrappers)
                if p.readable {
                    d.cli = p.harness
                    d.account = p.account
                    d.model = p.model ?? d.model
                    d.effort = p.effort ?? d.effort
                    d.mode = p.mode
                    d.flags = p.flags.isEmpty ? nil : p.flags
                } else {
                    d.command = command
                    d.cli = d.cli ?? RuntimeConfig.baseCLI(LaunchCommand(command).program)
                    unknownProgram = p.unknownProgram
                    plan.kept.append(name)
                }
            } else {
                d.cli = d.cli ?? RuntimeConfig.baseCLI(name)
            }
            if d.account == nil, !unknownProgram, let h = d.cli, personalHarnesses.contains(h) {
                let id = "\(h):personal"
                d.account = id
                if made[id] == nil, !accounts.contains(where: { $0.id == id }) {
                    made[id] = AgentAccountDef(id: id, harness: h, provider: h == "claude" ? .anthropic : .openai, login: .subscription)
                }
            }
            let secrets = d.env.filter(\.secret).map(\.key)
            if !secrets.isEmpty { plan.keys[name] = secrets }
            plan.agents.append(d)
        }
        plan.accounts = made.values.sorted { $0.id < $1.id }
        return plan
    }

    /// Writes the accounts and the agents. An agent that does not save stays in config.json. The caller sets `agentsMigrated`.
    @discardableResult
    @MainActor static func apply(_ p: Plan, catalog: AgentCatalog) async -> Outcome {
        var out = Outcome(blocked: p.blocked)
        for a in p.accounts {
            do { try await catalog.accounts.save(a); out.accounts.append(a.id) } catch { out.failed[a.id] = error.localizedDescription }
        }
        var cfg = catalog.config()
        for d in p.agents {
            do {
                try await catalog.save(d, scope: .shared, action: "moved")
                cfg.remove(d.name)
                out.moved.append(d.name)
                if let k = p.keys[d.name] { out.keys[d.name] = k }
            } catch {
                out.failed[d.name] = error.localizedDescription
            }
        }
        catalog.setConfig(cfg)
        return out
    }
}

extension AgentCatalog {
    /// Moves the local agents to the shared list, one time. nil: not now (no good read of a home with agent-defs yet, or done already).
    @discardableResult
    @MainActor func migrateLocal() async -> AgentMigration.Outcome? {
        let cfg = config()
        guard !cfg.agentsMigrated, homeDefs() == .yes, status == .ok else { return nil }
        let plan = AgentMigration.plan(cfg, shared: sharedDefs, accounts: accounts.accounts, machine: machine())
        let out = await AgentMigration.apply(plan, catalog: self)
        var after = config()
        after.agentsMigrated = true
        setConfig(after)
        post()
        return out
    }

    /// The note of the page after the move: agents of this Mac that have the name of a shared agent.
    var blockedNote: String? {
        guard config().agentsMigrated else { return nil }
        let n = local.filter { sharedDef($0.name) != nil }.count
        return n == 0 ? nil : "\(n) agent\(n == 1 ? "" : "s") of this Mac \(n == 1 ? "has" : "have") the name of a shared agent"
    }
}
