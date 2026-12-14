import Cocoa
import OverSireCore

// ─── Insights › Usage model ──────────────────────────────────────────────────
// The pure part of the Usage tab of Insights (OVERSIRE-895). It turns pages of the usage route into tiles, a stacked day series,
// three cards and a top table. The queries and the rows live here, so the tests need no view.

/// What the bars of each day stack by.
enum UsageSegment: String, CaseIterable {
    case model, phase, project, account

    var dimension: UsageDimension {
        switch self {
        case .model: return .model
        case .phase: return .phase
        case .project: return .project
        case .account: return .account
        }
    }

    var title: String { "By " + rawValue }

    static var saved: UsageSegment {
        get { UserDefaults.standard.string(forKey: "usageSegment").flatMap(UsageSegment.init) ?? .model }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "usageSegment") }
    }
}

/// The color and the mark of a series. The first three Okabe-Ito colors differ enough alone. A later series gets a dot pattern too.
enum SeriesLook: Hashable {
    case okabe(Int), phase(UsagePhase), other

    /// Blue, vermillion, reddish purple, bluish green, orange.
    static let okabeHex: [UInt32] = [0x0072B2, 0xD55E00, 0xCC79A7, 0x009E73, 0xE69F00]
}

/// The queries of the tab. `all` is the list that the page loads.
struct InsightsUsageQueries {
    let days: Int
    let project: String?
    let machine: String?
    let segment: UsageSegment
    let now: Date
    let zone: TimeZone

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    /// The start of the local day `days − 1` days ago.
    var since: Date {
        let c = calendar
        return c.date(byAdding: .day, value: 1 - days, to: c.startOfDay(for: now)) ?? now.addingTimeInterval(-Double(days) * 86_400)
    }

    /// The start of tomorrow. It keeps the query, and so its cache key, the same all day.
    var until: Date {
        let c = calendar
        return c.date(byAdding: .day, value: 1, to: c.startOfDay(for: now)) ?? now
    }

    private func make(_ by: [UsageDimension], limit: Int? = nil, since: Date? = nil, until: Date? = nil) -> UsageQuery {
        UsageQuery(by: by, project: project, machine: machine, cost: true, since: since ?? self.since, until: until ?? self.until,
                   tz: zone.identifier, limit: limit)
    }

    var byDay: UsageQuery { make([.day, segment.dimension], limit: 1000) }
    var byProject: UsageQuery { make([.project]) }
    var byPhase: UsageQuery { make([.phase]) }
    var byAccount: UsageQuery { make([.account]) }
    var byItem: UsageQuery { make([.item], limit: 10) }
    var byEpicItem: UsageQuery { make([.epic, .item], limit: 1000) }
    /// The `agents` of each epic. A sum of the item groups counts an agent of two items two times.
    var byEpic: UsageQuery { make([.epic], limit: 11) }
    var byScope: UsageQuery { make([.scope]) }

    /// The 7 days before. Only for 7 days: the 30 day view takes its 7-day tiles from the day series.
    var before: UsageQuery? {
        guard days == 7 else { return nil }
        let from = since
        return make([], since: calendar.date(byAdding: .day, value: -7, to: from), until: from)
    }

    var all: [UsageQuery] {
        [byDay, byProject, byPhase, byAccount, byItem, byEpicItem, byEpic, byScope] + [before].compactMap { $0 }
    }
}

/// The rows of the tab.
struct InsightsUsage {
    struct Tile {
        let value: String
        let caption: String
        let delta: InsightTile.Delta?
    }

    struct Series {
        let name: String
        let look: SeriesLook
        let total: Int
        let cost: UsageCostView
        /// A dot pattern on the segments, so that no two series differ by hue only.
        let pattern: Bool
    }

    struct StackedDay {
        let day: Date
        /// The tokens of each series, in series order.
        let values: [Int]
        /// The cost of each series, in series order. 0 for no cost.
        let costs: [Double]

        func value(_ m: UsageMeasure, _ i: Int) -> Double { m == .cost ? costs[i] : Double(values[i]) }
        func total(_ m: UsageMeasure) -> Double { m == .cost ? costs.reduce(0, +) : Double(values.reduce(0, +)) }
    }

    struct Bar {
        let name: String
        let tokens: Int
        let cost: UsageCostView
        let dim: Bool
        let phase: UsagePhase?

        func value(_ m: UsageMeasure) -> Double { m == .cost ? cost.amount ?? 0 : Double(tokens) }
    }

