import XCTest
import OverSireCore
@testable import OverSireApp

@MainActor
final class CIJobsKeeperTests: XCTestCase {
    private static let now = parseISO("2026-11-21T12:00:00Z")!
    private static let running = "in_progress"
    private var dir: URL!
    private let reader = FakeCIReader()

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ci-jobs-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func keeper(reader: FakeCIReader? = nil, clock: @escaping () -> Date = { CIJobsKeeperTests.now }) -> CIJobsKeeper {
        CIJobsKeeper(reader: reader ?? self.reader, store: dir.appendingPathComponent("ci-jobs.json"), clock: clock, saveDelay: 0)
    }

    private func runDoc(_ k: CIJobsKeeper, _ run: Int, attempt: Int? = 1) -> CIJobsDoc? { k.doc(repo: "o/r", run: "\(run)", attempt: attempt) }

    func testReceivedKeepsTheDocsWithNoCall() {
        let k = keeper()
        let doc = CIJobsDoc(repo: "o/r", run: "1", attempt: 1, status: "completed", conclusion: "failure", workflow: "ci", headSha: "a",
                            headBranch: "main", event: "push", url: "u", jobs: [], failures: [], final: true, fetchedAt: Self.now)
        k.received([doc])
        XCTAssertEqual(runDoc(k, 1), doc)
        XCTAssertEqual(reader.count("jobs"), 0)
    }

    func testAFetchedDocSurvivesARestart() async {
        reader.setJobs("o/r", run: "3", [.sample("31")])
        let k = keeper()
        _ = await k.fetchNow(repo: "o/r", run: .ci(3))
        k.flush()
        let k2 = keeper(reader: FakeCIReader())
        XCTAssertEqual(runDoc(k2, 3)?.final, true)
        XCTAssertEqual(k2.docs(nil).count, 1)
    }

