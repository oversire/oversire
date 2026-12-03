import XCTest
import CIGitHubActions
import GitHubKit
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

@MainActor
final class CIHistoryKeeperTests: XCTestCase {
    private var dir: URL!
    private var touched: [[String]] = []
    private var now = parseISO("2026-12-03T12:00:00Z")!
    private let reader = FakeCIReader()

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ci-history-\(UUID().uuidString)")
        touched = []
        now = parseISO("2026-12-03T12:00:00Z")!
    }

    override func tearDown() {
        RepoClient.home = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func keeper(quota: CIQuota? = nil, reader: FakeCIReader? = nil, keepDays: Int = 35, backfillDays: Int = 30) -> CIHistoryKeeper {
        CIHistoryKeeper(reader: reader ?? self.reader, quota: quota ?? CITestQuota.make(), store: dir, clock: { [unowned self] in self.now },
                        touch: { [unowned self] in self.touched.append($0) }, keepDays: keepDays, backfillDays: backfillDays)
    }

    /// A run created at `at`.
    private func run(_ id: Int, at: String, status: String = "completed", attempt: Int? = 1) -> Run {
        var r = Run.ci(id, status: status, conclusion: status == "completed" ? "success" : nil, updated: at, attempt: attempt)
        r.headTreeId = "tree\(id)"
        return r
    }

    private func drain(_ k: CIHistoryKeeper) async {
        k.tick()
        await settle { k.idle }
    }

    func testBackfillReadsThirtyDaysThenStops() async {
        reader.setHistory("o/r", [([run(1, at: "2026-12-02T10:00:00Z")], true), ([run(2, at: "2026-11-20T10:00:00Z")], true), ([run(3, at: "2026-11-10T10:00:00Z")], false)])
        for id in 1...3 { reader.setAllJobs("o/r", run: "\(id)", [.sample("j\(id)")]) }
        let k = keeper()
        k.observe(repos: ["o/r"])
        await drain(k)
        XCTAssertEqual(reader.historyCalls.map(\.page), [1, 2, 3])
        XCTAssertEqual(reader.historyCalls[0].since, parseISO("2026-11-03T00:00:00Z"), "30 days back, from the start of the UTC day")
        XCTAssertNil(reader.historyCalls[0].until)
        XCTAssertEqual(k.progress["o/r"]?.done, true)
        k.observe(repos: ["o/r"])
        await drain(k)
        XCTAssertEqual(reader.count("history"), 3, "no fourth call")
        XCTAssertEqual(touched.first, ["o/r"])
        let docs = k.docs()
        XCTAssertEqual(docs.filter { !($0.body?.isEmptyRuns ?? true) }.count, 3, "one doc for each day with runs")
        XCTAssertEqual(docs.first?.id, "o/r/2026-11-03", "days with no run have a doc too")
    }

    func testIncrementReadsFromCursorMinusOneDay() async {
        reader.setHistory("o/r", [([run(1, at: "2026-12-03T09:00:00Z")], false)])
        reader.setAllJobs("o/r", run: "1", [.sample("j1")])
        let k = keeper()
        k.observe(repos: ["o/r"])
        await drain(k)
        now = now.addingTimeInterval(1800)
        await drain(k)
        XCTAssertEqual(reader.count("history"), 1, "the last read is not an hour old")
        now = now.addingTimeInterval(3600)
        await drain(k)
        XCTAssertEqual(reader.historyCalls.last?.since, parseISO("2026-12-02T00:00:00Z"))
        XCTAssertEqual(reader.count("allJobs"), 1, "a known run keeps its jobs")
    }

    func testCursorSurvivesARestart() async {
        reader.setHistory("o/r", [([run(1, at: "2026-12-03T09:00:00Z")], false)])
        reader.setAllJobs("o/r", run: "1", [.sample("j1")])
        let k = keeper()
        k.observe(repos: ["o/r"])
        await drain(k)
        let again = FakeCIReader()
        again.setHistory("o/r", [([], false)])
        let k2 = keeper(reader: again)
        k2.observe(repos: ["o/r"])
        await drain(k2)
        XCTAssertEqual(again.count("history"), 0, "the cursor is on disk")
        XCTAssertFalse(k2.docs().isEmpty)
    }

    func testStopsWhenQuotaDegraded() async {
        reader.setHistory("o/r", [([run(1, at: "2026-12-02T10:00:00Z")], false)])
        let k = keeper(quota: CITestQuota.make(remaining: 100))
        k.observe(repos: ["o/r"])
        await drain(k)
        XCTAssertEqual(reader.count("history"), 0)
        XCTAssertEqual(reader.count("allJobs"), 0)
    }

    func testJobsOnlyForCompletedRunsOnce() async {
        reader.setHistory("o/r", [([run(1, at: "2026-12-03T09:00:00Z"), run(2, at: "2026-12-03T10:00:00Z", status: "in_progress")], false)])
        reader.setAllJobs("o/r", run: "1", [.sample("j1")])
        reader.setAllJobs("o/r", run: "2", [.sample("j2")])
        let k = keeper()
        k.observe(repos: ["o/r"])
        await drain(k)
        XCTAssertEqual(reader.count("allJobs"), 1)
        now = now.addingTimeInterval(3700)
        await drain(k)
        XCTAssertEqual(reader.count("allJobs"), 1, "the open run still has no jobs read, the done run is not read again")
        reader.setHistory("o/r", [([run(1, at: "2026-12-03T09:00:00Z"), run(2, at: "2026-12-03T10:00:00Z")], false)])
        now = now.addingTimeInterval(3700)
        await drain(k)
        XCTAssertEqual(reader.count("allJobs"), 2, "the run that ended gets its jobs")
    }

    func testRerunReadsJobsAgain() async {
        reader.setHistory("o/r", [([run(1, at: "2026-12-03T09:00:00Z")], false)])
        reader.setAllJobs("o/r", run: "1", [.sample("j1")])
        let k = keeper()
        k.observe(repos: ["o/r"])
        await drain(k)
        reader.setHistory("o/r", [([run(1, at: "2026-12-03T09:00:00Z", attempt: 2)], false)])
        now = now.addingTimeInterval(3700)
        await drain(k)
        XCTAssertEqual(reader.count("allJobs"), 2)
    }

    func testDropsDaysOlderThan35() async {
        now = parseISO("2026-12-03T12:00:00Z")!
        reader.setHistory("o/r", [([run(1, at: "2026-10-20T10:00:00Z"), run(2, at: "2026-11-20T10:00:00Z")], false)])
        for id in 1...2 { reader.setAllJobs("o/r", run: "\(id)", [.sample("j\(id)")]) }
        let k = keeper(keepDays: 35)
        k.observe(repos: ["o/r"])
        await drain(k)
        let ids = k.docs().map(\.id)
        XCTAssertFalse(ids.contains { $0.hasPrefix("o/r/2026-10") })
        XCTAssertTrue(ids.contains("o/r/2026-11-20"))
        let runs = k.docs().compactMap { $0.body?.runCount }.reduce(0, +)
        XCTAssertEqual(runs, 1)
    }

    func testFinalOnlyForClosedOldDays() async {
        reader.setHistory("o/r", [([run(1, at: "2026-12-03T09:00:00Z"), run(2, at: "2026-12-01T09:00:00Z"), run(3, at: "2026-11-30T09:00:00Z", status: "in_progress")], false)])
        let k = keeper()
        k.observe(repos: ["o/r"])
        await drain(k)
        func final(_ day: String) -> Bool? { try? MirrorCodec.value(CIHistoryDoc.self, from: k.docs().first { $0.id == "o/r/\(day)" }!.body!).final }
        XCTAssertEqual(final("2026-12-03"), false, "today")
        XCTAssertEqual(final("2026-12-01"), true)
        XCTAssertEqual(final("2026-11-30"), false, "a run is open")
    }

    func testLargeDaySplitsUnderOneMegabyte() async {
        let steps = (0..<40).map { Step(name: "step \($0) " + String(repeating: "x", count: 400), status: "completed", conclusion: "success", startedAt: "2026-12-02T10:00:00Z", completedAt: "2026-12-02T10:01:00Z") }
        var runs: [Run] = []
        for id in 1...80 {
            runs.append(run(id, at: "2026-12-02T10:00:00Z"))
            reader.setAllJobs("o/r", run: "\(id)", [Job(id: "p\(id)", name: "pass", status: "completed", conclusion: "success", url: nil, startedAt: nil, completedAt: nil, runnerName: nil, steps: steps),
                                                  Job(id: "f\(id)", name: "fail", status: "completed", conclusion: "failure", url: nil, startedAt: nil, completedAt: nil, runnerName: nil, steps: steps)])
        }
        reader.setHistory("o/r", [(runs, false)])
        let k = keeper(backfillDays: 2)
        k.observe(repos: ["o/r"])
        for _ in 0..<4 { await drain(k) }
        XCTAssertEqual(k.progress["o/r"]?.done, true)
        let day = k.docs().filter { $0.id.hasPrefix("o/r/2026-12-02") }
        XCTAssertGreaterThan(day.count, 1)
        XCTAssertTrue(day.contains { $0.id == "o/r/2026-12-02/1" })
        for d in day { XCTAssertLessThan(MirrorCodec.bytes(d.body!).count, 1 << 20) }
        let docs = day.compactMap { try? MirrorCodec.value(CIHistoryDoc.self, from: $0.body!) }
        XCTAssertEqual(docs.flatMap(\.runs).count, 80)
        XCTAssertTrue(docs.flatMap(\.runs).flatMap(\.jobs).filter { $0.conclusion == "success" }.allSatisfy { $0.steps == nil })
    }

    func testWindowSplitsWhenAllPagesAreFull() async {
        let full = (0..<100).map { run($0 + 1, at: "2026-12-02T10:00:00Z") }
        reader.setHistory("o/r", Array(repeating: (full, true), count: CIHistoryKeeper.maxPages))
        let k = keeper(backfillDays: 1)
        k.observe(repos: ["o/r"])
        await drain(k)
        XCTAssertTrue(reader.historyCalls.contains { $0.until != nil }, "the window splits into smaller windows")
    }

    func testClientReadsNothing() async {
        RepoClient.home = { _, _ in .object([:]) }
        let gh = ReplayGH()
        let ci = ActionsCI(owner: "o", repos: ["o/r"], client: GitHubClient(commands: gh, http: NoHTTP(), gh: "/bin/sh"))
        final class Accounts: RepoAccounts {
            let ci: ActionsCI
            init(_ ci: ActionsCI) { self.ci = ci }
            func codeHost(owner: String) -> (any CodeHost)? { nil }
            func ci(owner: String) -> (any CIProvider)? { ci }
        }
        let client = RepoClient(accounts: Accounts(ci))
        let h = await client.history("o/r", since: now, until: nil, page: 1)
        let j = await client.allJobs("o/r", runId: "1")
        XCTAssertNil(h)
        XCTAssertNil(j)
        XCTAssertTrue(gh.calls.isEmpty, "a client makes no GitHub call")
    }
}

private extension JSONValue {
    var runCount: Int? { (try? MirrorCodec.value(CIHistoryDoc.self, from: self))?.runs.count }
    var isEmptyRuns: Bool { runCount == 0 }
}
