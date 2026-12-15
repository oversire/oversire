import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class EpicTimeTests: XCTestCase {
    private let members: [(key: String, title: String)] = [("OVERSIRE-861", "Approval events"), ("OVERSIRE-862", "Approve commands")]

    private func fixture() throws -> AgentTimePage {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("Contract/fixtures/agent-time-page/epic-wall.json")))
    }

    private func merge(_ item: String, _ at: Date, id: String) -> Event {
        Event(seq: 1, seenAt: at, draft: EventDraft(id: id, at: at, kind: .gitMerge, item: item, actorType: .agent, actor: "a", via: "git", summary: "merged"))
    }

    func testRowsOfEachItemAndNotTied() throws {
        var p = try fixture()
        p.items.append(.init(item: "", time: AgentTimeSplit(model: 5000), activeMs: 5000, openMs: 5000))
        let t = EpicTime.build(p, epicKey: p.key, members: members.reversed(), merges: [:], mode: .agent)
        XCTAssertEqual(t.rows.map(\.key), [nil, "OVERSIRE-862", "OVERSIRE-861", ""])
        XCTAssertEqual(t.rows.map(\.title), [EpicTime.epicTitle, "OVERSIRE-862", "OVERSIRE-861", EpicTime.notTiedTitle])
        XCTAssertEqual(t.rows[2].split.machine, 30000)
        XCTAssertEqual(t.rows[2].tie, "worktree")
        XCTAssertEqual(t.rows[1].tie, "task text")
        XCTAssertFalse(t.rows[0].hasTime, "the fixture has no time on the epic itself")
    }

    func testWallSharesAddUpToWallTime() throws {
        let p = try fixture()
        let t = EpicTime.build(p, epicKey: p.key, members: members, merges: [:], mode: .wall)
        XCTAssertEqual(t.rows.reduce(0) { $0 + $1.wallMs }, p.wall?.wallMs)
        XCTAssertEqual(t.total.wallMs, 80000)
        XCTAssertEqual(t.rows.map(\.key), ["OVERSIRE-861", "OVERSIRE-862"], "the epic row has no time, the items sort by wall share")
        XCTAssertEqual(t.total.aloneMs, 60000)
    }

    func testOpenEndsAtTheLastMerge() throws {
        let p = try fixture()
        let first = try XCTUnwrap(p.items.first { $0.item == "OVERSIRE-862" }?.first)
        let merges = ["OVERSIRE-862": first.addingTimeInterval(600)]
        let t = EpicTime.build(p, epicKey: p.key, members: members, merges: merges, mode: .agent)
        XCTAssertEqual(t.rows.first { $0.key == "OVERSIRE-862" }?.openMs, 600_000)
        XCTAssertEqual(t.rows.first { $0.key == "OVERSIRE-861" }?.openMs, 90000, "no merge: the open time of the page")
        let early = EpicTime.build(p, epicKey: p.key, members: members, merges: ["OVERSIRE-862": first.addingTimeInterval(-60)], mode: .agent)
        XCTAssertEqual(early.rows.first { $0.key == "OVERSIRE-862" }?.openMs, 40000, "a merge before the first span does not count")
        XCTAssertEqual(t.total.openMs, 620_000, "the epic is open from its first span to the last merge")
    }

    func testMergesFromMemberRows() {
        let t0 = Date(timeIntervalSince1970: 1_793_000_000)
        let rows = [merge("oversire-861", t0, id: "a"), merge("OVERSIRE-861", t0.addingTimeInterval(300), id: "b"),
                    Event(seq: 2, seenAt: t0, draft: EventDraft(id: "c", at: t0.addingTimeInterval(900), kind: .itemStateChanged, item: "OVERSIRE-861", actorType: .human, actor: "a", via: "plane", summary: "done"))]
        XCTAssertEqual(EpicTime.merges(rows), ["OVERSIRE-861": t0.addingTimeInterval(300)])
    }

    func testTieWordsHideInferredTies() {
        XCTAssertEqual(EpicTime.tieWords("worktree"), "worktree")
        XCTAssertEqual(EpicTime.tieWords("session"), "session key")
        for t in ["carry", "action", "parent", "manual", "made-up", "", nil] { XCTAssertEqual(EpicTime.tieWords(t), "", t ?? "nil") }
    }

    func testWallTiles() {
        let w = AgentTimePage.Wall(wallMs: 7_800_000, agentMs: 14_040_000, parallel: 1.8, blockedMs: 730_000, idleMs: 300_000, time: AgentTimeSplit(), atWork: [])
        let tiles = EpicTime.wallTiles(w)
        XCTAssertEqual(tiles.map(\.value), ["2h 10m", "3h 54m", "1.8×", "12m 10s", "5m 00s"])
        XCTAssertEqual(tiles[0].caption, "wall time with an agent at work")
        XCTAssertTrue(tiles[4].caption.contains("not counted"))
    }

    func testWaits() {
        let w = AgentTimePage.Waits(approvals: AgentWaitStats(count: 3, totalMs: 19000, medianMs: 3000, longestMs: 15000, longestName: "Bash"))
        let rows = EpicTime.waits(w)
        XCTAssertEqual(rows.map(\.title), ["approvals", "questions"], "no reviews row when the page has none")
        XCTAssertEqual(rows[0], EpicTime.WaitRow(title: "approvals", count: 3, totalMs: 19000, medianMs: 3000, longestMs: 15000, longestName: "Bash"))
        var r = w
        r.reviews = AgentWaitStats(count: 1, totalMs: 60000, medianMs: 60000, longestMs: 60000)
        XCTAssertEqual(EpicTime.waits(r).map(\.title), ["approvals", "questions", "reviews"])
    }

    func testModeChangesTheQuery() throws {
        let d = TestAppData()
        d.projectStore.seed(EpicFixture.snap())
        let page = EpicPage(.epic("ENG", EpicFixture.deskId.rawValue, .time), data: d, router: Router())
        let epic = try XCTUnwrap(EpicFixture.snap().epic(EpicFixture.deskId))
        XCTAssertEqual(page.timeQuery(epic), AgentTimeQuery(key: epic.eventKey, tree: true))
        page.timeMode = .wall
        XCTAssertEqual(page.timeQuery(epic), AgentTimeQuery(key: epic.eventKey, tree: true, wall: true))
    }

    func testTabRows() throws {
        let d = TestAppData()
        let snap = EpicFixture.snap()
        d.projectStore.seed(snap)
        let epic = try XCTUnwrap(snap.epic(EpicFixture.deskId))
        TIME.reads = false
        TIME.clear()
        EPIC_BURNUPS.enabled = false
        defer {
            TIME.reads = true
            TIME.clear()
            EPIC_BURNUPS.enabled = true
        }
        var p = try fixture()
        p.key = epic.eventKey
        for i in p.items.indices { p.items[i].item = ["ENG-7", "ENG-8"][i] }
        let page = EpicPage(.epic("ENG", EpicFixture.deskId.rawValue, .time), data: d, router: Router())
        TIME.seed(page.timeQuery(epic), p)
        XCTAssertEqual(try XCTUnwrap(page.sections()?.last?.rows).map(\.id), ["time-controls", "time-tiles", "time-items", "time-waits", "time-foot"])
        page.timeMode = .wall
        TIME.seed(page.timeQuery(epic), p)
        TIME.seedSpans(page.spanQuery(epic), p.longest)
        let rows = try XCTUnwrap(page.sections()?.last?.rows)
        XCTAssertEqual(rows.map(\.id), ["time-controls", "time-tiles", "time-compare", "time-lanes", "time-items", "time-foot"])
        let lanes = try XCTUnwrap(rows.first { $0.id == "time-lanes" }).make()
        XCTAssertNotNil(lanes.subviews.lazy.compactMap { Self.find($0, AtWorkRow.self) }.first, "the lanes end with the agents at work")
    }

    func testNotTiedRowOffersTie() throws {
        var p = try fixture()
        p.items.append(.init(item: "", time: AgentTimeSplit(model: 5000), activeMs: 5000, openMs: 5000))
        let t = EpicTime.build(p, epicKey: p.key, members: members, merges: [:], mode: .agent)
        func tieButtons(_ v: NSView) -> [ActionButton] {
            ((v as? ActionButton).map { [$0] } ?? []).filter { $0.title == StatTable.tieTitle } + v.subviews.flatMap(tieButtons)
        }
        func notTied(_ table: StatTable) -> Row? {
            table.descendant { ($0 as? Row)?.accessibilityLabel()?.hasPrefix(EpicTime.notTiedTitle) == true } as? Row
        }
        let plain = StatTable.epicAgentTime(t, go: { _ in })
        XCTAssertTrue(tieButtons(plain).isEmpty)
        XCTAssertNil(notTied(plain)?.onClick, "the Not tied row opens nothing with no tie")

        var tied = 0
        let table = StatTable.epicAgentTime(t, go: { _ in }, onTie: { tied += 1 })
        XCTAssertEqual(tieButtons(table).count, 1)
        tieButtons(table).first?.performClick(nil)
        let row = try XCTUnwrap(notTied(table))
        row.onClick?()
        XCTAssertEqual(row.menuItems?().map(\.title), [StatTable.tieTitle])
        XCTAssertTrue(row.accessibilityLabel()?.contains("tie it to an item") == true)
        XCTAssertEqual(tied, 2)

        let wall = StatTable.epicWallTime(EpicTime.build(p, epicKey: p.key, members: members, merges: [:], mode: .wall), go: { _ in }, onTie: {})
        XCTAssertEqual(tieButtons(wall).count, 1)
    }

    private static func find<T: NSView>(_ v: NSView, _: T.Type) -> T? {
        if let t = v as? T { return t }
        return v.subviews.lazy.compactMap { find($0, T.self) }.first
    }
}
