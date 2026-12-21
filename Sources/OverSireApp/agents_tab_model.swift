import Foundation
import OverSireCore

// The text and the rows of Settings › Agents › Agents and Accounts (OVERSIRE-888). No view code here.

/// The text of the agent and account fields.
enum AgentText {
    static func mode(_ m: AgentMode?) -> String {
        switch m {
        case nil: "Default"
        case .some(.ask): "Ask"
        case .some(.plan): "Plan"
        case .some(.acceptEdits): "Accept edits"
        case .some(.skip): "Skip permissions"
        case .some(let o): o.rawValue
        }
    }

    static func login(_ l: AgentAccountLogin) -> String {
        switch l {
        case .subscription: "Subscription login of each Mac"
        case .oauth: "OAuth token"
        case .apiKey: "API key"
        default: l.rawValue
        }
    }

    /// The word of a secret login: "OAuth token", "API key".
    static func secretWord(_ l: AgentAccountLogin) -> String { l == .oauth ? "OAuth token" : "API key" }

    static func harness(_ h: String) -> String { AgentLimitsBoard.harnessTitle(h).prefix(1).uppercased() + AgentLimitsBoard.harnessTitle(h).dropFirst() }

    /// The tool name of a harness, for the chip of a card: "Claude Code".
    static func tool(_ h: String) -> String { h == "claude" ? "Claude Code" : harness(h) }

    /// "Anthropic", or the host of the base URL.
    static func callsGo(_ a: AgentAccountDef) -> String {
        if let u = a.baseUrl, let c = URLComponents(string: u), let h = c.host { return h + (c.path.isEmpty || c.path == "/" ? "" : c.path) }
        return AgentProvider.presets[a.provider]?.label ?? a.provider.rawValue
    }

    static func provider(_ p: AgentProvider, harness: String) -> String {
        let label = AgentProvider.presets[p]?.label ?? p.rawValue
        return p == .zai && harness == "claude" ? label + " (Anthropic format)" : label
    }

    /// The default env key of the secret of a login. nil: the user names it.
    static func secretKey(harness: String, login: AgentAccountLogin, provider: AgentProvider) -> String? {
        switch (harness, login) {
        case (_, .subscription): nil
        case ("claude", .oauth): "CLAUDE_CODE_OAUTH_TOKEN"
        case ("claude", _): provider == .anthropic ? "ANTHROPIC_API_KEY" : "ANTHROPIC_AUTH_TOKEN"
        case ("codex", _): "OPENAI_API_KEY"
        default: nil
        }
    }

    /// The account login of an observed login.
    static func defined(_ l: AgentLogin) -> AgentAccountLogin {
        switch l {
        case .token: .oauth
        case .apiKey: .apiKey
        default: .subscription
        }
    }

    /// "claude:btd" from "BTD" and "claude". nil: no usable name.
    static func accountID(harness: String, name: String) -> String? {
        var slug = ""
        for c in name.lowercased() {
            if c.isASCII, c.isLetter || c.isNumber { slug.append(c) } else if !slug.isEmpty, !slug.hasSuffix("-") { slug.append("-") }
        }
        slug = String(slug.prefix(48))
        while slug.hasSuffix("-") { slug.removeLast() }
        let id = "\(harness):\(slug)"
        return AgentAccountDef.validID(id) ? id : nil
    }

    /// The Levenshtein distance.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var prev = row[0]
            row[0] = i
            for j in 1...b.count {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return row[b.count]
    }

    /// The name with the first word spelled as a harness, when that word is one letter away from it: clause-sonnet → claude-sonnet.
    static func spelling(_ name: String, harnesses: [String] = RuntimeConfig.baseCLIs) -> String? {
        let head = name.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
        guard head.count >= 4, !harnesses.contains(head), let h = harnesses.first(where: { distance(head, $0) == 1 }) else { return nil }
        return h + name.dropFirst(head.count)
    }

    /// The title of the account that an import makes: "Claude · Btd", or "Z.ai" and "Z.ai · 2" for a provider with its own name.
    static func pendingTitle(_ s: ImportScript) -> String {
        let parts = s.account.split(separator: ":", maxSplits: 1).map(String.init)
        let h = parts.first ?? "claude"
        let name = parts.count > 1 ? parts[1] : s.account
        let cap = { (x: String) in x.prefix(1).uppercased() + x.dropFirst() }
        if [.zai, .openrouter, .bedrock, .vertex].contains(s.provider), let label = AgentProvider.presets[s.provider]?.label {
            let rest = name.hasPrefix(s.provider.rawValue) ? String(name.dropFirst(s.provider.rawValue.count)).trimmingCharacters(in: CharacterSet(charactersIn: "-")) : name
            return rest.isEmpty ? label : label + " · " + rest
        }
        return harness(h) + " · " + cap(name)
    }

