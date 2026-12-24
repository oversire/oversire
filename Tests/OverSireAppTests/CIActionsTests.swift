import XCTest
import OverSireAI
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

    override func setUp() async throws {
        data = TestAppData()
        link = ActionLink(data)
        let keeper = data.ciJobs
        let actions = CIActions(link: link, jobs: { keeper }, reader: data.ciReader, tracked: { ["o/r"] })
        spec = Dictionary(uniqueKeysWithValues: actions.specs.map { ($0.id, $0) })
    }

    private func run(_ id: String, _ args: [String: JSONValue]) async -> ActionResult {
        await spec[id]!.perform!(ActionArgs(.object(args)))
    }

    func testSpecKinds() {
        XCTAssertEqual(Set(spec.keys), ["ci.log", "ci.jobs", "ci.workflows", "ci.refresh", "ci.explain", "run.explain", "ci.rerun", "ci.rerunJob", "ci.cancel", "ci.dispatch", "ci.approve"])
        for id in ["ci.log", "ci.jobs", "ci.workflows", "ci.refresh", "ci.explain", "run.explain"] { XCTAssertEqual(spec[id]?.kind, .read, id) }
        XCTAssertEqual(spec["ci.log"]?.capability, .logs)
    }

    func testCIExplainUntrackedRepo() async {
        let r = await run("ci.explain", ["repo": .string("x/y"), "runId": .string("1")])
        guard case .notAllowed(let m) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(m.contains("OverSire does not track"), m)
    }

    // MARK: Explain

    private func withEngine(_ reply: String = #"{"cause":"lint found an unused import.","fix":"Remove it.","confidence":"high"}"#) -> FakeAIEngine {
        let engine = FakeAIEngine()
        engine.on(.failureReason, .success(reply))
        data.ciAssist = CIAssist(path: data.tmp + "/ci-explain.json", ai: { AIClient(cfg: AIConfig(), forward: engine.forward) },
                                 changedFiles: { _, _ in [] })
        return engine
    }

    private func failedRun(_ id: Int = 30) {
        data.ciReader.setJobs("o/r", run: "\(id)", [.sample("\(id)1", name: "build"), .sample("\(id)2", name: "lint", conclusion: "failure")])
        data.grouped = [("o/r", [.ci(id, conclusion: "failure", updated: Self.recent)])]
    }

    private func explained(_ r: ActionResult) throws -> CIExplanation {
        guard case .ok(_, let body?) = r else { throw XCTSkip("\(r)") }
        return try MirrorCodec.value(CIExplanation.self, from: body)
    }

    func testCIExplainNoEngine() async {
        data.ciAssist = CIAssist(path: data.tmp + "/ci-none.json", ai: { nil })
        failedRun()
        let r = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("30")])
        guard case .notAllowed(let m) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(m.contains("Settings › AI"), m)
    }

    func testCIExplainRunDidNotFail() async {
        let engine = withEngine()
        data.grouped = [("o/r", [.ci(31)])]
        let r = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("31")])
        XCTAssertEqual(r, .notAllowed("Run 31 did not fail."))
        XCTAssertEqual(engine.tasks.count, 0)
    }

    func testCIExplainUnknownRun() async {
        _ = withEngine()
        let r = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("404")])
        XCTAssertEqual(r, .notAllowed("OverSire has no run 404 in o/r."))
    }

    func testCIExplainFetchesAnUnloadedRun() async throws {
        let engine = withEngine()
        data.ciReader.setRun("o/r", .ci(32, conclusion: "failure"))
        data.ciReader.setJobs("o/r", run: "32", [.sample("321", conclusion: "failure")])
        let r = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("32")])
        XCTAssertEqual(try explained(r).source, .ai)
        XCTAssertEqual(engine.tasks.count, 1)
    }

    func testCIExplainPicksFailedJob() async throws {
        let engine = withEngine()
        failedRun()
        let r = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("30")])
        let view = try explained(r)
        XCTAssertEqual(engine.tasks[0].input.context["job"], "lint")
        XCTAssertEqual(view.job, "302")
        XCTAssertEqual(view.source, .ai)
        XCTAssertEqual(view.confidence, "high")
        XCTAssertEqual(view.attempt, 1)

        let named = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("30"), "job": .string("301"), "force": .bool(true)])
        XCTAssertEqual(try explained(named).job, "301")
        XCTAssertEqual(engine.tasks[1].input.context["job"], "build")
    }

    func testCIExplainSecondCallIsFromCache() async throws {
        let engine = withEngine()
        failedRun()
        _ = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("30")])
        let again = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("30")])
        XCTAssertEqual(try explained(again).source, .cache)
        XCTAssertEqual(engine.tasks.count, 1)
    }

    func testCIExplainUsesDocTail() async throws {
        let engine = withEngine()
        data.ciReader.setJobs("o/r", run: "33", [.sample("332", name: "lint", conclusion: "failure")])
        data.grouped = [("o/r", [.ci(33, conclusion: "failure", updated: Self.recent)])]
        data.ciJobs.received([CIJobsDoc(repo: "o/r", run: "33", attempt: 1, status: "completed", conclusion: "failure", workflow: "CI",
                                        headSha: "abc33", headBranch: "main", event: "push", url: "u",
                                        jobs: [.sample("332", name: "lint", conclusion: "failure")],
                                        failures: [CIFailureView(job: "lint", jobId: "332", step: "Lint", messages: ["unused import"],
                                                                 logTail: ["first", "second tail line"], url: nil)],
                                        final: true, fetchedAt: Date())])
        let r = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("33")])
        _ = try explained(r)
        XCTAssertEqual(data.ciReader.count("log"), 0, "the doc tail is enough")
        XCTAssertTrue(engine.tasks[0].input.text.contains("second tail line"))
    }

    func testCIExplainEngineError() async {
        _ = withEngine()
        let engine = FakeAIEngine()
        engine.on(.failureReason, .success("not json"))
        data.ciAssist = CIAssist(path: data.tmp + "/ci-bad.json", ai: { AIClient(cfg: AIConfig(), forward: engine.forward) },
                                 changedFiles: { _, _ in [] })
        failedRun()
        let r = await run("ci.explain", ["repo": .string("o/r"), "runId": .string("30")])
        XCTAssertEqual(r, .failed("Unexpected reply: The AI reply had no cause."))
    }
}
