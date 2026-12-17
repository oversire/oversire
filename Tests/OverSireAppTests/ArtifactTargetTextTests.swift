import XCTest
import OverSireCore
@testable import OverSireApp

/// The words of an artifact target (OVERSIRE-699).
final class ArtifactTargetTextTests: XCTestCase {
    private let btd = AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)
    private let plain = AgentAccountDef(id: "claude:btd", harness: "claude", provider: .anthropic, login: .oauth)
    private let zai = AgentAccountDef(id: "claude:zai", harness: "claude", provider: .zai, login: .apiKey,
                                      secretKey: "ANTHROPIC_AUTH_TOKEN")

    func testTitleOfTheBuiltinTargets() {
        XCTAssertEqual(ArtifactTargetText.title(nil, accounts: [btd]), "This Mac")
        XCTAssertEqual(ArtifactTargetText.title("mac", accounts: [btd]), "This Mac")
        XCTAssertEqual(ArtifactTargetText.title("trebi", accounts: [btd]), "Trebi")
        XCTAssertEqual(ArtifactTargetText.title("other", accounts: [btd]), "other")
    }

    func testTitleOfAClaudeAccountWithALabel() {
        XCTAssertEqual(ArtifactTargetText.title("claude:btd", accounts: [zai, btd]), "Claude · BTD")
    }

    func testTitleOfAClaudeAccountWithNoLabel() {
        XCTAssertEqual(ArtifactTargetText.title("claude:btd", accounts: [plain]), "Claude · Btd",
                       "displayLabel names the harness, with no second prefix")
    }

    func testTitleOfAMissingClaudeAccount() {
        XCTAssertEqual(ArtifactTargetText.title("claude:btd", accounts: [zai]), "Claude · Btd (no account)")
        XCTAssertEqual(ArtifactTargetText.title("claude:btd", accounts: []), "Claude · Btd (no account)")
        XCTAssertEqual(ArtifactTargetText.title("claude:btd-prod", accounts: []), "Claude · Btd-prod (no account)")
    }

    func testDefaultTitle() {
        XCTAssertEqual(ArtifactTargetText.defaultTitle(nil, accounts: [btd]), "This Mac (default)")
        XCTAssertEqual(ArtifactTargetText.defaultTitle("mac", accounts: [btd]), "This Mac")
        XCTAssertEqual(ArtifactTargetText.defaultTitle("trebi", accounts: [btd]), "Trebi")
        XCTAssertEqual(ArtifactTargetText.defaultTitle("claude:btd", accounts: [btd]), "Claude · BTD")
    }
}