    struct TopRow {
        let key: String
        let title: String
        /// "Epic · 6 items" or "Item".
        let kind: String
        let isEpic: Bool
        let tokens: Int
        let agents: Int?
        let epicWork: String?
        let cost: UsageCostView

        func value(_ m: UsageMeasure) -> Double { m == .cost ? cost.amount ?? 0 : Double(tokens) }
    }

    let tiles: [Tile]
    let days: [StackedDay]
    let series: [Series]
    let projects: [Bar]
    let phases: [Bar]
    let accounts: [Bar]
    let top: [TopRow]
    let hasCost: Bool
    let peak: (day: Date, value: Double)?
    /// The measure that the numbers use. It is `tokens` when the answer has no cost.
    let measure: UsageMeasure
}

extension UsageFigures {
    /// A day key "2026-12-11" as the start of that day in `zone`.
    static func day(_ key: String, zone: TimeZone) -> Date? {
        dayFormat(zone).date(from: key)
    }

    static func dayKey(_ d: Date, zone: TimeZone) -> String { dayFormat(zone).string(from: d) }

    private static func dayFormat(_ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    /// "Dec 11".
    static func dayLabel(_ d: Date, zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "MMM d"
        return f.string(from: d)
    }

    /// The figures of the Insights › Usage tab.
    /// - `pages`: the page of each query of `q.all`. A missing page counts as empty.
    /// - `names`: the display text of a project key and of an item or epic key.
    static func insights(_ q: InsightsUsageQueries, pages: [UsageQuery: TokenUsagePage],
                         names: (project: (String) -> String, item: (String) -> String?), labels: UsageLabels = .current,
                         measure wanted: UsageMeasure = .tokens) -> InsightsUsage {
        let zone = q.zone
        let dayPage = pages[q.byDay]
        let hasCost = pages.values.contains { p in labels.totalCost(p) != .absent || p.groups.contains { labels.cost($0) != .absent } }
        let measure: UsageMeasure = hasCost ? wanted : .tokens

        // The day series.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let dayList = (0..<q.days).compactMap { cal.date(byAdding: .day, value: $0, to: q.since) }
        let dayIndex = Dictionary(uniqueKeysWithValues: dayList.enumerated().map { (dayKey($1, zone: zone), $0) })
        let seg = q.segment
        func id(_ g: TokenUsageGroup) -> String {
            let raw = g.key[seg.rawValue] ?? ""
            return seg == .phase ? UsagePhase(rawValue: raw).shown.rawValue : raw
        }
        struct Cell {
            var tokens = 0
            var cost = UsageCostView.absent
            var amount: Double { cost.amount ?? 0 }
        }
        var totals: [String: Cell] = [:]
        var cells: [String: [Int: Cell]] = [:]
        for g in dayPage?.groups ?? [] {
            guard let at = g.key["day"].flatMap({ dayIndex[$0] }) else { continue }
            let k = id(g), c = labels.cost(g)
            totals[k, default: Cell()].tokens += g.tokens.total
            totals[k, default: Cell()].cost = totals[k]!.cost.adding(c)
            cells[k, default: [:]][at, default: Cell()].tokens += g.tokens.total
            cells[k, default: [:]][at, default: Cell()].cost = cells[k]![at]!.cost.adding(c)
        }
        func weight(_ k: String) -> Double { measure == .cost ? totals[k]?.amount ?? 0 : Double(totals[k]?.tokens ?? 0) }

        // The series: the fixed phases, else the 5 largest values and "Other".
        var picked: [(name: String, look: SeriesLook, keys: [String])] = []
        let present = totals.keys.filter { weight($0) > 0 || (totals[$0]?.tokens ?? 0) > 0 }
        if seg == .phase {
            for p in PhaseLook.order where present.contains(p.rawValue) { picked.append((PhaseLook.of(p).word, .phase(p), [p.rawValue])) }
        } else {
            func name(_ k: String) -> String {
                switch seg {
                case .model: return UsageLabels.model(k)
                case .account: return labels.account(k)
                case .project: return names.project(k)
                case .phase: return k
                }
            }
            let named = present.filter { !$0.isEmpty && !($0 == UsageQuery.unknownAccount && seg == .account) }
                .sorted { (weight($1), $0) < (weight($0), $1) }
            for (i, k) in named.prefix(5).enumerated() { picked.append((name(k), .okabe(i), [k])) }
            let rest = Array(named.dropFirst(5)) + present.filter { !named.contains($0) }
            if !rest.isEmpty {
                // An account with no id keeps its own name. Other segments fold it into "Other".
                let nameless = seg == .account && rest.allSatisfy { $0.isEmpty || $0 == UsageQuery.unknownAccount }
                picked.append((nameless ? "Unknown account" : "Other", .other, rest))
            }
        }
        let series = picked.enumerated().map { i, p -> InsightsUsage.Series in
            let t = p.keys.reduce(0) { $0 + (totals[$1]?.tokens ?? 0) }
            let c = p.keys.reduce(UsageCostView.absent) { $0.adding(totals[$1]?.cost ?? .absent) }
            var pattern = false
            if case .okabe = p.look { pattern = i >= 3 }
            return InsightsUsage.Series(name: p.name, look: p.look, total: t, cost: c, pattern: pattern)
        }
        let stacked = dayList.enumerated().map { at, d -> InsightsUsage.StackedDay in
            let parts = picked.map { p in p.keys.reduce(Cell()) { acc, k in
                var a = acc
                if let c = cells[k]?[at] { a.tokens += c.tokens; a.cost = a.cost.adding(c.cost) }
                return a
            } }
            return InsightsUsage.StackedDay(day: d, values: parts.map(\.tokens), costs: parts.map(\.amount))
        }
        let peak = stacked.max { $0.total(measure) < $1.total(measure) }.flatMap { d in d.total(measure) > 0 ? (d.day, d.total(measure)) : nil }

        // The tiles.
        let total = dayPage?.total.tokens.total ?? 0
        let periodCost = dayPage.map(labels.totalCost) ?? .absent
        var tiles: [InsightsUsage.Tile] = []
        func money(_ v: Double) -> String { CostFormat.usd(v) }
        func delta(_ now: Double, _ was: Double, _ f: @escaping (Double) -> String) -> InsightTile.Delta? {
            was > 0 ? InsightsOverview.delta(now, was: was, upIsBad: true, format: f) : nil
        }
        let tokenText: (Double) -> String = { UsageFormat.tokens(Int($0.rounded())) }
        let before = q.before.flatMap { pages[$0] }
        let beforeTokens = before.map { Double($0.total.tokens.total) } ?? 0
        let period = "\(q.days) days"
        tiles.append(.init(value: UsageFormat.tokens(total), caption: "tokens, \(period)",
                           delta: q.days == 7 ? delta(Double(total), beforeTokens, tokenText) : nil))
        if hasCost {
            let note = UsageFormat.costNote(periodCost) != nil
            var d: InsightTile.Delta?
            if q.days == 7, let before, let now = periodCost.amount, let was = labels.totalCost(before).amount { d = delta(now, was, money) }
            tiles.append(.init(value: UsageFormat.cost(periodCost) ?? "–", caption: note ? "est. cost · part not priced" : "est. cost, \(period)", delta: d))
        }
        if q.days > 7, stacked.count >= 14 {
            let last = stacked.suffix(7), prior = stacked.dropLast(7).suffix(7)
            let now = last.reduce(0) { $0 + $1.total(measure) }, was = prior.reduce(0) { $0 + $1.total(measure) }
            let f: (Double) -> String = measure == .cost ? money : tokenText
            tiles.append(.init(value: f(now), caption: "last 7 days", delta: delta(now, was, f)))
        }
        tiles.append(.init(value: UsageFormat.share(dayPage?.total.tokens.cacheRead ?? 0, of: total), caption: "of tokens are cache reads", delta: nil))
        if let scope = pages[q.byScope] {
            let sub = scope.groups.filter { $0.key["scope"] == "subagent" }.reduce(0) { $0 + $1.tokens.total }
            let all = scope.groups.reduce(0) { $0 + $1.tokens.total }
            tiles.append(.init(value: UsageFormat.share(sub, of: all), caption: "in subagents", delta: nil))
        } else {
            tiles.append(.init(value: "—", caption: "in subagents", delta: nil))
        }

        // The cards.
        func sum(_ gs: [TokenUsageGroup]) -> Cell {
            gs.reduce(Cell()) { a, g in
                var a = a
                a.tokens += g.tokens.total
                a.cost = a.cost.adding(labels.cost(g))
                return a
            }
        }
        func value(_ c: Cell) -> Double { measure == .cost ? c.amount : Double(c.tokens) }
        func bar(_ name: String, _ c: Cell, dim: Bool = false, phase: UsagePhase? = nil) -> InsightsUsage.Bar {
            InsightsUsage.Bar(name: name, tokens: c.tokens, cost: c.cost, dim: dim, phase: phase)
        }
        func ranked(_ page: TokenUsagePage?, _ dimension: String, _ fold: (String) -> String) -> [(key: String, cell: Cell)] {
            Dictionary(grouping: page?.groups ?? [], by: { fold($0.key[dimension] ?? "") }).map { ($0.key, sum($0.value)) }
                .sorted { (value($1.cell), $0.key) < (value($0.cell), $1.key) }
        }
        let projectRows = ranked(pages[q.byProject], "project") { $0 }
        let named = projectRows.filter { !$0.key.isEmpty }
        var projects = named.prefix(5).map { bar(names.project($0.key), $0.cell) }
        let rest = named.dropFirst(5)
        if let first = rest.first {
            let c = rest.reduce(Cell()) { a, r in Cell(tokens: a.tokens + r.cell.tokens, cost: a.cost.adding(r.cell.cost)) }
            projects.append(bar(names.project(first.key) + (rest.count > 1 ? " · \(rest.count - 1) more" : ""), c))
        }
        if let other = projectRows.first(where: { $0.key.isEmpty }) { projects.append(bar("Other", other.cell, dim: true)) }

        let byPhase = Dictionary(grouping: pages[q.byPhase]?.groups ?? [], by: { UsagePhase(rawValue: $0.key["phase"] ?? "").shown })
        let phases = PhaseLook.order.map { p in bar(PhaseLook.of(p).word, sum(byPhase[p] ?? []), phase: p) }

        let accountRows = ranked(pages[q.byAccount], "account") { $0.isEmpty ? UsageQuery.unknownAccount : $0 }
        let accounts = accountRows.map { r in
            bar(labels.account(r.key), r.cell, dim: r.key == UsageQuery.unknownAccount)
        }

        // The top table: the 5 largest epics, then the 5 largest items outside them.
        struct EpicSum {
            var cell = Cell()
            var own = 0
            var items = Set<String>()
        }
        var epics: [String: EpicSum] = [:]
        var inEpic = Set<String>()
        for g in pages[q.byEpicItem]?.groups ?? [] {
            guard let e = g.key["epic"], !e.isEmpty else { continue }
            let item = g.key["item"] ?? ""
            var s = epics[e] ?? EpicSum()
            s.cell = Cell(tokens: s.cell.tokens + g.tokens.total, cost: s.cell.cost.adding(labels.cost(g)))
            if item == e { s.own += g.tokens.total } else if !item.isEmpty { s.items.insert(item); inEpic.insert(item) }
            epics[e] = s
        }
        let epicAgents = Dictionary((pages[q.byEpic]?.groups ?? []).compactMap { g in g.key["epic"].map { ($0, g.agents) } }, uniquingKeysWith: { a, _ in a })
        var rows: [InsightsUsage.TopRow] = epics.sorted { (value($1.value.cell), $0.key) < (value($0.value.cell), $1.key) }.prefix(5).map { e, s in
            InsightsUsage.TopRow(key: e, title: names.item(e) ?? e, kind: "Epic · \(s.items.count) item\(s.items.count == 1 ? "" : "s")", isEpic: true,
                                 tokens: s.cell.tokens, agents: epicAgents[e] ?? nil, epicWork: UsageFormat.share(s.own, of: s.cell.tokens),
                                 cost: s.cell.cost)
        }
        let items = (pages[q.byItem]?.groups ?? []).filter { g in
            let k = g.key["item"] ?? ""
            return !k.isEmpty && epics[k] == nil && !inEpic.contains(k)
        }.map { g -> InsightsUsage.TopRow in
            let k = g.key["item"] ?? ""
            return InsightsUsage.TopRow(key: k, title: names.item(k) ?? k, kind: "Item", isEpic: false, tokens: g.tokens.total, agents: g.agents,
                                        epicWork: nil, cost: labels.cost(g))
        }.sorted { ($1.value(measure), $0.key) < ($0.value(measure), $1.key) }.prefix(5)
        rows += items
        rows.sort { ($1.value(measure), $0.key) < ($0.value(measure), $1.key) }

        return InsightsUsage(tiles: tiles, days: stacked, series: series, projects: projects, phases: phases, accounts: accounts, top: rows,
                             hasCost: hasCost, peak: peak, measure: measure)
    }
}
