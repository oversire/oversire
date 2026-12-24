import XCTest
@testable import OverSireApp

/// The agent rights of pull requests in the config (OVERSIRE-660). The daemon reads them.
final class RepoActionsTests: XCTestCase {
    func testRightsDefaultsAndDecode() throws {
        XCTAssertEqual(AgentPRRights(), AgentPRRights(comment: true, review: false, merge: false, close: false, deleteBranch: true))
        let old = try JSONDecoder().decode(AgentsConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(old.pr, AgentPRRights())
        let some = try JSONDecoder().decode(AgentPRRights.self, from: Data(#"{"merge":true}"#.utf8))
        XCTAssertEqual(some, AgentPRRights(merge: true))
    }
}
