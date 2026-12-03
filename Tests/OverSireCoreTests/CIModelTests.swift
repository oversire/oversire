import XCTest
@testable import OverSireCore

final class CIModelTests: XCTestCase {
    func run(_ wf: String, sha: String = "s", status: String = "completed", conclusion: String? = "success",
             created: String = "", updated: String = "") -> Run {
        Run(id: "3", name: wf, displayTitle: "t", status: status, conclusion: conclusion, headBranch: "main", headSha: sha,
            event: "workflow_dispatch", url: "u/\(wf)/\(sha)", updatedAt: updated, createdAt: created, startedAt: nil,
            number: 1, workflowName: wf, actorLogin: "a")
    }

    func testStartDateFallsBackToCreatedAt() {
        let created = "2026-10-01T10:00:00Z"
        XCTAssertEqual(run("ci", created: created).startDate, parseISO(created))
        let bad = Run(id: "3", name: "ci", displayTitle: "t", status: "completed", conclusion: nil, headBranch: "main", headSha: "s",
                      event: "push", url: "u", updatedAt: "", createdAt: created, startedAt: "not a date", number: 1,
                      workflowName: nil, actorLogin: nil)
        XCTAssertEqual(bad.startDate, parseISO(created))
        let started = Run(id: "3", name: "ci", displayTitle: "t", status: "completed", conclusion: nil, headBranch: "main", headSha: "s",
                          event: "push", url: "u", updatedAt: "", createdAt: created, startedAt: "2026-10-01T10:05:00Z", number: 1,
                          workflowName: nil, actorLogin: nil)
        XCTAssertEqual(started.startDate, parseISO("2026-10-01T10:05:00Z"))
    }

    func testGrouped() {
        let rows = [run("Deploy", sha: "s2"), run("Deploy", sha: "s1"), run("Deploy", sha: "s1"), run("Build", sha: "s1")].grouped()
        XCTAssertEqual(rows.map(\.count), [1, 1, 2], "other commits or the same workflow get their own row")
    }

    func testIsFailure() {
        XCTAssertTrue(run("ci", conclusion: "failure").isFailure)
        XCTAssertFalse(run("ci", status: "in_progress", conclusion: "failure").isFailure)
    }

    func testEstimatedTotal() {
        let now = parseISO("2026-10-02T00:00:00Z")!
        let hist = [run("ci", created: "2026-10-01T10:00:00Z", updated: "2026-10-01T10:02:00Z"),
                    run("ci", created: "2026-10-01T11:00:00Z", updated: "2026-10-01T11:04:00Z"),
                    run("ci", created: "2026-09-01T11:00:00Z", updated: "2026-09-01T11:30:00Z"),
                    run("lint", created: "2026-10-01T11:00:00Z", updated: "2026-10-01T11:10:00Z")]
        XCTAssertEqual(run("ci").estimatedTotal(history: hist, now: now), 180)
        XCTAssertNil(run("other").estimatedTotal(history: hist, now: now))
    }