    func testBadFileStartsEmpty() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("ci-jobs.json"))
        XCTAssertTrue(keeper().docs(nil).isEmpty)
    }

    func testFailedRunHasLogTailOfFortyLines() async {
        reader.setJobs("o/r", run: "2", [.sample("21", name: "test", conclusion: "failure"), .sample("22", name: "lint")])
        reader.setFailures("o/r", run: "2", [Failure(job: "test", step: "Run tests", messages: ["boom"])])
        reader.setLog("21", (1...100).map { "2026-11-20T10:00:00.0000000Z line \($0)" }.joined(separator: "\n"))
        let k = keeper()
        _ = await k.fetchNow(repo: "o/r", run: .ci(2, conclusion: "failure", updated: "2026-11-21T11:00:00Z"))
        let doc = try! XCTUnwrap(runDoc(k, 2))
        XCTAssertTrue(doc.final)
        XCTAssertEqual(doc.failures.count, 1)
        XCTAssertEqual(doc.failures[0].jobId, "21")
        XCTAssertEqual(doc.failures[0].step, "Run tests")
        XCTAssertEqual(doc.failures[0].logTail?.count, 40)
        XCTAssertEqual(doc.failures[0].logTail?.last, "line 100", "time stamps are cut")
    }

    func testRunningRunWithFailedJobHasFailureView() async {
        reader.setJobs("o/r", run: "6", [.sample("61", name: "test", conclusion: "failure"),
                                         .sample("62", name: "e2e", status: Self.running, conclusion: nil)])
        reader.setFailures("o/r", run: "6", [Failure(job: "test", step: "Run tests", messages: ["boom"])])
        reader.setLog("61", (1...5).map { "2026-11-20T10:00:00.0000000Z line \($0)" }.joined(separator: "\n"))
        let k = keeper()
        _ = await k.fetchNow(repo: "o/r", run: .ci(6, status: Self.running, conclusion: nil, updated: "2026-11-21T11:00:00Z"))
        let doc = try! XCTUnwrap(runDoc(k, 6))
        XCTAssertFalse(doc.final)
        XCTAssertEqual(doc.failures.count, 1)
        XCTAssertEqual(doc.failures[0].jobId, "61")
        XCTAssertEqual(doc.failures[0].step, "Run tests")
        XCTAssertEqual(doc.failures[0].logTail?.last, "line 5")
    }

    func testRunningRunReusesFailureView() async {
        reader.setJobs("o/r", run: "6", [.sample("61", name: "test", conclusion: "failure"),
                                         .sample("62", name: "e2e", status: Self.running, conclusion: nil)])
        reader.setFailures("o/r", run: "6", [Failure(job: "test", step: "Run tests", messages: ["boom"])])
        reader.setLog("61", "2026-11-20T10:00:00.0000000Z line 1")
        let k = keeper()
        _ = await k.fetchNow(repo: "o/r", run: .ci(6, status: Self.running, conclusion: nil, updated: "2026-11-21T11:00:00Z"))
        let first = try! XCTUnwrap(runDoc(k, 6))
        _ = await k.fetchNow(repo: "o/r", run: .ci(6, status: Self.running, conclusion: nil, updated: "2026-11-21T11:01:00Z"))
        XCTAssertEqual(reader.count("log"), 1)
        XCTAssertEqual(reader.count("failures"), 1)
        XCTAssertEqual(runDoc(k, 6)?.failures, first.failures)
    }

    func testTimedOutJobHasFailureView() async {
        reader.setJobs("o/r", run: "7", [.sample("71", name: "slow", conclusion: "timed_out"), .sample("72", name: "lint")])
        reader.setLog("71", "2026-11-20T10:00:00.0000000Z cut")
        let k = keeper()
        _ = await k.fetchNow(repo: "o/r", run: .ci(7, conclusion: "failure", updated: "2026-11-21T11:00:00Z"))
        XCTAssertEqual(runDoc(k, 7)?.failures.map(\.jobId), ["71"])
    }

    func testCancelledJobOfRunningRunHasNoFailureView() async {
        reader.setJobs("o/r", run: "8", [.sample("81", name: "old", conclusion: "cancelled"),
                                         .sample("82", name: "e2e", status: Self.running, conclusion: nil)])
        let k = keeper()
        _ = await k.fetchNow(repo: "o/r", run: .ci(8, status: Self.running, conclusion: nil, updated: "2026-11-21T11:00:00Z"))
        XCTAssertTrue(runDoc(k, 8)?.failures.isEmpty ?? false)
        XCTAssertEqual(reader.count("log"), 0)
    }

    func testAttemptsAreSeparateDocs() async {
        reader.setJobs("o/r", run: "7", [.sample("71")])
        let k = keeper()
        _ = await k.fetchNow(repo: "o/r", run: .ci(7, attempt: 1))
        _ = await k.fetchNow(repo: "o/r", run: .ci(7, attempt: 2))
        XCTAssertEqual(k.docs(nil).map(\.id), ["o/r/7/1", "o/r/7/2"])
        XCTAssertEqual(runDoc(k, 7, attempt: nil)?.attempt, 2, "nil gives the newest attempt")
    }

    func testChangeDuringFlightMakesOneMorePass() async {
        reader.hold()
        reader.setJobs("o/r", run: "8", [.sample("81", status: Self.running, conclusion: nil)])
        let k = keeper()
        let run = Run.ci(8, status: Self.running, conclusion: nil)
        let first = Task { await k.fetchNow(repo: "o/r", run: run) }
        await until("the fetch runs") { reader.count("jobs") == 1 }
        let more = [Task { await k.fetchNow(repo: "o/r", run: run) }, Task { await k.fetchNow(repo: "o/r", run: run) }]
        await flush()
        reader.release()
        for t in [first] + more { _ = await t.value }
        XCTAssertEqual(reader.count("jobs"), 2, "one running fetch and one more pass")
    }

    func testPruneDropsOldDocs() async {
        reader.setJobs("o/r", run: "10", [.sample("101")])
        let k = keeper()
        _ = await k.fetchNow(repo: "o/r", run: .ci(10))
        k.prune(now: Self.now.addingTimeInterval(8 * 24 * 3600))
        XCTAssertTrue(k.docs(nil).isEmpty)
    }

    func testPruneKeepsFiftyForEachRepo() async {
        var now = Self.now
        let k = keeper(clock: { now })
        for i in 1...55 {
            reader.setJobs("o/r", run: "\(100 + i)", [.sample("j\(i)")])
            _ = await k.fetchNow(repo: "o/r", run: .ci(100 + i))
            now = now.addingTimeInterval(1)
        }
        k.prune(now: now)
        XCTAssertEqual(k.docs(nil).count, 50)
        XCTAssertNil(k.doc(repo: "o/r", run: "101", attempt: 1), "the oldest are gone")
    }

    func testTailCutsLines() {
        let log = (1...10).map { "2026-11-20T10:00:00.0000000Z l\($0)" }.joined(separator: "\n")
        XCTAssertEqual(CIJobsKeeper.tail(log, lines: 3), ["l8", "l9", "l10"])
    }
}
