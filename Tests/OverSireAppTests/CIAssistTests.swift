import OverSireAI
import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class CIAssistTests: XCTestCase {
    private let run = Run(id: "99", name: "CI", displayTitle: "Fix the store", status: "completed", conclusion: "failure", headBranch: "main",
                          headSha: "abc123", event: "push", url: "https://github.com/o/r/actions/runs/99", updatedAt: "", createdAt: "", startedAt: nil,
                          number: 4, workflowName: "CI", actorLogin: nil, attempt: 1)

    private let job = Job(id: "5", name: "build", status: "completed", conclusion: "failure", url: nil, startedAt: nil, completedAt: nil,
                          runnerName: nil, steps: nil)

    private func assist(_ http: ScriptedHTTP, ai: @escaping () -> AIClient? = { nil }) -> CIAssist {
        let c = DaemonClient(base: URL(string: "http://127.0.0.1:1")!, token: nil, http: http)
        return CIAssist(path: NSTemporaryDirectory() + "ci-assist-\(UUID().uuidString).json", ai: ai, client: { c })
    }

    func testARecordOfTheDaemonMarksAFlakyWorkflow() {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ci-flaky-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let book = AIOutputBook(writes: StoreWrites(store: LocalStore(dir: dir)))
        let cia = assist(ScriptedHTTP())
        cia.outputs = book
        XCTAssertFalse(cia.isFlaky(repo: "o/r", run))
        book.put(.ciFlaky, "o/r|CI", hash: "", [String: String](), at: Date().addingTimeInterval(-86_400), keep: 9)
        XCTAssertTrue(cia.isFlaky(repo: "o/r", run))
        book.put(.ciFlaky, "o/r|CI", hash: "", [String: String](), at: Date().addingTimeInterval(-15 * 86_400), keep: 9)
        XCTAssertFalse(cia.isFlaky(repo: "o/r", run), "a mark holds 14 days")
    }

    func testExplainNeedsAnEngine() {
        let cia = assist(ScriptedHTTP())
        XCTAssertFalse(cia.hasEngine)
        XCTAssertFalse(cia.canExplain)
        cia.explain(repo: "o/r", run: run, job: job)
        XCTAssertTrue(cia.busy.isEmpty)
    }

    @MainActor
    func testExplainNowAsksTheDaemonOnce() async throws {
        let reply = #"{"repo":"o/r","run":"99","attempt":1,"cause":"The store keeps 2 rows.","fix":"Keep 3.","confidence":"high","at":"2026-12-01T10:00:00Z","source":"ai"}"#
        let http = ScriptedHTTP([.init(body: Data(reply.utf8))])
        let cia = assist(http)
        async let a = cia.explainNow(repo: "o/r", run: run, job: job, force: false)
        async let b = cia.explainNow(repo: "o/r", run: run, job: job, force: false)
        let (ra, rb) = await (a, b)
        XCTAssertEqual(try ra.get(), try rb.get())
        _ = await cia.explainNow(repo: "o/r", run: run, job: job, force: false)
        XCTAssertEqual(http.requests.map { $0.url!.path }, ["/v1/ci/runs/99/explain"], "a saved cause needs no call")
        XCTAssertEqual(http.body(0)["job"] as? String, "5")
        XCTAssertEqual(cia.explanation(run)?.cause, "The store keeps 2 rows.")
        XCTAssertTrue(cia.busy.isEmpty)
    }

    @MainActor
    func testExplainNowShowsTheTextOfTheDaemon() async {
        let cia = assist(ScriptedHTTP([.init(status: 422, body: Data(#"{"error":"Set an AI engine."}"#.utf8))]))
        let r = await cia.explainNow(repo: "o/r", run: run, job: job, force: false)
        guard case .failure(let e) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(e.message.contains("Set an AI engine."), e.message)
        XCTAssertNil(cia.explanation(run))
        XCTAssertTrue(cia.busy.isEmpty)
    }
}
