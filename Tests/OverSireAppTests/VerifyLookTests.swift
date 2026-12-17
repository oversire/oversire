import OverSireCore
import XCTest
@testable import OverSireApp

final class VerifyLookTests: XCTestCase {
    func testStatesHaveShapeAndWord() throws {
        let states: [VerifyRunState] = [.running, .queued, .passed, .failed, .cancelled]
        let looks = try states.map { VerifyLook.run(try sampleRun("r", state: $0)) }
        XCTAssertEqual(looks.map(\.word), ["Running", "Waits", "Passed", "Failed", "Cancelled"])
        XCTAssertEqual(Set(looks.map(\.shape)).count, looks.count)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertEqual(VerifyLook.time(try sampleRun("q", state: .queued, queuedAt: now.addingTimeInterval(-180)), now: now), "waits 3 min")
    }

    func testAStalledRunShowsStalled() throws {
        let stalled = try verifyFixture(VerifyRun.self, "verify-run", "stalled")
        let look = VerifyLook.run(stalled)
        XCTAssertEqual(look.word, "Stalled")
        let others: [VerifyRunState] = [.running, .queued, .passed, .failed, .cancelled]
        XCTAssertFalse(try others.map { VerifyLook.run(try sampleRun("r", state: $0)).shape }.contains(look.shape))
        var failed = stalled
        failed.state = .failed
        XCTAssertEqual(VerifyLook.run(failed).word, "Failed")
        XCTAssertNil(VerifyLook.stall(failed))
        let s = try XCTUnwrap(VerifyLook.stall(stalled, zone: TimeZone(identifier: "UTC")!))
        XCTAssertEqual(s.title, "No output and no CPU since 10:05 on mbp")
        XCTAssertEqual(s.body, stalled.stall?.hint)
    }
}
