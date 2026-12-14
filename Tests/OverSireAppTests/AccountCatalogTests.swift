import XCTest
import OverSireCore
@testable import OverSireApp

/// The defined accounts in the home store (OVERSIRE-887).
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

    func testLoadFromStore() async throws {
        let mba = try rig.app("mba"), mini = try rig.app("mini")
        try mba.catalog.accounts.save(zai)
        try mba.catalog.accounts.save(btd)
        XCTAssertEqual(mba.catalog.accounts.accounts.map(\.id), ["claude:btd", "claude:zai"])
        try await rig.sync(mba, mini) { mini.catalog.accounts.accounts.count == 2 }
        let got = try XCTUnwrap(mini.catalog.accounts.account("claude:zai"))
        XCTAssertEqual(got.baseUrl, "https://api.z.ai/api/anthropic", "the Z.ai provider fills the base URL")
        XCTAssertEqual(got.updatedBy, "mba")
        XCTAssertEqual(got.models, ["opus": "glm-4.6"])
        XCTAssertEqual(mini.catalog.accounts.account("claude:btd")?.importedFrom, "claude-btd")
        XCTAssertEqual(mini.catalog.accounts.account("claude:btd")?.name, "btd")
    }

    func testSaveEvent() throws {
        let mba = try rig.app("mba")
        try mba.catalog.accounts.save(zai)
        XCTAssertEqual(mba.kinds, [.accountChanged])
        XCTAssertEqual(mba.events[0].0, "Account claude:zai created (provider, login, secretKey, baseUrl, models)")
        XCTAssertEqual(mba.events[0].1, ["account": .string("claude:zai"), "harness": .string("claude"), "provider": .string("zai"), "action": .string("created"),
                                         "fields": .array(["provider", "login", "secretKey", "baseUrl", "models"].map(JSONValue.string))])
        try mba.catalog.accounts.save(zai)
        XCTAssertEqual(mba.events.count, 1, "a save with no change writes nothing")

        var again = try XCTUnwrap(mba.catalog.accounts.account("claude:zai"))
        again.region = "eu"
        again.baseUrl = "https://api.z.ai/api/other"
        try mba.catalog.accounts.save(again, by: EventActor(type: .agent, name: "claude/s1", via: "cli"))
        XCTAssertEqual(mba.events[1].1["action"], .string("saved"))
        XCTAssertEqual(mba.events[1].1["fields"], .array([.string("baseUrl"), .string("region")]))
        XCTAssertEqual(mba.actors[1].type, .agent)
    }

    func testABadAccountDoesNotSave() throws {
        let mba = try rig.app("mba")
        var bad = zai
        bad.secretKey = nil
        XCTAssertThrowsError(try mba.catalog.accounts.save(bad)) { XCTAssertEqual($0 as? CatalogError, .account([.noSecretKey])) }
        bad = btd
        bad.id = "btd"
        XCTAssertThrowsError(try mba.catalog.accounts.save(bad))
        XCTAssertTrue(mba.catalog.accounts.accounts.isEmpty)
        XCTAssertTrue(mba.events.isEmpty)
    }

    func testRemoveInUse() throws {
        let mba = try rig.app("mba")
        try mba.catalog.accounts.save(zai)
        try mba.catalog.save(AgentDef(name: "glm", cli: "claude", account: "claude:zai"), scope: .shared)
        XCTAssertEqual(mba.catalog.accounts.agents(of: "claude:zai"), ["glm"])
        XCTAssertThrowsError(try mba.catalog.accounts.remove("claude:zai")) {
            XCTAssertEqual($0 as? CatalogError, .accountInUse(id: "claude:zai", agents: ["glm"]))
            XCTAssertEqual($0.localizedDescription, "claude:zai is in use by glm. Change these agents first.")
        }
        XCTAssertNotNil(mba.catalog.accounts.account("claude:zai"))

        mba.catalog.remove("glm", scope: .shared)
        try mba.catalog.accounts.remove("claude:zai")
        XCTAssertEqual(mba.kinds.last, .accountRemoved)
        XCTAssertEqual(mba.events.last?.1, ["account": .string("claude:zai")])
        XCTAssertTrue(mba.catalog.accounts.accounts.isEmpty)
        XCTAssertThrowsError(try mba.catalog.accounts.remove("claude:zai")) { XCTAssertEqual($0 as? CatalogError, .missingAccount("claude:zai")) }
    }
}
