import OverSireAI
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

@MainActor
final class FindingsAIJobTests: XCTestCase {
    private var dir: URL!
    private let engine = FakeAIEngine()

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("findings-ai-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// 2026-12-07 is the Monday of 2026-W50.
    private func day(_ d: Int, hour: Int = AI_CFG.digestHour) -> Date {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = .current
        return cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: hour, minute: 5))!
    }

    private func job(_ http: ScriptedHTTP = ScriptedHTTP(), may: Bool = true, now: Date) -> FindingsAIJob {
        let c = DaemonClient(base: URL(string: "http://127.0.0.1:1")!, token: nil, http: http)
        let engine = engine
        let j = FindingsAIJob(ai: { AIClient(cfg: AIConfig(), router: AIRouter(engines: [engine])) }, client: { c }, mayAct: { may },
                              clock: { now }, state: dir.appendingPathComponent("findings-ai.json"))
        j.features = { [DaemonInfo.verifyFindingsAI] }
        j.done = {}
        return j
    }

    private func page(_ findings: [VerifyFinding]) throws -> ScriptedHTTP.Reply {
        var p = try verifyFixture(VerifyFindingsPage.self, "verify-findings-page", "two")
        p.findings = findings
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return .init(body: try enc.encode(p))
    }

    private func replies(_ findings: [VerifyFinding]) throws -> [ScriptedHTTP.Reply] {
        [try page(findings), .init(body: try verifyFixtureData("ci-stats", "seven-days")), .init(body: Data(#"{"updated":1}"#.utf8))]
    }

    private let rank = #"{"findings":[{"id":"f2","rank":1,"why":"Each release waits 20 min.","fix":"workOrder","fixShape":"timeout","diff":"+ timeout-minutes: 30","steps":["Add the timeout."]},{"id":"f1","rank":2,"why":"Few runs.","fix":"item"}]}"#

    func testDueOnMondayAfterTheHourOnly() {
        let j = job(now: day(7))
        XCTAssertTrue(j.due(now: day(7)))
        XCTAssertFalse(j.due(now: day(8)), "Tuesday")
        if AI_CFG.digestHour > 0 { XCTAssertFalse(j.due(now: day(7, hour: AI_CFG.digestHour - 1)), "before the hour") }
        j.features = { [] }
        XCTAssertFalse(j.due(now: day(7)), "an old home daemon")
    }

    func testNotDueWhenThisMacMayNotAct() {
        XCTAssertFalse(job(may: false, now: day(7)).due(now: day(7)))
    }

    func testRunWritesRankAndNoteOnceEachWeek() async throws {
        let http = ScriptedHTTP(try replies([try sampleFinding("f1", minutes: 10), try sampleFinding("f2", minutes: 90)]))
        engine.on(.findingRank, .success(rank))
        engine.on(.ciNote, .success("- Minutes went up 125%.\n- Two runs hung."))
        let j = job(http, now: day(7))
        let r = await j.run()
        XCTAssertEqual(try r.get(), 1)
        XCTAssertEqual(http.requests.map { $0.url?.path }, ["/v1/verify/findings", "/v1/ci/stats", "/v1/verify/findings/ai"])
        let body = http.body(2)
        XCTAssertEqual(body["week"] as? String, "2026-W50")
        let list = try XCTUnwrap(body["findings"] as? [[String: Any]])
        XCTAssertEqual(list.map { $0["id"] as? String }, ["f2", "f1"])
        XCTAssertEqual(list[0]["fixShape"] as? String, "timeout")
        let note = try XCTUnwrap(body["note"] as? [String: Any])
        XCTAssertEqual(note["text"] as? String, "Minutes went up 125%.\nTwo runs hung.")
        XCTAssertFalse(j.due(now: day(7)), "one time each week")
        XCTAssertFalse(job(now: day(7)).due(now: day(7)), "the week stays after a restart")
        XCTAssertTrue(j.due(now: day(14)))
    }

    func testFailedTaskKeepsTheWeekOpen() async throws {
        let http = ScriptedHTTP(try replies([try sampleFinding("f1")]))
        engine.on(.findingRank, .failure(.network("down")))
        engine.on(.ciNote, .success("Minutes went up."))
        let j = job(http, now: day(7))
        _ = await j.run()
        let body = http.body(2)
        XCTAssertEqual((body["findings"] as? [Any])?.count ?? 0, 0, "no rank: the old rank stays")
        XCTAssertNotNil(body["note"])
        XCTAssertTrue(j.due(now: day(7)), "the job tries again")
    }

    func testNothingWrittenWhenBothTasksFail() async throws {
        let http = ScriptedHTTP(try replies([try sampleFinding("f1")]))
        engine.on(.findingRank, .failure(.network("down")))
        engine.on(.ciNote, .failure(.network("down")))
        let r = await job(http, now: day(7)).run()
        XCTAssertThrowsError(try r.get())
        XCTAssertEqual(http.requests.count, 2)
    }

    func testAtMostFortyFindingsByCost() async throws {
        let all = try (1...45).map { try sampleFinding(String(format: "f%02d", $0), minutes: Double($0)) }
        let http = ScriptedHTTP(try replies(all))
        engine.on(.findingRank, .success(#"{"findings":[]}"#))
        engine.on(.ciNote, .success("Minutes went up."))
        _ = await job(http, now: day(7)).run()
        let text = try XCTUnwrap(engine.tasks.first { $0.kind == .findingRank }).input.text
        XCTAssertTrue(text.hasPrefix("f45 ·"), "the highest cost first")
        XCTAssertTrue(text.contains("f06 ·"))
        XCTAssertFalse(text.contains("f05 ·"))
    }
}