    /// The line under the editor after Check login.
    static func checkLine(_ r: AgentAccountCheck) -> (ok: Bool, text: String) {
        if r.ok { return (true, "The login works on \(r.machine.rawValue)." + (r.observed?.plan.map { " Plan: \($0)." } ?? "")) }
        return (false, "The login does not work on \(r.machine.rawValue): \(r.error?.message ?? r.error?.code.rawValue ?? "no answer").")
    }

    /// The line under the editor after Test session.
    static func testLine(_ r: AgentTestResult) -> (ok: Bool, text: String) {
        if r.ok { return (true, "\(r.agent) answered on \(r.machine.rawValue) in \(r.ms) ms" + (r.model.map { " with \($0)" } ?? "") + ".") }
        return (false, "\(r.agent) failed on \(r.machine.rawValue): \(r.error ?? "no answer").")
    }

    /// The command line that OverSire starts: the harness, the model, the effort, the mode and the flags.
    static func startLine(_ d: AgentDef) -> String {
        let harness = d.cli ?? d.name
        let base = AgentCommand.derived(AgentDef(name: d.name, cli: d.cli, command: d.command, mode: nil, flags: nil))
        var parts = [base.template]
        parts += AgentProfile(cli: d.cli, model: d.model ?? "", effort: d.effort ?? "").flags(for: base)
        if d.command == nil || d.command?.isEmpty == true {
            if let m = d.mode, let f = AgentCommand.modeFlags(harness: harness, mode: m) { parts += f }
            parts += d.flags ?? []
        }
        return parts.joined(separator: " ")
    }
}

/// One row of the table on the Agents tab.
struct AgentRowModel: Equatable {
    var name: String
    var scope: CatalogAgent.Scope?
    var isDefault = false
    /// The name that the mark "spelling?" suggests.
    var spelling: String?
    var account: String
    var accountNote: String
    var warn = false
    var model: String
    var effort: String
    var mode: String
    var runsOn: String
    var usedBy: String
    /// A row of the import plan: the agent does not exist yet.
    var afterImport = false
    var shadowed = false
    /// The price column: "$4 / $20", "Subscription · ≈ 3.0%". Empty when home keeps no prices.
    var price = ""
    var priceWarn = false
    /// Orca does not list the base CLI of the agent (OVERSIRE-1077). `orcaLine` says it: "Orca on mbp does not list codex."
    var orcaMissing = false
    var orcaLine = ""

    var label: String {
        var out = "\(name), account \(account), model \(model), effort \(effort), mode \(mode), runs on \(runsOn)"
        if isDefault { out += ", default agent" }
        if let s = spelling { out += ", spelling? \(s)" }
        if afterImport { out += ", after the import" }
        if warn { out += ", \(accountNote)" }
        if !price.isEmpty { out += ", price \(price)" }
        if orcaMissing { out += ", \(orcaLine)" }
        return out
    }
}

struct AgentsTableModel: Equatable {
    enum Filter: Int, CaseIterable { case all, shared, thisMac

        var title: String { ["All", "Shared", "This Mac"][rawValue] }
    }

    var rows: [AgentRowModel]

    struct Input {
        var agents: [CatalogAgent]
        var accounts: [AgentAccountDef]
        var defaultAgent: String
        var intakeAgent: String
        var runbooks: [Runbook] = []
        var machine: String
        /// A model id → its name, from the lists of the harness.
        var modelNames: [String: String] = [:]
        var plan: [ImportScript] = []
        var keys: [AgentSecretKey]?
        var filter = Filter.all
        /// The prices of home. nil: no prices, so no column.
        var prices: PricesPage?
        /// The agent kinds that Orca lists on `orcaMachine` (OVERSIRE-1077). nil: no list (Orca is off), so no warning.
        var orcaAgents: [RuntimeAgent]?
        var orcaMachine = ""
    }

