import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

final class ItemPageUpdateTests: XCTestCase {
    private func snap(title: String = "Item 1") -> ProjectSnapshot {
        let item = Item(id: "1", key: "ENG-1", title: title, url: "https://plane.example/ENG-1", statusOptionId: "p", fields: [:], assignees: [], labels: [],
                        author: "ada", updatedBy: "ada", updatedAt: Date(timeIntervalSince1970: 0), activityAt: Date(timeIntervalSince1970: 0),
                        commentCount: 0, lastComment: nil, mentionsMe: false, body: "A short description.")
        return ProjectSnapshot(summary: ProjectSummary(ref: ProjectRef(workspace: "acme", id: "w"), identifier: "ENG", title: "Board", url: "", closed: false),
                               statusOptions: [StatusOption(id: "p", name: "In progress", color: "#F59E0B", group: "started")], items: [item],
                               fetchedAt: Date(), me: "ada")
    }

    private func page(_ data: TestAppData) -> ItemPage {
        data.projectStore.seed(snap())
        let p = ItemPage(.item("ENG-1", .overview), data: data, router: Router())
        _ = p.view
        return p
    }

    func testChangeForAnotherItemDoesNotBuild() {
        let p = page(TestAppData())
        XCTAssertEqual(p.buildCount, 1)
        p.receive(DataChange(.agents, items: ["ENG-2"]))
        p.receive(DataChange(.agents))
        XCTAssertEqual(p.buildCount, 1)
    }

    func testNewTitleUpdatesOnlyTheHead() {
        let data = TestAppData()
        let p = page(data)
        data.projectStore.seed(snap(title: "Item 1, new title"))
        p.receive(DataChange(.projects))
        XCTAssertEqual(p.buildCount, 2)
        XCTAssertEqual(p.lastResult?.updated, 1)
        XCTAssertEqual(p.lastResult?.inserted, 0)
        XCTAssertEqual(p.lastResult?.removed, 0)
    }

    func testCleanupRunPostsOneChangeForTheItemAtEachEnd() {
        let data = TestAppData()
        var keys: [String?] = []
        let o = NotificationCenter.default.addObserver(forName: Cleaner.changed, object: data.cleaner, queue: nil) {
            keys.append($0.userInfo?[Cleaner.keyInfo] as? String)
        }
        let done = expectation(description: "run")
        data.cleaner.run([], key: "eng-1", data: data) { _ in done.fulfill() }
        wait(for: [done], timeout: 5)
        NotificationCenter.default.removeObserver(o)
        XCTAssertEqual(keys, ["ENG-1", "ENG-1"])
    }

    func testEpicChipText() {
        let snap = EpicFixture.snap(deskOthers: ["e2"])
        func chip(_ n: Int) -> (text: String, conflict: Bool, via: String?) {
            ItemPage.epicChipText(snap: snap, item: snap.items.first { $0.key == "ENG-\(n)" }!)
        }
        XCTAssertEqual(chip(8).text, "Epic: Review desk · 6/8 ▾")
        XCTAssertFalse(chip(8).conflict)
        XCTAssertEqual(chip(11).text, "No epic ▾")
        XCTAssertEqual(chip(12).text, "No epic ▾", "an epic that the project does not list counts as no epic")
        XCTAssertEqual(chip(7).text, "Epic: Review desk · 6/8 ▾")
        XCTAssertTrue(chip(7).conflict, "the tracker has the item in two modules")
    }

    func testInheritedEpicChipText() {
        let snap = EpicFixture.snap(subs: true)
        let sub = ItemPage.epicChipText(snap: snap, item: snap.items.first { $0.key == "ENG-13" }!)
        XCTAssertEqual(sub.text, "Epic: Review desk · 6/8")
        XCTAssertEqual(sub.via, "ENG-8")
        XCTAssertNil(ItemPage.epicChipText(snap: snap, item: snap.items.first { $0.key == "ENG-8" }!).via)
    }

    private func subPage(_ data: TestAppData, parentTitle: String? = nil) -> ItemPage {
        let snap = EpicFixture.snap(subs: true, parentTitle: parentTitle)
        data.projectStore.seed(snap)
        let p = ItemPage(.item("ENG-14", .overview), data: data, router: Router())
        _ = p.view
        return p
    }

    func testItemPageTitleBar() {
        let bar = subPage(TestAppData()).titleBar
        XCTAssertEqual(bar?.title, "ENG-14")
        XCTAssertEqual(bar?.subtitle, "Board › Review desk › ENG-8")
    }

    func testParentTitleChangeRebuildsHead() {
        let data = TestAppData()
        let p = subPage(data)
        _ = subPage(data, parentTitle: "New parent title")
        p.receive(DataChange(.projects))
        XCTAssertEqual(p.lastResult?.updated, 1)
    }
}
