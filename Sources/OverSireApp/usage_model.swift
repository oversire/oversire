import Foundation
import OverSireCore

// ─── Usage model ─────────────────────────────────────────────────────────────
// The pure part of the usage views: it turns pages of the usage route into rows. No AppKit.
// Each usage view and each usage test uses it. Sub-items add their own `extension UsageFigures`.

enum UsageMeasure: String {
    case tokens, cost

    static var saved: UsageMeasure {
        get { UserDefaults.standard.string(forKey: "usageMeasure").flatMap(UsageMeasure.init) ?? .tokens }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "usageMeasure") }
    }
}

/// The cost of a value, as the views show it. The home daemon calculates it. The core type `UsageCost` is the wire form.
enum UsageCostView: Hashable {
    /// The answer has no cost: an old home, or no prices.
    case absent
    case priced(Double)
    /// The period of a subscription has not ended.
    case provisional(Double)
    /// The priced sum, when some tokens have no price.
    case partlyPriced(Double)
    /// No token of the value has a price.
    case notPriced

    var amount: Double? {
        switch self {
        case .priced(let v), .provisional(let v), .partlyPriced(let v): return v
        case .absent, .notPriced: return nil
        }
    }

    /// The sum of two values. An absent value counts as nothing.
    func adding(_ o: UsageCostView) -> UsageCostView {
        switch (self, o) {
        case (.absent, _): return o
        case (_, .absent): return self
        case (.notPriced, .notPriced): return .notPriced
        default:
            let sum = (amount ?? 0) + (o.amount ?? 0)
            let partly = [self, o].contains { if case .notPriced = $0 { return true }; if case .partlyPriced = $0 { return true }; return false }
            let provisional = [self, o].contains { if case .provisional = $0 { return true }; return false }
            return partly ? .partlyPriced(sum) : provisional ? .provisional(sum) : .priced(sum)
        }
    }

    /// The value of a share of the work: each amount times `f`.
    func scaled(_ f: Double) -> UsageCostView {
        switch self {
        case .priced(let v): return .priced(v * f)
        case .provisional(let v): return .provisional(v * f)
        case .partlyPriced(let v): return .partlyPriced(v * f)
        case .absent, .notPriced: return self
        }
    }
}

extension UsageCostView {
    /// The cost object of home as a view value. `tokens` is the token total of the same group.
    /// A part priced value wins over a provisional one: the missing part matters more than the period.
    init(_ c: UsageCost?, tokens: Int) {
        guard let c else { self = .absent; return }
        if c.unpricedTokens > 0, c.unpricedTokens >= tokens { self = .notPriced }
        else if c.unpricedTokens > 0 { self = .partlyPriced(c.usd) }
        else if c.provisional { self = .provisional(c.usd) }
        else { self = .priced(c.usd) }
    }
}

/// What the views read from other tickets: the account label (accounts ticket) and the cost (prices ticket).
/// The default cost reads the `cost` object of home. The default label is nil. `current` is the one value that the views read.
/// Tests set their own.
struct UsageLabels {
    var accountLabel: (String) -> String? = { _ in nil }
    var cost: (TokenUsageGroup) -> UsageCostView = { UsageCostView($0.cost, tokens: $0.tokens.total) }
    var totalCost: (TokenUsagePage) -> UsageCostView = { UsageCostView($0.total.cost, tokens: $0.total.tokens.total) }

    nonisolated(unsafe) static var current = UsageLabels()

    /// The text of an account id. A missing account is "Unknown account".
    func account(_ id: String?) -> String {
        guard let id, !id.isEmpty, id != UsageQuery.unknownAccount else { return "Unknown account" }
        return accountLabel(id) ?? id
    }

    /// "claude-opus-5-5" gives "Opus 5.5". Another id stays as it is.
    static func model(_ id: String) -> String {
        let p = id.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 4, p[0] == "claude", !p[1].isEmpty, p[1].allSatisfy(\.isLowercase), Int(p[2]) != nil, Int(p[3]) != nil else { return id }
        return "\(p[1].prefix(1).uppercased())\(p[1].dropFirst()) \(p[2]).\(p[3])"
    }
}