    init(_ i: Input) {
        let accounts = Dictionary(i.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byScript = Dictionary(i.plan.filter { !$0.exists }.flatMap { s in s.usedBy.map { ($0, s.script) } }, uniquingKeysWith: { a, _ in a })
        let byScriptTitle = Dictionary(i.plan.filter { !$0.exists }.flatMap { s in s.usedBy.map { ($0, AgentText.pendingTitle(s)) } }, uniquingKeysWith: { a, _ in a })
        func users(_ name: String) -> String {
            var out: [String] = []
            if name == i.defaultAgent { out.append("▶ · queue") }
            if name == i.intakeAgent { out.append("Intake") }
            if i.runbooks.contains(where: { $0.steps.contains { $0.agent == name } }) { out.append("Runbooks") }
            return out.isEmpty ? "—" : out.joined(separator: " · ")
        }
        // An empty list (Orca is off) gives no warning: it tells nothing.
        let orca = i.orcaAgents.flatMap { $0.isEmpty ? nil : Set($0.map(\.id)) }
        func row(_ a: CatalogAgent) -> AgentRowModel {
            let d = a.def
            var r = AgentRowModel(name: a.name, scope: a.scope, isDefault: a.name == i.defaultAgent, spelling: AgentText.spelling(a.name),
                                  account: "", accountNote: "", model: d.model.map { i.modelNames[$0] ?? $0 } ?? "Auto",
                                  effort: d.effort ?? "Auto", mode: AgentText.mode(d.mode),
                                  runsOn: d.runsOn.map { $0.joined(separator: ", ") } ?? "Any Mac", usedBy: users(a.name),
                                  shadowed: a.shadowed && a.name != RuntimeConfig.intakeKey)
            if let cli = d.cli, let orca, !orca.contains(cli) {
                r.orcaMissing = true
                r.orcaLine = "Orca on \(i.orcaMachine) does not list \(cli)."
            }
            if let id = d.account, let acc = accounts[id] {
                r.account = acc.displayLabel
                r.accountNote = acc.login == .subscription ? "login on this Mac" : "\(AgentText.secretWord(acc.login)) on home"
                if acc.login != .subscription, let keys = i.keys, let k = acc.secretKey,
                   !keys.contains(where: { $0.scope == AgentSecrets.accountScope && $0.agent == acc.id && $0.key == k }) {
                    r.accountNote = "▲ no secret value on home"
                    r.warn = true
                }
            } else if let id = d.account {
                r.account = id
                r.accountNote = "▲ no account \(id)"
                r.warn = true
            } else if let s = byScript[a.name] {
                r.account = byScriptTitle[a.name] ?? AgentText.harness(d.cli ?? a.name)
                r.accountNote = "⚠ token in \(s) script"
                r.warn = true
            } else {
                r.account = d.cli == nil && d.command != nil ? "Terminal command" : "\(AgentText.harness(d.cli ?? a.name)) · login of this Mac"
                r.accountNote = d.cli == nil ? "no harness" : "no account set"
            }
            if let page = i.prices {
                let cell = PriceText.agentCell(page.agents.first { $0.agent == a.name })
                r.price = cell.text
                r.priceWarn = cell.warn
            }
            return r
        }
        var rows = i.agents.filter { a in
            switch i.filter {
            case .all: true
            case .shared: a.scope == .shared
            case .thisMac: a.scope == .local || a.def.runsOn == [i.machine]
            }
        }.map(row)
        let known = Set(i.agents.map(\.name))
        if i.filter != .shared {
            for n in RuntimeConfig.knownAgents + [i.defaultAgent] where !known.contains(n) && !rows.contains(where: { $0.name == n }) && i.filter == .all {
                rows.append(row(CatalogAgent(scope: .shared, def: AgentDef(name: n, cli: RuntimeConfig.baseCLI(n)))))
                rows[rows.count - 1].scope = nil
            }
        }
        if i.filter == .all {
            for s in i.plan where !s.exists && s.skipped == nil {
                guard let name = s.agent, !rows.contains(where: { $0.name == name }) else { continue }
                let model = s.models?["default"] ?? s.models?["opus"]
                rows.append(AgentRowModel(name: name, scope: nil, account: AgentText.pendingTitle(s),
                                          accountNote: s.login == .subscription ? "login on this Mac" : "\(AgentText.secretWord(s.login)) on home",
                                          model: model ?? "Auto", effort: "Auto", mode: "Skip permissions", runsOn: "Any Mac", usedBy: "—", afterImport: true,
                                          price: i.prices == nil ? "" : "—"))
            }
        }
        self.rows = rows.sorted { a, b in
            if a.afterImport != b.afterImport { return !a.afterImport }
            if a.isDefault != b.isDefault { return a.isDefault }
            return a.name < b.name
        }
    }
}

/// One card of the Accounts tab.
struct AccountCardModel: Equatable {
    enum Kind: Equatable { case defined(id: String), observed(id: String), pending(script: String) }

    struct Line: Equatable {
        var key: String
        var value: String
        var warn = false
    }

    var kind: Kind
    var title: String
    var chip: String
    var badge: String?
    var lines: [Line]

    var label: String { ([title, chip, badge].compactMap { $0 } + lines.map { "\($0.key) \($0.value)" }).joined(separator: ". ") }
}

struct AccountsModel: Equatable {
    var cards: [AccountCardModel]

    struct Input {
        var accounts: [AgentAccountDef]
        var agents: [CatalogAgent]
        var observed: [AgentAccount] = []
        var plan: [ImportScript] = []
        var keys: [AgentSecretKey]?
        var now: Date = Date()
        /// The prices of home. nil: no Price line.
        var prices: PricesPage?
    }

