import XCTest
import OverSireCore
@testable import OverSireApp

/// The defined accounts of Claude in the catalog (OVERSIRE-699).
@MainActor
final class AgentCatalogAccountsTests: XCTestCase {
    private let btd = AgentAccountDef(id: "claude:btd", harness: "claude", provider: .anthropic, login: .oauth)
    private let zai = AgentAccountDef(id: "claude:zai", harness: "claude", provider: .zai, login: .apiKey,
                                      secretKey: "ANTHROPIC_AUTH_TOKEN")
    private let codex = AgentAccountDef(id: "codex:work", harness: "codex", provider: .openai, login: .apiKey,
                                        secretKey: "OPENAI_API_KEY")
    private let other = AgentAccountDef(id: "opencode:free", harness: "opencode", provider: .anthropic, login: .apiKey,
                                        secretKey: "ANTHROPIC_AUTH_TOKEN")

    func testClaudeDefinedKeepsOnlyClaudeSortedByID() {
        let catalog = AgentCatalog(home: { .failure(.noHome) })
        catalog.accounts.set([zai, codex, btd, other])
        XCTAssertEqual(catalog.accounts.claudeDefined.map(\.id), ["claude:btd", "claude:zai"])
    }

    func testObservedAccountsAreNotIncluded() {
        let catalog = AgentCatalog(home: { .failure(.noHome) })
        // An observed account of the Mac login, as the agents tab shows it. It is not a defined record.
        let observed = AgentAccount(id: "login", harness: "claude", login: .subscription, origins: [], machines: [],
                                    level: .ok, readAt: Date(), source: .probe)
        XCTAssertNil(observed.defined)
        catalog.accounts.set([codex])
        XCTAssertTrue(catalog.accounts.claudeDefined.isEmpty, "no defined account of Claude, so no title to give")
    }
}
