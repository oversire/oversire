import OverSireCore
import XCTest
@testable import OverSireApp

final class VerifyLogBufferTests: XCTestCase {
    private func chunk(_ data: String, next: Int, done: Bool = false) -> VerifyLog {
        VerifyLog(run: "vr_1", data: data, next: next, done: done)
    }

    func testJoinsAPartialLineAcrossChunks() {
        var b = VerifyLogBuffer()
        XCTAssertEqual(b.absorb(chunk("a\nb", next: 3)), 0..<1)
        XCTAssertEqual(b.lines, ["a"])
        XCTAssertEqual(b.absorb(chunk("c\n", next: 5)), 1..<2)
        XCTAssertEqual(b.lines, ["a", "bc"])
        XCTAssertEqual(b.text, "a\nbc\n")
    }

    func testIgnoresAStaleChunk() {
        var b = VerifyLogBuffer()
        b.absorb(chunk("a\nb\n", next: 4))
        let before = b
        XCTAssertTrue(b.absorb(chunk("a\n", next: 2)).isEmpty)
        XCTAssertEqual(b, before)
    }

    func testKeepsTheLastLinesAndCountsTheDropped() {
        var b = VerifyLogBuffer()
        let all = (1...5010).map { "line \($0)" }
        let range = b.absorb(chunk(all.joined(separator: "\n") + "\n", next: 99))
        XCTAssertEqual(b.lines.count, VerifyLogBuffer.shownLimit)
        XCTAssertEqual(b.dropped, 10)
        XCTAssertEqual(b.lines.first, "line 11")
        XCTAssertEqual(range, 0..<5000)
        XCTAssertEqual(b.text.components(separatedBy: "\n").count, 5011, "the text keeps all lines")
    }

    func testMarksErrorAndFailedTestLines() {
        var b = VerifyLogBuffer()
        let log = ["=== RUN   TestQueueHold", "--- FAIL: TestQueueHold (0.01s)", "    hold_test.go:9: TestQueueHold got 1",
                   "--- PASS: TestMergePartialFail (0.00s)", "panic: boom", "ok  \tgithub.com/oversire/cli/wire\t0.3s"]
        b.absorb(chunk(log.joined(separator: "\n") + "\n", next: 1))
        XCTAssertEqual(b.errors(failed: ["TestQueueHold", "TestMergePartialFail"]), [1, 2, 4])
        XCTAssertEqual(b.errors(failed: []), [1, 4])
    }

    func testFirstLineOfATest() {
        var b = VerifyLogBuffer()
        b.absorb(chunk("=== RUN   TestQueue\n=== RUN   TestQueueHold\n--- FAIL: TestQueueHold (0.01s)\n", next: 1))
        XCTAssertEqual(b.firstLine(of: "TestQueueHold"), 1, "a longer name does not match")
        XCTAssertEqual(b.firstLine(of: "TestQueue"), 0)
        XCTAssertNil(b.firstLine(of: "TestOther"))
    }

    func testDoneFlushesTheLastLine() {
        var b = VerifyLogBuffer()
        b.absorb(chunk("a\nb", next: 3))
        XCTAssertEqual(b.lines, ["a"])
        XCTAssertEqual(b.absorb(chunk("", next: 3, done: true)), 1..<2)
        XCTAssertEqual(b.lines, ["a", "b"])
        XCTAssertTrue(b.done)
    }

    func testTheFixturesJoinWithDifferentRunIds() throws {
        var b = VerifyLogBuffer()
        b.absorb(try verifyFixture(VerifyLog.self, "verify-log", "more"))
        b.absorb(try verifyFixture(VerifyLog.self, "verify-log", "done"))
        XCTAssertEqual(b.lines.count, 3)
        XCTAssertTrue(b.done)
    }
}
