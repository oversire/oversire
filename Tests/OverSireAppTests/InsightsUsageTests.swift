import OverSireCore
import XCTest
@testable import OverSireApp

final class InsightsUsageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_249_600)  // 2026-12-14 12:00 UTC
    private let utc = TimeZone(identifier: "UTC")!
    private typealias F = UsageFigures

    private func queries(days: Int = 30, segment: UsageSegment = .model, project: String? = nil, machine: String? = nil) -> InsightsUsageQueries {
        InsightsUsageQueries(days: days, project: project, machine: machine, segment: segment, now: now, zone: utc)
    }

    private func tokens(_ n: Int) -> TokenCounts { TokenCounts(cacheRead: n) }

    private func group(_ key: [String: String], _ n: Int, agents: Int? = nil) -> TokenUsageGroup {
        TokenUsageGroup(key: key, tokens: tokens(n), messages: 1, first: now, last: now, models: [], agents: agents)
    }

    private func page(_ groups: [TokenUsageGroup], cache: Int? = nil) -> TokenUsagePage {
        var total = TokenCounts()
        for g in groups { total = total.adding(g.tokens) }
        if let cache { total.cacheRead = cache }
        return TokenUsagePage(since: now, until: now, tz: "UTC", by: [], total: TokenUsageTotal(tokens: total, messages: groups.count), groups: groups, more: false)
    }

    private func names() -> (project: (String) -> String, item: (String) -> String?) {
        ({ $0.uppercased() }, { $0 })
    }

    /// The pages of a query set. A page that the test does not set is empty.
    private func figures(_ q: InsightsUsageQueries, _ set: [UsageQuery: TokenUsagePage], labels: UsageLabels = UsageLabels(),
                         measure: UsageMeasure = .tokens) -> InsightsUsage {
        var pages = Dictionary(uniqueKeysWithValues: q.all.map { ($0, page([])) })
        for (k, v) in set { pages[k] = v }
        return F.insights(q, pages: pages, names: names(), labels: labels, measure: measure)
    }

    private func dayKey(_ q: InsightsUsageQueries, _ i: Int) -> String {
        F.dayKey(Calendar(identifier: .gregorian).date(byAdding: .day, value: i, to: q.since)!, zone: utc)
    }

    func testQueriesFor30Days() {
        let q = queries()
        XCTAssertEqual(q.all.count, 8)
        XCTAssertEqual(q.all[0].by.map(\.rawValue), ["day", "model"])
        XCTAssertEqual(queries(segment: .phase).all[0].by.map(\.rawValue), ["day", "phase"])
        XCTAssertTrue(q.all.contains { $0.by == [.scope] })
        XCTAssertTrue(q.all.allSatisfy { $0.tz == utc.identifier && $0.since == q.since })
        XCTAssertEqual(F.dayKey(q.since, zone: utc), "2026-11-15")
        XCTAssertEqual(q.byItem.limit, 10)
        XCTAssertEqual(q.byEpicItem.by.map(\.rawValue), ["epic", "item"])
        XCTAssertEqual(q.byEpic.limit, 11)
        XCTAssertEqual(q.all, queries().all, "the same day gives the same cache keys")
        let later = InsightsUsageQueries(days: 30, project: nil, machine: nil, segment: .model, now: now.addingTimeInterval(3600), zone: utc)
        XCTAssertEqual(q.all, later.all)
    }

    func testQueriesFor7Days() {
        let q = queries(days: 7)
        XCTAssertEqual(q.all.count, 9)
        let last = q.all[8]
        XCTAssertTrue(last.by.isEmpty)
        XCTAssertEqual(F.dayKey(q.since, zone: utc), "2026-12-08")
        XCTAssertEqual(last.since, q.since.addingTimeInterval(-7 * 86_400))
        XCTAssertEqual(last.until, q.since)
    }

    func testFiltersGoToEachQuery() {
        let q = queries(days: 7, project: "oversire", machine: "mbp")
        XCTAssertTrue(q.all.allSatisfy { $0.project == "oversire" && $0.machine == "mbp" })
    }

    func testSevenDayTileFromSeries() {
        let q = queries()
        // 14 days: 7 days of 442,857,143 and 7 days of 500,000,000.
        var gs: [TokenUsageGroup] = []
        for i in 0..<30 {
            gs.append(group(["day": dayKey(q, i), "model": "claude-opus-5-5"], i >= 23 ? 500_000_000 : i >= 16 ? 442_857_143 : 10))
        }
        let f = figures(q, [q.byDay: page(gs)])
        let tile = f.tiles.first { $0.caption == "last 7 days" }
        XCTAssertEqual(tile?.value, "3.5B")
        XCTAssertEqual(tile?.delta?.text, "▲ 13% · was 3.1B")
        XCTAssertEqual(f.tiles.first?.caption, "tokens, 30 days")
    }

    func testSevenDayViewTilesUseThePeriodBefore() {
        let q = queries(days: 7)
        let f = figures(q, [q.byDay: page([group(["day": dayKey(q, 3), "model": "m"], 4_000_000)]), q.before!: page([group([:], 2_000_000)])])
        XCTAssertEqual(f.tiles.first?.value, "4.0M")
        XCTAssertEqual(f.tiles.first?.delta?.text, "▲ 100% · was 2.0M")
        XCTAssertNil(f.tiles.first { $0.caption == "last 7 days" })
    }

    func testSeriesTopFivePlusOther() {
        let q = queries()
        let models = (1...7).map { "m\($0)" }
        let gs = models.enumerated().map { i, m in group(["day": dayKey(q, 5), "model": m], (8 - i) * 100) }
        let f = figures(q, [q.byDay: page(gs)])
        XCTAssertEqual(f.series.count, 6)
        XCTAssertEqual(f.series.last?.name, "Other")
        XCTAssertEqual(f.series.last?.look, SeriesLook.other)
        XCTAssertEqual(f.series.last?.total, 300 + 200)
        XCTAssertEqual(f.series.map(\.name).first, "m1")
        XCTAssertEqual(f.days[5].values, [800, 700, 600, 500, 400, 500])
        XCTAssertEqual(f.days.count, 30)
        XCTAssertEqual(f.peak?.value, 3500)
    }

    func testPatternAfterThree() {
        let q = queries()
        let gs = (0..<5).map { group(["day": dayKey(q, 1), "model": "m\($0)"], 100 - $0) }
        let f = figures(q, [q.byDay: page(gs)])
        XCTAssertEqual(f.series.map(\.pattern), [false, false, false, true, true])
        XCTAssertEqual(f.series[0].look, SeriesLook.okabe(0))
    }

    func testPhaseSeriesOrder() {
        let q = queries(segment: .phase)
        let gs = [group(["day": dayKey(q, 1), "phase": "work"], 300), group(["day": dayKey(q, 1), "phase": "plan"], 100),
                  group(["day": dayKey(q, 2), "phase": "orchestration"], 200), group(["day": dayKey(q, 2), "phase": "mystery"], 50)]
        let f = figures(q, [q.byDay: page(gs)])
        XCTAssertEqual(f.series.map(\.name), ["Plan", "Work", "Orchestration", "Other"])
        XCTAssertEqual(f.series.map(\.look), [.phase(.plan), .phase(.work), .phase(.orchestration), .phase(.other)])
        XCTAssertEqual(f.series.map(\.pattern), [false, false, false, false])
    }

    func testProjectCardMore() {
        let q = queries()
        var gs = (1...8).map { group(["project": $0 == 6 ? "btd" : "p\($0)"], 1000 - $0 * 10) }
        gs.append(group(["project": ""], 5))
        let f = figures(q, [q.byProject: page(gs)])
        XCTAssertEqual(f.projects.map(\.name), ["P1", "P2", "P3", "P4", "P5", "BTD · 2 more", "Other"])
        XCTAssertEqual(f.projects[5].tokens, 940 + 930 + 920)
        XCTAssertTrue(f.projects[6].dim)
    }

    func testPhaseCardKeepsOrderAndShowsEmptyReview() {
        let q = queries()
        let f = figures(q, [q.byPhase: page([group(["phase": "work"], 900), group(["phase": "plan"], 100)])])
        XCTAssertEqual(f.phases.map(\.name), ["Plan", "Spec check", "Work", "Review", "Orchestration", "Other"])
        XCTAssertEqual(f.phases[3].tokens, 0)
    }

    func testAccountCard() {
        let q = queries()
        var labels = UsageLabels()
        labels.accountLabel = { $0 == "claude:max" ? "Claude · Max" : nil }
        let f = figures(q, [q.byAccount: page([group(["account": ""], 5), group(["account": "claude:max"], 900), group(["account": "x:y"], 90)])], labels: labels)
        XCTAssertEqual(f.accounts.map(\.name), ["Claude · Max", "x:y", "Unknown account"])
        XCTAssertEqual(f.accounts.map(\.dim), [false, false, true])
    }

    func testTopMergesEpicsAndItems() {
        let q = queries()
        let epicItems = [group(["epic": "EP-1", "item": "EP-1"], 580), group(["epic": "EP-1", "item": "K-1"], 300), group(["epic": "EP-1", "item": "K-2"], 120),
                         group(["epic": "", "item": "K-9"], 50)]
        let items = [group(["item": "EP-1"], 580, agents: 2), group(["item": "K-1"], 300, agents: 3), group(["item": "K-2"], 120), group(["item": "K-9"], 50, agents: 1)]
        let f = figures(q, [q.byEpicItem: page(epicItems), q.byItem: page(items), q.byEpic: page([group(["epic": "EP-1"], 1000, agents: 7)])])
        XCTAssertEqual(f.top.map(\.key), ["EP-1", "K-9"], "K-1 and K-2 are in the epic")
        XCTAssertEqual(f.top[0].epicWork, "58%")
        XCTAssertEqual(f.top[0].kind, "Epic · 2 items")
        XCTAssertEqual(f.top[1].kind, "Item")
        XCTAssertNil(f.top[1].epicWork)
    }

    func testTopAgents() {
        let q = queries()
        let epicItems = [group(["epic": "EP-1", "item": "EP-1"], 500, agents: 2), group(["epic": "EP-1", "item": "K-1"], 500, agents: 3)]
        let items = [group(["item": "K-8"], 10, agents: 4), group(["item": "K-7"], 5)]
        let f = figures(q, [q.byEpicItem: page(epicItems), q.byItem: page(items), q.byEpic: page([group(["epic": "EP-1"], 1000, agents: 4)])])
        XCTAssertEqual(f.top.map(\.agents), [4, 4, nil], "the epic takes its own group, not the sum 5")
        XCTAssertEqual(f.top.map(\.key), ["EP-1", "K-8", "K-7"])
    }

    func testSubagentShareTile() {
        let q = queries()
        let f = figures(q, [q.byScope: page([group(["scope": "main"], 6_900), group(["scope": "subagent"], 22_900)])])
        XCTAssertEqual(f.tiles.last?.value, "77%")
        XCTAssertEqual(f.tiles.last?.caption, "in subagents")
        XCTAssertEqual(f.tiles.map(\.caption).filter { $0 == "of tokens are cache reads" }.count, 1)
    }

    func testCostTilesAndMeasure() {
        let q = queries()
        var labels = UsageLabels()
        labels.cost = { g in g.cost.map { .priced($0.usd) } ?? .absent }
        labels.totalCost = { $0.total.cost.map { .priced($0.usd) } ?? .absent }
        func cost(_ v: Double) -> UsageCost { UsageCost(usd: v, listUsd: v, provisional: false, unpricedTokens: 0) }
        var g1 = group(["day": dayKey(q, 3), "model": "a"], 10), g2 = group(["day": dayKey(q, 3), "model": "b"], 1000)
        g1.cost = cost(500)
        g2.cost = cost(2)
        var p = page([g1, g2])
        p.total.cost = cost(502)
        let f = figures(q, [q.byDay: p], labels: labels, measure: .cost)
        XCTAssertTrue(f.hasCost)
        XCTAssertEqual(f.measure, .cost)
        XCTAssertEqual(f.series[0].name, "a", "the cost ranks the series")
        XCTAssertEqual(f.tiles.map(\.caption).prefix(2), ["tokens, 30 days", "est. cost, 30 days"])
        XCTAssertEqual(f.tiles[1].value, "$502")
        XCTAssertEqual(figures(q, [q.byDay: p], measure: .cost).measure, .tokens, "no cost reader gives tokens")
    }

    func testDayInZone() {
        let nz = TimeZone(identifier: "Pacific/Auckland")!
        let d = F.day("2026-12-11", zone: nz)!
        XCTAssertEqual(F.dayKey(d, zone: nz), "2026-12-11")
        XCTAssertEqual(F.dayLabel(d, zone: nz), "Dec 11")
        XCTAssertNotEqual(F.dayKey(d, zone: TimeZone(identifier: "America/Los_Angeles")!), "2026-12-11")
    }
}
