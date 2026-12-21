import XCTest
@testable import OverSireCore

final class QueueAutopilotGlobalTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_797_844_320)

    func testPausedUntil() {
        let later = now.addingTimeInterval(3_600)
        XCTAssertEqual(QueueAutopilotGlobal(pausedUntil: later, updatedAt: now).pausedUntil(at: now), later, "an end time after now")
        XCTAssertNil(QueueAutopilotGlobal(pausedUntil: now, updatedAt: now).pausedUntil(at: now), "the end time itself is past")
        XCTAssertNil(QueueAutopilotGlobal(pausedUntil: now.addingTimeInterval(-60), updatedAt: now).pausedUntil(at: now), "a past time")
        XCTAssertNil(QueueAutopilotGlobal(updatedAt: now).pausedUntil(at: now), "no end time")
    }
}
