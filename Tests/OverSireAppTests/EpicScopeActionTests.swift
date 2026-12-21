import AppKit
import OverSireAssistant
import OverSireCore
import XCTest
@testable import OverSireApp

/// The read epic.scope on a snapshot in memory. 1 is a leaf of the epic and 3 (Backlog) is a leaf under the parent 2 of the epic.
/// 5 is a parent with no epic: the child parent 6 has the Backlog leaf 7 and the leaf 8. 9 is one leaf.
/// 3 waits on 7. 7 waits on 1 and on 8.
final class EpicScopeActionTests: XCTestCase {
    private func args(_ o: [String: JSONValue]) -> ActionArgs { ActionArgs(.object(o)) }

    private static let ref = ProjectRef(workspace: "w", id: "oversire")
    private static let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")
    private static let backlog = StatusOption(id: "backlog", name: "Backlog", color: "", group: "backlog")
    private static let done = StatusOption(id: "done", name: "Done", color: "", group: "completed")

    private static func key(_ n: Int) -> String { "OVERSIRE-\(n)" }

    private static func item(_ key: String, _ status: StatusOption, parent: String? = nil, epic: String? = nil) -> Item {
        Item(id: key, key: key, title: "Item \(key)", url: "", statusOptionId: status.id, fields: [:], assignees: [], labels: [], author: nil,
             updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false,
             parentId: parent, epicId: epic.map(EpicID.init(rawValue:)))
    }

