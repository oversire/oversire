import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

@MainActor
final class ReviewChangesTabTests: XCTestCase {
    private var saved = true

    override func setUp() {
        super.setUp()
        saved = ReviewDesk.maxFilesOn
        ReviewDesk.maxFilesOn = true
    }

    override func tearDown() {
        ReviewDesk.maxFilesOn = saved
        UserDefaults.standard.removeObject(forKey: "review.maxFiles")
        super.tearDown()
    }

    private struct Rig {
        let tab: ReviewChangesTab
        let desk: ReviewDesk
        let window: NSWindow
        let pane: TwoPane
        let row: PageRow
    }

    private func rig() -> Rig {
        let files = (0..<60).map { ReviewFile(repo: "cli", path: "d\($0 % 4)/f\($0).swift", status: .modified, added: 1, removed: 0) }
        let s = ReviewSummary(key: "K-1", kind: .code, machine: "mba", state: .ready, root: "/src", updatedAt: Date())
        let diff = FileDiff(repo: "cli", path: files[0].path, status: .modified, hunks: UIShots.longDiff.hunks)
        let desk = ReviewDesk(detail: ReviewDetail(summary: s, files: files, comments: []), diffs: [diff])
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let home = NSView()
        w.contentView = home
        let tab = ReviewChangesTab()
        tab.window = { w }
        let row = tab.rows(desk).first { $0.id == "body" }!
        let pane = row.make() as! TwoPane
        home.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.leadingAnchor.constraint(equalTo: home.leadingAnchor), pane.trailingAnchor.constraint(equalTo: home.trailingAnchor),
            pane.topAnchor.constraint(equalTo: home.topAnchor), pane.bottomAnchor.constraint(equalTo: home.bottomAnchor),
        ])
        w.layoutIfNeeded()
        return Rig(tab: tab, desk: desk, window: w, pane: pane, row: row)
    }

    private func find<T: NSView>(_ v: NSView, _ match: (T) -> Bool = { _ in true }) -> T? {
        if let t = v as? T, match(t) { return t }
        for s in v.subviews { if let f: T = find(s, match) { return f } }
        return nil
    }

    private func modal(_ r: Rig) -> DiffModal? { find(r.window.contentView!) }

    /// Builds the rows again, as the page does after a change, and runs the update of the body row.
    private func update(_ r: Rig) {
        let row = r.tab.rows(r.desk).first { $0.id == "body" }!
        row.update?(r.pane)
        r.window.layoutIfNeeded()
    }

    // MARK: Merged review

    private func landed(pushed: Bool = false, source: LandedSource = .merge, path: String = "/Users/ada/src/app") -> LandedRepo {
        LandedRepo(name: "app", path: path, base: "main", branch: "fritz-21", from: "829100e0000000000000000000000000000000aa",
                   to: "dadb83a0000000000000000000000000000000bb", commits: 2, files: 2, added: 5, removed: 1, mode: "fastForward", source: source,
                   web: pushed ? "https://github.com/ada/app" : nil, pushed: pushed)
    }

    private func mergedDesk(_ l: [LandedRepo], mode: ReviewMode? = nil) -> ReviewDesk {
        let s = ReviewSummary(key: "FRITZ-21", kind: .code, machine: "mba", state: .merged, root: "/src",
                              repos: [ReviewRepo(name: "app", branch: "fritz-21", base: "main", ahead: 2, behind: 0, merge: .fastForward)],
                              note: "Done", updatedAt: Date(), mode: mode, mergedAt: Date(timeIntervalSince1970: 1_793_000_000), landed: l)
        let files = [ReviewFile(repo: "app", path: "a.go", status: .modified, added: 3, removed: 1), ReviewFile(repo: "app", path: "b.go", status: .added, added: 2, removed: 0)]
        return ReviewDesk(detail: ReviewDetail(summary: s, files: files))
    }

    private func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
    private func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }

    func testLandedTexts() {
        let l = landed()
        XCTAssertEqual(ReviewChangesTab.localLink(l, machine: "mbp"), "mbp:/Users/ada/src/app @ 829100e..dadb83a")
        XCTAssertEqual(ReviewChangesTab.localLink(landed(source: .count), machine: "mbp"), "mbp:/Users/ada/src/app @ 829100e..dadb83a · estimate")
        var none = landed(source: .none)
        none.from = nil
        XCTAssertEqual(ReviewChangesTab.localLink(none, machine: "mbp"), "mbp:/Users/ada/src/app")
        XCTAssertNil(ReviewChangesTab.gitDiffCommand(none))
        XCTAssertEqual(ReviewChangesTab.gitDiffCommand(l), "git -C /Users/ada/src/app diff 829100e0000000000000000000000000000000aa..dadb83a0000000000000000000000000000000bb")
        XCTAssertEqual(ReviewChangesTab.gitDiffCommand(landed(path: "/Users/ada/my app")),
                       "git -C '/Users/ada/my app' diff 829100e0000000000000000000000000000000aa..dadb83a0000000000000000000000000000000bb")
        XCTAssertNil(ReviewChangesTab.compareURL(l))
        XCTAssertEqual(ReviewChangesTab.compareURL(landed(pushed: true))?.absoluteString,
                       "https://github.com/ada/app/compare/829100e0000000000000000000000000000000aa...dadb83a0000000000000000000000000000000bb")
        var noWeb = landed(pushed: true)
        noWeb.web = nil
        XCTAssertNil(ReviewChangesTab.compareURL(noWeb))
        XCTAssertEqual(ReviewChangesTab.pushMark(l).word, "Only local: not pushed")
        XCTAssertEqual(ReviewChangesTab.pushMark(landed(pushed: true)).word, "Also on origin/main")
    }

    private func repos(_ n: Int) -> [LandedRepo] {
        (1...n).map { i in
            LandedRepo(name: "r\(i)", path: "/src/r\(i)", base: "main", branch: "fritz-21", from: "aaaaaaa\(i)", to: "bbbbbbb\(i)", commits: 1,
                       mode: "fastForward", source: .reflog, pushed: false)
        }
    }

    private func rows(_ v: NSView) -> [Row] { ((v as? Row).map { [$0] } ?? []) + v.subviews.flatMap(rows) }

    func testManyLandedReposAreCompactRows() {
        let tab = ReviewChangesTab()
        let card = tab.rows(mergedDesk(repos(8))).first { $0.id == "repos" }!.make()
        XCTAssertEqual(rows(card).count, 8)
        XCTAssertEqual(texts(card).filter { $0.hasPrefix("Merged locally") }.count, 1, "one chip for all repos")
        XCTAssertTrue(texts(card).contains("8 repos · 8 commits"))
        XCTAssertEqual(buttons(card).filter { $0.title == "Copy links" }.count, 1)
        XCTAssertFalse(buttons(card).map(\.title).contains("Open in Terminal"), "Terminal needs a picked repo")
        XCTAssertFalse(texts(card).contains("Local link"), "the rows do not repeat the link box")
    }

    func testMergedCountsComeFromTheLandedRepos() {
        var l = repos(3)
        for i in l.indices { l[i].files = i + 1; l[i].added = 10; l[i].removed = 2 }
        let s = mergedDesk(l).summary
        XCTAssertEqual(s.fileCount, 6)
        XCTAssertEqual(s.commitCount, 3)
        XCTAssertEqual(s.added, 30)
        XCTAssertEqual(s.removed, 6)
        XCTAssertEqual(mergedDesk([]).summary.commitCount, 2, "no landed repos: the repos count")
    }

    func testLandedRowPicksTheRepo() {
        let tab = ReviewChangesTab()
        let desk = mergedDesk(repos(3))
        var reloads = 0
        tab.reload = { reloads += 1 }
        let row = rows(tab.rows(desk).first { $0.id == "repos" }!.make())[1]
        row.onClick?()
        XCTAssertEqual(desk.filter.repo, "r2")
        XCTAssertEqual(reloads, 1)
        let picked = tab.rows(desk).first { $0.id == "repos" }!.make()
        XCTAssertTrue(buttons(picked).map(\.title).contains("Copy link"), "the footer acts on the picked repo")
        rows(picked)[1].onClick?()
        XCTAssertNil(desk.filter.repo)
    }

    func testLandedFooterCopiesAllWithNoPick() {
        XCTAssertEqual(ReviewChangesTab.landedAllButtons(repos(2), machine: "mbp").compactMap { ($0 as? NSButton)?.title }, ["Copy links", "Copy git diff"])
        XCTAssertEqual(repos(2).compactMap(ReviewChangesTab.gitDiffCommand), ["git -C /src/r1 diff aaaaaaa1..bbbbbbb1", "git -C /src/r2 diff aaaaaaa2..bbbbbbb2"])
    }

    func testMergedCardHasNoMergeButton() {
        let tab = ReviewChangesTab()
        let local = tab.rows(mergedDesk([landed()])).first { $0.id == "repos" }!.make()
        let titles = buttons(local).map(\.title)
        XCTAssertFalse(titles.contains("Merge…"))
        XCTAssertFalse(titles.contains("Fix with agent"))
        XCTAssertTrue(["Copy link", "Copy git diff", "Open in Terminal"].allSatisfy(titles.contains))
        XCTAssertFalse(titles.contains("GitHub ↗"), "GitHub shows only after a push")
        XCTAssertTrue(texts(local).contains("Only local: not pushed"))
        XCTAssertTrue(texts(local).contains("mba:/Users/ada/src/app @ 829100e..dadb83a"))
        XCTAssertTrue(texts(local).contains("fritz-21 → main"))
        XCTAssertFalse(buttons(local).first { $0.title == "Open in Terminal" }!.isEnabled, "the folder is on another machine")

        let pushed = tab.rows(mergedDesk([landed(pushed: true)])).first { $0.id == "repos" }!.make()
        XCTAssertTrue(buttons(pushed).map(\.title).contains("GitHub ↗"))
        XCTAssertTrue(texts(pushed).contains("Also on origin/main"))

        let pr = tab.rows(mergedDesk([], mode: .pr)).first { $0.id == "repos" }!.make()
        XCTAssertFalse(buttons(pr).map(\.title).contains("Merge…"), "a merged pull request has no Merge button")
    }

    func testPRMergedCard() {
        let pr = ReviewPR(repo: "ada/app", folder: "app", number: 7, url: "https://github.com/ada/app/pull/7", branch: "fritz-22", base: "main",
                          headSha: "abc", state: .merged)
        let s = ReviewSummary(key: "FRITZ-22", kind: .code, machine: "mba", state: .merged, root: "/src", note: "Done", updatedAt: Date(), mode: .pr,
                              prs: [pr], mergedAt: Date(timeIntervalSince1970: 1_793_000_000))
        let desk = ReviewDesk(detail: ReviewDetail(summary: s, files: [ReviewFile(repo: "app", path: "a.go", status: .modified, added: 3, removed: 1)]))
        let tab = ReviewChangesTab()
        let v = tab.rows(desk).first { $0.id == "repos" }!.make()
        let titles = buttons(v).map(\.title)
        XCTAssertTrue(titles.contains("Pull request #7 ↗"))
        XCTAssertTrue(titles.contains("Copy link"))
        XCTAssertEqual(titles.filter { $0.hasPrefix("Pull request") }.count, 1, "the link shows one time")
        XCTAssertFalse(titles.contains("Merge…"))
        XCTAssertFalse(titles.contains("Fix with agent"))
        XCTAssertTrue(texts(v).contains("https://github.com/ada/app/pull/7"))
        XCTAssertTrue(texts(v).contains("Pull request"))
        XCTAssertTrue(texts(v).contains(ReviewChangesTab.prChipText(pr, mergedAt: s.mergedAt)))
        XCTAssertTrue(ReviewChangesTab.prChipText(pr, mergedAt: s.mergedAt).hasPrefix("Merged on GitHub · PR #7 · "))
        XCTAssertEqual(ReviewChangesTab.prChipText(pr, mergedAt: nil), "Merged on GitHub · PR #7")
        withExtendedLifetime((tab, desk)) {}

        var open = s
        open.state = .ready
        let openDesk = ReviewDesk(detail: ReviewDetail(summary: open))
        let openTab = ReviewChangesTab()
        let openCard = openTab.rows(openDesk).first { $0.id == "repos" }!.make()
        withExtendedLifetime((openTab, openDesk)) {}
        XCTAssertTrue(buttons(openCard).map(\.title).contains("Pull request #7"), "an open review keeps its old button")
        XCTAssertFalse(buttons(openCard).map(\.title).contains("Pull request #7 ↗"))
    }

    func testTheLandedCardTellsWhenTheDaemonDoesNotAnswer() {
        let desk = mergedDesk([landed()])
        desk.review.seed(Read(value: desk.detail, at: Date(), error: "down", tries: 1))
        let tab = ReviewChangesTab()
        let v = tab.rows(desk).first { $0.id == "repos" }!.make()
        withExtendedLifetime(tab) {}
        XCTAssertTrue(texts(v).contains("The diff is on mba. The daemon on mba does not answer."))
        XCTAssertTrue(texts(v).contains("·  2 commits"), "the counts come from the cached summary")
    }

    func testReadOnlyDiffHasNoPick() throws {
        let desk = mergedDesk([landed()])
        let file = desk.files[0]
        let panel = DiffPanel(desk: desk, threads: ReviewThreads(desk))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        panel.translatesAutoresizingMaskIntoConstraints = true
        w.contentView = panel
        panel.update(file, diff: UIShots.longDiff)
        w.layoutIfNeeded()
        panel.table.fit(force: true)
        let t = panel.table
        XCTAssertFalse(t.commentable)
        t.showPlus()
        let r = try XCTUnwrap(t.items.indices.first { t.place(row: $0, column: 0) != nil })
        t.view.scrollRowToVisible(r)
        t.view.layoutSubtreeIfNeeded()
        let cell = try XCTUnwrap(t.view.view(atColumn: 0, row: r, makeIfNecessary: true) as? DiffLineCell)
        cell.layoutSubtreeIfNeeded()
        XCTAssertFalse(cell.gutterPicks().contains(true), "no gutter takes a pick")
        XCTAssertFalse(cell.plusShown)
        w.close()
    }

    func testTheFilePanelMovesIntoTheLargeViewAndBack() {
        let r = rig()
        let p = r.tab.panel(r.desk)
        r.desk.collapsed = ["cli/d3"]
        update(r)
        p.card.scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        p.card.scroll.reflectScrolledClipView(p.card.scroll.contentView)
        let head = p.head
        let search: NSSearchField? = find(head)
        XCTAssertTrue(p.card.isDescendant(of: r.pane.side), "the page holds the panel")

        r.desk.maximized = true
        update(r)
        let m = modal(r)
        XCTAssertNotNil(m)
        XCTAssertTrue(p.card.isDescendant(of: m!), "the panel is in the large view")
        XCTAssertTrue(p.head === head)
        XCTAssertTrue(find(p.head) as NSSearchField? === search)
        XCTAssertEqual(p.card.scroll.contentView.bounds.origin.y, 200, accuracy: 0.5)
        let closed: TreeRow? = find(p.card) { $0.accessibilityLabel()?.hasSuffix(", closed") == true }
        XCTAssertNotNil(closed, "the closed folder stays closed")
        let note: NSTextField? = find(r.pane.side) { $0.stringValue.contains("files are in the large view") }
        XCTAssertNotNil(note)

        ReviewDesk.maxFilesOn = false
        update(r)
        XCTAssertTrue(p.card.isDescendant(of: r.pane.side))
        XCTAssertNotNil(modal(r), "the diff stays in the large view")
        XCTAssertTrue(modal(r)!.panel?.isDescendant(of: modal(r)!) == true)
        XCTAssertEqual(p.card.scroll.contentView.bounds.origin.y, 200, accuracy: 0.5)

        ReviewDesk.maxFilesOn = true
        update(r)
        XCTAssertTrue(p.card.isDescendant(of: modal(r)!))

        r.desk.maximized = false
        update(r)
        XCTAssertNil(modal(r))
        XCTAssertTrue(p.card.isDescendant(of: r.pane.side))
        XCTAssertEqual(p.card.scroll.contentView.bounds.origin.y, 200, accuracy: 0.5)

        r.desk.filter.query = "f1"
        update(r)
        XCTAssertEqual(search?.stringValue, "f1", "the search field keeps its text")
    }

    func testTheBodyRowHashFollowsTheChoice() {
        let r = rig()
        let a = r.tab.rows(r.desk).first { $0.id == "body" }!.hash
        ReviewDesk.maxFilesOn = false
        let b = r.tab.rows(r.desk).first { $0.id == "body" }!.hash
        XCTAssertNotEqual(a, b)
    }

    // MARK: Failed reads (OVERSIRE-462)

    private func failedDesk() async -> (ReviewDesk, ReviewFile, FakeReviewSource) {
        let src = FakeReviewSource(machine: "mba")
        let sum = ReviewSummary(key: "K-1", kind: .code, machine: "mba", state: .ready, root: "/src", updatedAt: Date())
        let f = ReviewFile(repo: "cli", path: "a.go", status: .modified, added: 1, removed: 0)
        let d = FileDiff(repo: "cli", path: "a.go", status: .modified, hunks: UIShots.longDiff.hunks)
        src.seed([ReviewDetail(summary: sum, files: [f])], diffs: [d])
        let desk = ReviewDesk(summary: sum, source: src, tracker: nil, bus: ChangeBus(schedule: { _, _ in }), schedule: { _, _ in })
        await desk.load()
        src.failure = ProviderError.transport("The request timed out.")
        await desk.diff(f)
        return (desk, f, src)
    }

    func testAFailedDiffShowsTheNoteWithTryAgain() async throws {
        let (desk, f, src) = await failedDesk()
        let panel = DiffPanel(desk: desk, threads: ReviewThreads(desk))
        panel.update(f, diff: nil)
        let note: ReadNote = try XCTUnwrap(find(panel))
        let again: ActionButton = try XCTUnwrap(find(note) { $0.title == "Try again" })
        let reason: NSTextField? = find(note) { $0.stringValue == "The request timed out." }
        XCTAssertNotNil(reason)
        src.failure = nil
        again.performClick(nil)
        await desk.diffRead(f).settled()
        XCTAssertNotNil(desk.shownDiff(f))
        panel.update(f, diff: desk.shownDiff(f))
        XCTAssertNil(find(panel) as ReadNote?)
    }

    func testAStaleDiffDimsTheTableAndKeepsItsAccessory() async throws {
        let (desk, f, src) = await failedDesk()
        src.failure = nil
        await desk.diff(f, force: true)
        src.failure = ProviderError.transport("down")
        await desk.diff(f, force: true)
        let panel = DiffPanel(desk: desk, threads: ReviewThreads(desk))
        panel.update(f, diff: desk.shownDiff(f))
        XCTAssertEqual(panel.table.scroll.alphaValue, 0.6, accuracy: 0.01)
        XCTAssertNil(find(panel) as ReadNote?)
        let again: IconButton? = find(panel) { $0.accessibilityLabel()?.hasPrefix("Try again") == true }
        XCTAssertNotNil(again, "the header shows Try again")
    }

    func testTheReviewErrorRowIsAReadNote() async throws {
        let src = FakeReviewSource(machine: "mba")
        src.failure = ProviderError.transport("down")
        let sum = ReviewSummary(key: "K-1", kind: .code, machine: "mba", state: .ready, root: "/src", updatedAt: Date())
        let desk = ReviewDesk(summary: sum, source: src, tracker: nil, bus: ChangeBus(schedule: { _, _ in }), schedule: { _, _ in })
        await desk.load()
        let rows = ReviewChangesTab().rows(desk)
        let row = try XCTUnwrap(rows.first { $0.id == "error" })
        let note = row.make() as? ReadNote
        XCTAssertNotNil(note)
        XCTAssertFalse(rows.contains { $0.id == "loading" }, "a failed read shows no loading row")
        let plan = ReviewDesk(summary: ReviewSummary(key: "K-1", kind: .plan, machine: "mba", state: .ready, root: "/src", updatedAt: Date()),
                              source: src, tracker: nil, bus: ChangeBus(schedule: { _, _ in }), schedule: { _, _ in })
        await plan.load()
        XCTAssertTrue(ReviewPlanTab().rows(plan).first { $0.id == "error" }?.make() is ReadNote)
    }
}
