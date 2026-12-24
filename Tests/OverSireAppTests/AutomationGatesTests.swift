import XCTest
@testable import OverSireApp

@MainActor
final class AutomationGatesTests: XCTestCase {
    // OVERSIRE-524: a client turns off each gate, also with no owner.
    func testClientTurnsOffEachGate() {
        XCTAssertTrue(ClientMode.mayAct(.full, owner: nil), "Full with no group acts")
        XCTAssertTrue(ClientMode.mayAct(.full, owner: true))
        XCTAssertFalse(ClientMode.mayAct(.full, owner: false))
        XCTAssertFalse(ClientMode.mayAct(.client, owner: nil))
        XCTAssertFalse(ClientMode.mayAct(.client, owner: true))
    }
}