/// The word, the letter and the color of a phase. The word and the letter make sure that color is never the only signal.
struct PhaseLook: Hashable {
    let word: String
    let letter: String
    /// Okabe-Ito. `usage_charts.swift` gives the light theme a darker tone.
    let hex: UInt32
    let hatch: Bool

    static let order: [UsagePhase] = [.plan, .specCheck, .work, .review, .orchestration, .other]

    static func of(_ p: UsagePhase) -> PhaseLook {
        switch p.shown {
        case .plan: return PhaseLook(word: "Plan", letter: "P", hex: 0x56B4E9, hatch: false)
        case .specCheck: return PhaseLook(word: "Spec check", letter: "C", hex: 0xE69F00, hatch: false)
        case .work: return PhaseLook(word: "Work", letter: "W", hex: 0x009E73, hatch: false)
        case .review: return PhaseLook(word: "Review", letter: "R", hex: 0xCC79A7, hatch: false)
        case .orchestration: return PhaseLook(word: "Orchestration", letter: "O", hex: 0x8D929C, hatch: true)
        default: return PhaseLook(word: "Other", letter: "·", hex: 0x8D929C, hatch: false)
        }
    }
}

enum UsageFormat {
    /// "224", "748K", "18.9M", "29.8B".
    static func tokens(_ n: Int) -> String {
        let v = Double(n)
        if n < 1000 { return String(n) }
        if v < 999_500 { return String(format: "%.0fK", v / 1e3) }
        if v < 999_950_000 { return String(format: "%.1fM", v / 1e6) }
        return String(format: "%.1fB", v / 1e9)
    }

    /// "619,446".
    static func full(_ n: Int) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    /// A share as a percent: "95%". From 96% it has one decimal: "97.3%".
    static func share(_ part: Int, of whole: Int) -> String {
        guard whole > 0, part > 0 else { return "0%" }
        let p = Double(part) / Double(whole) * 100
        if p < 1 { return "<1%" }
        if p >= 99.95 { return "100%" }
        return p >= 96 ? String(format: "%.1f%%", p) : String(format: "%.0f%%", p)
    }

    /// "$6.59", "≈ $50", "not priced". Nil when the answer has no cost.
    static func cost(_ c: UsageCostView) -> String? {
        switch c {
        case .absent: return nil
        case .notPriced: return "not priced"
        case .priced(let v), .partlyPriced(let v): return CostFormat.usd(v)
        case .provisional(let v): return "≈ " + CostFormat.usd(v)
        }
    }

    static func costNote(_ c: UsageCostView) -> String? {
        if case .partlyPriced = c { return "part not priced" }
        return nil
    }

    /// For VoiceOver: "1.2 million tokens", "748 thousand tokens", "224 tokens".
    static func words(_ n: Int) -> String {
        let v = Double(n)
        if n < 1000 { return "\(n) token\(n == 1 ? "" : "s")" }
        if v < 999_500 { return String(format: "%.0f thousand tokens", v / 1e3) }
        if v < 999_950_000 { return String(format: "%.1f million tokens", v / 1e6) }
        return String(format: "%.1f billion tokens", v / 1e9)
    }

    /// "Dec 13, 19:30".
    static func moment(_ d: Date, zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "MMM d, HH:mm"
        return f.string(from: d)
    }

    static func clock(_ d: Date, zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}

/// The figures of the Usage tab of an epic.
struct EpicUsage {
    let tiles: UsageFigures.Tiles
    let epicWork: Int
    let itemWork: Int
    let epicCost: UsageCostView
    let itemCost: UsageCostView
    /// 0 when the answer has no session page.
    let agents: Int
    let sessions: Int
    /// The epic first (not with a split), then the members, then the items that left the epic.
    let rows: [UsageFigures.ItemSplitRow]
    let hasCost: Bool

    var isEmpty: Bool { tiles.tokens == 0 }

