import XCTest
@testable import OverSireCore

final class PlanMapLayoutTests: XCTestCase {
    typealias F = PlanFixture

    private func layout(_ f: F, _ grouping: PlanMapGrouping = .epicLanes, step: Int = 2) -> PlanMapLayout {
        PlanMapLayout.build(f.graph, schedule: f.schedule, grouping: grouping, step: step)
    }

    private func rows(_ l: PlanMapLayout, _ keys: [Int]) -> [Int?] { keys.map { l.places[F.key($0)]?.row } }

    func testLanesOrderOtherEpicsNoEpic() {
        var f = F()
        f.scope = .project
        f.epic("a")
        f.epic("b")
        f.item(1, "a")
        f.item(4, "a")
        f.item(2, "b")
        f.item(3, nil)
        f.block(4, by: 1)
        f.relations[F.key(1)] = [ItemRelation(kind: .blockedBy, item: F.ref("SLING-40"))]
        let l = layout(f)
        XCTAssertEqual(l.lanes.map(\.id), [.other, .epic("a"), .epic("b"), .noEpic])
        XCTAssertEqual(l.lanes.map(\.keys), [["SLING-40"], [F.key(1), F.key(4)], [F.key(2)], [F.key(3)]], "the keys of a lane go by day, then row")
        XCTAssertEqual(l.lanes.map(\.rows), [1, 1, 1, 1])
        XCTAssertEqual(l.places["SLING-40"]?.lane, 0)
        XCTAssertEqual(l.places["SLING-40"]?.outside, true)
        XCTAssertEqual(l.places[F.key(3)]?.lane, 3, "a place points to its lane")
        XCTAssertEqual(l.places[F.key(4)]?.outside, false)
        XCTAssertEqual(l.days, 4)
        let one = layout(f, .oneGraph)
        XCTAssertEqual(one.lanes.map(\.id), [.other, .all])
        XCTAssertEqual(one.lanes.last?.keys, [1, 2, 3, 4].map(F.key))
        XCTAssertEqual(one.lanes.last?.rows, 3)
    }

    func testDayIsTheForecastStart() {
        var f = F()
        f.epic("e")
        f.item(1, "e", days: 4)
        f.item(2, "e")
        f.item(3, "e", F.doing, start: -3, days: 2)
        f.block(2, by: 1)
        let l = layout(f)
        XCTAssertEqual(l.places[F.key(1)]?.day, 0)
        XCTAssertEqual(l.places[F.key(2)]?.day, 4)
        XCTAssertEqual(l.places[F.key(3)]?.day, 0, "a start before today sits on today")
        XCTAssertEqual(l.days, 6, "the first day after all open work")
    }

    func testBarycenterKeepsAChainOnOneRow() {
        var f = F()
        f.epic("e")
        for n in 1...3 { f.item(n, "e") }
        f.block(2, by: 1)
        f.block(3, by: 2)
        let chain = layout(f)
        XCTAssertEqual(rows(chain, [1, 2, 3]), [0, 0, 0])
        XCTAssertEqual([1, 2, 3].map { chain.places[F.key($0)]?.day }, [0, 2, 4])
        XCTAssertEqual(chain.lanes.first?.rows, 1)

        var g = F()
        g.epic("e")
        for n in 1...4 { g.item(n, "e") }
        g.block(2, by: 1)
        g.block(3, by: 1)
        g.block(4, by: 2, 3)
        let fork = layout(g)
        XCTAssertEqual(rows(fork, [2, 3]), [0, 1], "a fork puts the two dependents on the free rows nearest their blocker")
        XCTAssertEqual(rows(fork, [4]), [0], "the mean row of 0 and 1 is a tie: the lower row wins")
        XCTAssertEqual(fork.lanes.first?.rows, 2)

        var x = F()
        x.epic("a")
        x.epic("b")
        x.item(1, "a")
        x.item(2, "b")
        x.block(2, by: 1)
        XCTAssertEqual(layout(x).lanes.map(\.keys), [[F.key(1)], [F.key(2)]], "epic lanes keep each epic in its own lane")
        XCTAssertEqual(rows(layout(x, .oneGraph), [1, 2]), [0, 0], "one graph keeps the chain on one row")
    }

    func testOutsideBlockerSitsBeforeItsTarget() {
        var f = F()
        f.epic("e")
        f.item(1, "e", days: 4)
        f.item(2, "e")
        f.block(2, by: 1)
        f.relations[F.key(2)] = (f.relations[F.key(2)] ?? []) + [ItemRelation(kind: .blockedBy, item: F.ref("SLING-40"))]
        let l = layout(f)
        XCTAssertEqual(l.places[F.key(2)]?.day, 4)
        XCTAssertEqual(l.places["SLING-40"], PlanMapLayout.Place(key: "SLING-40", lane: 0, day: 2, row: 0, outside: true))
        XCTAssertEqual(l.lanes.first?.id, .other)
        XCTAssertEqual(l.lanes.first?.keys, ["SLING-40"])
        XCTAssertEqual(l.lanes.first?.rows, 1)
        XCTAssertEqual(l.lanes.map(\.id), [.other, .epic("e")])
        XCTAssertEqual(layout(f, step: 1).places["SLING-40"]?.day, 3)

        var g = F()
        g.epic("e")
        g.item(1, "e", days: 3)
        g.relations[F.key(1)] = [ItemRelation(kind: .blockedBy, item: F.ref("TREBI-7")), ItemRelation(kind: .blocks, item: F.ref("SLING-41"))]
        let m = layout(g)
        XCTAssertEqual(m.places[F.key(1)]?.day, 0, "an outside blocker does not move the start")
        XCTAssertEqual(m.places["TREBI-7"]?.day, 0, "an outside blocker of a node on today sits on today")
        XCTAssertEqual(m.places["SLING-41"]?.day, 3, "an outside dependent sits at the end of its blocker")
        XCTAssertEqual(m.lanes.first?.keys, ["TREBI-7", "SLING-41"])
        XCTAssertEqual(m.days, 3)
    }

    func testDoneNodesAreNotPlaced() {
        var f = F()
        f.scope = .project
        f.epic("e")
        f.epic("d")
        f.item(1, "e")
        f.item(2, "e", F.done)
        f.item(3, "d", F.done)
        f.item(4, nil, F.done)
        let l = layout(f)
        XCTAssertNotNil(f.node(2), "a done leaf of an open epic stays a node of the graph")
        XCTAssertEqual(Set(l.places.keys), [F.key(1)])
        XCTAssertEqual(l.lanes.map(\.id), [.epic("e")], "an epic with only done items gets no lane")
        XCTAssertEqual(l.days, 2)

        var d = F()
        d.epic("e")
        d.item(1, "e", F.done)
        let none = layout(d)
        XCTAssertEqual(none.lanes, [])
        XCTAssertEqual(none.places, [:])
        XCTAssertEqual(none.days, 1)
        XCTAssertEqual(layout(d, .oneGraph).lanes, [])
    }

    func testSameDayChainStacksDown() {
        var f = F()
        f.epic("e")
        f.item(1, "e", F.doing)
        f.item(2, "e", F.doing)
        f.block(1, by: 2)
        let l = layout(f)
        XCTAssertEqual([1, 2].map { l.places[F.key($0)]?.day }, [0, 0], "two started items sit on today")
        XCTAssertEqual(rows(l, [2, 1]), [0, 1], "the node with a dependent takes the first row and leaves room below it")
    }
}
