import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

final class ProjectStoreDoneStateTests: XCTestCase {
    let ref = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE")
    let todo = StatusOption(id: "s-todo", name: "Todo", color: "", group: "unstarted")
    let done = StatusOption(id: "s-done", name: "Done", color: "", group: "completed")
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func item(_ n: Int, status: String, parent: String? = nil) -> Item {
        Item(id: "i\(n)", key: "OVERSIRE-\(n)", title: "Item \(n)", url: "https://plane/OVERSIRE-\(n)", statusOptionId: status,
             fields: [:], assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: t0, activityAt: t0,
             commentCount: 0, lastComment: nil, mentionsMe: false, parentId: parent)
    }

    func snap(items: [Item], index: [ItemStub]? = nil) -> ProjectSnapshot {
        ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                        statusOptions: [todo, done], items: items, fetchedAt: t0, index: index)
    }

    func testDoneStateFromLoadedItem() {
        let d = TestAppData()
        d.projectStore.seed(snap(items: [item(1, status: "s-todo"), item(2, status: "s-done")]))
        XCTAssertEqual(d.projectStore.doneState(key: "OVERSIRE-2"), true)
        XCTAssertEqual(d.projectStore.doneState(key: "OVERSIRE-1"), false)
    }

    func testDoneStateFromIndexStub() {
        let d = TestAppData()
        let stubs = [ItemStub(id: "b", parentId: nil, stateId: "s-done", activityAt: t0, key: "OVERSIRE-2"),
                     ItemStub(id: "p", parentId: nil, stateId: "s-done", activityAt: t0, key: "OVERSIRE-3"),
                     ItemStub(id: "c", parentId: "p", stateId: "s-todo", activityAt: t0, key: "OVERSIRE-4")]
        d.projectStore.seed(snap(items: [], index: stubs))
        XCTAssertEqual(d.projectStore.doneState(key: "OVERSIRE-2"), true)
        XCTAssertEqual(d.projectStore.doneState(key: "OVERSIRE-3"), false)
    }

    func testDoneStateOfUnknownKeyIsNil() {
        let d = TestAppData()
        d.projectStore.seed(snap(items: [item(1, status: "s-todo")]))
        XCTAssertNil(d.projectStore.doneState(key: "NOPE-1"))
        XCTAssertFalse(d.projectStore.isDone(key: "NOPE-1"))
    }

    func testBlockersDropClosedBlockerOutsideTheWindow() {
        let d = TestAppData()
        let a = item(1, status: "s-todo")
        let stubs = [ItemStub(id: "b", parentId: nil, stateId: "s-done", activityAt: t0, key: "OVERSIRE-2")]
        d.projectStore.seed(snap(items: [a], index: stubs))
        let b = ItemRef(project: ref, id: "b", key: "OVERSIRE-2", url: URL(string: "https://plane/OVERSIRE-2")!)
        d.projectStore.relations.seed(a.key, [ItemRelation(kind: .blockedBy, item: b)])
        XCTAssertEqual(d.projectStore.blockers(of: a.key), [])
    }
}
