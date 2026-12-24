import Foundation
import OverSireCore

// The local agents of config.json move to the home store (OVERSIRE-887, OVERSIRE-1282).
// A local agent becomes an AgentDef with runsOn = this Mac. Its command becomes the fields account, mode, flags, model and effort.
// A command that the parse cannot read stays as `command`. When home has another agent with the name, the agent moves as name-machine.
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
        /// Local names whose definition home has for this Mac: only the local one goes away.
        var same: [String] = []
        /// New name → local name, for an agent whose name home has with another definition.
        var renamed: [String: String] = [:]
        /// Agent → the secret keys that need a value on home.
        var keys: [String: [String]] = [:]
        /// The agents whose command stays as `command`.
        var kept: [String] = []
        var isEmpty: Bool { agents.isEmpty && same.isEmpty }
    }

    struct Outcome: Equatable {
        /// The local names that are on home now.
        var moved: [String] = []
        var failed: [String: String] = [:]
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
        var taken = Dictionary(shared.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var plan = Plan()
        var made: [String: AgentAccountDef] = [:]
        let names = Set(cfg.commands.keys).union(cfg.profiles.keys).union(cfg.env.keys).union(cfg.runsOn.keys).filter(cfg.isLocal).sorted()
        for name in names {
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
                }
            } else {
                d.cli = d.cli ?? RuntimeConfig.baseCLI(name)
            }
            if d.account == nil, !unknownProgram, let h = d.cli, personalHarnesses.contains(h) { d.account = "\(h):personal" }
            // The first name that is free, or that has this definition on home. `runsOn` does not count.
            var target = name
            var n = 1
            var same = false
            while let other = taken[target] {
                var copy = d
                copy.name = target
                copy.runsOn = other.runsOn
                same = copy.sameDefinition(as: other)
                if same { break }
                target = "\(name)-\(machine.lowercased())" + (n == 1 ? "" : "-\(n)")
                n += 1
            }
            if target != name { plan.renamed[target] = name }
            if same {
                // The agent of home must still start on this Mac, when the local one did.
                if var home = taken[target], let list = home.runsOn, !list.contains(machine), d.runsOn?.contains(machine) == true {
                    home.runsOn = list + [machine]
                    taken[target] = home
                    plan.agents.append(home)
                } else {
                    plan.same.append(name)
                }
                continue
            }
            d.name = target
            taken[target] = d
            if let h = d.cli, let id = d.account, id == "\(h):personal", !accounts.contains(where: { $0.id == id }) {
                made[id] = AgentAccountDef(id: id, harness: h, provider: h == "claude" ? .anthropic : .openai, login: .subscription)
            }
            if d.command != nil { plan.kept.append(target) }
            let secrets = d.env.filter(\.secret).map(\.key)
            if !secrets.isEmpty { plan.keys[target] = secrets }
            plan.agents.append(d)
        }
        plan.accounts = made.values.sorted { $0.id < $1.id }
        return plan
    }

    /// Writes the accounts and the agents. The name of each agent that is on home goes into `localAgentsMoved`.
    @discardableResult
    @MainActor static func apply(_ p: Plan, catalog: AgentCatalog) async -> Outcome {
        var out = Outcome(moved: p.same)
        var notes: [String] = []
        let home = (try? catalog.home().get().machine) ?? "home"
        for a in p.accounts {
            do { try await catalog.accounts.save(a); out.accounts.append(a.id) } catch { out.failed[a.id] = error.localizedDescription }
        }
        for d in p.agents {
            let old = p.renamed[d.name] ?? d.name
            do {
                try await catalog.save(d, scope: .shared, action: "moved")
                out.moved.append(old)
                let keys = p.keys[d.name] ?? []
                guard !keys.isEmpty || old != d.name else { continue }
                var note = "Agent \(old) moved to \(home)" + (old == d.name ? "." : " as \(d.name).")
                if !keys.isEmpty { note += " Give it the value of \(keys.joined(separator: ", ")) there." }
                if old != d.name { note += " A rule or a default with \(old) now means the shared agent \(old). Select \(d.name) to use the moved one." }
                notes.append(note)
            } catch {
                out.failed[old] = error.localizedDescription
            }
        }
        var cfg = catalog.config()
        // An older app does not move the agents again.
        cfg.agentsMigrated = true
        cfg.localAgentsMoved += out.moved
        cfg.localAgentsNote += notes
        catalog.setConfig(cfg)
        return out
    }
}

extension AgentCatalog {
    /// Moves the agents of this Mac that are left to the shared list. nil: nothing to move, or not now
    /// (no good read of a home with agent-defs yet, or a move runs).
    @discardableResult
    @MainActor func migrateLocal() async -> AgentMigration.Outcome? {
        guard !moving, homeDefs() == .yes, status == .ok else { return nil }
        let plan = AgentMigration.plan(config(), shared: sharedDefs, accounts: accounts.accounts, machine: machine())
        guard !plan.isEmpty else { return nil }
        moving = true
        defer { moving = false }
        let out = await AgentMigration.apply(plan, catalog: self)
        post()
        return out
    }
}