    init(_ i: Input) {
        func agents(of id: String) -> String {
            let list = i.agents.filter { $0.def.account == id }.map(\.name).sorted()
            return list.isEmpty ? "none yet" : list.joined(separator: ", ")
        }
        func limits(_ a: AgentAccountDef) -> AccountCardModel.Line {
            guard let o = i.observed.first(where: { $0.defined == a.id }) else {
                return .init(key: "Limits", value: a.login == .apiKey ? "no numbers for an API key" : "not read yet")
            }
            if o.error?.code == .unsupported { return .init(key: "Limits", value: "this harness reads no limits") }
            if o.limits?.windows.isEmpty ?? true { return .init(key: "Limits", value: "no numbers · \(o.level.mark) \(o.level.word)") }
            return .init(key: "Limits", value: "\(o.level.mark) \(o.level.word)" + (o.plan.map { " · \($0)" } ?? ""), warn: o.level.alerts)
        }
        var out: [AccountCardModel] = []
        for a in i.accounts {
            var lines: [AccountCardModel.Line] = []
            var login = AgentText.login(a.login)
            if a.login != .subscription, let key = a.secretKey {
                if let k = i.keys?.first(where: { $0.scope == AgentSecrets.accountScope && $0.agent == a.id && $0.key == key }) {
                    login += " · on home, set \(Self.day(k.setAt))"
                } else if i.keys != nil {
                    lines.append(.init(key: "Login", value: login + " · ▲ no value on home", warn: true))
                    login = ""
                } else {
                    login += " · on home"
                }
            }
            if !login.isEmpty { lines.append(.init(key: "Login", value: login)) }
            lines.append(.init(key: "Calls go to", value: AgentText.callsGo(a)))
            if let m = a.models, !m.isEmpty {
                var seen: [String] = []
                for alias in AgentAccountDef.modelAliases { if let v = m[alias], !seen.contains(v) { seen.append(v) } }
                lines.append(.init(key: "Models", value: seen.joined(separator: ", ")))
            }
            lines.append(.init(key: "Agents", value: agents(of: a.id)))
            if let page = i.prices {
                lines.append(.init(key: "Price", value: PriceText.summary(page.accounts.first { $0.account == a.id }?.pricing, cards: page.cards)))
            }
            lines.append(limits(a))
            out.append(AccountCardModel(kind: .defined(id: a.id), title: a.displayLabel, chip: AgentText.tool(a.harness), lines: lines))
        }
        let known = Set(i.accounts.map(\.id))
        for s in i.plan where !s.exists && s.skipped == nil && !known.contains(s.account) {
            var lines: [AccountCardModel.Line] = [
                .init(key: "Login", value: "\(AgentText.secretWord(s.login)) · now in \(s.script) script"),
                .init(key: "Calls go to", value: s.baseUrl.flatMap { URLComponents(string: $0) }.flatMap { c in c.host.map { $0 + c.path } }
                      ?? AgentProvider.presets[s.provider]?.label ?? s.provider.rawValue),
            ]
            if let m = s.models, !m.isEmpty {
                var seen: [String] = []
                for alias in AgentAccountDef.modelAliases { if let v = m[alias], !seen.contains(v) { seen.append(v) } }
                lines.append(.init(key: "Models", value: seen.joined(separator: ", ")))
            }
            lines.append(.init(key: "Agents", value: s.agent.map { "\($0) (after import)" } ?? "none yet"))
            if i.prices != nil { lines.append(.init(key: "Price", value: "not set")) }
            let harness = s.account.split(separator: ":").first.map(String.init) ?? "claude"
            out.append(AccountCardModel(kind: .pending(script: s.script), title: AgentText.pendingTitle(s),
                                        chip: AgentText.tool(harness), badge: "⚠ import", lines: lines))
        }
        for o in i.observed where o.defined == nil {
            let machines = o.machines.map(\.rawValue).joined(separator: ", ")
            var lines: [AccountCardModel.Line] = [.init(key: "Login", value: AgentText.login(AgentText.defined(o.login)))]
            if let p = o.plan { lines.append(.init(key: "Plan", value: p)) }
            lines.append(.init(key: "Limits", value: "\(o.level.mark) \(o.level.word)"))
            out.append(AccountCardModel(kind: .observed(id: o.id.rawValue), title: AgentText.harness(o.harness) + (o.plan.map { " · \($0)" } ?? ""),
                                        chip: AgentText.tool(o.harness), badge: "Seen on \(machines.isEmpty ? "home" : machines), not defined", lines: lines))
        }
        cards = out
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return f.string(from: d)
    }
}