    private static func snapshot(_ identifier: String, _ items: [Item], _ epics: [Epic]) -> ProjectSnapshot {
        let ref = ProjectRef(workspace: "w", id: identifier.lowercased())
        return ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: identifier, title: identifier, url: "", closed: false),
                               statusOptions: [todo, backlog, done], items: items, fetchedAt: Date(), epics: epics)
    }

    private static func seedRelations(_ d: TestAppData, _ blocks: [String: [String]]) {
        for (key, by) in blocks {
            let rels = by.map { ItemRelation(kind: .blockedBy, item: ItemRef(project: ref, id: $0, key: $0, url: URL(string: "https://plane/\($0)")!)) }
            d.projectStore.relations.seed(key, rels)
        }
    }

    /// A project with no tracker. The leaves have relations. The parents 2, 5 and 6 have none, so a read of them does not end.
    private func rig() -> TestAppData {
        let d = TestAppData()
        d.caps = [.epics]
        let epic = Epic(id: EpicID(rawValue: "e1"), title: "Run scope", state: .active, url: "", project: Self.ref)
        let items = [
            Self.item(Self.key(1), Self.todo, epic: "e1"), Self.item(Self.key(2), Self.todo, epic: "e1"),
            Self.item(Self.key(3), Self.backlog, parent: Self.key(2)), Self.item(Self.key(4), Self.done, parent: Self.key(2)),
            Self.item(Self.key(5), Self.todo), Self.item(Self.key(6), Self.todo, parent: Self.key(5)),
            Self.item(Self.key(7), Self.backlog, parent: Self.key(6)), Self.item(Self.key(8), Self.todo, parent: Self.key(6)),
            Self.item(Self.key(9), Self.todo),
        ]
        d.projectStore.seed(Self.snapshot("OVERSIRE", items, [epic]))
        Self.seedRelations(d, [Self.key(3): [Self.key(7)], Self.key(7): [Self.key(1), Self.key(8)],
                                Self.key(1): [], Self.key(8): [], Self.key(9): []])
        return d
    }

    func testEpicScopeOfAnEpicAndOfAParent() async throws {
        let d = rig()
        let epic = await d.actions.run("epic.scope", args(["epic": .string("Run scope")]))
        guard case .ok(let summary, let data?, _) = epic else { return XCTFail("\(epic)") }
        XCTAssertEqual(summary, "Run scope: 2 leaf tickets, 1 with a blocker. Relations 4 of 7 loaded: the order can change.")
        XCTAssertEqual(data["kind"], .string("epic"))
        XCTAssertEqual(data["project"], .string("OVERSIRE"))
        XCTAssertEqual(data["epic"], .string("e1"))
        XCTAssertEqual(data["shortId"], .string("e1"))
        XCTAssertEqual(data["title"], .string("Run scope"))
        XCTAssertEqual(data["item"]?.string?.hasPrefix("EPIC-"), true, "an epic with no vendor key has a derived key")
        XCTAssertNil(data["key"])
        XCTAssertEqual(data["relations"], .object(["loaded": .int(4), "total": .int(7), "failed": .int(0)]))
        XCTAssertEqual(data["leaves"], .array([
            .object(["key": .string("OVERSIRE-1"), "title": .string("Item OVERSIRE-1"), "state": .string("ready"), "status": .string("Todo"),
                     "blockers": .array([]), "external": .array([]), "unknown": .array([])]),
            .object(["key": .string("OVERSIRE-3"), "title": .string("Item OVERSIRE-3"), "state": .string("waits"), "status": .string("Backlog"),
                     "parent": .string("OVERSIRE-2"), "blockers": .array([]), "external": .array([.string("OVERSIRE-7")]), "unknown": .array([])]),
        ]), "the done leaf 4 is out. 7 is outside the epic.")
        XCTAssertEqual(data["parents"], .array([.object(["key": .string("OVERSIRE-2"), "title": .string("Item OVERSIRE-2")])]))

        let parent = await d.actions.run("epic.scope", args(["key": .string("oversire-5")]))
        guard case .ok(let parentSummary, let under?, _) = parent else { return XCTFail("\(parent)") }
        XCTAssertEqual(parentSummary, "OVERSIRE-5 Item OVERSIRE-5: 2 leaf tickets, 1 with a blocker. Relations 2 of 4 loaded: the order can change.")
        XCTAssertEqual(under["kind"], .string("parent"))
        XCTAssertEqual(under["key"], .string("OVERSIRE-5"))
        XCTAssertEqual(under["item"], .string("OVERSIRE-5"))
        XCTAssertEqual(under["title"], .string("Item OVERSIRE-5"))
        XCTAssertNil(under["epic"])
        XCTAssertEqual(under["relations"], .object(["loaded": .int(2), "total": .int(4), "failed": .int(0)]), "the keys under the parent, not the plan keys")
        XCTAssertEqual(under["leaves"], .array([
            .object(["key": .string("OVERSIRE-8"), "title": .string("Item OVERSIRE-8"), "state": .string("ready"), "status": .string("Todo"),
                     "parent": .string("OVERSIRE-6"), "blockers": .array([]), "external": .array([]), "unknown": .array([])]),
            .object(["key": .string("OVERSIRE-7"), "title": .string("Item OVERSIRE-7"), "state": .string("waits"), "status": .string("Backlog"),
                     "parent": .string("OVERSIRE-6"), "blockers": .array([.string("OVERSIRE-8")]), "external": .array([.string("OVERSIRE-1")]), "unknown": .array([])]),
        ]), "the Backlog leaf is in the scope. 1 is outside it.")
        XCTAssertEqual(under["parents"], .array([.object(["key": .string("OVERSIRE-6"), "title": .string("Item OVERSIRE-6")])]))

        let leaf = await d.actions.run("epic.scope", args(["key": .string("OVERSIRE-9")]))
        XCTAssertEqual(leaf, .notAllowed("OVERSIRE-9 is one ticket. A run of one ticket is a Ship."))
        let none = await d.actions.run("epic.scope", args([:]))
        XCTAssertEqual(none, .notAllowed("Give an epic or the key of a parent item."))
        let both = await d.actions.run("epic.scope", args(["epic": .string("Run scope"), "key": .string("OVERSIRE-5")]))
        XCTAssertEqual(both, .notAllowed("Give an epic or a key, not both."))
        let unknownItem = await d.actions.run("epic.scope", args(["key": .string("OVERSIRE-99")]))
        XCTAssertEqual(unknownItem, .notAllowed("OverSire has no loaded item OVERSIRE-99."))
        let unknownEpic = await d.actions.run("epic.scope", args(["epic": .string("Nope")]))
        XCTAssertEqual(unknownEpic, .notAllowed("No loaded project has an epic Nope."))
    }

    func testAnEpicKeyIsTheEpic() async throws {
        let d = TestAppData()
        d.caps = [.epics]
        // As in Jira: the epic is an item with a vendor key, and its leaves are in it.
        let ref = ProjectRef(workspace: "w", id: "proj")
        let epic = Epic(id: EpicID(rawValue: "e2"), key: "PROJ-5", title: "Billing", state: .active, url: "", project: ref)
        let items = [Self.item("PROJ-5", Self.todo, epic: "e2"), Self.item("PROJ-6", Self.todo, epic: "e2")]
        d.projectStore.seed(Self.snapshot("PROJ", items, [epic]))
        Self.seedRelations(d, ["PROJ-5": [], "PROJ-6": []])
        let byKey = await d.actions.run("epic.scope", args(["key": .string("proj-5")]))
        guard case .ok(_, let data?, _) = byKey else { return XCTFail("\(byKey)") }
        XCTAssertEqual(data["kind"], .string("epic"), "a key that names an epic is that epic, not the item of the same key")
        XCTAssertEqual(data["epic"], .string("e2"))
        XCTAssertEqual(data["shortId"], .string("PROJ-5"))
        XCTAssertEqual(data["item"], .string("PROJ-5"))
        XCTAssertEqual(data["leaves"]?.array?.compactMap { $0["key"]?.string }, ["PROJ-5", "PROJ-6"])
        let byEpic = await d.actions.run("epic.scope", args(["epic": .string("PROJ-5")]))
        XCTAssertEqual(byEpic, byKey)
    }
}
