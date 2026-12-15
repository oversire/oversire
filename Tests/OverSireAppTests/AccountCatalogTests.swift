import XCTest
import OverSireCore
@testable import OverSireApp

/// The defined accounts on the home daemon (OVERSIRE-887, OVERSIRE-937).
@MainActor
final class AccountCatalogTests: XCTestCase {
    private var rig = CatalogRig()

    override func setUp() async throws {
        rig = CatalogRig()
        RuntimeConfig.shared = SharedAgents()
    }

    override func tearDown() async throws {
        RuntimeConfig.shared = SharedAgents()
        rig.cleanUp()
    }

    private let btd = AgentAccountDef(id: "claude:btd", harness: "claude", provider: .anthropic, login: .oauth, secretKey: "CLAUDE_CODE_OAUTH_TOKEN",
                                      importedFrom: "claude-btd")
    private let zai = AgentAccountDef(id: "claude:zai", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN",
                                      models: ["opus": "glm-4.6"])

    func testLoadFromHome() async throws {
        let mba = try rig.app("mba"), mini = try rig.app("mini")
        try await mba.catalog.accounts.save(zai)
        try await mba.catalog.accounts.save(btd)
        XCTAssertEqual(mba.catalog.accounts.accounts.map(\.id), ["claude:btd", "claude:zai"])
        XCTAssertEqual(rig.daemon.accountDefs.map(\.id), ["claude:btd", "claude:zai"])
        try await rig.sync(mba, mini) { mini.catalog.accounts.accounts.count == 2 }
        let got = try XCTUnwrap(mini.catalog.accounts.account("claude:zai"))
        XCTAssertEqual(got.baseUrl, "https://api.z.ai/api/anthropic", "the Z.ai provider fills the base URL")
        XCTAssertEqual(got.updatedBy, "app", "home stamps the record")
        XCTAssertEqual(got.models, ["opus": "glm-4.6"])
        XCTAssertEqual(mini.catalog.accounts.account("claude:btd")?.importedFrom, "claude-btd")
        XCTAssertEqual(mini.catalog.accounts.account("claude:btd")?.name, "btd")
    }

    func testHomeWritesTheEvent() async throws {
        let mba = try rig.app("mba")
        try await mba.catalog.accounts.save(zai)
        XCTAssertTrue(mba.events.isEmpty, "the app writes no event of a shared change")
        XCTAssertEqual(rig.rows.map(\.1), ["Account claude:zai created"])
        try await mba.catalog.accounts.save(zai)
        XCTAssertEqual(rig.daemon.requests.filter { $0.httpMethod == "PUT" }.count, 1, "a save with no change writes nothing")

        var again = try XCTUnwrap(mba.catalog.accounts.account("claude:zai"))
        again.region = "eu"
        try await mba.catalog.accounts.save(again, by: EventActor(type: .agent, name: "claude/s1", via: "cli"))
        XCTAssertEqual(rig.rows.last?.2, .agent)
        XCTAssertEqual(mba.catalog.accounts.account("claude:zai")?.region, "eu")
    }

    func testABadAccountDoesNotSave() async throws {
        let mba = try rig.app("mba")
        var bad = zai
        bad.secretKey = nil
        let e = await thrown { try await mba.catalog.accounts.save(bad) }
        XCTAssertEqual(e as? CatalogError, .account([.noSecretKey]))
        bad = btd
        bad.id = "btd"
        _ = await thrown { try await mba.catalog.accounts.save(bad) }
        XCTAssertTrue(mba.catalog.accounts.accounts.isEmpty)
        XCTAssertTrue(rig.daemon.requests.isEmpty)
    }

    func testRemoveInUse() async throws {
        let mba = try rig.app("mba")
        try await mba.catalog.accounts.save(zai)
        try await mba.catalog.save(AgentDef(name: "glm", cli: "claude", account: "claude:zai"), scope: .shared)
        XCTAssertEqual(mba.catalog.accounts.agents(of: "claude:zai"), ["glm"])
        let e = await thrown { try await mba.catalog.accounts.remove("claude:zai") }
        XCTAssertEqual(e as? CatalogError, .accountInUse(id: "claude:zai", agents: ["glm"]))
        XCTAssertEqual(e?.localizedDescription, "claude:zai is in use by glm. Change these agents first.")
        XCTAssertNotNil(mba.catalog.accounts.account("claude:zai"))
        XCTAssertFalse(rig.daemon.requests.contains { $0.httpMethod == "DELETE" }, "the check runs before the call")

        try await mba.catalog.remove("glm", scope: .shared)
        try await mba.catalog.accounts.remove("claude:zai")
        XCTAssertEqual(rig.rows.last?.0, .accountRemoved)
        XCTAssertTrue(mba.catalog.accounts.accounts.isEmpty)
        XCTAssertTrue(rig.daemon.accountDefs.isEmpty)
        let gone = await thrown { try await mba.catalog.accounts.remove("claude:zai") }
        XCTAssertEqual(gone as? CatalogError, .missingAccount("claude:zai"))
    }
}
