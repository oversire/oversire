import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

final class EpicChangesTests: XCTestCase {
    private func review(_ key: String, _ state: ReviewState, files: Int = 1, mode: ReviewMode? = nil, prs: [ReviewPR]? = nil, ahead: Int = 0,
                        dirty: Bool = false, mergedAt: Date? = nil) -> ReviewSummary {
        ReviewSummary(key: key, kind: .code, machine: "mini", state: state, root: "/src",
                      repos: [ReviewRepo(name: "app", branch: "agent/\(key.lowercased())", base: "main", ahead: ahead, files: files, dirty: dirty)],
                      updatedAt: Date(), mode: mode, prs: prs, mergedAt: mergedAt)
    }

    private func entries(_ reviews: [String: ReviewSummary], folded: [String: ReviewSummary] = [:], subs: [String: [String]] = [:],
                         members: [String] = ["A-1", "A-2", "A-3"]) -> [EpicChanges.Entry] {
        EpicChanges.entries(members: members.map { (key: $0, title: "Title \($0)") },
                            subItems: { k in (subs[k] ?? []).map { (key: $0, title: "Sub \($0)") } },
                            review: { reviews[$0] }, folded: { folded[$0] })
    }

    func testEntriesStateAndOrder() {
        let list = entries(["A-2": review("A-2", .ready), "A-3": review("A-3", .merged)])
        XCTAssertEqual(list.map(\.key), ["A-2", "A-3", "A-1"], "entries with code first, in member order")
        XCTAssertEqual(list.map(\.state), [.pending, .merged, .none])
    }

    func testFoldedSubItemGoesUnderItsParent() {
        let parent = review("A-1", .ready)
        let list = entries(["A-1": parent], folded: ["A-1-1": parent, "B-9": review("B-9", .ready)], subs: ["A-1": ["A-1-1"], "A-2": ["A-2-1", "A-2-2"]],
                           members: ["A-1", "A-2"])
        XCTAssertEqual(list.map(\.key), ["A-1", "A-2"], "A-1-1 is a group of the review of A-1")
        let own = entries(["A-1": parent, "A-1-2": review("A-1-2", .merged)], subs: ["A-1": ["A-1-2"]], members: ["A-1"])
        XCTAssertEqual(own.map(\.key), ["A-1", "A-1-2"])
        XCTAssertEqual(own[1].parent, "A-1")
        XCTAssertEqual(own[1].state, .merged)
    }

    func testFilter() {
        let list = entries(["A-1": review("A-1", .merged), "A-2": review("A-2", .waiting)])
        XCTAssertEqual(EpicChanges.filtered(list, .merged).map(\.key), ["A-1"])
        XCTAssertEqual(EpicChanges.filtered(list, .pending).map(\.key), ["A-2"])
        XCTAssertEqual(EpicChanges.filtered(list, .all).count, 3)
    }

    func testFileCountSumsTheSummaries() {
        let list = entries(["A-1": review("A-1", .merged, files: 3), "A-2": review("A-2", .ready, files: 5)])
        XCTAssertEqual(EpicChanges.fileCount(list), 8)
        XCTAssertTrue(EpicChanges.totals(list).hasPrefix("2 items with code · ● 1 merged · ◐ 1 pending · 8 files"))
    }

    func testSourceLineMergedPR() {
        let pr = ReviewPR(repo: "o/app", number: 1398, url: "u", branch: "agent/a-1", base: "main", headSha: "x", state: .merged)
        let at = Date(timeIntervalSince1970: 1_796_897_520)   // Dec 10 2026 10:12 UTC
        var s = review("A-1", .merged, mode: .pr, prs: [pr], ahead: 3, mergedAt: at)
        s.landed = [LandedRepo(name: "app", path: "/p", base: "main", to: "abc", commits: 3, files: 1, source: .merge)]
        XCTAssertEqual(EpicChanges.sourceLine(s, zone: TimeZone(identifier: "UTC")!), "Merged · PR #1398 · 3 commits · Dec 10 10:12")
    }

    func testSourceLinePending() {
        let pr = ReviewPR(repo: "o/app", number: 1412, url: "u", branch: "agent/sling-687", base: "main", headSha: "x", state: .open)
        var s = review("SLING-687", .ready, mode: .pr, prs: [pr])
        s.repos[0].branch = "agent/sling-687"
        XCTAssertEqual(EpicChanges.sourceLine(s), "Pending · PR #1412 open · agent/sling-687 · mini")
        var local = review("SLING-690", .ready, ahead: 1)
        local.repos[0].branch = "agent/sling-690"
        XCTAssertEqual(EpicChanges.sourceLine(local), "Pending · no PR · 1 commit · agent/sling-690 · mini")
        var dirty = review("SLING-689", .waiting, dirty: true)
        dirty.repos[0].branch = "agent/sling-689"
        XCTAssertEqual(EpicChanges.sourceLine(dirty), "Pending · no PR · uncommitted · agent/sling-689 · mini")
    }

