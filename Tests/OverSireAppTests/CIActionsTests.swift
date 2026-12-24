import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

@MainActor
final class CIActionsTests: XCTestCase {
    // CIJobs keeps only the runs of the last 24 h.
    private static let recent = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
    private var data: TestAppData!
    private var link: ActionLink!
    private var spec: [String: ActionSpec] = [:]
    private var rig: CIOpsTests.Rig!

    override func setUp() async throws {
        data = TestAppData()
        rig = CIOpsTests.Rig()
        link = ActionLink(data)
        let keeper = data.ciJobs
        let actions = CIActions(link: link, jobs: { keeper }, reader: data.ciReader, ops: rig.ops, tracked: { ["o/r"] })
        spec = Dictionary(uniqueKeysWithValues: actions.specs.map { ($0.id, $0) })
    }

    private func run(_ id: String, _ args: [String: JSONValue]) async -> ActionResult {
        await spec[id]!.perform!(ActionArgs(.object(args)))
    }

    func testCIRefusalIsNotAllowed() async {
        rig.rights.set(AgentCIRights(cancel: false, approve: false))
        let args = ActionArgs(.object(["repo": .string("fake/app"), "run": .string("1")]), caller: .cli(agent: "codex"))
        for id in ["ci.cancel", "ci.approve"] {
            let r = await spec[id]!.perform!(args)
            guard case .notAllowed(let m) = r else { return XCTFail("\(id): \(r)") }
            XCTAssertTrue(m.contains("Settings"), m)
        }
        XCTAssertEqual(rig.fake.vendorCalls, 0)
    }

    func testCINoopIsOk() async {
        rig.fake.put(FakeCI.run(id: "1", status: "in_progress", conclusion: nil, attempt: 2))
        let r = await spec["ci.rerun"]!.perform!(ActionArgs(.object(["repo": .string("fake/app"), "run": .string("1")]), caller: .cli(agent: nil)))
        guard case .ok(let summary, let body?) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(summary.contains("No new rerun"), summary)
        XCTAssertEqual(body.object?["noop"]?.bool, true)
    }

    func testSpecKinds() {
        XCTAssertEqual(Set(spec.keys), ["ci.log", "ci.jobs", "ci.workflows", "ci.refresh", "ci.explain", "run.explain", "ci.rerun", "ci.rerunJob", "ci.cancel", "ci.dispatch", "ci.approve"])
        for id in ["ci.log", "ci.jobs", "ci.workflows", "ci.refresh", "ci.explain", "run.explain"] { XCTAssertEqual(spec[id]?.kind, .read, id) }
        XCTAssertEqual(spec["ci.log"]?.capability, .logs)
    }

    func testLogUntrackedRepo() async {
        for id in ["ci.log", "ci.jobs", "ci.workflows", "ci.refresh"] {
            let r = await run(id, ["repo": .string("x/y"), "jobId": .string("1"), "runId": .string("1")])
            guard case .notAllowed(let m) = r else { return XCTFail("\(id): \(r)") }
            XCTAssertTrue(m.contains("OverSire does not track"), m)
        }
    }

    func testLogAnswersView() async throws {
        data.ciReader.setLog("77", (1...300).map { "line \($0)" }.joined(separator: "\n"))
        let r = await run("ci.log", ["repo": .string("o/r"), "jobId": .string("77"), "lines": .int(50)])
        guard case .ok(_, let body?) = r else { return XCTFail("\(r)") }
        let view = try MirrorCodec.value(CILogView.self, from: body)
        XCTAssertEqual(view.lines.count, 50)
        XCTAssertEqual(view.lines.last, "line 300")
        XCTAssertTrue(view.truncated)
        XCTAssertFalse(view.complete, "an unknown job is not complete")
        XCTAssertFalse(view.cached)
        XCTAssertEqual(view.source, .poll)
    }

    func testLogShortAndCompleteJob() async throws {
        data.ciReader.setJobs("o/r", run: "5", [.sample("78")])
        data.ciReader.setLog("78", "a\nb\nc")
        _ = await data.ciJobs.fetchNow(repo: "o/r", run: .ci(5, updated: Self.recent))
        let r = await run("ci.log", ["repo": .string("o/r"), "jobId": .string("78")])
        guard case .ok(_, let body?) = r else { return XCTFail("\(r)") }
        let view = try MirrorCodec.value(CILogView.self, from: body)
        XCTAssertEqual(view.lines, ["a", "b", "c"])
        XCTAssertFalse(view.truncated)
        XCTAssertTrue(view.complete)
        XCTAssertEqual(view.run, "5")
    }

    func testLogMissing() async {
        let r = await run("ci.log", ["repo": .string("o/r"), "jobId": .string("404")])
        XCTAssertEqual(r, .failed("The log of job 404 is not available."))
    }

    func testLogLinesAreClamped() async throws {
        data.ciReader.setLog("79", (1...5).map { "l\($0)" }.joined(separator: "\n"))
        let r = await run("ci.log", ["repo": .string("o/r"), "jobId": .string("79"), "lines": .int(0)])
        guard case .ok(_, let body?) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(try MirrorCodec.value(CILogView.self, from: body).lines, ["l5"])
    }

    func testJobsUsesDocUnlessFresh() async throws {
        data.ciReader.setJobs("o/r", run: "9", [.sample("91")])
        let run9 = Run.ci(9, updated: Self.recent)
        data.grouped = [("o/r", [run9])]
        _ = await data.ciJobs.fetchNow(repo: "o/r", run: run9)
        XCTAssertEqual(data.ciReader.count("jobs"), 1)

        let held = await run("ci.jobs", ["repo": .string("o/r"), "runId": .string("9")])
        guard case .ok(_, let body?) = held else { return XCTFail("\(held)") }
        XCTAssertEqual(try MirrorCodec.value(CIJobsDoc.self, from: body).jobs.count, 1)
        XCTAssertEqual(data.ciReader.count("jobs"), 1, "no reader call")

        let fresh = await run("ci.jobs", ["repo": .string("o/r"), "runId": .string("9"), "fresh": .bool(true)])
        guard case .ok = fresh else { return XCTFail("\(fresh)") }
        XCTAssertEqual(data.ciReader.count("jobs"), 2)
    }

    func testJobsFetchesWhenNoDoc() async throws {
        data.ciReader.setJobs("o/r", run: "12", [.sample("121"), .sample("122")])
        data.grouped = [("o/r", [.ci(12, updated: Self.recent)])]
        let r = await run("ci.jobs", ["repo": .string("o/r"), "runId": .string("12")])
        guard case .ok(_, let body?) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(try MirrorCodec.value(CIJobsDoc.self, from: body).jobs.count, 2)
    }

    func testJobsUnknownRun() async {
        let r = await run("ci.jobs", ["repo": .string("o/r"), "runId": .string("404")])
        guard case .notAllowed = r else { return XCTFail("\(r)") }
    }

    func testRefreshCallsApp() async {
        let r = await run("ci.refresh", ["repo": .string("o/r")])
        guard case .ok = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data.ciRefreshed, ["o/r"])
    }
}
