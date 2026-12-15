import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class ItemTimeTabTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)

    override func tearDown() {
        TIME.reads = true
        TIME.clear()
        USAGE.reads = true
        JOURNAL.seed("ENG-1", [])
        super.tearDown()
    }

    private func find<T: NSView>(_ v: NSView, _ match: (T) -> Bool = { _ in true }) -> T? {
        if let t = v as? T, match(t) { return t }
        for s in v.subviews { if let f: T = find(s, match) { return f } }
        return nil
    }

    private func span(_ id: String, _ kind: AgentSpanKind, _ from: TimeInterval, _ to: TimeInterval, turn: Int) -> AgentSpan {
        AgentSpan(id: id, start: t0.addingTimeInterval(from), end: t0.addingTimeInterval(to), machine: "mini", harness: "claude", session: "s1",
                  kind: kind, source: "transcript", turn: turn)
    }

    private var page: AgentTimePage {
        AgentTimePage(key: "ENG-1", total: AgentTimeSplit(model: 120_000, machine: 300_000), activeMs: 420_000, idleMs: 0, openMs: 420_000, first: t0,
                      last: t0.addingTimeInterval(420), phases: [.init(phase: .work, time: AgentTimeSplit(model: 120_000, machine: 300_000))],
                      agents: [.init(session: "s1", phase: .work, time: AgentTimeSplit(model: 120_000, machine: 300_000), first: t0,
                                     last: t0.addingTimeInterval(420), spans: 3)])
    }

    private var spans: [AgentSpan] {
        [span("m1", .model, 0, 60, turn: 1), span("p1", .machine, 60, 360, turn: 2), span("m2", .model, 360, 420, turn: 2)]
    }

    private func itemPage(_ tab: Route.ItemTab, rows: [OverSireCore.Event] = []) -> (ItemPage, Router) {
        let item = Item(id: "1", key: "ENG-1", title: "Item 1", url: "https://plane.example/ENG-1", statusOptionId: "p", fields: [:], assignees: [], labels: [],
                        author: "ada", updatedBy: "ada", updatedAt: t0, activityAt: t0, commentCount: 0, lastComment: nil, mentionsMe: false, body: "")
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ProjectRef(workspace: "acme", id: "w"), identifier: "ENG", title: "Board", url: "", closed: false),
                                   statusOptions: [StatusOption(id: "p", name: "In progress", color: "#F59E0B", group: "started")], items: [item], fetchedAt: Date(), me: "ada")
        let data = TestAppData()
        data.projectStore.seed(snap)
        USAGE.reads = false
        TIME.reads = false
        TIME.clear()
        JOURNAL.seed("ENG-1", rows)
        let router = Router()
        let p = ItemPage(.item("ENG-1", tab), data: data, router: router)
        _ = p.view
        return (p, router)
    }

    private func ids(_ p: ItemPage) -> [String] { p.sections()?.flatMap(\.rows).map(\.id) ?? [] }

    func testTabOrder() {
        let all = Route.ItemTab.allCases
        XCTAssertEqual(all.firstIndex(of: .time), all.firstIndex(of: .usage)! + 1)
        XCTAssertEqual(all.firstIndex(of: .activity), all.firstIndex(of: .time)! + 1)
    }

    func testRoute() {
        XCTAssertEqual(Route(path: "item/K-1/time"), .item("K-1", .time))
        XCTAssertEqual(Route.item("K-1", .time).path, "item/K-1/time")
    }

    func testRowsOfThePage() {
        let (p, _) = itemPage(.time)
        TIME.seed(AgentTimeQuery(key: "ENG-1", tree: true), page)
        TIME.seedSpans(AgentSpanQuery(key: "ENG-1", tree: true), spans)
        XCTAssertEqual(ids(p).filter { $0.hasPrefix("time-") }, ["time-controls", "time-tiles", "time-bar", "time-lanes", "time-phases", "time-foot"])
    }

    func testOldDaemonNote() throws {
        let (p, _) = itemPage(.time)
        TIME.seed(AgentTimeQuery(key: "ENG-1", tree: true), nil, status: .oldDaemon("devbox"))
        let note = try XCTUnwrap(p.sections()?.flatMap(\.rows).first { $0.id == "time-note" }).make()
        let text: NSTextField = try XCTUnwrap(find(note) { $0.stringValue.contains("does not keep agent time") })
        XCTAssertEqual(text.stringValue, "The daemon on devbox does not keep agent time yet. Update oversire on devbox.")
    }

    func testTimelineChipOpensTheTurn() throws {
        let d = EventDraft(id: "e1", at: t0.addingTimeInterval(421), kind: .turnEnded, item: "ENG-1", machine: "mba", session: "s1", actorType: .agent,
                           actor: "claude", via: "daemon", summary: "Turn 2 ended",
                           payload: ["durationSec": .int(360), "time": .object(["model": .int(60000), "machine": .int(300_000)])])
        let (p, router) = itemPage(.activity, rows: [OverSireCore.Event(seq: 1, seenAt: t0, draft: d)])
        let list = try XCTUnwrap(p.sections()?.flatMap(\.rows).first { $0.id == "tl-rows" }).make()
        let chip: TimeChip = try XCTUnwrap(find(list))
        XCTAssertEqual(chip.mark.text, "6m 00s · Machine 5m 00s")
        XCTAssertEqual(chip.accessibilityRole(), .button)
        chip.onClick?()
        XCTAssertEqual(router.current, .item("ENG-1", .time))
        XCTAssertNotNil(p.timeWantedTurn)
        p.show(.item("ENG-1", .time))
        TIME.seed(AgentTimeQuery(key: "ENG-1", tree: true), page)
        XCTAssertTrue(ids(p).contains("time-controls"), "no spans yet: the tab waits")
        XCTAssertNotNil(p.timeWantedTurn)
        TIME.seedSpans(AgentSpanQuery(key: "ENG-1", tree: true), spans)
        XCTAssertTrue(ids(p).contains("time-turn-spans"))
        XCTAssertEqual(p.timeTurn, "turn:s1:main:2")
        XCTAssertNil(p.timeWantedTurn)
    }

    func testTreeToggleChangesTheQuery() throws {
        let (p, _) = itemPage(.time)
        TIME.seed(AgentTimeQuery(key: "ENG-1", tree: true), page)
        let item = try XCTUnwrap(p.data.projectStore.item(key: "ENG-1")?.2)
        XCTAssertTrue(p.timeQuery(item: item).tree)
        let controls = try XCTUnwrap(p.sections()?.flatMap(\.rows).first { $0.id == "time-controls" }).make()
        let tree: Segmented = try XCTUnwrap(find(controls) { $0.accessibilityLabel() == "Sub-items" })
        tree.selectedSegment = 1
        _ = tree.target?.perform(tree.action)
        XCTAssertFalse(p.timeTree)
        XCTAssertEqual(p.timeQuery(item: item), AgentTimeQuery(key: "ENG-1", tree: false))
        XCTAssertEqual(p.spanQuery(item: item).tree, false)
    }

    func testStateResetsOnAnotherItem() {
        let (p, _) = itemPage(.time)
        p.timeAgent = "a1"
        p.timeTree = false
        p.timeTurn = "turn:s1:main:1"
        p.timeWantedTurn = DateInterval(start: t0, duration: 1)
        p.show(.item("ENG-1", .activity))
        XCTAssertEqual(p.timeAgent, "a1", "another tab of the same item keeps the state")
        p.show(.item("ENG-2", .time))
        XCTAssertEqual(p.timeAgent, "")
        XCTAssertTrue(p.timeTree)
        XCTAssertNil(p.timeTurn)
        XCTAssertNil(p.timeWantedTurn)
    }
}
