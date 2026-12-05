import OverSireCore
import XCTest
@testable import OverSireApp

/// A source with a script of answers. It records the offsets that it gets.
final class ScriptedVerifySource: VerifyRunSource, @unchecked Sendable {
    enum Step { case log(VerifyLog), fail(Error) }
    private let lock = NSLock()
    private var script: [Step]
    private var _offsets: [Int] = []
    private var _runs = 0
    var run: VerifyRun?
    var runError: Error?

    init(_ script: [Step], run: VerifyRun? = nil) {
        self.script = script
        self.run = run
    }

    var offsets: [Int] { lock.withLock { _offsets } }
    var runCalls: Int { lock.withLock { _runs } }

    func run(_ id: String) async throws -> VerifyRun {
        lock.withLock { _runs += 1 }
        if let runError { throw runError }
        guard let run else { throw ProviderError.notFound }
        return run
    }

    func log(_ id: String, after: Int, wait: TimeInterval) async throws -> VerifyLog {
        let step = lock.withLock { () -> Step in
            _offsets.append(after)
            return script.isEmpty ? .fail(ProviderError.notFound) : script.removeFirst()
        }
        switch step {
        case .log(let l): return l
        case .fail(let e): throw e
        }
    }
}

/// Counts its calls and does not wait.
final class PauseCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _secs: [TimeInterval] = []
    var secs: [TimeInterval] { lock.withLock { _secs } }
    var pause: @Sendable (TimeInterval) async -> Void { { [self] s in lock.withLock { _secs.append(s) } } }
}

@MainActor
final class VerifyLogTailTests: XCTestCase {
    private func tail(_ source: ScriptedVerifySource, pause: PauseCounter = PauseCounter()) -> VerifyLogTail {
        VerifyLogTail(run: "vr_1", source: source, now: { Date(timeIntervalSince1970: 0) }, pause: pause.pause)
    }

    func testFollowsUntilDone() async throws {
        let more = try verifyFixture(VerifyLog.self, "verify-log", "more")
        let done = try verifyFixture(VerifyLog.self, "verify-log", "done")
        let source = ScriptedVerifySource([.log(more), .log(done)])
        let t = tail(source)
        var ended = 0
        t.onEnd = { ended += 1 }
        t.start()
        await t.settled()
        XCTAssertEqual(source.offsets, [0, 4096])
        XCTAssertEqual(t.buffer.text, more.data + done.data)
        XCTAssertTrue(t.buffer.done)
        XCTAssertEqual(ended, 1)
        t.start()
        await t.settled()
        XCTAssertEqual(source.offsets.count, 2, "a done log does not start again")
    }

    func testEmptyAnswerPausesBeforeAsking() async throws {
        let done = try verifyFixture(VerifyLog.self, "verify-log", "done")
        let source = ScriptedVerifySource([.log(VerifyLog(run: "vr_1", data: "", next: 0, done: false)), .log(done)])
        let pause = PauseCounter()
        let t = tail(source, pause: pause)
        t.start()
        await t.settled()
        XCTAssertEqual(pause.secs, [2])
        XCTAssertEqual(source.offsets, [0, 0])
    }

    func testNotFoundStopsWithTheMachineNote() async {
        let source = ScriptedVerifySource([.fail(ProviderError.notFound)])
        let t = tail(source)
        t.machine = "mini"
        t.start()
        await t.settled()
        XCTAssertEqual(t.state, .failed("The log is on mini, and it does not answer. Or the daemon no longer keeps it."))
        XCTAssertEqual(source.offsets.count, 1)
    }

    func testAnotherErrorPausesAndAsksAgain() async throws {
        let done = try verifyFixture(VerifyLog.self, "verify-log", "done")
        let source = ScriptedVerifySource([.fail(ProviderError.transport("down")), .fail(ProviderError.transport("down")), .log(done)])
        let pause = PauseCounter()
        let t = tail(source, pause: pause)
        t.start()
        await t.settled()
        XCTAssertEqual(pause.secs, [2, 5])
        XCTAssertEqual(source.offsets, [0, 0, 0])
        XCTAssertTrue(t.buffer.done)
    }

    func testStopCancels() async throws {
        let more = try verifyFixture(VerifyLog.self, "verify-log", "more")
        let source = ScriptedVerifySource([.log(more), .log(more), .log(more)])
        let t = tail(source)
        t.onChange = { [unowned t] _ in t.stop() }
        t.start()
        await t.settled()
        let n = source.offsets.count
        XCTAssertEqual(n, 1)
        await Task.yield()
        XCTAssertEqual(source.offsets.count, n)
    }
}
