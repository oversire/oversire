import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class EpicChangesTests: XCTestCase {
    private func review(_ key: String, _ state: ReviewState, files: Int = 1, mode: ReviewMode? = nil, prs: [ReviewPR]? = nil, ahead: Int = 0,
                        dirty: Bool = false, mergedAt: Date? = nil, pending: Int = 0, approval: ReviewApproval? = nil) -> ReviewSummary {
        ReviewSummary(key: key, kind: .code, machine: "mini", state: state, pending: pending, root: "/src",
                      repos: [ReviewRepo(name: "app", branch: "agent/\(key.lowercased())", base: "main", ahead: ahead, files: files, dirty: dirty)],
                      updatedAt: Date(), mode: mode, prs: prs, mergedAt: mergedAt, approval: approval)
    }

    private func approval(stale: Bool = false, by: ReviewApproval.StaleCause? = nil) -> ReviewApproval {
        ReviewApproval(round: 1, at: Date(timeIntervalSince1970: 1_793_000_000), stale: stale, staleBy: stale ? by ?? .heads : nil)
    }

    /// A folded parent A-1 with the parts A-1-1 and A-1 itself. Each part has one repo.
    private func folded(_ parts: [(String, ReviewState, Int, ReviewApproval?)], files: Int = 2) -> ReviewSummary {
        ReviewSummary(key: "A-1", kind: .code, machine: "mini", state: .ready, root: "/src",
                      repos: parts.map { ReviewRepo(name: "app", branch: "b-\($0.0)", base: "main", ahead: 1, added: 5, removed: 1, files: files, item: $0.0) },
                      updatedAt: Date(),
                      parts: parts.map { ReviewPart(key: $0.0, root: "/src", state: $0.1, pending: $0.2, approval: $0.3) })
    }

    private func group(_ e: EpicChanges.Entry, tree: FileTree?, desk: ReviewDesk? = nil, files: [ReviewFile] = [], note: String? = nil) -> EpicChangesGroup {
        EpicChangesGroup(entry: e, files: files, note: note, desk: desk, loaded: tree != nil, tree: tree)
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
        XCTAssertTrue(EpicChanges.totals(list).hasPrefix("2 items with code · ✓ 1 merged · ◐ 1 pending · 8 files"))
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

    func testArborParts() {
        let own = entries(["A-1": review("A-1", .ready)], members: ["A-1"])
        let p1 = EpicChanges.arborParts(own)
        XCTAssertEqual(p1.count, 1)
        XCTAssertEqual(p1.first?.summary.key, "A-1")
        XCTAssertNil(p1.first?.part)
        let s = folded([("A-1-1", .ready, 0, nil), ("A-1", .ready, 0, nil)])
        let held = entries([:], folded: ["A-1": s, "A-1-1": s], subs: ["A-1": ["A-1-1"]], members: ["A-1"])
        XCTAssertEqual(EpicChanges.arborParts(held).map(\.part), ["A-1", "A-1-1"])
        XCTAssertTrue(EpicChanges.arborParts(entries(["A-1": review("A-1", .merged)], members: ["A-1"])).isEmpty)
        var merged = folded([("A-1-1", .merged, 0, nil), ("A-1", .merged, 0, nil)])
        merged.state = .merged
        XCTAssertTrue(EpicChanges.arborParts(entries(["A-1": merged], members: ["A-1"])).isEmpty)
        let withWhole = folded([("A-1-1", .ready, 0, nil), ("A-1", .ready, 0, nil)])
        let mixed = entries([:], folded: ["A-1": withWhole, "A-1-1": withWhole], subs: ["A-1": ["A-1-1"]], members: ["A-1"])
        let once = EpicChanges.arborParts([EpicChanges.Entry(key: "A-1", title: "t", review: withWhole, part: nil)] + mixed)
        XCTAssertEqual(once.map(\.part), [nil])
    }

    // MARK: Ticket tree

    func testTicketMarks() {
        let fresh = approval(), stale = approval(stale: true)
        let cases: [(ReviewState, ReviewApproval?, String, String)] = [
            (.merged, fresh, "✓", "Merged"), (.conflict, fresh, "✕", "Conflict"), (.waiting, stale, "●", "Agent working"), (.waiting, fresh, "●", "Agent working"),
            (.ready, fresh, "☑", "Approved"), (.ready, stale, "↻", "Changed since approval"), (.ready, nil, "◆", "Ready to approve"),
        ]
        for (state, a, glyph, word) in cases {
            let m = ReviewMark.ticket(state, approval: a)
            XCTAssertEqual([m.glyph, m.word], [glyph, word], "\(state) \(a != nil)")
        }
        let e = entries(["A-1": review("A-1", .waiting, approval: stale)], members: ["A-1"])[0]
        XCTAssertEqual(EpicChanges.mark(e)?.word, "Agent working", "waiting beats a stale approval")
        XCTAssertNil(EpicChanges.mark(entries([:], members: ["A-1"])[0]), "no review, no mark")
    }

    func testApprovalState() {
        func state(_ s: ReviewSummary) -> EpicChanges.ApprovalState { EpicChanges.approval(entries([s.key: s], members: [s.key])[0]) }
        XCTAssertEqual(state(review("A-1", .ready)), .none)
        XCTAssertEqual(state(review("A-1", .ready, approval: approval())), .approved)
        XCTAssertEqual(state(review("A-1", .ready, approval: approval(stale: true))), .changedSince)
        XCTAssertEqual(state(review("A-1", .merged, approval: approval())), .none, "a merged review has no approval")
        let two = folded([("A-1-1", .ready, 0, approval()), ("A-1", .ready, 0, approval())])
        XCTAssertEqual(state(two), .approved)
        XCTAssertEqual(state(folded([("A-1-1", .ready, 0, approval()), ("A-1", .ready, 0, nil)])), .none)
        XCTAssertEqual(state(folded([("A-1-1", .ready, 0, approval(stale: true)), ("A-1", .ready, 0, approval())])), .changedSince)
        let part = EpicChanges.Entry(key: "A-1-1", title: "t", parent: "A-1", review: two, part: "A-1-1")
        XCTAssertEqual(EpicChanges.approval(part), .approved)
    }

    func testApproveGate() {
        func gate(_ s: ReviewSummary?) -> EpicChanges.ApproveGate { EpicChanges.gate(entries(s.map { [$0.key: $0] } ?? [:], members: ["A-2"])[0]) }
        XCTAssertEqual(gate(nil), .hidden)
        XCTAssertEqual(gate(review("A-2", .merged)), .hidden)
        XCTAssertEqual(gate(review("A-2", .waiting)), .blocked("The agent works on A-2. Approve when it is done."))
        XCTAssertEqual(gate(review("A-2", .conflict)), .blocked("A-2 has a merge conflict. Fix it first."))
        XCTAssertEqual(gate(review("A-2", .ready, pending: 2)), .blocked("A-2 has 2 pending comments. Submit them on its Changes tab."))
        XCTAssertEqual(gate(review("A-2", .ready, pending: 1)), .blocked("A-2 has 1 pending comment. Submit it on its Changes tab."))
        XCTAssertEqual(gate(review("A-2", .ready)), .open)
        XCTAssertEqual(gate(review("A-2", .ready, approval: approval(stale: true))), .open, "a stale approval can be approved again")
        XCTAssertEqual(gate(review("A-2", .ready, pending: 3, approval: approval())), .open, "the button is the undo")

        let f = folded([("A-2-1", .ready, 0, nil), ("A-2", .waiting, 0, nil)])
        let part = EpicChanges.Entry(key: "A-2", title: "t", review: f, part: "A-2")
        XCTAssertEqual(EpicChanges.gate(part), .blocked("The agent works on A-2. Approve when it is done."), "a part uses its own state")
        XCTAssertEqual(EpicChanges.gate(EpicChanges.Entry(key: "A-2-1", title: "t", parent: "A-2", review: f, part: "A-2-1")), .open)
        let parent = EpicChanges.Entry(key: "A-2", title: "t", review: f)
        XCTAssertEqual(EpicChanges.gate(parent), .open, "one ready part and no pending comments")
        let commented = folded([("A-2-1", .ready, 0, nil), ("A-2", .ready, 1, nil)])
        XCTAssertEqual(EpicChanges.gate(EpicChanges.Entry(key: "A-2", title: "t", review: commented)),
                       .blocked("A-2 has 1 pending comment. Submit it on its Changes tab."))
        let none = folded([("A-2-1", .waiting, 0, nil), ("A-2", .waiting, 0, nil)])
        XCTAssertEqual(EpicChanges.gate(EpicChanges.Entry(key: "A-2", title: "t", review: none)), .blocked("The agent works on A-2. Approve when it is done."))
    }

    func testShownHidesApprovedUntilTheSwitch() {
        let list = entries(["A-1": review("A-1", .ready, approval: approval()), "A-2": review("A-2", .ready, approval: approval(stale: true)),
                            "A-3": review("A-3", .ready)])
        XCTAssertEqual(EpicChanges.shown(list, .all, showApproved: false).map(\.key), ["A-2", "A-3"], "a stale approval always shows")
        XCTAssertEqual(EpicChanges.shown(list, .all, showApproved: true).map(\.key), ["A-1", "A-2", "A-3"])
        XCTAssertEqual(EpicChanges.shown(list, .merged, showApproved: true), [])
    }

    func testTotalsCountApproved() {
        let list = entries(["A-1": review("A-1", .merged), "A-2": review("A-2", .ready)])
        XCTAssertEqual(EpicChanges.totals(list, approved: 1), "2 items with code · ✓ 1 merged · ◐ 1 pending · ☑ 1 approved · 2 files · +0 −0")
    }

    func testPartCountsComeFromItsRepos() {
        let f = folded([("A-1-1", .ready, 0, nil), ("A-1", .ready, 0, nil)], files: 3)
        XCTAssertEqual(EpicChanges.counts(EpicChanges.Entry(key: "A-1-1", title: "t", review: f, part: "A-1-1")).files, 3)
        XCTAssertEqual(EpicChanges.counts(EpicChanges.Entry(key: "A-1-1", title: "t", review: f, part: "A-1-1")).added, 5)
        XCTAssertEqual(EpicChanges.counts(EpicChanges.Entry(key: "A-1", title: "t", review: f)).files, 6, "the parent counts all parts")
    }

    func testInitialOpenIsThePickElseTheFirstReady() {
        let list = entries(["A-1": review("A-1", .merged), "A-2": review("A-2", .waiting), "A-3": review("A-3", .ready, approval: approval(stale: true)),
                            "A-4": review("A-4", .ready)], members: ["A-1", "A-2", "A-3", "A-4", "A-5"])
        XCTAssertEqual(EpicChanges.initialOpen(list, pick: "A-4"), ["A-4"])
        XCTAssertEqual(EpicChanges.initialOpen(list, pick: "A-5"), ["A-3"], "a pick with no review does not count")
        XCTAssertEqual(EpicChanges.initialOpen(list, pick: nil), ["A-3"], "changed since approval waits for you")
        XCTAssertEqual(EpicChanges.initialOpen(list.filter { $0.key == "A-1" || $0.key == "A-2" }, pick: nil), ["A-1"], "else the first with a review")
        XCTAssertEqual(EpicChanges.initialOpen([], pick: nil), [])
    }

    func testNextTicketSkipsWorkingApprovedMergedAndWraps() {
        let list = entries(["A-1": review("A-1", .ready), "A-2": review("A-2", .ready), "A-3": review("A-3", .waiting), "A-4": review("A-4", .merged),
                            "A-5": review("A-5", .ready, approval: approval()), "A-6": review("A-6", .ready)],
                           members: ["A-1", "A-2", "A-3", "A-4", "A-5", "A-6", "A-7"])
        XCTAssertEqual(EpicChanges.nextTicket(after: "A-2", in: list)?.key, "A-6", "working, merged and approved tickets are skipped")
        XCTAssertEqual(EpicChanges.nextTicket(after: "A-6", in: list)?.key, "A-1", "it wraps")
        XCTAssertEqual(EpicChanges.nextTicket(after: "A-9", in: list)?.key, "A-1", "an unknown key starts at the top")
        XCTAssertNil(EpicChanges.nextTicket(after: "A-1", in: list.filter { $0.key == "A-1" }), "no other ticket")
    }

    private func desk(_ key: String, _ paths: [(String, String)], summary s: ReviewSummary) -> ReviewDesk {
        let files = paths.map { ReviewFile(repo: $0.0, path: $0.1, status: .modified, added: 1, removed: 0) }
        return ReviewDesk(detail: ReviewDetail(summary: s, files: files, comments: []))
    }

    private func tree(_ d: ReviewDesk, item: String? = nil, hidden: Set<FileGroup> = []) -> FileTree {
        var t = d.tree
        t.filter = FileFilter(item: item, hidden: hidden)
        return t
    }

    func testRowsTicketThenRepoOnlyForManyReposThenFolders() {
        var one = review("A-1", .ready)
        let d1 = desk("A-1", [("app", "core/x/a.go"), ("app", "core/x/b.go")], summary: one)
        var two = review("A-2", .ready)
        two.repos.append(ReviewRepo(name: "py", branch: "b", base: "main", ahead: 1, files: 1))
        let d2 = desk("A-2", [("app", "main.go"), ("py", "lib/c.py")], summary: two)
        one.title = nil
        let es = entries(["A-1": one, "A-2": two], members: ["A-1", "A-2", "A-3"])
        let groups = [group(es[0], tree: tree(d1), desk: d1, files: d1.files), group(es[1], tree: tree(d2), desk: d2, files: d2.files), group(es[2], tree: nil)]
        let rows = EpicChanges.rows(groups, open: ["A-1", "A-2", "A-3"], view: .tree)
        func text(_ r: EpicChanges.TreeRow) -> String {
            switch r {
            case .ticket(let e, let open, _): return "ticket \(e.key) \(open)"
            case .note(_, let t, _): return "note \(t)"
            case .tree(_, _, let r): return "\(r.kind) \(r.name) @\(r.depth)"
            }
        }
        XCTAssertEqual(rows.map(text), [
            "ticket A-1 true", "folder core/x @1", "file a.go @2", "file b.go @2",
            "ticket A-2 true", "repo app @1", "file main.go @2", "repo py @1", "folder lib @2", "file c.py @3",
            "ticket A-3 false",
        ], "one repo has no repo row, a one-child chain is one row, a ticket with no review does not open")
    }

    func testAPartTicketDropsItsPartRow() {
        let f = folded([("A-1-1", .ready, 0, nil), ("A-1", .ready, 0, nil)])
        let d = desk("A-1", [("app", "a.go"), ("app", "dir/b.go")], summary: f)
        var files = d.files
        files[0].item = "A-1-1"
        files[1].item = "A-1"
        let folded = ReviewDesk(detail: ReviewDetail(summary: f, files: files, comments: []))
        let part = EpicChanges.Entry(key: "A-1-1", title: "t", parent: "A-1", review: f, part: "A-1-1")
        let parent = EpicChanges.Entry(key: "A-1", title: "t", review: f)
        let rows = EpicChanges.rows([group(part, tree: tree(folded, item: "A-1-1"), desk: folded, files: [files[0]])], open: ["A-1-1"], view: .tree)
        guard case .tree(_, _, let first) = rows[1] else { return XCTFail("a file row") }
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(first.kind, .file)
        XCTAssertEqual(first.depth, 1, "the file sits under the ticket")
        let all = EpicChanges.rows([group(parent, tree: tree(folded), desk: folded, files: files)], open: ["A-1"], view: .tree)
        XCTAssertEqual(all.count, 6, "the parent ticket keeps the part rows")
        guard case .tree(_, _, let partRow) = all[1] else { return XCTFail("a part row") }
        XCTAssertEqual(partRow.kind, .part)
        XCTAssertEqual(partRow.depth, 1)
    }

    func testListViewRowsSitUnderTheTicket() {
        let s = review("A-1", .ready)
        let d = desk("A-1", [("app", "x/a.go"), ("app", "y/b.go")], summary: s)
        let e = entries(["A-1": s], members: ["A-1"])[0]
        let rows = EpicChanges.rows([group(e, tree: tree(d), desk: d, files: d.files)], open: ["A-1"], view: .list)
        let depths = rows.compactMap { r -> Int? in if case .tree(_, _, let t) = r { return t.depth }; return nil }
        XCTAssertEqual(depths, [1, 1])
    }

    func testNotesStandForAMissingTree() {
        let s = review("A-1", .ready)
        let e = entries(["A-1": s], members: ["A-1"])[0]
        let loading = EpicChangesGroup(entry: e, files: [], note: "Loading the changes of A-1…", desk: nil, loaded: false, loading: true)
        XCTAssertEqual(EpicChanges.rows([loading], open: ["A-1"], view: .tree).last, .note(ticket: "A-1", text: "Loading the changes of A-1…", loading: true))
        XCTAssertEqual(EpicChanges.rows([loading], open: [], view: .tree).count, 1, "a closed ticket has no note")
        let d = desk("A-1", [("app", "a.go")], summary: s)
        let hidden = tree(d, hidden: [.changed])
        XCTAssertEqual(EpicChanges.rows([group(e, tree: hidden, desk: d, files: d.files)], open: ["A-1"], view: .tree).last,
                       .note(ticket: "A-1", text: "No files match.", loading: false))
        let empty = desk("A-1", [], summary: s)
        XCTAssertEqual(EpicChanges.rows([group(e, tree: tree(empty), desk: empty)], open: ["A-1"], view: .tree).last,
                       .note(ticket: "A-1", text: "No changed files.", loading: false))
    }

    func testStepsCrossOpenTicketsOnly() {
        let a = review("A-1", .ready), b = review("A-2", .ready), c = review("A-3", .ready)
        let da = desk("A-1", [("app", "a.go")], summary: a), db = desk("A-2", [("app", "b.go"), ("app", "c.go")], summary: b), dc = desk("A-3", [("app", "d.go")], summary: c)
        let es = entries(["A-1": a, "A-2": b, "A-3": c])
        let groups = [group(es[0], tree: tree(da), desk: da), group(es[1], tree: tree(db), desk: db), group(es[2], tree: tree(dc), desk: dc)]
        let steps = EpicChanges.steps(groups, open: ["A-1", "A-3"], view: .tree)
        XCTAssertEqual(steps.map { "\($0.desk) \($0.file)" }, ["mini/code/A-1 app/a.go", "mini/code/A-3 app/d.go"])
    }
}

@MainActor
final class EpicChangesPageTests: XCTestCase {
    override func tearDown() {
        REVIEWS.sources = ReviewBook.groupSources
        REVIEWS.clear()
        PageToast.current?.dismiss()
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
        let file: Row = try XCTUnwrap(find(pane.side) { (r: Row) in r.accessibilityLabel()?.contains(" b.go,") == true })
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

    // MARK: Approve

    private func summary(_ key: String, _ state: ReviewState, pending: Int = 0, approval: ReviewApproval? = nil) -> ReviewSummary {
        ReviewSummary(key: key, kind: .code, machine: "mba", state: state, pending: pending, root: "/src",
                      repos: [ReviewRepo(name: "app", branch: "b-\(key)", base: "main", ahead: 1, added: 3, removed: 1, files: 1)], updatedAt: Date(), approval: approval)
    }

    private struct Rig {
        let page: EpicPage
        let window: NSWindow
        let src: FakeReviewSource

        func row() throws -> PageRow { try XCTUnwrap(page.sections()?.last?.rows.first { $0.id == "changes-body" }) }

        /// A new pane for the current state of the page.
        func pane() throws -> TwoPane {
            let pane = try XCTUnwrap(try row().make() as? TwoPane)
            let home = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 700))
            home.addSubview(pane)
            pane.frame = home.bounds
            home.layoutSubtreeIfNeeded()
            return pane
        }

        func update(_ pane: TwoPane) throws {
            try row().update?(pane)
            pane.superview?.layoutSubtreeIfNeeded()
        }
    }

    private func rig(_ list: [(String, ReviewState, Int, ReviewApproval?)]) async -> Rig {
        let src = FakeReviewSource(machine: "mba")
        var sums: [ReviewSummary] = []
        for (key, state, pending, approval) in list {
            let s = summary(key, state, pending: pending, approval: approval)
            let file = ReviewFile(repo: "app", path: key.lowercased() + ".go", status: .modified, added: 3, removed: 1)
            src.seed([ReviewDetail(summary: s, files: [file], comments: [])],
                     diffs: [FileDiff(repo: "app", path: file.path, status: .modified, hunks: UIShots.longDiff.hunks)])
            sums.append(s)
        }
        REVIEWS.sources = { [src] }
        REVIEWS.set(["mba": ReviewsPage(reviews: sums, notPushed: [])])
        let d = TestAppData()
        d.projectStore.seed(EpicFixture.snap())
        let page = EpicPage(.epic("ENG", EpicFixture.deskId.rawValue, .changes), data: d, router: Router())
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = page.view
        return Rig(page: page, window: w, src: src)
    }

    private func ticket(_ pane: TwoPane, _ key: String) -> EpicTicketRow? {
        find(pane.side) { (r: EpicTicketRow) in r.accessibilityLabel()?.hasPrefix(key + ",") == true }
    }

    private func fileRow(in v: NSView, _ file: String) -> TreeRow? {
        find(v) { (r: TreeRow) in !(r is EpicTicketRow) && r.accessibilityLabel()?.contains(" \(file),") == true }
    }

    private func fileRow(_ pane: TwoPane, _ file: String) -> TreeRow? { fileRow(in: pane.side, file) }

    /// Waits until the ticket tree shows the file.
    private func loaded(_ r: Rig, _ file: String) async -> Bool {
        await Wait.until { (try? r.pane()).flatMap { self.fileRow($0, file) } != nil }
    }

    func testOnlyTheOpenTicketLoads() async throws {
        let r = await rig([("ENG-7", .ready, 0, nil), ("ENG-8", .ready, 0, nil)])
        r.page.reload(reason: "test")
        let ok = await Wait.until { r.src.calls.contains("review ENG-7") }
        XCTAssertTrue(ok)
        XCTAssertFalse(r.src.calls.contains("review ENG-8"), "a closed ticket does not read")
        let pane = try r.pane()
        try XCTUnwrap(ticket(pane, "ENG-8")).onClick?()
        let loaded = await Wait.until { r.src.calls.contains("review ENG-8") }
        XCTAssertTrue(loaded, "an opened ticket reads")
        XCTAssertEqual(r.page.changesOpen, ["ENG-7", "ENG-8"])
    }

    func testApproveHidesTheTicketOpensTheNextAndShowsTheToast() async throws {
        let r = await rig([("ENG-7", .ready, 0, nil), ("ENG-8", .ready, 0, nil)])
        r.page.reload(reason: "test")
        let ok = await loaded(r, "eng-7.go")
        XCTAssertTrue(ok)
        let pane = try r.pane()
        let file = try XCTUnwrap(fileRow(pane, "eng-7.go"))
        file.onClick?()
        XCTAssertEqual(r.page.changesPick?.review, "mba/code/ENG-7")

        let t7 = try XCTUnwrap(ticket(try r.pane(), "ENG-7"), "ticket row")
        let button = try XCTUnwrap(t7.approveButton, "approve button of \(t7.accessibilityLabel() ?? "")")
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(button.toolTip, "Approve ENG-7. It sends no prompt to the agent. The ticket hides.")
        button.performClick(nil)
        let moved = await Wait.until { r.page.changesPick?.review == "mba/code/ENG-8" }
        XCTAssertTrue(moved, "the next ticket is picked")
        XCTAssertEqual(r.src.calls.filter { $0.hasPrefix("submit") }, ["submit ENG-7"])
        XCTAssertNotNil(REVIEWS.review("ENG-7")?.approval)
        XCTAssertNil(r.window.attachedSheet, "no merge sheet")
        XCTAssertEqual(PageToast.current?.text, "ENG-7 approved. It is hidden.")
        XCTAssertEqual(r.page.changesOpen, ["ENG-8"])
        let shown = EpicChanges.shown(EpicChanges.entries(members: [(key: "ENG-7", title: "t"), (key: "ENG-8", title: "t")], subItems: { _ in [] },
                                                          review: { REVIEWS.review($0, kind: .code) }, folded: { _ in nil }), .all, showApproved: false)
        XCTAssertEqual(shown.map(\.key), ["ENG-8"])
    }

    func testUndoCallsUnapproveAndShowsTheTicket() async throws {
        let r = await rig([("ENG-7", .ready, 0, nil), ("ENG-8", .ready, 0, nil)])
        r.page.reload(reason: "test")
        _ = await Wait.until { r.src.calls.contains("review ENG-7") }
        let pane = try r.pane()
        try XCTUnwrap(ticket(pane, "ENG-7")?.approveButton).performClick(nil)
        let toasted = await Wait.until { PageToast.current != nil }
        XCTAssertTrue(toasted)
        try XCTUnwrap(PageToast.current?.button).performClick(nil)
        let undone = await Wait.until { r.src.calls.contains("unapprove ENG-7") && REVIEWS.review("ENG-7")?.approval == nil }
        XCTAssertTrue(undone)
        XCTAssertNil(PageToast.current)
        let enabled = await Wait.until { (try? r.pane()).flatMap { self.ticket($0, "ENG-7")?.approveButton?.toolTip?.hasPrefix("Approve ENG-7.") } == true }
        XCTAssertTrue(enabled, "the ticket shows again with an approve button")
    }

    private func blocked(_ list: [(String, ReviewState, Int, ReviewApproval?)], tip: String) async throws {
        let r = await rig(list)
        r.page.reload(reason: "test")
        let pane = try r.pane()
        let button = try XCTUnwrap(ticket(pane, "ENG-7")?.approveButton)
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(button.toolTip, tip)
        button.performClick(nil)
        XCTAssertFalse(r.src.calls.contains { $0.hasPrefix("submit") })
    }

    func testAWorkingTicketCannotBeApproved() async throws {
        try await blocked([("ENG-7", .waiting, 0, nil)], tip: "The agent works on ENG-7. Approve when it is done.")
    }

    func testAConflictTicketCannotBeApproved() async throws {
        try await blocked([("ENG-7", .conflict, 0, nil)], tip: "ENG-7 has a merge conflict. Fix it first.")
    }

    func testPendingCommentsBlockApprove() async throws {
        try await blocked([("ENG-7", .ready, 2, nil)], tip: "ENG-7 has 2 pending comments. Submit them on its Changes tab.")
    }

    func testAFrameThatFlipsToWorkingDisablesApprove() async throws {
        let r = await rig([("ENG-7", .ready, 0, nil)])
        r.page.reload(reason: "test")
        let pane = try r.pane()
        XCTAssertEqual(ticket(pane, "ENG-7")?.approveButton?.isEnabled, true)
        let s = summary("ENG-7", .waiting)
        r.src.seed([ReviewDetail(summary: s, files: [ReviewFile(repo: "app", path: "eng-7.go", status: .modified, added: 3, removed: 1)], comments: [])])
        await REVIEWS.apply(ReviewEvent(event: .changed, key: "ENG-7", kind: .code, machine: "mba"), from: "mba")
        try r.update(pane)
        let row = try XCTUnwrap(ticket(pane, "ENG-7"))
        XCTAssertEqual(row.approveButton?.isEnabled, false)
        XCTAssertTrue(row.accessibilityLabel()?.contains("Agent working") == true)
    }

    func testAStaleApprovalShowsChangedSinceApproval() async throws {
        let stale = ReviewApproval(round: 1, at: Date(), stale: true, staleBy: .worked)
        let r = await rig([("ENG-7", .ready, 0, stale)])
        r.page.reload(reason: "test")
        let pane = try r.pane()
        let row = try XCTUnwrap(ticket(pane, "ENG-7"), "a stale approval shows with the switch off")
        XCTAssertTrue(row.accessibilityLabel()?.contains("Changed since approval") == true)
        let texts = allText(row)
        XCTAssertTrue(texts.contains("↻ Changed since approval"))
        XCTAssertTrue(texts.contains("The agent worked since approval ·"))
        XCTAssertEqual(row.approveButton?.isEnabled, true)
        XCTAssertEqual(row.approveButton?.accessibilityLabel(), "Approve ENG-7")
    }

    private func allText(_ v: NSView) -> [String] {
        var out: [String] = []
        if let t = v as? NSTextField { out.append(t.stringValue) }
        v.subviews.forEach { out += allText($0) }
        return out
    }

    func testADaemonRefusalShowsTheNote() async throws {
        let r = await rig([("ENG-7", .ready, 0, nil)])
        r.src.failures["ENG-7"] = ProviderError.vendor(code: "409", message: "The agent works on ENG-7. Approve when it is done.")
        r.page.reload(reason: "test")
        let pane = try r.pane()
        try XCTUnwrap(ticket(pane, "ENG-7")?.approveButton).performClick(nil)
        let shown = await Wait.until { r.page.note != nil }
        XCTAssertTrue(shown)
        XCTAssertEqual(r.page.note?.1, "ENG-7 is not approved. The agent works on ENG-7. Approve when it is done.")
        XCTAssertNil(PageToast.current)
    }

    // MARK: Large view

    func testMaximizeMovesTheTreeIntoTheLargeView() async throws {
        let r = await rig([("ENG-7", .ready, 0, nil), ("ENG-8", .ready, 0, nil)])
        r.page.reload(reason: "test")
        let ok = await loaded(r, "eng-7.go")
        XCTAssertTrue(ok)
        let pane = try r.pane()
        try XCTUnwrap(fileRow(pane, "eng-7.go")).onClick?()
        try r.update(pane)
        let desk = try XCTUnwrap(REVIEWS.review("ENG-7").flatMap(REVIEWS.desk))
        desk.maximized = true
        try r.update(pane)
        let modal = try XCTUnwrap(find(r.window.contentView!) { (m: DiffModal) in true })
        modal.layoutSubtreeIfNeeded()
        let files = try XCTUnwrap(modal.files)
        XCTAssertNotNil(find(files) { (t: EpicTicketRow) in t.accessibilityLabel()?.hasPrefix("ENG-8,") == true }, "the ticket tree is in the large view")
        XCTAssertEqual(files.frame.width, EpicPage.changesSide, accuracy: 1)
        XCTAssertTrue(modal.panel?.desk === desk)

        desk.maximized = false
        try r.update(pane)
        XCTAssertNil(modal.superview, "the large view closes")
        XCTAssertNotNil(find(pane.side) { (t: EpicTicketRow) in true }, "the tree is back in the page")
    }

    func testAPickInAnotherTicketKeepsTheLargeView() async throws {
        let r = await rig([("ENG-7", .ready, 0, nil), ("ENG-8", .ready, 0, nil)])
        r.page.reload(reason: "test")
        _ = await Wait.until { r.src.calls.contains("review ENG-7") }
        let pane = try r.pane()
        try XCTUnwrap(ticket(pane, "ENG-8")).onClick?()
        let both = await Wait.until { r.src.calls.contains("review ENG-8") && REVIEWS.review("ENG-8").flatMap(REVIEWS.desk)?.detail != nil }
        XCTAssertTrue(both)
        try r.update(pane)
        let first = try XCTUnwrap(REVIEWS.review("ENG-7").flatMap(REVIEWS.desk))
        let second = try XCTUnwrap(REVIEWS.review("ENG-8").flatMap(REVIEWS.desk))
        try XCTUnwrap(fileRow(pane, "eng-7.go")).onClick?()
        first.maximized = true
        try r.update(pane)
        let modal = try XCTUnwrap(find(r.window.contentView!) { (m: DiffModal) in true })
        let other = try XCTUnwrap(fileRow(in: modal.files!, "eng-8.go"))
        other.onClick?()
        try r.update(pane)
        XCTAssertTrue(second.maximized)
        XCTAssertFalse(first.maximized)
        XCTAssertTrue(modal.panel?.desk === second, "the large view shows the file of the other ticket")
        XCTAssertNotNil(modal.superview)
    }
}
