import XCTest
import OverSireCore
@testable import OverSireApp

/// The cards and the editor of Settings › Agents › Accounts (OVERSIRE-888).
@MainActor
final class AccountsTabTests: XCTestCase {
    private var rig = CatalogRig()

    override func setUp() async throws {
        rig = CatalogRig()
        RuntimeConfig.shared = SharedAgents()
        AccountDraft.current = nil
    }

    override func tearDown() async throws {
        RuntimeConfig.shared = SharedAgents()
        AccountDraft.current = nil
        rig.cleanUp()
    }

    private let me = AgentAccountDef(id: "claude:personal", harness: "claude", provider: .anthropic, login: .subscription)
    private let zai = AgentAccountDef(id: "claude:zai", label: "Z.ai", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN",
                                      baseUrl: "https://api.z.ai/api/anthropic", models: ["opus": "GLM-5.3", "haiku": "GLM-5.3-Air"],
                                      env: [EnvVar(key: "API_TIMEOUT_MS", value: "3000000")], importedFrom: "claudez")

    private func observed(_ id: String, defined: String?, plan: String? = nil, level: AgentLimitLevel = .ok) -> AgentAccount {
        AgentAccount(id: AgentAccountID(rawValue: id), harness: "claude", login: .subscription, plan: plan, origins: [.login(machine: "mbp", home: "user")],
                     machines: ["mbp"], limits: AgentLimits(rejected: false, windows: [AgentLimitWindow(key: .weekly, minutes: 10080, usedPercent: 72, level: level)]),
                     level: level, readAt: Date(), source: .probe, defined: defined)
    }

    func testCardsWithLink() {
        let agents = [CatalogAgent(scope: .shared, def: AgentDef(name: "claude", cli: "claude", account: "claude:personal"))]
        let m = AccountsModel(.init(accounts: [me], agents: agents, observed: [observed("acc-1", defined: "claude:personal", plan: "Max 5x", level: .warn)]))
        let card = m.cards[0]
        XCTAssertEqual(card.kind, .defined(id: "claude:personal"))
        XCTAssertEqual(card.title, "Claude · Personal")
        XCTAssertEqual(card.chip, "Claude Code")
        XCTAssertEqual(card.lines.first { $0.key == "Agents" }?.value, "claude")
        XCTAssertEqual(card.lines.first { $0.key == "Calls go to" }?.value, "Anthropic")
        let limits = card.lines.first { $0.key == "Limits" }
        XCTAssertEqual(limits?.value.contains("Max 5x"), true)
        XCTAssertEqual(limits?.warn, true, "a warn level has a mark and the warn color")
        XCTAssertEqual(m.cards.count, 1, "a linked observed account has no card of its own")
    }

    func testUnlinkedObserved() {
        let m = AccountsModel(.init(accounts: [], agents: [], observed: [observed("acc-9", defined: nil, plan: "Pro")]))
        XCTAssertEqual(m.cards.count, 1)
        XCTAssertEqual(m.cards[0].kind, .observed(id: "acc-9"))
        XCTAssertEqual(m.cards[0].badge, "Seen on mbp, not defined")
        XCTAssertEqual(m.cards[0].title, "Claude · Pro")
    }

    func testPendingImportCards() {
        let script = ImportScript(script: "claudez", path: "~/bin/claudez", account: "claude:zai-2", provider: .zai, login: .apiKey,
                                  secretKey: "ANTHROPIC_AUTH_TOKEN", baseUrl: "https://api.z.ai/api/anthropic", models: ["opus": "GLM-5.3"], agent: "glm")
        let m = AccountsModel(.init(accounts: [me], agents: [], plan: [script]))
        let card = m.cards[1]
        XCTAssertEqual(card.kind, .pending(script: "claudez"))
        XCTAssertEqual(card.title, "Z.ai · 2")
        XCTAssertEqual(card.badge, "⚠ import")
        XCTAssertEqual(card.lines.first { $0.key == "Login" }?.value, "API key · now in claudez script")
        XCTAssertEqual(card.lines.first { $0.key == "Calls go to" }?.value, "api.z.ai/api/anthropic")
        XCTAssertEqual(card.lines.first { $0.key == "Agents" }?.value, "glm (after import)")
    }

