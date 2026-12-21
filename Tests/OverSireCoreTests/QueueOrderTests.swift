import XCTest
@testable import OverSireCore

/// The queue order of a project: pins, then the map, then the key (OVERSIRE-1091).
final class QueueOrderTests: XCTestCase {
    typealias F = PlanFixture

    /// Items 1 to 5 are ready. 1 has slack 4, 2 and 3 are critical, 5 has slack 1 and unblocks 3 items, 4 has slack 1 and unblocks 1 item.
    private static func ranked() -> PlanFixture {
        var f = F()
        f.epic("e")
        f.item(1, "e", days: 6)
        f.item(2, "e", days: 6)
        f.item(3, "e", days: 10)
        f.item(4, "e", days: 2)
        f.item(5, "e", days: 2)
        f.item(8, "e", days: 4)
        f.item(9, "e", days: 3)
        f.item(10, "e", days: 7)
        f.item(11, "e", days: 5)
        f.item(12, "e", days: 7)
        f.block(8, by: 2)
        f.block(9, by: 5)
        f.block(10, by: 5)
        f.block(11, by: 5)
        f.block(12, by: 4)
        return f
    }

    func testPinsFirstThenCriticalThenSlackThenUnblocksThenKey() {
        let f = Self.ranked(), g = f.graph, s = f.schedule
        let keys = [1, 2, 3, 4, 5].map(F.key)
        func slack(_ n: Int) -> Int? { s.slots[F.key(n)]?.slack }
        XCTAssertEqual([slack(1), slack(2), slack(3), slack(4), slack(5)], [4, 0, 0, 1, 1])
        XCTAssertEqual(g.downstream(of: F.key(5)).count, 3)
        XCTAssertEqual(g.downstream(of: F.key(4)).count, 1)

        XCTAssertEqual(QueueOrder.sorted(keys, graph: g, schedule: s, pins: [F.key(1)]), [1, 2, 3, 5, 4].map(F.key),
                       "the pin, the two critical items in key order, slack 1 with 3 unblocked items, slack 1 with 1")
        XCTAssertEqual(QueueOrder.sorted(keys, graph: g, schedule: s, pins: []), [2, 3, 5, 4, 1].map(F.key), "with no pin the map order holds")
        XCTAssertEqual(QueueOrder.sorted(keys, graph: g, schedule: s, pins: [F.key(4), F.key(1)]), [4, 1, 2, 3, 5].map(F.key), "pins in pin order")
        XCTAssertEqual(QueueOrder.sorted(keys, graph: g, schedule: s, pins: [F.key(8)]), [2, 3, 5, 4, 1].map(F.key), "a pin that names no key adds nothing")
        XCTAssertEqual(QueueOrder.sorted([F.key(5), F.key(4)], graph: g, schedule: s, pins: []), [5, 4].map(F.key), "the given order does not matter")
    }

    func testKeysOutsideTheGraphGoLastByFallback() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, "e")
        f.item(3, nil)
        f.item(4, nil)
        f.item(5, nil)
        let g = f.graph, s = f.schedule
        let given = [5, 3, 4, 2, 1].map(F.key)
        XCTAssertEqual(QueueOrder.sorted(given, graph: g, schedule: s, pins: []), [1, 2, 5, 3, 4].map(F.key),
                       "the nodes first, then the other keys in the given order")
        let rank = [F.key(3): 1, F.key(4): 0, F.key(5): 1]
        XCTAssertEqual(QueueOrder.sorted(given, graph: g, schedule: s, pins: [], fallback: { rank[$0] ?? 0 }), [1, 2, 4, 5, 3].map(F.key),
                       "fallback up, then the given order")
        XCTAssertEqual(QueueOrder.sorted(["oversire-5", F.key(1)], graph: g, schedule: s, pins: ["OVERSIRE-5"]), [5, 1].map(F.key), "keys are upper case")
        XCTAssertEqual(QueueOrder.why(F.key(3), graph: g, schedule: s, pins: []), .notPlanned)
    }

    func testReadyExcludesWaitingWorkingAndExcluded() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, "e")
        f.item(3, "e")
        f.item(4, "e")
        f.item(5, "e", F.backlog)
        f.block(2, by: 1)
        f.signals = PlanSignals(working: [F.key(3): "Claude on mba"])
        let g = f.graph, s = f.schedule
        XCTAssertEqual(f.node(2)?.state, .waits)
        XCTAssertEqual(f.node(3)?.state, .working)
        XCTAssertEqual(QueueOrder.ready(graph: g, schedule: s, pins: []), [1, 4, 5].map(F.key), "1 is critical, 5 has no spec and can plan")
        XCTAssertEqual(QueueOrder.ready(graph: g, schedule: s, pins: [F.key(5)]), [5, 1, 4].map(F.key))
        XCTAssertEqual(QueueOrder.ready(graph: g, schedule: s, pins: [F.key(2), F.key(4)], excluding: ["oversire-1"]), [4, 5].map(F.key),
                       "a pin does not make a waiting item ready, and an excluded key is left out")
        XCTAssertEqual(QueueOrder.waiting(graph: g), [2].map(F.key))
        XCTAssertEqual(QueueWhy.slack(2).text, "slack 2 d")
    }

    func testWhy() {
        var f = F()
        f.epic("e")
        f.item(1, "e", days: 7)
        f.item(2, "e", days: 4)
        f.item(3, "e")
        f.item(4, "e", F.done)
        let g = f.graph, s = f.schedule
        XCTAssertEqual(QueueOrder.why(F.key(1), graph: g, schedule: s, pins: []), .critical)
        XCTAssertEqual(QueueOrder.why(F.key(2), graph: g, schedule: s, pins: []), .slack(3))
        XCTAssertEqual(QueueOrder.why(F.key(3), graph: g, schedule: s, pins: [F.key(3)]), .pinned)
        XCTAssertEqual(QueueOrder.why(F.key(4), graph: g, schedule: s, pins: []), .notPlanned, "a done item has no slot")
        XCTAssertEqual(QueueOrder.why("OVERSIRE-9", graph: g, schedule: s, pins: []), .notPlanned, "no node")
        XCTAssertEqual(QueueOrder.why("OVERSIRE-9", graph: g, schedule: s, pins: [F.key(9)]), .pinned, "a pin outside the graph")
        XCTAssertEqual([QueueWhy.pinned, .critical, .slack(3), .notPlanned].map(\.text), ["pinned", "critical", "slack 3 d", "not planned"])
    }

    func testRunIsPlanThenShipWithNoSpec() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, "e", F.backlog)
        let g = f.graph
        XCTAssertEqual(QueueOrder.run(F.key(1), graph: g), .ship)
        XCTAssertEqual(QueueOrder.run(F.key(2), graph: g), .planThenShip)
        XCTAssertEqual(QueueOrder.run("OVERSIRE-9", graph: g), .ship)
    }
}
