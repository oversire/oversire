import XCTest
import OverSireCore

final class ApprovalsTests: XCTestCase {
    func testAfterLimitDefaults() throws {
        XCTAssertNil(ApprovalSettings.defaults.afterLimit)
        XCTAssertEqual(ApprovalSettings.defaults.limitResume, AfterLimit(on: true, waitSec: 60, text: "continue", cap: 3))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let s: ApprovalSettings = try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("Contract/fixtures/approval-settings/after-limit.json")))
        XCTAssertEqual(s.limitResume, AfterLimit(on: false, waitSec: 300, text: "go on", cap: 1))
        var edited = s
        edited.afterLimit = nil
        XCTAssertEqual(edited.limitResume, AfterLimit.defaults)
    }
}