    func testPreviewHidesSecret() {
        let rows = zai.envPreview()
        let token = rows.first { $0.key == "ANTHROPIC_AUTH_TOKEN" }
        XCTAssertNotNil(token)
        XCTAssertNil(token?.value, "the preview holds no secret value")
        XCTAssertEqual(rows.first { $0.key == "ANTHROPIC_BASE_URL" }?.value, "https://api.z.ai/api/anthropic")
        XCTAssertEqual(rows.first { $0.key == "ANTHROPIC_DEFAULT_OPUS_MODEL" }?.value, "GLM-5.3")
        XCTAssertEqual(rows.first { $0.key == "API_TIMEOUT_MS" }?.value, "3000000")
        let card = AccountsModel(.init(accounts: [zai], agents: [], keys: [])).cards[0]
        XCTAssertEqual(card.lines.first { $0.key == "Login" }?.value, "API key · ▲ no value on home")
        XCTAssertEqual(card.lines.first { $0.key == "Login" }?.warn, true)
    }

    func testCardShowsSetDayNotTheValue() {
        let key = AgentSecretKey(scope: AgentSecrets.accountScope, agent: "claude:zai", key: "ANTHROPIC_AUTH_TOKEN", setAt: Date(timeIntervalSince1970: 1_797_000_000))
        let card = AccountsModel(.init(accounts: [zai], agents: [], keys: [key])).cards[0]
        let login = card.lines.first { $0.key == "Login" }?.value ?? ""
        XCTAssertTrue(login.hasPrefix("API key · on home, set "), login)
    }

    func testPresetFillsURL() async throws {
        let app = try rig.app("mbp")
        var a = AgentAccountDef(id: "claude:z", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN")
        a.baseUrl = nil
        try await app.catalog.accounts.save(a)
        XCTAssertEqual(app.catalog.accounts.account("claude:z")?.baseUrl, "https://api.z.ai/api/anthropic")
        XCTAssertEqual(AgentProvider.presets[.openrouter]?.baseUrl, "https://openrouter.ai/api")
        XCTAssertEqual(AgentText.provider(.zai, harness: "claude"), "Z.ai (Anthropic format)")
        XCTAssertEqual(AgentText.provider(.anthropic, harness: "claude"), "Anthropic")
    }

    func testDefaultSecretKeys() {
        XCTAssertEqual(AgentText.secretKey(harness: "claude", login: .oauth, provider: .anthropic), "CLAUDE_CODE_OAUTH_TOKEN")
        XCTAssertEqual(AgentText.secretKey(harness: "claude", login: .apiKey, provider: .anthropic), "ANTHROPIC_API_KEY")
        XCTAssertEqual(AgentText.secretKey(harness: "claude", login: .apiKey, provider: .zai), "ANTHROPIC_AUTH_TOKEN")
        XCTAssertEqual(AgentText.secretKey(harness: "codex", login: .apiKey, provider: .openai), "OPENAI_API_KEY")
        XCTAssertNil(AgentText.secretKey(harness: "claude", login: .subscription, provider: .anthropic))
    }

    func testAccountIDFromName() {
        XCTAssertEqual(AgentText.accountID(harness: "claude", name: "BTD"), "claude:btd")
        XCTAssertEqual(AgentText.accountID(harness: "claude", name: "My Team Key"), "claude:my-team-key")
        XCTAssertNil(AgentText.accountID(harness: "claude", name: "  "))
    }

    func testCheckLoginResult() {
        let plan = AgentAccount(id: "acc", harness: "claude", login: .subscription, plan: "Max 5x", origins: [], machines: ["mbp"], level: .ok,
                                readAt: Date(), source: .probe)
        let ok = AgentAccountCheck(account: "claude:personal", machine: "mbp", ok: true, observed: plan, at: Date())
        XCTAssertEqual(AgentText.checkLine(ok).text, "The login works on mbp. Plan: Max 5x.")
        XCTAssertTrue(AgentText.checkLine(ok).ok)
        let bad = AgentAccountCheck(account: "claude:zai", machine: "mbp", ok: false, error: AgentAccountError(code: .failed, message: "401 invalid key"), at: Date())
        XCTAssertEqual(AgentText.checkLine(bad).text, "The login does not work on mbp: 401 invalid key.")
        XCTAssertFalse(AgentText.checkLine(bad).ok)
    }

    func testRemoveIsBlockedWhileAnAgentUsesTheAccount() async throws {
        let app = try rig.app("mbp")
        try await app.catalog.accounts.save(me)
        try await app.catalog.save(AgentDef(name: "claude", cli: "claude", account: "claude:personal"), scope: .shared)
        let e = await thrown { try await app.catalog.accounts.remove("claude:personal") }
        XCTAssertNotNil(e)
        XCTAssertEqual(app.catalog.accounts.agents(of: "claude:personal"), ["claude"])
    }
}