    /// The sum of the rows, for the legend and the total row. With a split the rows hold epic work, which counts once.
    var phases: [UsageFigures.PhaseSlice] {
        PhaseLook.order.map { p in
            UsageFigures.PhaseSlice(phase: p, tokens: rows.reduce(0) { $0 + ($1.phases[p] ?? 0) },
                                    cost: rows.reduce(UsageCostView.absent) { $0.adding($1.phaseCosts[p] ?? .absent) })
        }
    }

    var total: UsageFigures.ItemSplitRow {
        UsageFigures.ItemSplitRow(key: "", title: "Total", own: true, phases: Dictionary(phases.map { ($0.phase, $0.tokens) }, uniquingKeysWith: { a, _ in a }),
                                         models: [], tokens: rows.reduce(0) { $0 + $1.tokens },
                                         cost: rows.reduce(UsageCostView.absent) { $0.adding($1.cost) },
                                         phaseCosts: Dictionary(phases.map { ($0.phase, $0.cost) }, uniquingKeysWith: { a, _ in a }))
    }
}

/// The rows of the usage views.
enum UsageFigures {
    struct Fraction: Hashable {
        let part: Int
        let of: Int

        var text: String {
            guard part == 1 else { return "\(part)/\(of)" }
            return [2: "½", 3: "⅓", 4: "¼", 5: "⅕", 6: "⅙", 8: "⅛"][of] ?? "1/\(of)"
        }
    }

    struct Tiles: Hashable {
        let tokens: Int
        let cost: UsageCostView
        let cacheRead: Int
        let cacheReadShare: String
        let cacheWrite: Int
        let output: Int
        let freshInput: Int
    }

    struct PhaseSlice: Hashable {
        let phase: UsagePhase
        let tokens: Int
        let cost: UsageCostView

        /// The size of the segment for a measure.
        func value(_ m: UsageMeasure) -> Double { m == .cost ? cost.amount ?? 0 : Double(tokens) }
    }

    struct AgentRow: Hashable {
        let id: String
        let session: String
        let subagent: String?
        let title: String
        let detail: String
        let type: String
        let phase: UsagePhase
        /// The account ids, the largest first. "unknown" for no account.
        let accounts: [String]
        let models: [String]
        let item: String?
        let messages: Int
        let tokens: TokenCounts
        let cost: UsageCostView
        let first: Date
        let last: Date
        /// Set only on a row of the epic share.
        let share: Fraction?

        func value(_ m: UsageMeasure) -> Double { m == .cost ? cost.amount ?? 0 : Double(tokens.total) }
    }

    struct ItemSplitRow: Hashable {
        let key: String
        let title: String
        let own: Bool
        let phases: [UsagePhase: Int]
        let models: [String]
        let tokens: Int
        let cost: UsageCostView
        /// The cost of each phase. Empty when the answer has no cost.
        var phaseCosts: [UsagePhase: UsageCostView] = [:]
        /// Set on a row that holds a share of the epic work.
        var share: Fraction?

        var isEmpty: Bool { tokens == 0 }
    }

    struct ItemUsage {
        let tiles: Tiles
        let phases: [PhaseSlice]
        let agents: [AgentRow]
        let split: [ItemSplitRow]
        let accounts: [String]
        let span: (start: Date, end: Date)?
        let hasCost: Bool

        var isEmpty: Bool { tiles.tokens == 0 && agents.isEmpty }
    }

    // MARK: Agents

