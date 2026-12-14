import Cocoa
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class EpicUsageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)
    private let utc = TimeZone(identifier: "UTC")!
    private typealias F = UsageFigures
    private let epicKey = "EPIC-9a8b7c"
    private let keys = ["OVERSIRE-856", "OVERSIRE-857", "OVERSIRE-858", "OVERSIRE-859", "OVERSIRE-860", "OVERSIRE-861"]

    override func tearDown() {
        UsageSample.epicMembers = []
    }

    private var members: [(key: String, title: String)] { keys.map { (key: $0, title: "Title \($0)") } }

    private func pages(key: String? = nil) -> (items: TokenUsagePage, sessions: TokenUsagePage) {
        UsageSample.epicMembers = keys
        let q = F.epicQueries(eventKey: key ?? epicKey, start: nil, now: now, zone: utc)
        return (UsageSample.epic(q.items, now: now)!, UsageSample.epic(q.sessions, now: now)!)
    }

    private func figures(split: Bool = false, sessions: Bool = true, labels: UsageLabels = UsageLabels()) -> EpicUsage {
        let p = pages()
        return F.epic(eventKey: epicKey, title: "The epic itself", members: members, byItemPhase: p.items, bySession: sessions ? p.sessions : nil,
                      split: split, labels: labels)
    }

    func testEpicWorkVersusItems() {
        let u = figures()
        XCTAssertEqual(UsageFormat.tokens(u.epicWork), "56.0M")
        XCTAssertEqual(UsageFormat.tokens(u.itemWork), "62.2M")
        XCTAssertEqual(UsageFormat.tokens(u.tiles.tokens), "118.2M")
        XCTAssertEqual(u.epicWork + u.itemWork, u.tiles.tokens)
        let tiles = EpicPage.usageTiles(u, measure: .tokens)
        XCTAssertEqual(tiles.count, 4)
        XCTAssertEqual(UsageFormat.share(u.epicWork, of: u.tiles.tokens), "47%")
        XCTAssertEqual(UsageFormat.share(u.itemWork, of: u.tiles.tokens), "53%")
    }

    func testMemberWithNoRows() {
        let u = figures()
        let row = u.rows.first { $0.key == "OVERSIRE-857" }!
        XCTAssertTrue(row.isEmpty)
        XCTAssertTrue(row.phases.isEmpty)
        XCTAssertEqual(row.tokens, 0)
        let bars = ItemPhaseBars(u.rows, measure: .tokens) { _ in }
        XCTAssertTrue(bars.descendant { ($0 as? NSTextField)?.stringValue == "No agent recorded for this item." } != nil)
    }

    func testOrder() {
        let u = figures()
        XCTAssertEqual(u.rows.first?.key, epicKey)
        XCTAssertTrue(u.rows[0].own)
        let rest = Array(u.rows.dropFirst())
        XCTAssertEqual(rest.count, 6)
        XCTAssertEqual(rest.map(\.tokens), rest.map(\.tokens).sorted(by: >))
        XCTAssertEqual(rest.first?.key, "OVERSIRE-861")
        XCTAssertEqual(rest.last?.key, "OVERSIRE-857")
    }

    func testSplit() {
        let whole = figures(), u = figures(split: true)
        XCTAssertFalse(u.rows.contains { $0.own })
        XCTAssertEqual(u.rows.count, 6)
        XCTAssertTrue(u.rows.allSatisfy { $0.share == F.Fraction(part: 1, of: 6) })
        XCTAssertEqual(u.rows[0].share?.text, "⅙")
        let epic = whole.rows[0]
        for p in [UsagePhase.plan, .specCheck, .orchestration] {
            let parts = u.rows.map { $0.phases[p] ?? 0 }
            XCTAssertEqual(parts.reduce(0, +), epic.phases[p])
            XCTAssertLessThanOrEqual(parts.max()! - parts.min()!, 1)
        }
        // The member with no rows gets its share too.
        XCTAssertGreaterThan(u.rows.first { $0.key == "OVERSIRE-857" }!.tokens, 0)
        XCTAssertEqual(u.rows.reduce(0) { $0 + $1.tokens }, whole.rows.reduce(0) { $0 + $1.tokens })
        XCTAssertEqual(u.total.tokens, u.tiles.tokens)
        // The tiles keep the real split.
        XCTAssertEqual(u.epicWork, whole.epicWork)
        XCTAssertEqual(u.itemWork, whole.itemWork)
    }

    func testAgentCount() {
        let u = figures()
        XCTAssertEqual(u.agents, 8)
        XCTAssertEqual(u.sessions, 1)
        XCTAssertEqual(EpicPage.usageTiles(u, measure: .tokens).count, 4)
        let none = figures(sessions: false)
        XCTAssertEqual(none.agents, 0)
        XCTAssertEqual(EpicPage.usageTiles(none, measure: .tokens).count, 3)
    }

    func testTrackerKeyAndHashKey() {
        for key in ["OVERSIRE-12", "EPIC-9a8b7c"] {
            let q = F.epicQueries(eventKey: key, start: nil, now: now, zone: utc)
            XCTAssertEqual(q.items.epic, key)
            XCTAssertEqual(q.sessions.epic, key)
            XCTAssertEqual(q.items.by, [.item, .phase])
            XCTAssertEqual(q.sessions.by, [.session])
            XCTAssertNil(q.items.item)
            XCTAssertEqual(q.items.limit, 1000)
        }
        let start = Date(timeIntervalSince1970: 1_792_000_000)
        let q = F.epicQueries(eventKey: "K", start: start, now: now, zone: utc)
        XCTAssertEqual(q.items.since, F.since(start, now: now, zone: utc))
    }

    func testItemThatLeftTheEpicCountsInTheTotal() {
        let p = pages()
        let stray = TokenUsageGroup(key: ["item": "OVERSIRE-999", "phase": "work"], tokens: TokenCounts(input: 0, output: 0, cacheRead: 1_000_000), messages: 1,
                                    first: now, last: now, models: [], phase: .work)
        let page = TokenUsagePage(since: p.items.since, until: p.items.until, tz: "UTC", by: p.items.by,
                                  total: TokenUsageTotal(tokens: p.items.total.tokens.adding(stray.tokens), messages: 1), groups: p.items.groups + [stray], more: false)
        let u = F.epic(eventKey: epicKey, title: "The epic itself", members: members, byItemPhase: page, bySession: nil, split: false, labels: UsageLabels())
        XCTAssertEqual(u.rows.last?.title, "Items that left the epic")
        XCTAssertEqual(u.rows.last?.tokens, 1_000_000)
        XCTAssertEqual(u.rows.reduce(0) { $0 + $1.tokens }, u.tiles.tokens)
    }

    func testCostViewShowsCostShares() {
        var labels = UsageLabels()
        labels.cost = { .priced(Double($0.tokens.total) / 1e6) }
        labels.totalCost = { p in .priced(p.groups.reduce(0) { $0 + Double($1.tokens.total) / 1e6 }) }
        let u = figures(labels: labels)
        XCTAssertTrue(u.hasCost)
        let tiles = EpicPage.usageTiles(u, measure: .cost)
        XCTAssertEqual(tiles.count, 5)
        let bars = ItemPhaseBars(u.rows, measure: .cost) { _ in }
        XCTAssertNotNil(bars.descendant { ($0 as? NSTextField)?.stringValue == UsageFormat.cost(u.rows[0].cost) })
    }

    func testTableHasATotalRowAndSharedMarks() {
        let u = figures(split: true)
        let t = StatTable.usageItems(title: "Items", rows: u.rows, measure: .tokens, hasCost: false, total: u.total) { _ in }
        XCTAssertNotNil(t.descendant { ($0 as? NSTextField)?.stringValue == "Total" })
        XCTAssertNotNil(t.descendant { ($0 as? NSTextField)?.stringValue.hasPrefix("⅙ ") == true })
    }

    func testTabHasItsPath() {
        XCTAssertEqual(Route.epic("OVERSIRE", "e1", .usage).path, "epic/OVERSIRE/e1/usage")
        XCTAssertEqual(Route(path: "epic/OVERSIRE/e1/usage"), .epic("OVERSIRE", "e1", .usage))
    }
}
