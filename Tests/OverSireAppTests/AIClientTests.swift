import XCTest
import OverSireAI
import OverSireCore
@testable import OverSireApp

/// The AI calls of the app against the engine of the home daemon (OVERSIRE-1284).
@MainActor
final class AIClientTests: XCTestCase {
    private var saved: (ai: AIConfig, mode: AppMode)!

    override func setUp() async throws {
        saved = (AI_CFG, MODE)
        AI_CFG = AIConfig()
        MODE = .full
    }

    override func tearDown() async throws { (AI_CFG, MODE) = saved }

    /// The answers of the home, in order. It keeps each call.
    private final class Home: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [Result<AppCallResult, ProviderError>]
        private var sent: [MemberCallRequest] = []

        init(_ replies: [Result<AppCallResult, ProviderError>]) { self.replies = replies }

        var calls: [MemberCallRequest] { lock.withLock { sent } }

        var forward: AIClient.Forward {
            { [self] req in
                try lock.withLock {
                    sent.append(req)
                    return try (replies.count > 1 ? replies.removeFirst() : replies[0]).get()
                }
            }
        }
    }

    private static func answer(_ json: String, status: AppCallResult.Status = .ok, summary: String = "") -> Result<AppCallResult, ProviderError> {
        .success(AppCallResult(id: "a-1", status: status, summary: summary, data: try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))))
    }

    private static let text = answer(#"{"schema":1,"task":"t","engine":"api-key","text":"Hello","at":"2026-12-24T10:00:00Z"}"#)
    private static let late: Result<AppCallResult, ProviderError> = .failure(.vendor(code: "504", message: "The daemon did not answer."))

    private func recap(_ ai: AIClient) async -> Result<String, AIError> {
        await withCheckedContinuation { c in ai.run(.recap, AIInput(text: "rows"), id: "recap:A-1") { c.resume(returning: $0) } }
    }

    func testARunGivesTheAnswerOfTheHome() async throws {
        let cases: [(name: String, replies: [Result<AppCallResult, ProviderError>], step: TimeInterval, want: Result<String, AIError>, calls: Int)] = [
            ("an answer", [Self.text], 0, .success("Hello"), 1),
            ("a refusal gives the reason", [Self.answer("{}", status: .notAllowed, summary: "Set up AI in Settings → AI.")], 0,
             .failure(.unavailable("Set up AI in Settings → AI.")), 1),
            ("a time-out, then the answer", [Self.late, Self.text], 60, .success("Hello"), 2),
            ("time-outs for more than 4 min", [Self.late], 100, .failure(.unavailable("The daemon did not answer.")), 3),
            ("no daemon", [.failure(.transport("No home daemon."))], 0, .failure(.network("No home daemon.")), 1),
        ]
        for c in cases {
            let home = Home(c.replies)
            var time = Date(timeIntervalSince1970: 0)
            let ai = AIClient(cfg: AIConfig(), forward: home.forward) { defer { time += c.step }; return time }
            let got = await recap(ai)
            XCTAssertEqual(got, c.want, c.name)
            XCTAssertEqual(home.calls.count, c.calls, c.name)
            XCTAssertEqual(home.calls.first?.action, "ai.task", c.name)
            XCTAssertEqual(Set(home.calls.map { $0.args["id"]?.string }).count, 1, "\(c.name): the same id joins the task")
        }
    }

    func testEachRunOfTheSameRecapHasItsOwnID() async {
        let home = Home([Self.text])
        let ai = AIClient(cfg: AIConfig(), forward: home.forward)
        _ = await recap(ai)
        _ = await recap(ai)
        let ids = home.calls.compactMap { $0.args["id"]?.string }
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertTrue(ids.allSatisfy { $0.hasPrefix("recap:A-1:") }, "\(ids)")
    }

    func testTheTestAsksForTheEngineOfTheConfig() async {
        let home = Home([Self.answer(#"{"ms":1500}"#)])
        var cfg = AIConfig()
        cfg.engine = .localCLI
        let got = await withCheckedContinuation { c in AIClient(cfg: cfg, forward: home.forward).test { c.resume(returning: $0) } }
        XCTAssertEqual(got, .success(1.5))
        XCTAssertEqual(home.calls.first, MemberCallRequest(action: "ai.test", args: .object(["engine": .string("local-cli")])))
    }

    func testTheAppHasAnAIOnlyWhenTheHomeIsReady() async {
        for ready in [true, false] {
            let ai = AIHome()
            ai.forward = Home([Self.answer(#"{"ready":\#(ready),"engines":[]}"#)]).forward
            await ai.refresh()
            XCTAssertEqual(ai.current != nil, ready)
        }
    }

    func testTheTableOfTheCLIsIsThatOfTheHome() async {
        let home = Home([Self.answer(#"[{"harness":"claude","name":"Claude","supported":true,"ready":true,"login":"ok","jobs":true}]"#)])
        let ai = AIHome()
        ai.forward = home.forward
        await ai.loadCLIs(again: true)
        XCTAssertEqual(ai.clis, [AICLI(harness: "claude", supported: true, ready: true, login: "ok", jobs: true)])
        XCTAssertFalse(ai.detecting)
        XCTAssertEqual(home.calls.first, MemberCallRequest(action: "ai.clis", args: .object(["refresh": .bool(true)])))
    }

    func testAClientShowsTheEngineOfTheHome() async {
        MODE = .client
        AI_CFG.tidy = false
        let ai = AIHome()
        ai.forward = Home([Self.answer(#"{"ready":true,"engines":[]}"#),
                           Self.answer(#"{"sections":{"engine":{"value":{"engine":"localCLI","model":"m","enabled":true},"hash":""}}}"#)]).forward
        await ai.refresh()
        XCTAssertEqual([AI_CFG.engine.rawValue, AI_CFG.model], ["localCLI", "m"])
        XCTAssertTrue(AI_CFG.enabled)
        XCTAssertFalse(AI_CFG.tidy, "a setting that is not of the engine stays")
    }
}