    /// The groups of the dimension `session` (with an optional second dimension) as one row for each agent.
    /// An agent is a `{session, subagent}` pair. A pair in two groups (two items, two accounts) gives one row.
    static func agentRows(_ groups: [TokenUsageGroup], accounts: [String: [String: Int]] = [:], divide: Int = 1, labels: UsageLabels,
                          idSuffix: String = "") -> [AgentRow] {
        struct Acc {
            var g: TokenUsageGroup
            var tokens = TokenCounts()
            var messages = 0
            var cost = UsageCostView.absent
            var models: [String] = []
            var accounts: [String: Int] = [:]
            var items: [String: Int] = [:]
            var first = Date.distantFuture, last = Date.distantPast
            var biggest = -1
        }
        var by: [String: Acc] = [:]
        var order: [String] = []
        for g in groups {
            guard let session = g.key["session"], !session.isEmpty else { continue }
            let sub = g.key["subagent"].flatMap { $0.isEmpty ? nil : $0 }
            let id = "usage-agent:\(session):\(sub ?? "main")"
            if by[id] == nil { by[id] = Acc(g: g); order.append(id) }
            var a = by[id]!
            a.tokens = a.tokens.adding(g.tokens)
            a.messages += g.messages
            a.cost = a.cost.adding(labels.cost(g))
            for m in g.models where !a.models.contains(m) { a.models.append(m) }
            a.first = min(a.first, g.first)
            a.last = max(a.last, g.last)
            if let acct = g.key["account"] { a.accounts[acct.isEmpty ? UsageQuery.unknownAccount : acct, default: 0] += g.tokens.total }
            if let item = g.key["item"], !item.isEmpty { a.items[item, default: 0] += g.tokens.total }
            if g.tokens.total > a.biggest { a.biggest = g.tokens.total; a.g = g }
            by[id] = a
        }
        return order.compactMap { id in
            guard var a = by[id] else { return nil }
            let g = a.g
            let session = g.key["session"] ?? ""
            let sub = g.key["subagent"].flatMap { $0.isEmpty ? nil : $0 }
            for (acct, n) in accounts[id] ?? [:] { a.accounts[acct, default: 0] += n }
            let share = divide > 1 ? Fraction(part: 1, of: divide) : nil
            let task = g.subagentTask.flatMap { $0.isEmpty ? nil : $0 }
            let detail: String
            if let share { detail = "epic agent · \(share.text) share" }
            else if let sub { detail = "subagent \(sub.prefix(7)) · session \(session.prefix(8))" }
            else { detail = a.items.max { $0.value < $1.value }?.key ?? "" }
            return AgentRow(id: id + idSuffix, session: session, subagent: sub, title: task ?? "Main session \(session.prefix(8))", detail: detail,
                            type: g.subagentType.flatMap { $0.isEmpty ? nil : $0 } ?? "main", phase: (g.phase ?? .other).shown,
                            accounts: a.accounts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key), models: a.models,
                            item: a.items.max { $0.value < $1.value }?.key, messages: Self.part(a.messages, divide),
                            tokens: a.tokens.divided(divide), cost: divide > 1 ? a.cost.scaled(1 / Double(divide)) : a.cost,
                            first: a.first, last: a.last, share: share)
        }
    }

    private static func part(_ n: Int, _ by: Int) -> Int { by > 1 ? Int((Double(n) / Double(by)).rounded()) : n }

    // MARK: Item