    func testIDsDecodeFromNumbers() throws {
        let json = #"{"id":42,"name":"ci","displayTitle":"t","status":"queued","headBranch":"main","headSha":"s","event":"push","url":"u","updatedAt":"","createdAt":"","number":7}"#
        let r = try JSONDecoder().decode(Run.self, from: Data(json.utf8))
        XCTAssertEqual(r.id, "42")
        XCTAssertEqual(try JSONDecoder().decode(Run.self, from: JSONEncoder().encode(r)), r)
        let job = try JSONDecoder().decode(Job.self, from: Data(#"{"id":9,"name":"build"}"#.utf8))
        XCTAssertEqual(job.id, "9")
    }

    func testParseISO() {
        XCTAssertNotNil(parseISO("2026-10-01T10:00:00Z"))
        XCTAssertNotNil(parseISO("2026-10-01T10:00:00.123Z"))
        XCTAssertNil(parseISO(""))
        XCTAssertNil(parseISO(nil))
    }

    // MARK: Stuck runs

    private func iso(_ s: String) -> Date { parseISO("2026-12-02T" + s + ":00Z")! }

    private func wf(_ number: Int, _ status: String, created: String, updated: String? = nil, started: String? = nil, branch: String = "main",
                    workflow: String = "release", attempt: Int? = 1, conclusion: String? = nil) -> Run {
        Run(id: "\(number)id", name: workflow, displayTitle: "t", status: status, conclusion: conclusion, headBranch: branch, headSha: "s",
            event: "push", url: "u/\(number)", updatedAt: updated ?? created, createdAt: created, startedAt: started, number: number,
            workflowName: workflow, actorLogin: "a", attempt: attempt)
    }

    func testQueuedOverOneHourIsStuck() {
        let now = iso("12:00")
        let r = wf(1, "queued", created: "2026-12-02T10:59:00Z")
        XCTAssertEqual([r].stuck(now: now).map(\.reason), [.queuedTooLong])
        XCTAssertTrue(r.queuedTooLong(now: now))
        let fresh = wf(1, "queued", created: "2026-12-02T11:01:00Z")
        XCTAssertEqual([fresh].stuck(now: now), [])
        XCTAssertFalse(fresh.isStuck(among: [fresh], now: now))
    }

    func testSupersededRepro() {
        let runs = [wf(136, "completed", created: "2026-12-02T17:17:00Z", updated: "2026-12-02T17:24:00Z", conclusion: "success"),
                    wf(135, "queued", created: "2026-12-02T17:13:00Z"), wf(134, "queued", created: "2026-12-02T16:58:00Z")]
        let stuck = runs.stuck(now: iso("17:30"))
        XCTAssertEqual(stuck.map(\.run.number), [134, 135], "oldest first")
        XCTAssertEqual(stuck.map(\.reason), [.superseded, .superseded])
        XCTAssertEqual(stuck.map { $0.newer?.number }, [136, 136])
        XCTAssertEqual(stuck[0].since, parseISO("2026-12-02T16:58:00Z"))
    }

    func testOtherBranchOrWorkflowDoesNotSupersede() {
        let queued = wf(134, "queued", created: "2026-12-02T16:58:00Z")
        let dev = wf(136, "completed", created: "2026-12-02T17:17:00Z", updated: "2026-12-02T17:24:00Z", branch: "dev")
        let other = wf(137, "completed", created: "2026-12-02T17:17:00Z", updated: "2026-12-02T17:24:00Z", workflow: "ci")
        XCTAssertEqual([dev, queued].stuck(now: iso("17:30")), [])
        XCTAssertEqual([other, queued].stuck(now: iso("17:30")), [])
    }

    func testRerunIsNotSupersededByEarlierFinish() {
        let newer = wf(136, "completed", created: "2026-12-02T17:17:00Z", updated: "2026-12-02T17:24:00Z")
        let rerun = wf(134, "queued", created: "2026-12-02T16:58:00Z", started: "2026-12-02T17:50:00Z", attempt: 2)
        XCTAssertEqual([newer, rerun].stuck(now: iso("18:00")), [])
    }

    func testNoDatesNeverStuck() {
        let r = wf(1, "queued", created: "")
        XCTAssertEqual([r, wf(2, "completed", created: "", updated: "")].stuck(now: iso("18:00")), [])
    }

    func testInProgressNeverStuck() {
        let running = wf(1, "in_progress", created: "2026-12-01T10:00:00Z")
        XCTAssertEqual([running].stuck(now: iso("18:00")), [])
        XCTAssertFalse(running.waitsToStart)
    }

    func testWaitsToStart() {
        for status in ["queued", "pending", "requested", "waiting"] { XCTAssertTrue(wf(1, status, created: "").waitsToStart, status) }
        XCTAssertFalse(wf(1, "completed", created: "").waitsToStart)
        let old = "2026-12-01T10:00:00Z"
        for status in ["pending", "requested"] { XCTAssertTrue(wf(1, status, created: old).queuedTooLong(now: iso("12:00")), status) }
        let waiting = wf(1, "waiting", created: old)
        XCTAssertFalse(waiting.queuedTooLong(now: iso("12:00")), "a waiting run has no age rule")
        let newer = wf(2, "completed", created: "2026-12-01T11:00:00Z", updated: "2026-12-01T11:05:00Z")
        XCTAssertEqual([newer, waiting].stuck(now: iso("12:00")).map(\.reason), [.superseded], "the newer run rule applies")
    }
}
