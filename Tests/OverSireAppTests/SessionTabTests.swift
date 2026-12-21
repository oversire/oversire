import OverSireCore
import XCTest
@testable import OverSireApp

/// The tab rule of a start in a tab (OVERSIRE-1073): one tab for each epic, else the tab of the parent item, else the tab of the item.
final class SessionTabTests: XCTestCase {
    private let ref = ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "CAR")
    private let epic = Epic(id: "e1", key: "DIS", title: "Discovery v0", state: .active, url: "", project: ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1"))

    private func item(_ key: String, _ n: Int, epic: EpicID? = nil, parent: String? = nil) -> Item {
        Item(id: "i\(n)", key: key, title: "Add the adapter", url: "", statusOptionId: nil, fields: [:], assignees: [], labels: [], author: nil,
             updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false, parentId: parent, epicId: epic)
    }

    private func snap(_ items: [Item], epics: [Epic]? = nil) -> ProjectSnapshot {
        ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "CAR", title: "Carromator", url: "", closed: false), statusOptions: [], items: items,
                        fetchedAt: Date(), epics: epics)
    }

    func testEpicTab() {
        let items = [item("CAR-146", 146, epic: epic.id), item("CAR-147", 147, epic: epic.id)]
        XCTAssertEqual(SessionTab.of(items[0], in: snap(items, epics: [epic])), LaunchTab(key: "epic:e1", title: "DIS · Discovery v0"))
        XCTAssertEqual(SessionTab.of(items[1], in: snap(items, epics: [epic])).key, "epic:e1", "the items of one epic share the tab")
    }

    func testEpicWithNoKey() {
        let module = Epic(id: "e2", title: "Discovery v0", state: .active, url: "", project: ref)
        let it = item("CAR-146", 146, epic: module.id)
        XCTAssertEqual(SessionTab.of(it, in: snap([it], epics: [module])), LaunchTab(key: "epic:e2", title: "Discovery v0"))
        let long = Epic(id: "e3", key: "BIG", title: String(repeating: "x", count: 100), state: .active, url: "", project: ref)
        let mine = item("CAR-148", 148, epic: long.id)
        XCTAssertEqual(SessionTab.of(mine, in: snap([mine], epics: [long])).title.count, SessionTab.maxTitle, "a title is cut at 60 characters")
    }

    func testParentTab() {
        let parent = item("CAR-140", 140, parent: nil)
        var child = item("CAR-146", 146)
        child.parentId = parent.id
        XCTAssertEqual(SessionTab.of(child, in: snap([parent, child])), LaunchTab(key: "item:CAR-140", title: "CAR-140 · Add the adapter"))
    }

    func testOwnTab() {
        let it = item("CAR-153", 153)
        XCTAssertEqual(SessionTab.of(it, in: snap([it])), LaunchTab(key: "item:CAR-153", title: "CAR-153"))
        // An item with an epic that the snapshot does not know, or a parent that is not loaded, gets the next tab of the rule.
        var orphan = item("CAR-154", 154, epic: EpicID(rawValue: "gone"), parent: "nope")
        XCTAssertEqual(SessionTab.of(orphan, in: snap([orphan])), LaunchTab(key: "item:CAR-154", title: "CAR-154"))
        orphan.parentId = item("CAR-1", 1).id
        XCTAssertEqual(SessionTab.of(orphan, in: snap([item("CAR-1", 1)])), LaunchTab(key: "item:CAR-1", title: "CAR-1 · Add the adapter"), "no epic known, the parent counts")
    }

    func testKeysWithOneEpic() {
        let items = [item("CAR-146", 146, epic: epic.id), item("car-147", 147, epic: epic.id), item("CAR-150", 150)]
        let s = snap(items, epics: [epic])
        XCTAssertEqual(SessionTab.of(keys: ["CAR-146", "CAR-147"], in: s), LaunchTab(key: "epic:e1", title: "DIS · Discovery v0"))
        XCTAssertNil(SessionTab.of(keys: ["CAR-146", "CAR-150"], in: s), "a key with no epic gives no shared tab")
        XCTAssertNil(SessionTab.of(keys: ["CAR-146", "CAR-999"], in: s), "a key that is not loaded gives no tab")
        XCTAssertNil(SessionTab.of(keys: [], in: s))
    }

    func testKeysWithTwoEpicsGiveNil() {
        let other = Epic(id: "e2", key: "PLAN", title: "Plan v0", state: .active, url: "", project: ref)
        let items = [item("CAR-146", 146, epic: epic.id), item("CAR-147", 147, epic: other.id)]
        XCTAssertNil(SessionTab.of(keys: ["CAR-146", "CAR-147"], in: snap(items, epics: [epic, other])))
    }

    /// The `in` arg of session.start and runbook.start.
    func testPlaceArg() {
        XCTAssertEqual(SessionTab.place(nil), .success(nil))
        XCTAssertEqual(SessionTab.place(""), .success(nil), "empty takes the project setting")
        XCTAssertEqual(SessionTab.place("tab"), .success(.tab))
        XCTAssertEqual(SessionTab.place("Workspace"), .success(.workspace))
        XCTAssertEqual(SessionTab.place("card"), .failure(PlaceArgError()))
    }
}