    /// The figures of the Usage tab of an item.
    /// - `subs`: the sub-items, in order. Empty for an item with no sub-items.
    /// - `byItemPhase`, `bySessionItem`, `bySessionAccount`: the answers of the three queries of the tab.
    /// - `epicShare`: the epic agents (`by=session` with `account` as an optional second dimension) and the member count.
    static func item(key: String, subs: [(key: String, title: String)], byItemPhase: TokenUsagePage, bySessionItem: TokenUsagePage,
                     bySessionAccount: TokenUsagePage, epicShare: (page: TokenUsagePage, members: Int)? = nil, ownTitle: String = "This item (own work)",
                     labels: UsageLabels = .current) -> ItemUsage {
        var accountsOf: [String: [String: Int]] = [:]
        for g in bySessionAccount.groups {
            guard let s = g.key["session"], !s.isEmpty else { continue }
            let id = "usage-agent:\(s):\(g.key["subagent"].flatMap { $0.isEmpty ? nil : $0 } ?? "main")"
            let acct = g.key["account"].flatMap { $0.isEmpty ? nil : $0 } ?? UsageQuery.unknownAccount
            accountsOf[id, default: [:]][acct, default: 0] += g.tokens.total
        }
        var agents = agentRows(bySessionItem.groups, accounts: accountsOf, labels: labels)
        var shared: [AgentRow] = []
        if let epicShare, epicShare.members > 0 {
            shared = agentRows(epicShare.page.groups, divide: epicShare.members, labels: labels, idSuffix: ":share")
            agents += shared
        }

        // Phases, from the item and phase groups, then the share.
        var tokensOf: [UsagePhase: Int] = [:]
        var costOf: [UsagePhase: UsageCostView] = [:]
        for g in byItemPhase.groups {
            let p = UsagePhase(rawValue: g.key["phase"] ?? "").shown
            tokensOf[p, default: 0] += g.tokens.total
            costOf[p] = (costOf[p] ?? .absent).adding(labels.cost(g))
        }
        for r in shared {
            tokensOf[r.phase, default: 0] += r.tokens.total
            costOf[r.phase] = (costOf[r.phase] ?? .absent).adding(r.cost)
        }
        let phases = PhaseLook.order.map { PhaseSlice(phase: $0, tokens: tokensOf[$0] ?? 0, cost: costOf[$0] ?? .absent) }

        var total = byItemPhase.total.tokens
        var totalCost = labels.totalCost(byItemPhase)
        for r in shared {
            total = total.adding(r.tokens)
            totalCost = totalCost.adding(r.cost)
        }
        let all = total.total
        let tiles = Tiles(tokens: all, cost: totalCost, cacheRead: total.cacheRead, cacheReadShare: UsageFormat.share(total.cacheRead, of: all),
                          cacheWrite: total.cacheWrite5m + total.cacheWrite1h, output: total.output, freshInput: total.input)

        var seen: [String] = []
        for a in agents.flatMap(\.accounts) where !seen.contains(a) { seen.append(a) }
        let split = subs.isEmpty ? [] : splitRows(key: key, subs: subs, page: byItemPhase, ownTitle: ownTitle, labels: labels)
        let first = agents.map(\.first).min(), last = agents.map(\.last).max()
        let costs = phases.map(\.cost) + agents.map(\.cost) + split.map(\.cost) + [totalCost]
        return ItemUsage(tiles: tiles, phases: phases, agents: agents, split: split, accounts: seen,
                         span: first.flatMap { f in last.map { (f, $0) } }, hasCost: costs.contains { $0 != .absent })
    }

    /// One row for the item itself, one for each sub-item, then one for each other item of the tree.
    static func splitRows(key: String, subs: [(key: String, title: String)], page: TokenUsagePage, ownTitle: String,
                          labels: UsageLabels) -> [ItemSplitRow] {
        struct Acc {
            var phases: [UsagePhase: Int] = [:]
            var phaseCosts: [UsagePhase: UsageCostView] = [:]
            var models: [String] = []
            var tokens = 0
            var cost = UsageCostView.absent
        }
        var by: [String: Acc] = [:]
        for g in page.groups {
            let k = (g.key["item"] ?? "").uppercased()
            var a = by[k] ?? Acc()
            let phase = UsagePhase(rawValue: g.key["phase"] ?? "").shown
            a.phases[phase, default: 0] += g.tokens.total
            a.phaseCosts[phase] = (a.phaseCosts[phase] ?? .absent).adding(labels.cost(g))
            for m in g.models where !a.models.contains(m) { a.models.append(m) }
            a.tokens += g.tokens.total
            a.cost = a.cost.adding(labels.cost(g))
            by[k] = a
        }
        func row(_ k: String, _ title: String, own: Bool) -> ItemSplitRow {
            let a = by.removeValue(forKey: k.uppercased()) ?? Acc()
            return ItemSplitRow(key: k, title: title, own: own, phases: a.phases, models: a.models, tokens: a.tokens, cost: a.cost,
                                phaseCosts: a.phaseCosts)
        }
        var out = [row(key, ownTitle, own: true)]
        for s in subs where s.key.uppercased() != key.uppercased() { out.append(row(s.key, s.title, own: false)) }
        for k in by.keys.sorted() where !k.isEmpty { out.append(row(k, k, own: false)) }
        return out
    }

