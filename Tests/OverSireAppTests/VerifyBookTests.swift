import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The contract fixture Contract/fixtures/<type>/<name>.json.
func verifyFixtureData(_ type: String, _ name: String, file: String = #filePath) throws -> Data {
    let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"))
}

func verifyFixture<T: Decodable>(_: T.Type, _ type: String, _ name: String) throws -> T {
    try DaemonClient.decode(try verifyFixtureData(type, name))
}

/// A finding from the fixture verify-finding/new, with other values.
func sampleFinding(_ id: String, state: VerifyFindingState = .new, severity: VerifySeverity = .high, repo: String = "trebi-ai/trebi-ui",
                   minutes: Double? = 100) throws -> VerifyFinding {
    var f = try verifyFixture(VerifyFinding.self, "verify-finding", "new")
    f.id = id
    f.state = state
    f.severity = severity
    f.repo = repo
    f.minutes30d = minutes
    return f
}

/// A run from the fixture verify-run/running, with other values.
func sampleRun(_ id: String, state: VerifyRunState = .running, repo: String = "oversire/cli", queuedAt: Date = Date(), item: String? = "OVERSIRE-633") throws -> VerifyRun {
    var r = try verifyFixture(VerifyRun.self, "verify-run", "running")
    r.id = id
    r.state = state
    r.repo = repo
    r.queuedAt = queuedAt
    r.item = item
    return r
}

