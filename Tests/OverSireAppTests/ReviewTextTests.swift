import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

final class ReviewTextTests: XCTestCase {
    private func text(_ shown: String, code: String? = nil) -> DiffText {
        let t = DiffText(labelWithString: shown)
        t.code = code ?? shown
        return t
    }

    func testAPieceOfAShortFormGivesTheFullLine() {
        let full = String(repeating: "x", count: 20)
        let t = text(String(full.prefix(10)) + " …", code: full)
        XCTAssertEqual(t.piece(NSRange(location: 4, length: t.length - 4)), String(full.dropFirst(4)))
        XCTAssertEqual(t.piece(NSRange(location: 0, length: 3)), "xxx")
        XCTAssertEqual(text(" ", code: "").piece(NSRange(location: 0, length: 1)), "", "an empty line shows a space and copies nothing")
    }

    func testTheAbsolutePathJoinsTheRootTheGroupAndTheRepo() {
        let s = ReviewSummary(key: "A-1", kind: .code, machine: "mba", state: .ready, root: "/src/ws", group: ".wt/a-1", updatedAt: Date())
        let f = ReviewFile(repo: "cli", path: "core/a.go", status: .modified, added: 1, removed: 0)
        XCTAssertEqual(ReviewDesk(detail: ReviewDetail(summary: s)).absolutePath(f), "/src/ws/.wt/a-1/cli/core/a.go")
        var bare = s
        bare.group = nil
        XCTAssertEqual(ReviewDesk(detail: ReviewDetail(summary: bare)).absolutePath(f), "/src/ws/cli/core/a.go")
    }

    func testTheAbsolutePathUsesTheRepoPath() {
        let repo = ReviewRepo(name: "app", branch: "a-1", base: "main", ahead: 1, path: "/src/ws/.wt/a-1")
        let s = ReviewSummary(key: "A-1", kind: .code, machine: "mba", state: .ready, root: "/src/ws", group: ".wt/a-1", repos: [repo], updatedAt: Date())
        let f = ReviewFile(repo: "app", path: "core/a.go", status: .modified, added: 1, removed: 0)
        XCTAssertEqual(ReviewDesk(detail: ReviewDetail(summary: s)).absolutePath(f), "/src/ws/.wt/a-1/core/a.go")
    }

    func testReadOnlyBar() {
        let t0 = Date(timeIntervalSince1970: 1_793_000_000)
        let s = ReviewSummary(key: "FRITZ-21", kind: .code, machine: "mba", state: .merged, round: 2, root: "/src", updatedAt: t0)
        let anchor = ReviewAnchor.code(repo: "app", path: "a.go", line: 1, side: .new)
        let comments = (1...3).map { ReviewComment(id: "c\($0)", key: "FRITZ-21", round: 1, state: .answered, anchor: anchor, text: "t", createdAt: t0) }
        let rounds = (1...2).map { ReviewRound(n: $0, verdict: .requestChanges, count: 1, submittedAt: t0, delivery: .sent) }
        let desk = ReviewDesk(detail: ReviewDetail(summary: s, comments: comments, rounds: rounds))
        XCTAssertTrue(desk.readOnly)
        let bar = ReviewThreads(desk).reviewBar()
        func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
        func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
        XCTAssertTrue(texts(bar).contains("Merged"))
        XCTAssertTrue(texts(bar).contains("The review is closed. 2 rounds · 3 comments. Read only."))
        XCTAssertTrue(buttons(bar).isEmpty, "no Submit, no Discard")
        XCTAssertEqual(ReviewThreads.readOnlyText(rounds: 1, comments: 1), "The review is closed. 1 round · 1 comment. Read only.")
    }

    func testReadOnlyBarOfAMergedPR() {
        let s = ReviewSummary(key: "FRITZ-22", kind: .code, machine: "mba", state: .merged, root: "/src", updatedAt: Date(), mode: .pr)
        let desk = ReviewDesk(detail: ReviewDetail(summary: s))
        let bar = ReviewThreads(desk).reviewBar()
        func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
        XCTAssertTrue(texts(bar).contains("Merged"))
        XCTAssertTrue(texts(bar).contains("The same files and diff as the PR. Read only."))
    }

    func testThePatchOfAFileDiff() {
        let d = FileDiff(repo: "cli", path: "a.go", status: .modified, hunks: [
            DiffHunk(oldStart: 1, oldLines: 2, newStart: 1, newLines: 2, header: "func a()", lines: [
                DiffLine(kind: .ctx, old: 1, new: 1, text: "x"),
                DiffLine(kind: .del, old: 2, text: "y"),
                DiffLine(kind: .add, new: 2, text: "z"),
            ]),
        ])
        XCTAssertEqual(d.patch, "--- a/a.go\n+++ b/a.go\n@@ -1,2 +1,2 @@ func a()\n x\n-y\n+z\n")
        let added = FileDiff(repo: "cli", path: "b.go", status: .added, hunks: [])
        XCTAssertEqual(added.patch, "--- /dev/null\n+++ b/b.go\n")
    }
}