    // MARK: Epic

    /// The figures of the Usage tab of an epic. The epic work is the group of the epic key. An item that left the epic still counts in the total.
    static func epic(eventKey: String, title: String, members: [(key: String, title: String)], byItemPhase: TokenUsagePage, bySession: TokenUsagePage?,
                     split: Bool, labels: UsageLabels = .current) -> EpicUsage {
        struct Bucket {
            var phases: [UsagePhase: Int] = [:]
            var phaseCosts: [UsagePhase: UsageCostView] = [:]
            var models: [String] = []
            var cost = UsageCostView.absent
            var tokens: Int { phases.values.reduce(0, +) }

            mutating func add(_ o: Bucket) {
                for (p, n) in o.phases { phases[p, default: 0] += n }
                for (p, c) in o.phaseCosts { phaseCosts[p] = (phaseCosts[p] ?? .absent).adding(c) }
                for m in o.models where !models.contains(m) { models.append(m) }
                cost = cost.adding(o.cost)
            }
        }
        let epicKey = eventKey.uppercased()
        var by: [String: Bucket] = [:]
        for g in byItemPhase.groups {
            var b = Bucket()
            let p = UsagePhase(rawValue: g.key["phase"] ?? "").shown
            b.phases[p] = g.tokens.total
            b.phaseCosts[p] = labels.cost(g)
            b.models = g.models
            b.cost = labels.cost(g)
            by[(g.key["item"] ?? "").uppercased(), default: Bucket()].add(b)
        }
        let epicWork = by.removeValue(forKey: epicKey) ?? Bucket()
        let list = members.filter { $0.key.uppercased() != epicKey }
        var memberBuckets = list.map { by.removeValue(forKey: $0.key.uppercased()) ?? Bucket() }
        var left = Bucket()
        for k in by.keys.sorted() { left.add(by[k]!) }

        // The split is a view only: the tiles keep the real work of the items.
        let itemTokens = (memberBuckets + [left]).reduce(0) { $0 + $1.tokens }
        let itemCost = (memberBuckets + [left]).reduce(UsageCostView.absent) { $0.adding($1.cost) }
        var shares: [Fraction?] = Array(repeating: nil, count: list.count)
        if split, !list.isEmpty {
            // Each phase divides exactly: the first members take the remainder.
            let n = list.count
            for (p, v) in epicWork.phases {
                for i in 0..<n { memberBuckets[i].phases[p, default: 0] += v / n + (i < v % n ? 1 : 0) }
            }
            for (p, c) in epicWork.phaseCosts {
                for i in 0..<n { memberBuckets[i].phaseCosts[p] = (memberBuckets[i].phaseCosts[p] ?? .absent).adding(c.scaled(1 / Double(n))) }
            }
            for i in 0..<n {
                memberBuckets[i].cost = memberBuckets[i].cost.adding(epicWork.cost.scaled(1 / Double(n)))
                for m in epicWork.models where !memberBuckets[i].models.contains(m) { memberBuckets[i].models.append(m) }
                shares[i] = Fraction(part: 1, of: n)
            }
        }
        func row(_ key: String, _ title: String, own: Bool, _ b: Bucket, _ share: Fraction? = nil) -> ItemSplitRow {
            ItemSplitRow(key: key, title: title, own: own, phases: b.phases, models: b.models, tokens: b.tokens, cost: b.cost,
                         phaseCosts: b.phaseCosts, share: share)
        }
        var rows = list.enumerated().map { i, m in row(m.key, m.title, own: false, memberBuckets[i], shares[i]) }
        rows = rows.enumerated().sorted { a, b in (b.element.tokens, a.offset) < (a.element.tokens, b.offset) }.map(\.element)
        if !split { rows.insert(row(eventKey, title, own: true, epicWork), at: 0) }
        if left.tokens > 0 { rows.append(row("", "Items that left the epic", own: false, left)) }

        let total = byItemPhase.total.tokens
        let totalCost = labels.totalCost(byItemPhase)
        let all = total.total
        let tiles = Tiles(tokens: all, cost: totalCost, cacheRead: total.cacheRead, cacheReadShare: UsageFormat.share(total.cacheRead, of: all),
                          cacheWrite: total.cacheWrite5m + total.cacheWrite1h, output: total.output, freshInput: total.input)
        let groups = bySession?.groups.filter { $0.key["session"].map { !$0.isEmpty } ?? false } ?? []
        let hasCost = ([totalCost, epicWork.cost] + rows.map(\.cost)).contains { $0 != .absent }
        return EpicUsage(tiles: tiles, epicWork: epicWork.tokens, itemWork: itemTokens, epicCost: epicWork.cost, itemCost: itemCost,
                         agents: groups.count, sessions: Set(groups.compactMap { $0.key["session"] }).count, rows: rows, hasCost: hasCost)
    }

