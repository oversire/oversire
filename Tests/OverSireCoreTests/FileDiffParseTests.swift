import XCTest
@testable import OverSireCore

final class FileDiffParseTests: XCTestCase {
    func testFileDiffParseGitHubPatch() {
        let patch = """
        @@ -3,4 +3,5 @@ func main() {
         one
        -two
        +two!
        +three
         four
        @@ -20 +21,2 @@ type T struct {
        -last
        \\ No newline at end of file
        +last
        +more
        \\ No newline at end of file
        """
        let d = FileDiff.parse(patch: patch, repo: "app", path: "a.go", status: .modified)
        XCTAssertFalse(d.truncated || d.binary)
        XCTAssertEqual(d.hunks.count, 2)
        let h = d.hunks[0]
        XCTAssertEqual([h.oldStart, h.oldLines, h.newStart, h.newLines], [3, 4, 3, 5])
        XCTAssertEqual(h.header, "func main() {")
        XCTAssertEqual(h.lines, [
            DiffLine(kind: .ctx, old: 3, new: 3, text: "one"),
            DiffLine(kind: .del, old: 4, text: "two"),
            DiffLine(kind: .add, new: 4, text: "two!"),
            DiffLine(kind: .add, new: 5, text: "three"),
            DiffLine(kind: .ctx, old: 5, new: 6, text: "four"),
        ])
        let g = d.hunks[1]
        XCTAssertEqual([g.oldStart, g.oldLines, g.newStart, g.newLines], [20, 1, 21, 2], "a missing count is 1")
        XCTAssertEqual(g.lines.map(\.text), ["last", "last", "more"], "the no newline marker is no line")
        XCTAssertEqual(g.lines.map(\.old), [20, nil, nil])
        XCTAssertEqual(g.lines.map(\.new), [nil, 21, 22])
    }

    func testHeadAndEmptyContextLines() {
        let d = FileDiff.parse(patch: "--- a/x\n+++ b/x\n@@ -1,3 +1,3 @@\n a\n\n-b\n+c\n", repo: "r", path: "x", status: .modified)
        XCTAssertEqual(d.hunks.count, 1)
        XCTAssertEqual(d.hunks[0].lines.map(\.kind), [.ctx, .ctx, .del, .add])
        XCTAssertEqual(d.hunks[0].lines[1], DiffLine(kind: .ctx, old: 2, new: 2, text: ""))
    }

    func testNoPatch() {
        XCTAssertTrue(FileDiff.parse(patch: nil, repo: "r", path: "big.json", status: .modified).truncated)
        let bin = FileDiff.parse(patch: nil, repo: "r", path: "a.png", status: .added, binary: true)
        XCTAssertTrue(bin.binary && !bin.truncated && bin.hunks.isEmpty)
    }

    func testFileDiffParseRoundTrip() {
        let d = FileDiff(repo: "r", path: "new/b.txt", oldPath: "old/b.txt", status: .renamed, hunks: [
            DiffHunk(oldStart: 1, oldLines: 3, newStart: 1, newLines: 3, header: "func f() {", lines: [
                DiffLine(kind: .ctx, old: 1, new: 1, text: "a"),
                DiffLine(kind: .del, old: 2, text: "b"),
                DiffLine(kind: .add, new: 2, text: "c"),
                DiffLine(kind: .ctx, old: 3, new: 3, text: ""),
            ]),
            DiffHunk(oldStart: 40, oldLines: 1, newStart: 40, newLines: 2, lines: [
                DiffLine(kind: .ctx, old: 40, new: 40, text: "-- not a head"),
                DiffLine(kind: .add, new: 41, text: "++ nor this"),
            ]),
        ])
        XCTAssertEqual(FileDiff.parse(patch: d.patch, repo: d.repo, path: d.path, oldPath: d.oldPath, status: d.status), d)
    }
}