final class VerifyBookTests: XCTestCase {
    private func whoami() throws -> ScriptedHTTP.Reply {
        let text = String(decoding: try verifyFixtureData("daemon-info", "features"), as: UTF8.self)
            .replacingOccurrences(of: #"["launch-env", "agent-secrets"]"#, with: #"["verify", "verify-findings", "ci-stats"]"#)
        XCTAssertTrue(text.contains("ci-stats"))
        return ScriptedHTTP.Reply(body: Data(text.utf8))
    }

    private func book(_ http: ScriptedHTTP, clock: @escaping () -> Date = Date.init) -> VerifyBook {
        let c = DaemonClient(base: URL(string: "http://127.0.0.1:1")!, token: nil, http: http)
        return VerifyBook(client: { c }, clock: clock, bus: ChangeBus(schedule: { _, _ in }))
    }

    func testRefreshLoadsFindingsAndCounts() async throws {
        let http = ScriptedHTTP([try whoami(), .init(body: try verifyFixtureData("verify-findings-page", "two")),
                                 .init(body: try verifyFixtureData("verify-runs-page", "two"))])
        let b = book(http)
        await b.refresh()
        XCTAssertEqual(b.findings.count, 2)
        XCTAssertEqual(b.counts[.new], 1)
        XCTAssertEqual(b.counts[.ignored], 1)
        XCTAssertEqual(b.newCount, 1)
        XCTAssertEqual(b.runs.count, 2)
        XCTAssertTrue(b.available.isSuperset(of: [DaemonInfo.verify, DaemonInfo.verifyFindings, DaemonInfo.ciStats]))
        XCTAssertEqual(http.requests.count, 3)
    }

    func testApplyFrameUpdatesNewCount() throws {
        let b = VerifyBook(bus: ChangeBus(schedule: { _, _ in }))
        var posts = 0
        let token = NotificationCenter.default.addObserver(forName: VerifyBook.changed, object: b, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        let f = try sampleFinding("a")
        b.apply(f)
        XCTAssertEqual(b.newCount, 1)
        b.apply(f)
        XCTAssertEqual(posts, 1, "the same copy changes nothing")
        var open = f
        open.state = .open
        b.apply(open)
        XCTAssertEqual(b.newCount, 0)
        XCTAssertEqual(b.counts[.open], 1)
        XCTAssertEqual(b.findings.count, 1)
    }

    func testAFrameClearsTheStall() throws {
        let b = VerifyBook(bus: ChangeBus(schedule: { _, _ in }))
        var posts = 0
        let token = NotificationCenter.default.addObserver(forName: VerifyBook.changed, object: b, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        var r = try verifyFixture(VerifyRun.self, "verify-run", "stalled")
        b.apply(r)
        XCTAssertTrue(b.runs[0].isStalled)
        r.stall = nil
        b.apply(r)
        XCTAssertNil(b.runs[0].stall)
        XCTAssertEqual(posts, 2)
    }

        func testAStallPostsOneNotice() throws {
        let center = NoticeCenterTests.FakeCenter()
        let b = VerifyBook(bus: ChangeBus(schedule: { _, _ in }))
        b.notices = NoticeCenter(center: center)
        var r = try verifyFixture(VerifyRun.self, "verify-run", "stalled")
        b.apply(r)
        var again = r
        again.waiters = 2
        b.apply(again)
        XCTAssertEqual(center.delivered.map(\.identifier), ["verify-stall:" + r.id], "the same stall posts one notice")
        XCTAssertEqual(b.stalled, 1)
        let n = center.delivered[0].content
        XCTAssertEqual(n.title, "⚠ Verify stalled · oversire/cli")
        XCTAssertEqual(n.subtitle, "go test · on mbp")
        XCTAssertEqual(n.body, r.stall?.hint)
        XCTAssertEqual(n.userInfo["run"] as? String, r.id)

        r.stall = nil
        b.apply(r)
        XCTAssertEqual(center.removed, [["verify-stall:" + r.id]])
        XCTAssertEqual(b.stalled, 0)

        r.stall = VerifyStall(since: Date(timeIntervalSince1970: 1_800_000_000), hint: "No output and no CPU for 5 min.")
        b.apply(r)
        XCTAssertEqual(center.delivered.count, 2, "a new stall posts a new notice")
        r.state = .failed
        b.apply(r)
        XCTAssertEqual(center.removed.count, 2, "the end of the run withdraws it")
    }

        func testOpenMovesNewToOpenOnce() async throws {
        let text = String(decoding: try verifyFixtureData("verify-finding", "new"), as: UTF8.self)
            .replacingOccurrences(of: #""state": "new""#, with: #""state": "open""#)
        let http = ScriptedHTTP([.init(body: Data(text.utf8)), .init(body: Data(text.utf8))])
        let b = book(http)
        let f = try verifyFixture(VerifyFinding.self, "verify-finding", "new")
        b.set(findings: [f], runs: [], available: [DaemonInfo.verifyFindings])
        await b.openNow(f.id)
        await b.openNow(f.id)
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(http.requests.first?.httpMethod, "POST")
        XCTAssertEqual(http.body(0)["state"] as? String, "open")
        XCTAssertEqual(b.findings.first?.state, .open)
    }

    func testLongWaitsCountsOnlyOverTwoMinutes() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let b = VerifyBook(clock: { now }, bus: ChangeBus(schedule: { _, _ in }))
        b.set(findings: [], runs: [
            try sampleRun("short", state: .queued, queuedAt: now.addingTimeInterval(-119)),
            try sampleRun("long", state: .queued, queuedAt: now.addingTimeInterval(-121)),
            try sampleRun("busy", state: .running, queuedAt: now.addingTimeInterval(-600)),
        ], available: [])
        XCTAssertEqual(b.longWaits, 1)
    }

    func testStatsCacheSixtySeconds() async throws {
        var now = Date(timeIntervalSince1970: 2_000_000_000)
        let ci = try verifyFixtureData("ci-stats", "seven-days"), load = try verifyFixtureData("verify-stats", "seven-days")
        let http = ScriptedHTTP([.init(body: ci), .init(body: load), .init(body: ci), .init(body: load)])
        let b = book(http, clock: { now })
        b.set(findings: [], runs: [], available: [DaemonInfo.ciStats])
        let first = await b.stats(days: 7, org: nil)
        XCTAssertNotNil(first.ci)
        XCTAssertNotNil(first.load)
        XCTAssertNil(first.error)
        now += 59
        _ = await b.stats(days: 7, org: nil)
        XCTAssertEqual(http.requests.count, 2)
        now += 2
        _ = await b.stats(days: 7, org: nil)
        XCTAssertEqual(http.requests.count, 4)
        XCTAssertTrue(http.requests[0].url?.absoluteString.contains("/v1/ci/stats?days=7") == true)
    }

    func testStatsNeedTheFeature() async throws {
        let http = ScriptedHTTP()
        let b = book(http)
        let r = await b.stats(days: 7, org: nil)
        XCTAssertNil(r.ci)
        XCTAssertNotNil(r.error)
        XCTAssertTrue(http.requests.isEmpty)
    }
}