    // MARK: Queries

    /// The two queries of the Usage tab of an epic: tokens by item and phase, and by session.
    static func epicQueries(eventKey: String, start: Date?, now: Date, zone: TimeZone) -> (items: UsageQuery, sessions: UsageQuery) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let since = since(start, now: c.startOfDay(for: now), zone: zone)
        return (UsageQuery(by: [.item, .phase], epic: eventKey, cost: true, since: since, limit: 1000),
                UsageQuery(by: [.session], epic: eventKey, cost: true, since: since, limit: 1000))
    }

    /// The queries of the Usage tab of an item: tokens by item and phase, by session and item, and by session and account.
    /// With `epicKey` it adds the epic agents (the epic share) as a fourth query.
    static func itemQueries(key: String, created: Date?, account: String?, epicKey: String?, now: Date, zone: TimeZone) -> [UsageQuery] {
        // The start of the local day keeps the query, and so its cache key, the same all day.
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let since = since(created, now: c.startOfDay(for: now), zone: zone)
        let base = UsageQuery(account: account, item: key, tree: true, cost: true, since: since)
        func by(_ d: [UsageDimension]) -> UsageQuery { var q = base; q.by = d; return q }
        var day = by([.session, .day])
        day.limit = 1000
        var out = [by([.item, .phase]), by([.session, .item]), by([.session, .account]), day]
        if let epicKey { out.append(UsageQuery(by: [.session, .account], account: account, item: epicKey, cost: true, since: since)) }
        return out
    }

    /// The active time of the agents for the cut of the lanes (OVERSIRE-939): the first to the last message of each agent on each day,
    /// from the `session,day` page. An agent that the page does not have, or an epic share row, gives its bar. No page, or a page with `more`: the bars.
    static func activity(_ agents: [AgentRow], page: TokenUsagePage?) -> [DateInterval] {
        func bar(_ r: AgentRow) -> DateInterval { DateInterval(start: r.first, end: max(r.first, r.last)) }
        guard let page, !page.more else { return agents.map(bar) }
        var days: [String: [DateInterval]] = [:]
        for g in page.groups {
            guard let s = g.key["session"], !s.isEmpty else { continue }
            let sub = g.key["subagent"].flatMap { $0.isEmpty ? nil : $0 } ?? "main"
            days["\(s):\(sub)", default: []].append(DateInterval(start: g.first, end: max(g.first, g.last)))
        }
        return agents.flatMap { r -> [DateInterval] in
            guard r.share == nil, let list = days["\(r.session):\(r.subagent ?? "main")"] else { return [bar(r)] }
            return list
        }
    }

    // MARK: Time range

    /// The start of the range: one day before the local day of `start`. With no `start`: 365 days before `now`.
    static func since(_ start: Date?, now: Date, zone: TimeZone) -> Date {
        guard let start else { return now.addingTimeInterval(-365 * 86_400) }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c.date(byAdding: .day, value: -1, to: c.startOfDay(for: start)) ?? start.addingTimeInterval(-86_400)
    }
}

