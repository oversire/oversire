import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

@MainActor
final class PlanCrossProjectTests: XCTestCase {
    let account = AccountID(provider: "plane", id: "ocral")
    let trebiRef = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "trebi-p", key: "TREBI")
    let slingRef = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "sling-p", key: "SLING")
    let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")
    let done = StatusOption(id: "done", name: "Done", color: "", group: "completed")
    let today = Date(timeIntervalSince1970: 1_800_000_000)

    func item(_ key: String, id: String, status: StatusOption, epic: EpicID? = nil) -> Item {
        Item(id: id, key: key, title: key, url: "https://plane/\(key)", statusOptionId: status.id, fields: [:], assignees: [], labels: [],
             author: nil, updatedBy: nil, updatedAt: today, activityAt: today, commentCount: 0, lastComment: nil, mentionsMe: false,
             epicId: epic)
    }

    func trebiSnap() -> ProjectSnapshot {
        let epic = Epic(id: EpicID(rawValue: "e1"), title: "Epic", state: .active, url: "https://plane/e1", project: trebiRef)
        return ProjectSnapshot(summary: ProjectSummary(ref: trebiRef, identifier: "TREBI", title: "Trebi", url: "", closed: false),
                               statusOptions: [todo, done], items: [item("TREBI-1", id: "t-1", status: todo, epic: epic.id)],
                               fetchedAt: today, epics: [epic])
    }

    func slingSnap(_ status: StatusOption) -> ProjectSnapshot {
        ProjectSnapshot(summary: ProjectSummary(ref: slingRef, identifier: "SLING", title: "Sling", url: "", closed: false),
                        statusOptions: [todo, done], items: [item("SLING-40", id: "s-40", status: status)], fetchedAt: today)
    }

    func seedBlocker(_ d: TestAppData, key: String) {
        let ref = ItemRef(project: slingRef, id: "s-40", key: key, url: URL(string: "https://plane/\(key)")!)
        d.projectStore.relations.seed("TREBI-1", [ItemRelation(kind: .blockedBy, item: ref)])
    }

    func testPlanSeesDoneBlockerInWatchedProject() {
        let d = TestAppData()
        let trebi = trebiSnap()
        d.projectStore.seed(trebi)
        d.projectStore.seed(slingSnap(done))
        seedBlocker(d, key: "SLING-40")
        let model = PlanModel.build(data: d, snap: trebi, controls: PlanControls(), today: today)
        XCTAssertEqual(model.graph.nodes["TREBI-1"]?.state, .ready)
        XCTAssertEqual(model.graph.nodes["TREBI-1"]?.external, [])
    }

    func testPlanKeepsUnknownBlockerWaiting() {
        let d = TestAppData()
        let trebi = trebiSnap()
        d.projectStore.seed(trebi)
        seedBlocker(d, key: "LIB-7")
        let model = PlanModel.build(data: d, snap: trebi, controls: PlanControls(), today: today)
        let node = model.graph.nodes["TREBI-1"]
        XCTAssertEqual(node?.state, .waits)
        XCTAssertEqual(node?.unknown, ["LIB-7"])
        let facts = PlanItemFacts(key: "TREBI-1", model: model, showCritical: true)
        XCTAssertEqual(facts?.waits.first?.sub, "other project · state unknown")
    }

    func testFingerprintChangesWhenOutsideBlockerCloses() {
        let d = TestAppData()
        let trebi = trebiSnap()
        d.projectStore.seed(trebi)
        d.projectStore.seed(slingSnap(todo))
        seedBlocker(d, key: "SLING-40")
        let before = PlanModel.build(data: d, snap: trebi, controls: PlanControls(), today: today)
        XCTAssertEqual(before.graph.nodes["TREBI-1"]?.external, ["SLING-40"])
        d.projectStore.seed(slingSnap(done))
        let after = PlanModel.build(data: d, snap: trebi, controls: PlanControls(), today: today)
        XCTAssertEqual(after.graph.nodes["TREBI-1"]?.external, [])
        XCTAssertNotEqual(before.fingerprint, after.fingerprint)
    }
}
