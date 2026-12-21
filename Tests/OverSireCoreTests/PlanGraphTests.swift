import XCTest
@testable import OverSireCore

final class PlanGraphTests: XCTestCase {
    typealias F = PlanFixture

    func testStateOrder() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, "e", F.backlog)
        f.item(3, "e")
        f.item(4, "e", F.backlog)
        f.item(5, "e", F.done)
        f.block(2, by: 3)
        f.signals = PlanSignals(working: [F.key(1): "Claude on mba"], input: [F.key(1): "Why?"])
        XCTAssertEqual(f.node(1)?.state, .working, "working wins over input")
        XCTAssertEqual(f.node(2)?.state, .waits, "an open blocker wins over no spec")
        XCTAssertEqual(f.node(3)?.state, .ready)
        XCTAssertEqual(f.node(4)?.state, .nospec)
        XCTAssertEqual(f.node(5)?.state, .done)
        XCTAssertEqual(f.node(1)?.started, true)
        XCTAssertEqual(f.node(3)?.started, false)
    }

    func testOnlyOpenEpics() {
        var f = F()
        f.epic("a")
        f.epic("p", .none, .planned)
        f.epic("x", .none, .done)
        f.item(1, "a")
        f.item(2, "p")
        f.item(3, "x")
        f.item(4, nil)
        XCTAssertEqual(Set(f.graph.nodes.keys), [F.key(1), F.key(2)])
        XCTAssertEqual(f.graph.epics.map(\.id), ["a", "p"])
    }

    func testDoneBlockerIsNotOpen() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, "e", F.done)
        f.item(3, nil, F.done)
        f.block(1, by: 2, 3)
        XCTAssertEqual(f.node(1)?.blockers, [])
        XCTAssertEqual(f.node(1)?.external, [])
        XCTAssertEqual(f.node(1)?.state, .ready)
    }

    func testUnknownBlockerStaysOpen() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, nil)
        f.block(1, by: 99, 2)
        XCTAssertEqual(f.node(1)?.blockers, [])
        XCTAssertEqual(f.node(1)?.external, [F.key(99), F.key(2)])
        XCTAssertEqual(f.node(1)?.unknown, [F.key(99)])
        XCTAssertEqual(f.node(1)?.state, .waits)
    }

    func testOutsideDoneBlockerIsNotOpen() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.block(1, by: 99)
        f.outside = { $0 == F.key(99) ? true : nil }
        let g = f.graph
        XCTAssertEqual(g.nodes[F.key(1)]?.external, [])
        XCTAssertEqual(g.nodes[F.key(1)]?.unknown, [])
        XCTAssertEqual(g.nodes[F.key(1)]?.state, .ready)
    }

    func testOutsideOpenBlockerWaits() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.block(1, by: 99)
        f.outside = { $0 == F.key(99) ? false : nil }
        let g = f.graph
        XCTAssertEqual(g.nodes[F.key(1)]?.external, [F.key(99)])
        XCTAssertEqual(g.nodes[F.key(1)]?.unknown, [])
        XCTAssertEqual(g.nodes[F.key(1)]?.state, .waits)
    }

    func testOutsideIsNotAskedForKnownKeys() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, "e")
        f.item(3, "e", F.done)
        f.item(4, nil)
        f.index = [ItemStub(id: "i98", parentId: nil, stateId: F.todo.id, activityAt: nil, key: "OVERSIRE-98")]
        f.block(1, by: 2, 3, 4, 98, 99)
        var asked: [String] = []
        f.outside = { key in asked.append(key); return false }
        _ = f.node(1)
        XCTAssertEqual(asked, [F.key(99)])
    }

    func testBlocksRelationOfTheOtherItem() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, "e")
        f.relations[F.key(2)] = [ItemRelation(kind: .blocks, item: F.ref(F.key(1)))]
        f.block(1, by: 2)
        XCTAssertEqual(f.node(1)?.blockers, [F.key(2)], "one edge, also when both sides tell it")
    }

    func testCycleDropsOneEdge() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, "e")
        f.block(1, by: 2)
        f.block(2, by: 1)
        let g = f.graph
        XCTAssertEqual(g.dropped, [PlanEdge(from: F.key(1), to: F.key(2))])
        XCTAssertEqual(g.order, [F.key(2), F.key(1)])
        XCTAssertEqual(g.nodes[F.key(1)]?.blockers, [F.key(2)])
    }

    func testOrderIsTopologicalWithKeyTies() {
        var f = F()
        f.epic("e")
        for n in [10, 9, 2, 1] { f.item(n, "e") }
        f.block(1, by: 10)
        XCTAssertEqual(f.graph.order, [F.key(2), F.key(9), F.key(10), F.key(1)])
        XCTAssertEqual(f.graph.dependents(of: F.key(10)), [F.key(1)])
    }

    func testDepthColumns() {
        var f = F()
        f.epic("e")
        for n in 1...6 { f.item(n, "e", n == 6 ? F.done : F.todo) }
        for n in 2...5 { f.block(n, by: n - 1) }
        let g = f.graph
        XCTAssertEqual((1...5).map { g.depth(F.key($0)) }, [1, 2, 3, 4, 5])
        XCTAssertEqual((1...5).map { g.column(F.key($0)) }, [1, 2, 3, 4, 4])
        XCTAssertEqual(g.column(F.key(6)), 0)
        XCTAssertEqual(g.members(of: "e"), (1...6).map(F.key))
    }

    func testDurationFromStartDue() {
        var f = F()
        f.item(1, nil)
        f.items[0] = Item(id: "1", key: "K-1", title: "", url: "", statusOptionId: nil, fields: ["Start": "2026-11-02", "Due": "2026-11-04"],
                          assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: F.today, activityAt: F.today, commentCount: 0,
                          lastComment: nil, mentionsMe: false)
        XCTAssertEqual(PlanGraph.duration(f.items[0], calendar: F.calendar, defaultDays: 2), 3)
        f.item(2, nil, start: 0)
        XCTAssertEqual(PlanGraph.duration(f.items[1], calendar: F.calendar, defaultDays: 2), 2, "no Due")
        XCTAssertEqual(PlanGraph.duration(f.items[1], calendar: F.calendar, defaultDays: 5), 5)
    }

    func testStartDayOnlyWhenStarted() {
        var f = F()
        f.epic("e")
        f.item(1, "e", F.doing, start: -3, days: 2)
        f.item(2, "e", F.todo, start: 4, days: 2)
        XCTAssertEqual(f.node(1)?.startDay, -3)
        XCTAssertNil(f.node(2)?.startDay)
        XCTAssertEqual(f.node(2)?.dueDay, 5)
    }

    func testKeyOrderIsNumeric() {
        XCTAssertEqual(["ENG-10", "ENG-9", "ABC-100"].sorted(by: PlanGraph.keyOrder), ["ABC-100", "ENG-9", "ENG-10"])
    }

    // MARK: Project scope

    func testProjectScopeTakesLeavesAndInheritsTheEpic() {
        var f = F()
        f.scope = .project
        f.epic("e")
        f.item(1, "e")
        f.item(2, nil, parent: F.key(1))
        f.item(3, nil, parent: F.key(1))
        let g = f.graph
        XCTAssertEqual(Set(g.nodes.keys), [F.key(2), F.key(3)], "the parent with open sub-items is not a node")
        XCTAssertEqual(g.nodes[F.key(2)]?.epic, "e")
        XCTAssertEqual(g.nodes[F.key(3)]?.epic, "e")
        XCTAssertEqual(g.nodes[F.key(2)]?.parent, F.key(1))
        XCTAssertEqual(g.nodes[F.key(3)]?.parent, F.key(1))
        XCTAssertEqual(g.loose, [], "the leaves take the epic of the parent")
        XCTAssertEqual(g.members(of: "e"), [F.key(2), F.key(3)])
    }

    func testParentLinksMoveToTheLeaves() {
        var f = F()
        f.scope = .project
        f.epic("e")
        f.item(1, "e")
        f.item(2, nil, parent: F.key(1))
        f.item(3, nil, parent: F.key(1))
        f.item(9, "e")
        f.item(4, "e")
        f.block(1, by: 9)
        f.block(4, by: 1)
        let g = f.graph
        XCTAssertEqual(g.nodes[F.key(2)]?.blockers, [F.key(9)])
        XCTAssertEqual(g.nodes[F.key(3)]?.blockers, [F.key(9)], "each leaf has blocker 9")
        XCTAssertEqual(g.nodes[F.key(4)]?.blockers, [F.key(2), F.key(3)], "an item that the parent blocks waits for the leaves")
        XCTAssertEqual(g.dependents(of: F.key(9)), [F.key(2), F.key(3)])
        XCTAssertEqual(g.edges, [PlanEdge(from: F.key(9), to: F.key(2)), PlanEdge(from: F.key(9), to: F.key(3)),
                                 PlanEdge(from: F.key(2), to: F.key(4)), PlanEdge(from: F.key(3), to: F.key(4))])
    }

    func testParentWithNoLoadedOpenLeafStaysANode() {
        var f = F()
        f.scope = .project
        f.epic("e")
        f.item(1, "e")
        f.index = [ItemStub(id: "sub-1", parentId: F.key(1), stateId: F.todo.id, activityAt: nil, key: F.key(98))]
        f.block(1, by: 99)
        let g = f.graph
        XCTAssertEqual(g.nodes[F.key(1)]?.blockers, [], "the sub-item that the index only holds makes the parent a node")
        XCTAssertEqual(g.nodes[F.key(1)]?.external, [F.key(99)])
    }

    func testProjectScopeAddsNoEpicItemsButNotBacklog() {
        var f = F()
        f.scope = .project
        f.epic("e")
        f.item(1, "e")
        f.item(2, nil)
        f.item(3, nil, F.backlog)
        let g = f.graph
        XCTAssertEqual(Set(g.nodes.keys), [F.key(1), F.key(2)])
        XCTAssertEqual(g.loose, [F.key(2)])
        XCTAssertNil(g.nodes[F.key(2)]?.epic)
        f.scope = .openEpics
        XCTAssertEqual(Set(f.graph.nodes.keys), [F.key(1)], "the old scope keeps the item with no epic out")
    }

    func testOpenEpicsScopeIsUnchanged() {
        let f = F.demo, g = f.graph
        XCTAssertEqual(g.order, (300...321).map(F.key) + [421, 425, 426, 429, 431, 437, 440, 432, 433, 435, 436, 441, 450, 451, 452, 460, 461, 462, 470, 471, 480].map(F.key))
        XCTAssertTrue(g.nodes.values.allSatisfy { $0.parent == nil && $0.outsideDependents.isEmpty && $0.epic != nil })
        XCTAssertTrue(g.loose.isEmpty)
        var p = F.demo
        p.scope = .project
        XCTAssertEqual(p.graph, g, "the demo has no sub-item and no item without an epic")
    }

    func testOutsideDependent() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.relations[F.key(1)] = [ItemRelation(kind: .blocks, item: F.ref("SLING-40"))]
        XCTAssertEqual(f.node(1)?.outsideDependents, ["SLING-40"])
        XCTAssertEqual(f.node(1)?.blockers, [], "the relation does not block item 1")
        f.outside = { $0 == "SLING-40" ? true : nil }
        XCTAssertEqual(f.node(1)?.outsideDependents, [], "a done key is left out")
    }

    func testReducedEdgesDropTransitiveEdges() {
        var f = F()
        f.epic("e")
        for n in 1...3 { f.item(n, "e") }
        f.block(3, by: 2, 1)
        f.block(2, by: 1)
        let g = f.graph
        XCTAssertEqual(g.edges, [PlanEdge(from: F.key(1), to: F.key(2)), PlanEdge(from: F.key(2), to: F.key(3)), PlanEdge(from: F.key(1), to: F.key(3))])
        XCTAssertEqual(g.reducedEdges, [PlanEdge(from: F.key(1), to: F.key(2)), PlanEdge(from: F.key(2), to: F.key(3))])
    }

    func testDownstreamAndUpstream() {
        var f = F()
        f.epic("e")
        for n in 1...4 { f.item(n, "e") }
        f.block(2, by: 1)
        f.block(3, by: 1)
        f.block(4, by: 2, 3)
        let g = f.graph
        XCTAssertEqual(g.downstream(of: F.key(1)), Set([2, 3, 4].map(F.key)))
        XCTAssertEqual(g.upstream(of: F.key(4)), Set([1, 2, 3].map(F.key)))
        XCTAssertEqual(g.downstream(of: F.key(2)), [F.key(4)])
        XCTAssertEqual(g.upstream(of: F.key(2)), [F.key(1)])
        XCTAssertEqual(g.downstream(of: F.key(4)), [])
        XCTAssertEqual(g.upstream(of: F.key(1)), [])
        XCTAssertEqual(g.reducedEdges.count, 4, "no edge of a diamond is transitive")
    }

    /// 1 → 2 → 4 and 1 → 3 → 4: a diamond.
    func testChainHasBlockersAndDependentsTransitively() {
        var f = F()
        f.epic("e")
        for n in 1...5 { f.item(n, "e") }
        f.block(2, by: 1)
        f.block(3, by: 1)
        f.block(4, by: 2, 3)
        let g = f.graph
        XCTAssertEqual(g.chain(of: F.key(2)), [1, 2, 4].map(F.key), "the key, its blocker and its dependent, also through other nodes")
        XCTAssertEqual(g.chain(of: F.key(1)), [1, 2, 3, 4].map(F.key), "each item that waits on the key")
        XCTAssertEqual(g.chain(of: F.key(4)), [1, 2, 3, 4].map(F.key), "each item that the key waits on")
        XCTAssertEqual(g.chain(of: F.key(5)), [F.key(5)], "a key with no link is its own chain")
    }

    func testChainOfAnUnknownKeyIsEmpty() {
        var f = F()
        f.epic("e")
        f.item(1, "e")
        f.item(2, "e")
        f.block(2, by: 1)
        f.relations[F.key(1)] = [ItemRelation(kind: .blocks, item: F.ref("SLING-40"))]
        let g = f.graph
        XCTAssertEqual(g.chain(of: F.key(1).lowercased()), [F.key(1), F.key(2)], "a key has no case")
        XCTAssertEqual(g.chain(of: "SLING-40"), [], "an item of another project is not a node")
        XCTAssertEqual(g.chain(of: F.key(99)), [], "an unknown key is not a node")
        XCTAssertEqual(g.chain(of: ""), [])
    }

    func testDurationFromEstimate() {
        var f = F()
        f.scope = .project
        f.item(1, nil, estimate: "3")
        f.item(2, nil, estimate: "l")
        f.item(3, nil, estimate: "XL")
        f.item(4, nil, estimate: "huge")
        f.item(5, nil, days: 3, estimate: "8")
        f.item(6, nil, estimate: "0")
        f.item(7, nil, estimate: " 12 ")
        let days = f.items.map { PlanGraph.duration($0, calendar: F.calendar, defaultDays: 2) }
        XCTAssertEqual(days, [3, 4, 8, 2, 3, 2, 12], "Start and Due win over Estimate")
        XCTAssertEqual(f.node(1)?.days, 3)
        XCTAssertNil(PlanGraph.estimateDays("61"))
        XCTAssertNil(PlanGraph.estimateDays(""))
        XCTAssertNil(PlanGraph.estimateDays(nil))
    }

    func testScopeKeysIncludeParents() {
        var f = F()
        f.epic("z")
        f.epic("a")
        f.item(1, "z")
        f.item(2, nil, parent: F.key(1))
        f.item(3, "a")
        f.item(4, nil)
        f.item(5, nil, F.backlog)
        f.item(6, "z", F.done)
        XCTAssertEqual(PlanGraph.scopeKeys(f.snap, epics: f.epics), [1, 2, 3, 4].map(F.key), "the parent and the leaves, in epic order, then the no-epic key")
    }

    // MARK: Under scope

    /// 1 is the parent, 2 a child parent with the Backlog leaves 3 and 4, 5 a done leaf and 9 a leaf outside.
    func testUnderHoldsTheOpenLeavesOfAParent() {
        var f = F()
        f.scope = .under
        f.root = F.key(1)
        f.epic("e")
        f.item(1, nil)
        f.item(2, nil, parent: F.key(1))
        f.item(3, "e", F.backlog, parent: F.key(2))
        f.item(4, nil, F.backlog, parent: F.key(2))
        f.item(5, nil, F.done, parent: F.key(1))
        f.item(9, "e")
        f.block(2, by: 9)
        f.block(3, by: 4)
        let g = f.graph
        XCTAssertEqual(g.order, [F.key(4), F.key(3)], "the Backlog leaves are nodes, with or without an epic. The done leaf is not.")
        XCTAssertEqual(g.nodes[F.key(3)]?.parent, F.key(2))
        XCTAssertEqual(g.nodes[F.key(3)]?.blockers, [F.key(4)], "a blocker in the scope")
        XCTAssertEqual(g.nodes[F.key(4)]?.external, [F.key(9)], "the link of a folded parent applies to its leaves. 9 is outside the scope.")
        XCTAssertEqual(PlanGraph.scopeKeys(f.snap, epics: f.epics, root: F.key(1)), [1, 2, 3, 4].map(F.key), "the leaves and the folded parents")
    }

    func testUnderWithNoRootIsEmpty() {
        var f = F()
        f.scope = .under
        f.epic("e")
        f.item(1, "e")
        f.item(2, nil, F.backlog)
        XCTAssertEqual(f.graph.nodes, [:])
        f.root = F.key(1)
        XCTAssertEqual(Set(f.graph.nodes.keys), [F.key(1)], "a root with no open sub-item is its own node")
    }
}