/// The token mark of a Timeline row (OVERSIRE-893).
struct TokenMark: Hashable {
    /// "9.5M tok" or "9.5M tok · $3.34".
    let text: String
    /// For VoiceOver: "9.5 million tokens, 3 dollars 34 est."
    let spoken: String
    let phase: UsagePhase?
    /// The `AgentRow.id` of the agent. Empty when the row has no session.
    let focus: String
}

extension UsageFigures {
    /// The mark of a turn, subagent or session row. The tokens come from the row. The phase and the cost come from `page`
    /// (the `session,item` query), when it has the agent. A turn or a session row has no cost: the group counts more than the row.
    static func mark(_ e: Event, page: TokenUsagePage?, labels: UsageLabels) -> TokenMark? {
        guard [Event.Kind.turnEnded, .subagentEnded, .sessionEnded].contains(e.kind), let t = e.tokens else { return nil }
        var text = UsageFormat.tokens(t.total) + " tok"
        var spoken = UsageFormat.words(t.total)
        var phase: UsagePhase?
        var focus = ""
        if let k = e.usageKey {
            focus = "usage-agent:\(k.session):\(k.subagent ?? "main")"
            let groups = (page?.groups ?? []).filter { $0.key["session"] == k.session && ($0.key["subagent"] ?? "") == (k.subagent ?? "") }
            if let row = agentRows(groups, labels: labels).first {
                phase = row.phase
                if e.kind == .subagentEnded, let v = row.cost.amount, let c = UsageFormat.cost(row.cost) {
                    text += " · " + c
                    spoken += ", " + dollarWords(v, provisional: c.hasPrefix("≈"))
                }
            }
        }
        return TokenMark(text: text, spoken: spoken, phase: phase, focus: focus)
    }

    /// "3 dollars 34 est." and, from $1,000, "10827 dollars est.".
    private static func dollarWords(_ v: Double, provisional: Bool) -> String {
        let cents = Int((v * 100).rounded())
        let d = cents / 100, c = cents % 100
        let words = v >= 1000 || c == 0 ? "\(d) dollars" : "\(d) dollars \(c)"
        return (provisional ? "about " : "") + words + " est."
    }

    /// The tokens of the item so far. The page total, else the rows: an ended session counts its `session.ended` row only
    /// (it holds the subagents). A session that runs counts its turn and subagent rows. Nil for no tokens.
    static func soFar(_ rows: [Event], page: TokenUsagePage?) -> Int? {
        if let page { return page.total.tokens.total > 0 ? page.total.tokens.total : nil }
        var ended: [String: Int] = [:]
        var parts: [String: Int] = [:]
        for e in rows {
            guard let t = e.tokens else { continue }
            let s = e.session ?? "-"
            switch e.kind {
            case .sessionEnded: ended[s, default: 0] += t.total
            case .turnEnded, .subagentEnded: parts[s, default: 0] += t.total
            default: break
            }
        }
        let sum = Set(ended.keys).union(parts.keys).reduce(0) { $0 + (ended[$1] ?? parts[$1] ?? 0) }
        return sum > 0 ? sum : nil
    }
}

extension TokenCounts {
    func adding(_ o: TokenCounts) -> TokenCounts {
        TokenCounts(input: input + o.input, output: output + o.output, cacheRead: cacheRead + o.cacheRead,
                    cacheWrite5m: cacheWrite5m + o.cacheWrite5m, cacheWrite1h: cacheWrite1h + o.cacheWrite1h, reasoning: reasoning + o.reasoning)
    }

    /// Each count divided by `n`, rounded. Used for a share of the epic work.
    func divided(_ n: Int) -> TokenCounts {
        guard n > 1 else { return self }
        func d(_ v: Int) -> Int { Int((Double(v) / Double(n)).rounded()) }
        return TokenCounts(input: d(input), output: d(output), cacheRead: d(cacheRead), cacheWrite5m: d(cacheWrite5m), cacheWrite1h: d(cacheWrite1h),
                           reasoning: d(reasoning))
    }
}
