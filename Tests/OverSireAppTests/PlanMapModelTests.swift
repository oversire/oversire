import OverSireCore
import XCTest
@testable import OverSireApp

final class PlanMapModelTests: XCTestCase {
    typealias M = PlanMapModel

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private static let today = calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12))!
    private static let project = ProjectRef(account: AccountID(provider: "plane", id: "acme"), id: "4", key: "OVERSIRE")
    private static let sling = ProjectRef(account: AccountID(provider: "plane", id: "acme"), id: "sling", key: "SLING")
    private static let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")
    private static let doing = StatusOption(id: "doing", name: "In Progress", color: "", group: "started")
    private static let backlog = StatusOption(id: "backlog", name: "Backlog", color: "", group: "backlog")
    private static let done = StatusOption(id: "done", name: "Done", color: "", group: "completed")

    private var items: [Item] = []
    private var epics: [Epic] = []
    private var relations: [String: [ItemRelation]] = [:]

    private static func key(_ n: Int) -> String { "OVERSIRE-\(n)" }

    private static func ymd(_ d: Int) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: calendar.date(byAdding: .day, value: d, to: today)!)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private func item(_ n: Int, _ epic: String?, _ status: StatusOption = todo, start: Int? = nil, days: Int? = nil) {
        var fields: [String: String] = [:]
        if let days {
            fields["Start"] = Self.ymd(start ?? 0)
            fields["Due"] = Self.ymd((start ?? 0) + days - 1)
        }
        items.append(Item(id: Self.key(n), key: Self.key(n), title: "Item \(n)", url: "", statusOptionId: status.id, fields: fields,
                          assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Self.today, activityAt: Self.today,
                          commentCount: 0, lastComment: nil, mentionsMe: false, epicId: epic.map(EpicID.init(rawValue:))))
    }

    private func epic(_ id: String, _ state: EpicState = .active) {
        epics.append(Epic(id: EpicID(rawValue: id), title: id, state: state, url: "", project: Self.project))
    }

    private func block(_ n: Int, by b: Int...) {
        relations[Self.key(n), default: []] += b.map { n in
            let k = Self.key(n)
            return ItemRelation(kind: .blockedBy, item: ItemRef(project: Self.project, id: k, key: k, url: URL(string: "https://plane/\(k)")!))
        }
    }

    /// The item waits on a key of another project that OverSire does not watch.
    private func outside(_ n: Int, blockedBy key: String) {
        relations[Self.key(n), default: []].append(ItemRelation(kind: .blockedBy, item: ItemRef(project: Self.sling, id: key, key: key,
                                                                                                url: URL(string: "https://plane/\(key)")!)))
    }

    private func build(signals: PlanSignals = PlanSignals(), grouping: PlanMapGrouping = .epicLanes,
                       scope: PlanScope = .openEpics) -> (model: M, graph: PlanGraph) {
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: Self.project, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                                   statusOptions: [Self.todo, Self.doing, Self.backlog, Self.done], items: items, fetchedAt: Self.today, epics: epics)
        let graph = PlanGraph.build(snap, epics: epics, relations: relations, signals: signals, today: Self.today, calendar: Self.calendar, scope: scope)
        let schedule = PlanSchedule.build(graph)
        let layout = PlanMapLayout.build(graph, schedule: schedule, grouping: grouping)
        return (M.build(layout, graph: graph, schedule: schedule, signals: signals, label: { $0 }), graph)
    }

    private func model(signals: PlanSignals = PlanSignals()) -> M { build(signals: signals).model }

    func testNoEpicChainIsOneLane() {
        epic("e")
        item(1, "e")
        item(5, nil)
        item(6, nil)
        block(6, by: 5)
        let m = build(scope: .project).model
        XCTAssertEqual(m.lanes.map(\.id), [.epic("e"), .noEpic], "the items with no epic share one lane after the epics")
        XCTAssertEqual(m.node(Self.key(6))?.epic, nil)
        XCTAssertEqual(m.edges.first { $0.to == Self.key(6) }?.line, .within, "an edge inside the lane No epic is solid")
        XCTAssertEqual(m.lanes[1].open, 2)
    }

    func testNodeFrameFromDayAndRow() {
        epic("e")
        item(1, "e", days: 4)
        item(2, "e")
        item(3, "e")
        block(2, by: 1)
        block(3, by: 1)
        let m = model()
        XCTAssertEqual(m.node(Self.key(1))?.frame, CGRect(x: 24, y: 10, width: 84, height: 24))
        // Day 4: x = 24 + 4 × 75. Row 1: y = lane y + 6 + 32 + 4.
        XCTAssertEqual(m.node(Self.key(3))?.frame, CGRect(x: 24 + 4 * 75, y: 6 + 32 + 4, width: 84, height: 24))
        XCTAssertEqual(m.lanes.count, 1)
        XCTAssertEqual(m.lanes[0].height, 76, "two rows: 2 × 32 + 2 × 6")
        XCTAssertEqual(m.lanes[0].open, 3)
        XCTAssertEqual(m.lanes[0].critical, 3, "each node has no slack")
        XCTAssertEqual(m.size.height, 76)
        XCTAssertEqual(m.size.width, 24 + 6 * 75 + 24)
        XCTAssertEqual(m.end, 6)
    }

    func testEdgeLines() {
        epic("a")
        epic("b")
        item(1, "a")
        item(2, "b")
        item(3, "b")
        block(2, by: 1)
        block(3, by: 2)
        outside(3, blockedBy: "SLING-40")
        let m = model()
        func edge(_ a: Int, _ b: String) -> M.Edge? { m.edges.first { $0.from == Self.key(a) && $0.to == b } }
        XCTAssertEqual(edge(1, Self.key(2))?.line, .crossEpic)
        XCTAssertEqual(edge(2, Self.key(3))?.line, .within)
        XCTAssertEqual(m.edges.first { $0.from == "SLING-40" }?.line, .outside)
        let e = edge(1, Self.key(2))!
        XCTAssertEqual(e.path.first, CGPoint(x: m.node(Self.key(1))!.frame.maxX, y: m.node(Self.key(1))!.frame.midY))
        XCTAssertEqual(e.path.last?.x, m.node(Self.key(2))!.frame.minX - 1, "the curve ends one point before the node")
        XCTAssertEqual(m.lanes.map(\.id), [.other, .epic("a"), .epic("b")])
        XCTAssertEqual(m.node("sling-40")?.lane, 0, "a key has no case")
        XCTAssertEqual(m.node("SLING-40")?.frame.width, M.outsideW)
        XCTAssertEqual(m.node("SLING-40")?.glyph, .outside)
    }

    func testCriticalEdgeOnlyWhenTouching() {
        epic("e")
        item(1, "e", days: 2)
        item(2, "e", days: 2)
        item(3, "e", Self.doing, start: 3, days: 1)
        block(2, by: 1)
        block(3, by: 1)
        let m = model()
        XCTAssertTrue(m.node(Self.key(1))!.critical)
        XCTAssertTrue(m.node(Self.key(3))!.critical, "a started item with no slack is critical")
        func edge(_ b: Int) -> M.Edge { m.edges.first { $0.from == Self.key(1) && $0.to == Self.key(b) }! }
        XCTAssertTrue(edge(2).critical, "2 starts on the day that 1 ends")
        XCTAssertFalse(edge(3).critical, "3 starts one day after 1 ends")
    }

    func testGlyphs() {
        epic("e")
        for n in 1...6 { item(n, "e", n == 3 ? Self.doing : Self.todo) }
        block(4, by: 5)
        let m = model(signals: PlanSignals(working: [Self.key(1): "Claude on mba"], input: [Self.key(6): "Why?"], planning: [Self.key(2)]))
        func glyph(_ n: Int) -> M.Glyph { m.node(Self.key(n))!.glyph }
        XCTAssertEqual(glyph(1), .runs)
        XCTAssertEqual(glyph(2), .planning)
        XCTAssertEqual(glyph(3), .you, "started, and no agent works on it")
        XCTAssertEqual(glyph(4), .waits)
        XCTAssertEqual(glyph(5), .ready)
        XCTAssertEqual(glyph(6), .input)
    }

    func testNoSpecIsDashed() {
        epic("e")
        item(1, "e")
        item(2, "e", Self.backlog)
        let m = model()
        XCTAssertFalse(m.node(Self.key(1))!.noSpec)
        XCTAssertTrue(m.node(Self.key(2))!.noSpec)
    }

    func testHitAndOrder() {
        epic("a")
        epic("b")
        item(1, "a")
        item(2, "a")
        item(3, "b")
        item(4, "b")
        block(2, by: 1)
        let m = model()
        let a = m.node(Self.key(1))!.frame, lane = m.lanes[1]
        XCTAssertEqual(m.hit(CGPoint(x: a.minX + 2, y: a.midY)), Self.key(1))
        XCTAssertEqual(m.hit(CGPoint(x: 30, y: lane.y + 14)), Self.key(3), "the first row of the second lane")
        XCTAssertEqual(m.hit(CGPoint(x: 30, y: lane.y + 46)), Self.key(4), "the second row")
        XCTAssertEqual(m.hit(CGPoint(x: 400, y: 400)), nil)
        XCTAssertEqual(m.order, [1, 2, 3, 4].map(Self.key), "lane, then x, then y")
    }

    func testChainOfANode() {
        epic("a")
        for n in 1...5 { item(n, "a") }
        block(2, by: 1)
        block(3, by: 1)
        block(4, by: 2, 3)
        outside(1, blockedBy: "SLING-40")
        let (m, g) = build()
        XCTAssertEqual(m.chain(of: Self.key(2), graph: g), Set([1, 2, 4].map(Self.key)), "the key, its upstream and its downstream")
        XCTAssertEqual(m.chain(of: Self.key(5), graph: g), [Self.key(5)])
        XCTAssertEqual(m.chain(of: Self.key(1), graph: g), Set(["SLING-40"] + [1, 2, 3, 4].map(Self.key)), "an outside blocker is on the chain")
        XCTAssertEqual(m.chain(of: "SLING-40", graph: g), ["SLING-40", Self.key(1)])
    }

    func testArrowNavigation() {
        epic("a")
        epic("b")
        item(1, "a")
        item(2, "a")
        item(3, "a")
        item(10, "b")
        block(2, by: 1)
        block(3, by: 2)
        let m = model()
        XCTAssertEqual(m.next(from: Self.key(1), .right), Self.key(2))
        XCTAssertEqual(m.next(from: Self.key(2), .left), Self.key(1))
        XCTAssertNil(m.next(from: Self.key(1), .left))
        XCTAssertNil(m.next(from: Self.key(3), .right))
        XCTAssertEqual(m.next(from: Self.key(1), .down), Self.key(10))
        XCTAssertEqual(m.next(from: Self.key(2), .down), Self.key(10))
        XCTAssertEqual(m.next(from: Self.key(10), .up), Self.key(1), "the nearest node above")
        XCTAssertEqual(m.next(from: Self.key(10), .right), Self.key(2), "the nearest node on the right")
    }
}
