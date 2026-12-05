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
}
