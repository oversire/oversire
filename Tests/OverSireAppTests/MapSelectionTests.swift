import OverSireCore
import XCTest
@testable import OverSireApp

/// `MapSelection` on the plan of a small project: CAR-1 to CAR-4, each 2 days, and CAR-9 and CAR-10.
final class MapSelectionTests: XCTestCase {
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private static let today = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12))!
    private static let project = ProjectRef(workspace: "ocral", id: "carromator")
    private static let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")

    private static func key(_ n: Int) -> String { "CAR-\(n)" }

    /// The plan of six items with no epic, each on day 0 and day 1. `blocks` gives the blockers of an item.
    private static func plan(_ blocks: [Int: [Int]]) -> (graph: PlanGraph, schedule: PlanSchedule) {
        let cal = calendar
        func ymd(_ d: Int) -> String {
            let c = cal.dateComponents([.year, .month, .day], from: cal.date(byAdding: .day, value: d, to: today)!)
            return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        }
        let items = [1, 2, 3, 4, 9, 10].map { n in
            Item(id: "i\(n)", key: key(n), title: "Item \(n)", url: "", statusOptionId: todo.id, fields: ["Start": ymd(0), "Due": ymd(1)],
                 assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: today, activityAt: today, commentCount: 0, lastComment: nil,
                 mentionsMe: false, epicId: nil)
        }
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: project, identifier: "CAR", title: "carromator", url: "", closed: false),
                                   statusOptions: [todo], items: items, fetchedAt: today)
        var relations: [String: [ItemRelation]] = [:]
        for (n, by) in blocks {
            relations[key(n)] = by.map { ItemRelation(kind: .blockedBy, item: ItemRef(project: project, id: key($0), key: key($0), url: URL(string: "https://plane/\($0)")!)) }
        }
        let graph = PlanGraph.build(snap, epics: [], relations: relations, signals: PlanSignals(), today: today, calendar: calendar, scope: .project)
        return (graph, PlanSchedule.build(graph))
    }

    func testClickSelectsOnlyOneItem() {
        var s = MapSelection()
        XCTAssertTrue(s.isEmpty)
        XCTAssertFalse(s.isMany)
        s.click("CAR-1", extend: false)
        s.click("CAR-2", extend: true)
        XCTAssertEqual(s.keys, ["CAR-1", "CAR-2"])
        XCTAssertTrue(s.isMany)
        s.click("car-3", extend: false)
        XCTAssertEqual(s.keys, ["CAR-3"], "a click selects only this item")
        XCTAssertEqual(s.anchor, "CAR-3", "a key has no case")
        XCTAssertFalse(s.isMany)
    }

    func testExtendTogglesAndMovesTheAnchor() {
        var s = MapSelection()
        s.click("CAR-1", extend: false)
        s.click("CAR-2", extend: true)
        XCTAssertEqual(s.anchor, "CAR-2", "the last clicked key is the anchor")
        s.click("CAR-2", extend: true)
        XCTAssertEqual(s.keys, ["CAR-1"])
        XCTAssertEqual(s.anchor, "CAR-1", "the newest other key becomes the anchor")
        s.click("CAR-2", extend: true)
        s.click("CAR-3", extend: true)
        s.click("CAR-1", extend: true)
        XCTAssertEqual(s.keys, ["CAR-2", "CAR-3"])
        XCTAssertEqual(s.anchor, "CAR-3", "the anchor stays when another key leaves")
        s.click("CAR-3", extend: true)
        XCTAssertEqual(s.anchor, "CAR-2")
        s.click("CAR-2", extend: true)
        XCTAssertTrue(s.isEmpty)
        XCTAssertNil(s.anchor)
    }

    func testAddUppercasesAndKeepDropsGoneKeys() {
        var s = MapSelection()
        s.add(["car-1", "CAR-2", "car-1"])
        XCTAssertEqual(s.keys, ["CAR-1", "CAR-2"], "a key comes one time")
        XCTAssertEqual(s.anchor, "CAR-1", "with no anchor, the first added key is the anchor")
        s.add(["CAR-10"])
        XCTAssertEqual(s.anchor, "CAR-1", "an anchor stays")
        s.click("CAR-9", extend: true)
        s.keep(["CAR-2", "CAR-9", "CAR-99"])
        XCTAssertEqual(s.keys, ["CAR-2", "CAR-9"], "a key that is not valid leaves")
        XCTAssertEqual(s.anchor, "CAR-9")
        s.keep(["CAR-2"])
        XCTAssertEqual(s.keys, ["CAR-2"])
        XCTAssertEqual(s.anchor, "CAR-2", "the newest key that stays is the anchor")
        s.keep([])
        XCTAssertTrue(s.isEmpty)
        XCTAssertNil(s.anchor)
        s.add(["CAR-3"])
        XCTAssertEqual(s.anchor, "CAR-3")
        s.clear()
        XCTAssertTrue(s.isEmpty)
        XCTAssertNil(s.anchor)
    }

    /// The order of the clicks changes nothing for the view: the same keys and the same anchor are the same selection.
    func testSelectionsAreEqualByKeysAndAnchor() {
        var a = MapSelection(), b = MapSelection()
        a.click("CAR-1", extend: false)
        a.click("CAR-2", extend: true)
        b.click("CAR-2", extend: false)
        b.click("CAR-1", extend: true)
        XCTAssertEqual(a.keys, b.keys)
        XCTAssertNotEqual(a, b, "the anchors differ")
        b.click("CAR-2", extend: true)
        b.click("CAR-2", extend: true)
        XCTAssertEqual(a, b, "the same keys and the same anchor")
        b.keep(["CAR-1", "CAR-2", "CAR-3"])
        XCTAssertEqual(a, b, "a key that stays valid changes nothing")
    }

    func testOrderedFollowsTheScheduleThenTheGraph() {
        // 4 → 3 → 2 → 1: the chain order is the opposite of the key order.
        let chain = Self.plan([1: [2], 2: [3], 3: [4]])
        var s = MapSelection()
        for n in 1...4 { s.click(Self.key(n), extend: n > 1) }
        XCTAssertEqual(chain.schedule.slots[Self.key(4)]?.start, 0)
        XCTAssertEqual(chain.schedule.slots[Self.key(1)]?.start, 6)
        XCTAssertEqual(s.ordered(graph: chain.graph, schedule: chain.schedule), [4, 3, 2, 1].map(Self.key), "by the start of the slot")
        XCTAssertEqual(s.ordered(graph: chain.graph, schedule: nil), [4, 3, 2, 1].map(Self.key), "with no schedule, the graph order")
        XCTAssertEqual(s.ordered(graph: chain.graph, schedule: PlanSchedule(slots: [:], end: 1)), [4, 3, 2, 1].map(Self.key), "with no slot, the graph order")
        // CAR-9 comes before CAR-10 only when the slots agree.
        var pair = MapSelection()
        pair.click(Self.key(10), extend: false)
        pair.click(Self.key(9), extend: true)
        let free = Self.plan([:])
        XCTAssertEqual(pair.ordered(graph: free.graph, schedule: free.schedule), [9, 10].map(Self.key), "the same start day: the key order")
        let tied = Self.plan([9: [10]])
        XCTAssertEqual(pair.ordered(graph: tied.graph, schedule: tied.schedule), [10, 9].map(Self.key), "10 blocks 9: 10 starts first")
        XCTAssertEqual(pair.ordered(graph: tied.graph, schedule: nil), [10, 9].map(Self.key), "with no schedule, the graph order")
    }

    func testOrderedPutsExternalKeysLast() {
        let p = Self.plan([2: [1]])
        var s = MapSelection()
        s.click("TREBI-12", extend: false)
        s.click(Self.key(2), extend: true)
        s.click("sling-40", extend: true)
        s.click(Self.key(1), extend: true)
        XCTAssertEqual(s.keys, ["SLING-40", "TREBI-12", "CAR-1", "CAR-2"], "a key has no case")
        XCTAssertEqual(s.ordered(graph: p.graph, schedule: p.schedule), [Self.key(1), Self.key(2), "SLING-40", "TREBI-12"],
                       "the items of the project in map order, then the other keys in key order")
    }
}