    func testPRLinksComeFromTheEvents() {
        func row(_ id: String, _ kind: Event.Kind, _ item: String, _ n: Int, url: String?, at: Double) -> Event {
            var p: [String: JSONValue] = ["number": .int(n)]
            if let url { p["url"] = .string(url) }
            return Event(seq: 1, seenAt: Date(), draft: EventDraft(id: id, at: Date(timeIntervalSince1970: at), kind: kind, item: item, actorType: .human, actor: "a",
                                                                   via: "poll", summary: "#\(n) x", payload: p))
        }
        let links = EpicChanges.prLinks([row("1", .prOpened, "a-1", 5, url: "https://x/5", at: 20), row("2", .prMerged, "A-1", 5, url: "https://x/5", at: 10),
                                         row("3", .prOpened, "A-2", 6, url: nil, at: 1)])
        XCTAssertEqual(links["A-1"], EpicChanges.PRLink(number: 5, url: "https://x/5", merged: true), "a merged row wins")
        XCTAssertEqual(links["A-2"]?.number, 6)
        XCTAssertNil(links["A-3"])
    }

    func testNoReviewEntryKeepsItsPR() {
        let pr = EpicChanges.PRLink(number: 7, url: nil, merged: false)
        let list = EpicChanges.entries(members: [(key: "A-1", title: "t")], subItems: { _ in [] }, review: { _ in nil }, folded: { _ in nil }, pr: { _ in pr })
        XCTAssertEqual(list.first?.pr, pr)
        XCTAssertEqual(list.first?.state, EpicChanges.State.none)
    }
}

@MainActor
final class EpicChangesPageTests: XCTestCase {
    override func tearDown() {
        REVIEWS.set([:])
        super.tearDown()
    }

    private func find<T: NSView>(_ v: NSView, _ match: (T) -> Bool = { _ in true }) -> T? {
        if let t = v as? T, match(t) { return t }
        for s in v.subviews { if let f: T = find(s, match) { return f } }
        return nil
    }

    func testPickShowsTheDiffOfTheFile() throws {
        let files = [ReviewFile(repo: "app", path: "a.go", status: .modified, added: 3, removed: 1), ReviewFile(repo: "app", path: "b.go", status: .added, added: 2, removed: 0)]
        let s = ReviewSummary(key: "ENG-8", kind: .code, machine: "mba", state: .ready, root: "/src",
                              repos: [ReviewRepo(name: "app", branch: "eng-8", base: "main", ahead: 1, files: 2)], updatedAt: Date())
        let diff = FileDiff(repo: "app", path: "b.go", status: .added, hunks: UIShots.longDiff.hunks)
        let desk = ReviewDesk(detail: ReviewDetail(summary: s, files: files, comments: []), diffs: [diff])
        REVIEWS.set(["mba": ReviewsPage(reviews: [s], notPushed: [])])
        REVIEWS.put(desk)

        let d = TestAppData()
        d.projectStore.seed(EpicFixture.snap())
        let page = EpicPage(.epic("ENG", EpicFixture.deskId.rawValue, .changes), data: d, router: Router())
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = page.view
        func body() throws -> PageRow { try XCTUnwrap(page.sections()?.last?.rows.first { $0.id == "changes-body" }) }

        let row = try body()
        let pane = try XCTUnwrap(row.make() as? TwoPane)
        let home = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 700))
        home.addSubview(pane)
        pane.frame = home.bounds
        home.layoutSubtreeIfNeeded()
        XCTAssertNil(find(pane.main) { (v: DiffPanel) in true }, "no pick: the main pane asks for a file")
        let file: Row = try XCTUnwrap(find(pane.side) { (r: Row) in r.accessibilityLabel()?.hasPrefix("b.go") == true })
        file.onClick?()
        XCTAssertEqual(desk.file, "app/b.go")

        let again = try body()
        again.update?(pane)
        home.layoutSubtreeIfNeeded()
        let panel: DiffPanel = try XCTUnwrap(find(pane.main))
        XCTAssertTrue(panel.desk === desk)
        XCTAssertEqual(panel.table.file?.path, "b.go")
    }

    func testTabShowsTheFileCount() throws {
        let s = ReviewSummary(key: "ENG-8", kind: .code, machine: "mba", state: .merged, root: "/src",
                              repos: [ReviewRepo(name: "app", branch: "eng-8", base: "main", ahead: 1, files: 4)], updatedAt: Date())
        REVIEWS.set(["mba": ReviewsPage(reviews: [s], notPushed: [])])
        let d = TestAppData()
        d.projectStore.seed(EpicFixture.snap())
        let page = EpicPage(.epic("ENG", EpicFixture.deskId.rawValue, .overview), data: d, router: Router())
        let tabs = try XCTUnwrap(page.sections()?.first?.rows.first { $0.id == "tabs" })
        XCTAssertNotNil(find(tabs.make()) { (v: NSView) in (v as? NSTextField)?.stringValue == "Changes" || v.accessibilityLabel()?.hasPrefix("Changes") == true })
    }
}
