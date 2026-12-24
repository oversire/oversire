import XCTest
import OverSireCore
@testable import OverSireApp

@MainActor
final class CIJobsKeeperTests: XCTestCase {
    private static let now = parseISO("2026-11-21T12:00:00Z")!
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ci-jobs-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func keeper() -> CIJobsKeeper {
        CIJobsKeeper(store: dir.appendingPathComponent("ci-jobs.json"), saveDelay: 0)
    }

    private func made(_ run: Int, attempt: Int = 1, at: Date = CIJobsKeeperTests.now) -> CIJobsDoc {
        CIJobsDoc(repo: "o/r", run: "\(run)", attempt: attempt, status: "completed", conclusion: "failure", workflow: "ci", headSha: "a",
                  headBranch: "main", event: "push", url: "u", jobs: [], failures: [], final: true, fetchedAt: at)
    }

    private func runDoc(_ k: CIJobsKeeper, _ run: Int, attempt: Int? = 1) -> CIJobsDoc? { k.doc(repo: "o/r", run: "\(run)", attempt: attempt) }

    func testReceivedDocsSurviveARestart() {
        let k = keeper()
        k.received([made(1)])
        XCTAssertEqual(runDoc(k, 1), made(1))
        k.flush()
        let k2 = keeper()
        XCTAssertEqual(runDoc(k2, 1), made(1))
        XCTAssertEqual(k2.docs(nil).count, 1)
    }

    func testBadFileStartsEmpty() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("ci-jobs.json"))
        XCTAssertTrue(keeper().docs(nil).isEmpty)
    }

    func testAttemptsAreSeparateDocs() {
        let k = keeper()
        k.received([made(7), made(7, attempt: 2)])
        XCTAssertEqual(k.docs(nil).map(\.id), ["o/r/7/1", "o/r/7/2"])
        XCTAssertEqual(runDoc(k, 7, attempt: nil)?.attempt, 2, "nil gives the newest attempt")
    }

    func testPruneDropsOldDocs() {
        let k = keeper()
        k.received([made(10)])
        k.prune(now: Self.now.addingTimeInterval(8 * 24 * 3600))
        XCTAssertTrue(k.docs(nil).isEmpty)
    }

    func testPruneKeepsFiftyForEachRepo() {
        let k = keeper()
        k.received((1...55).map { made(100 + $0, at: Self.now.addingTimeInterval(Double($0))) })
        k.prune(now: Self.now.addingTimeInterval(56))
        XCTAssertEqual(k.docs(nil).count, 50)
        XCTAssertNil(k.doc(repo: "o/r", run: "101", attempt: 1), "the oldest are gone")
    }

    func testTailCutsLines() {
        let log = (1...10).map { "2026-11-20T10:00:00.0000000Z l\($0)" }.joined(separator: "\n")
        XCTAssertEqual(CIJobsKeeper.tail(log, lines: 3), ["l8", "l9", "l10"])
    }
}
