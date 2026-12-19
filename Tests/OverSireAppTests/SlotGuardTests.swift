import XCTest
@testable import OverSireApp

/// A copy of the app in a slot of Verify does not start (OVERSIRE-1020).
final class SlotGuardTests: XCTestCase {
    func testVerifySlotPath() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let slots = home.appendingPathComponent(".local/share/oversire/verify/target/slots/oversire/oversire", isDirectory: true)
        XCTAssertTrue(SlotGuard.inVerifySlot(slots.appendingPathComponent("1/OverSire.app")))
        XCTAssertTrue(SlotGuard.inVerifySlot(slots.appendingPathComponent("w2/oversire/OverSire.app")))
        // The path is standardized before the check: a path that goes up out of the slot is not in it.
        XCTAssertFalse(SlotGuard.inVerifySlot(slots.appendingPathComponent("1/../../../../elsewhere/OverSire.app")))
        XCTAssertFalse(SlotGuard.inVerifySlot(URL(fileURLWithPath: "/Applications/OverSire.app")))
        XCTAssertFalse(SlotGuard.inVerifySlot(home.appendingPathComponent("Projects/oversire/OverSire.app")))
        XCTAssertFalse(SlotGuard.inVerifySlot(URL(fileURLWithPath: ".wt/x/oversire/OverSire.app", relativeTo: home)))
    }
}
