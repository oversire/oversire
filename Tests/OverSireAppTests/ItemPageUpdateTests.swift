import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

final class ItemPageUpdateTests: XCTestCase {
    override func tearDown() {
        REVIEWS.set([:])
        super.tearDown()
    }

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

    // MARK: Merged review

    private func landed() -> LandedRepo {
        LandedRepo(name: "app", path: "/Users/ada/src/app", base: "main", branch: "eng-1", from: "829100e0000000000000000000000000000000aa",
                   to: "dadb83a0000000000000000000000000000000bb", commits: 2, source: .merge)
    }

    private func seedMerged() {
        let s = ReviewSummary(key: "ENG-1", kind: .code, machine: "mba", state: .merged, root: "/src",
                              repos: [ReviewRepo(name: "app", branch: "eng-1", base: "main", ahead: 2, behind: 0, files: 2, merge: .fastForward)],
                              updatedAt: Date(), mergedAt: Date(timeIntervalSince1970: 1_793_000_000), landed: [landed()])
        REVIEWS.set(["mba": ReviewsPage(reviews: [s], notPushed: [])])
    }

    private func find<T: NSView>(_ v: NSView, _ match: (T) -> Bool) -> T? {
        if let t = v as? T, match(t) { return t }
        for s in v.subviews { if let f: T = find(s, match) { return f } }
        return nil
    }

    private func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }

    func testChangesTabForMergedReview() throws {
        seedMerged()
        let s = try XCTUnwrap(REVIEWS.review("ENG-1", kind: .code))
        XCTAssertEqual(ItemPage.reviewTab("Changes", s, count: s.fileCount).label, "Changes, Merged, 2 files")
        let p = page(TestAppData())
        let tabs = try XCTUnwrap(p.sections()?.flatMap(\.rows).first { $0.id == "tabs" })
        let strip = tabs.make()
        XCTAssertNotNil(find(strip) { (v: NSView) in v.accessibilityLabel() == "Changes, Merged, 2 files" }, "the Changes tab stays after the merge")
    }

    func testLandedCardReplacesWorktreeCard() throws {
        seedMerged()
        let data = TestAppData()
        let p = page(data)
        func overview() -> [PageRow] { p.sections()?.first { $0.id == "overview" }?.rows ?? [] }
        XCTAssertTrue(overview().contains { $0.id == "landed" })
        XCTAssertFalse(overview().contains { $0.id == "worktree" })
        let card = try XCTUnwrap(overview().first { $0.id == "landed" }).make()
        XCTAssertTrue(texts(card).contains("Landed"))
        XCTAssertTrue(texts(card).contains("mba:/Users/ada/src/app @ 829100e..dadb83a"))
        XCTAssertTrue(texts(card).contains("Not pushed. A compare link shows here after a push."))
        XCTAssertTrue(texts(card).contains("The worktree is removed. The commits stay on main, and a hidden ref keeps them."))
        XCTAssertNotNil(find(card) { (b: NSButton) in b.title == "Copy link" })
        XCTAssertNotNil(find(card) { (b: NSButton) in b.title == "Changes →" })

        // A folder that is still there keeps the Worktree card.
        data.bindings.seed(WorktreeBinding(key: "ENG-1", machine: "mba", root: "/src", group: ".wt/eng-1"))
        data.worktreeScan.set(["mba": WorktreesPage(worktrees: [WorktreeInfo(path: "/src/.wt/eng-1/app", repo: "app", branch: "eng-1", base: "main", uncommitted: 0, ahead: 0)], at: Date())])
        XCTAssertTrue(overview().contains { $0.id == "worktree" })
        XCTAssertFalse(overview().contains { $0.id == "landed" })

        // A folder that the scan does not list is gone.
        data.worktreeScan.set(["mba": WorktreesPage(worktrees: [], at: Date())])
        XCTAssertTrue(overview().contains { $0.id == "landed" })
    }

    func testGitMergeRowViewChanges() throws {
        seedMerged()
        let row = OverSireCore.Event(seq: 1, seenAt: Date(), draft: EventDraft(
            id: "git:dadb83a:refs/heads/main", at: Date(timeIntervalSince1970: 1_793_000_000), kind: .gitMerge, item: "ENG-1", machine: "mba",
            actorType: .human, actor: "ada", via: "app", summary: "Merged eng-1 into main (app)"))
        let data = TestAppData()
        data.projectStore.seed(snap())
        JOURNAL.seed("ENG-1", [row])
        defer { JOURNAL.seed("ENG-1", []) }
        let router = Router()
        let p = ItemPage(.item("ENG-1", .activity), data: data, router: router)
        _ = p.view
        let list = try XCTUnwrap(p.sections()?.flatMap(\.rows).first { $0.id == "tl-rows" }).make()
        let button: ActionButton = try XCTUnwrap(find(list) { $0.title == "View changes" })
        button.performClick(nil)
        XCTAssertEqual(router.current, .item("ENG-1", .changes))

        let card = EventDetailCard(row, pageKey: "ENG-1", body: nil, mode: .payload, markdown: MarkdownView(width: 600), go: { router.go($0) }, onMode: { _ in }, onClose: {})
        router.go(.home)
        let detail: ActionButton = try XCTUnwrap(find(card) { $0.title == "View changes" })
        detail.performClick(nil)
        XCTAssertEqual(router.current, .item("ENG-1", .changes))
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
