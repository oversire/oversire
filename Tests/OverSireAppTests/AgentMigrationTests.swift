import XCTest
import OverSireCore
@testable import OverSireApp

/// The local agents move to the home daemon (OVERSIRE-887, OVERSIRE-1282).
@MainActor
final class AgentMigrationTests: XCTestCase {
    private var rig = CatalogRig()

    override func setUp() async throws {
        rig = CatalogRig()
        RuntimeConfig.shared = SharedAgents()
    }

    override func tearDown() async throws {
        RuntimeConfig.shared = SharedAgents()
        rig.cleanUp()
    }

    /// The runtime of config.json on the Mac of the user (2026-12-14).
    private func userConfig() throws -> RuntimeConfig {
        try JSONDecoder().decode(RuntimeConfig.self, from: Data("""
        {"agent":"claude","commands":{
          "claude":"claude -n {name} --dangerously-skip-permissions",
          "claude-btd":"claude-btd -n {name} --dangerously-skip-permissions",
          "claude-max":"claude -n {name} --dangerously-skip-permissions",
          "clause-sonnet":"claude -n {name} --model sonnet --dangerously-skip-permissions",
          "intake":"claude -n {name} --permission-mode plan --dangerously-skip-permissions"},
         "profiles":{"claude-btd":{"cli":"claude","effort":"","model":""},
                     "claude-max":{"cli":"claude","effort":"max","model":"opus"},
                     "clause-sonnet":{"cli":"claude","effort":"high","model":""}}}
        """.utf8))
    }

    private let btd = AgentAccountDef(id: "claude:btd", harness: "claude", provider: .anthropic, login: .oauth,
                                      secretKey: "CLAUDE_CODE_OAUTH_TOKEN", importedFrom: "claude-btd")

    private func agent(_ p: AgentMigration.Plan, _ name: String) throws -> AgentDef { try XCTUnwrap(p.agents.first { $0.name == name }, name) }

    func testUserSetup() throws {
        let plan = AgentMigration.plan(try userConfig(), shared: [], accounts: [btd], machine: "mbp")
        XCTAssertEqual(plan.agents.map(\.name), ["claude", "claude-btd", "claude-max", "clause-sonnet", "intake"])
        XCTAssertEqual(plan.accounts.map(\.id), ["claude:personal"])
        XCTAssertEqual(plan.accounts[0].login, .subscription)
        XCTAssertEqual(plan.accounts[0].provider, .anthropic)
        XCTAssertNil(plan.accounts[0].secretKey)
        XCTAssertTrue(plan.kept.isEmpty)

        let rows: [[String?]] = plan.agents.map { [$0.name, $0.cli, $0.account, $0.model, $0.effort, $0.mode?.rawValue, $0.flags?.joined(separator: " "), $0.command, $0.runsOn?.joined()] }
        XCTAssertEqual(rows, [
            ["claude", "claude", "claude:personal", nil, nil, "skip", nil, nil, "mbp"],
            ["claude-btd", "claude", "claude:btd", nil, nil, "skip", nil, nil, "mbp"],
            ["claude-max", "claude", "claude:personal", "opus", "max", "skip", nil, nil, "mbp"],
            ["clause-sonnet", "claude", "claude:personal", "sonnet", "high", "skip", nil, nil, "mbp"],
            ["intake", "claude", "claude:personal", nil, nil, "plan", "--dangerously-skip-permissions", nil, "mbp"],
        ])
    }

    func testTheDerivedCommandKeepsTheMeaning() throws {
        let cfg = try userConfig()
        let plan = AgentMigration.plan(cfg, shared: [], accounts: [btd], machine: "mbp")
        XCTAssertEqual(AgentCommand.derived(try agent(plan, "claude")).template, "claude -n {name} --dangerously-skip-permissions")
        XCTAssertEqual(AgentCommand.derived(try agent(plan, "intake")).template,
                       "claude -n {name} --permission-mode plan --dangerously-skip-permissions")
        XCTAssertEqual(AgentCommand.derived(try agent(plan, "claude-btd")).template, "claude -n {name} --dangerously-skip-permissions",
                       "the account carries the token, so the wrapper is not in the command")
    }

    func testAnUnmappedWrapperStaysAsCommand() throws {
        let plan = AgentMigration.plan(try userConfig(), shared: [], accounts: [], machine: "mbp")
        let d = try agent(plan, "claude-btd")
        XCTAssertEqual(d.command, "claude-btd -n {name} --dangerously-skip-permissions")
        XCTAssertNil(d.account, "the wrapper holds the login")
        XCTAssertEqual(d.cli, "claude", "from the profile")
        XCTAssertEqual(plan.kept, ["claude-btd"])
    }

    func testUnreadableCommandStays() {
        let cfg = try! JSONDecoder().decode(RuntimeConfig.self, from: Data("""
        {"commands":{"a":"claude -n {name} --append-system-prompt 'be brief'","b":"claude --dangerously-skip-permissions",
                     "c":"claude -n {name} --model","d":"claude -n {name} | tee x","e":"codex -m gpt-5.5 --dangerously-bypass-approvals-and-sandbox"}}
        """.utf8))
        let plan = AgentMigration.plan(cfg, shared: [], accounts: [], machine: "mbp")
        let by = Dictionary(uniqueKeysWithValues: plan.agents.map { ($0.name, $0) })
        XCTAssertEqual(by["a"]?.command, "claude -n {name} --append-system-prompt 'be brief'")
        XCTAssertEqual(by["b"]?.command, "claude --dangerously-skip-permissions", "no `-n {name}`: the derived command would add it")
        XCTAssertEqual(by["c"]?.command, "claude -n {name} --model")
        XCTAssertEqual(by["d"]?.command, "claude -n {name} | tee x")
        XCTAssertEqual(by["a"]?.account, "claude:personal", "the program is the harness")
        XCTAssertEqual(by["e"]?.model, "gpt-5.5")
        XCTAssertEqual(by["e"]?.mode, .skip)
        XCTAssertEqual(by["e"]?.account, "codex:personal")
        XCTAssertEqual(plan.accounts.map(\.id), ["claude:personal", "codex:personal"])
        XCTAssertEqual(plan.accounts.map(\.provider), [.anthropic, .openai])
        XCTAssertEqual(plan.kept.sorted(), ["a", "b", "c", "d"])
    }

    func testAnOtherHarnessGetsNoAccount() {
        var cfg = RuntimeConfig()
        cfg.add("pi-fast", cli: "pi")
        let plan = AgentMigration.plan(cfg, shared: [], accounts: [], machine: "mbp")
        XCTAssertNil(plan.agents.first?.account)
        XCTAssertEqual(plan.agents.first?.cli, "pi")
        XCTAssertTrue(plan.accounts.isEmpty)
    }

    // OVERSIRE-1282: home has the same agent, or another agent with the name.
    func testAnAgentWithTheNameOnHome() async throws {
        let mba = try rig.app("mba")
        mba.cfg = try userConfig()
        await mba.catalog.load()
        try await mba.catalog.accounts.save(AgentAccountDef(id: "claude:personal", harness: "claude", provider: .anthropic, login: .subscription))
        var same = AgentDef(name: "claude", cli: "claude", account: "claude:personal", runsOn: ["mini"])
        same.mode = .skip
        try await mba.catalog.save(same, scope: .shared)
        var everywhere = AgentDef(name: "clause-sonnet", cli: "claude", account: "claude:personal", model: "sonnet", effort: "high")
        everywhere.mode = .skip
        try await mba.catalog.save(everywhere, scope: .shared)
        try await mba.catalog.save(AgentDef(name: "claude-max", cli: "claude", model: "claude-opus-5-5"), scope: .shared)
        let got = await mba.catalog.migrateLocal()
        XCTAssertEqual(got?.moved, ["clause-sonnet", "claude", "claude-btd", "claude-max", "intake"])
        XCTAssertNil(mba.catalog.sharedDef("clause-sonnet")?.runsOn)
        XCTAssertNil(mba.catalog.sharedDef("claude-mba"), "the same agent: only the local one goes away")
        XCTAssertEqual(mba.catalog.sharedDef("claude")?.runsOn, ["mini", "mba"], "it still starts on this Mac")
        XCTAssertEqual(mba.catalog.sharedDef("claude-max")?.model, "claude-opus-5-5", "the shared agent is not changed")
        XCTAssertEqual(mba.catalog.sharedDef("claude-max-mba")?.effort, "max")
        XCTAssertTrue(mba.catalog.local.isEmpty)
        XCTAssertEqual(mba.cfg.profile("claude-max").model, "claude-opus-5-5", "the old name means the shared agent")
        XCTAssertEqual(mba.cfg.localAgentsNote, ["Agent claude-max moved to mini as claude-max-mba. "
            + "A rule or a default with claude-max now means the shared agent claude-max. Select claude-max-mba to use the moved one."])
    }

    // A failed move stays on this Mac. The next start moves what is left. `config.json` keeps each entry.
    func testAFailedMoveAndTheNextStart() async throws {
        let mba = try rig.app("mba")
        mba.cfg = try userConfig()
        do { let r = await mba.catalog.migrateLocal(); XCTAssertNil(r, "no move before a good read of home") }
        await mba.catalog.load()
        mba.online = false
        let failed = await mba.catalog.migrateLocal()
        XCTAssertEqual(failed?.moved, [])
        XCTAssertNotNil(failed?.failed["claude-max"])
        XCTAssertTrue(mba.cfg.isLocal("claude-max"))

        mba.online = true
        let got = await mba.catalog.migrateLocal()
        XCTAssertEqual(got?.moved.count, 5)
        XCTAssertEqual(got?.accounts, ["claude:personal"])
        XCTAssertEqual(mba.cfg.localAgentsMoved, got?.moved)
        XCTAssertEqual(mba.cfg.commands.count, 5, "an older app sees the same as before")
        XCTAssertTrue(mba.cfg.localAgentsNote.isEmpty)
        XCTAssertEqual(mba.catalog.agents.map(\.name), ["claude", "claude-btd", "claude-max", "clause-sonnet", "intake"])
        XCTAssertEqual(rig.rows.map(\.0), [.accountChanged] + Array(repeating: .agentChanged, count: 5), "home writes one row for each record")
        do { let r = await mba.catalog.migrateLocal(); XCTAssertNil(r, "nothing is left") }

        let l = mba.cfg.launch("claude-max", name: "ENG-4", key: "ENG-4", title: "t", device: "app-1")
        XCTAssertEqual([l.model, l.effort, l.definedAccount], ["opus", "max", "claude:personal"])
        XCTAssertEqual(l.command, "claude -n ENG-4 --dangerously-skip-permissions")
        XCTAssertEqual(l.runsOn, ["mba"])
        XCTAssertEqual(mba.cfg.intakeCommand.template, "claude -n {name} --permission-mode plan --dangerously-skip-permissions")
    }

    func testOldHomeNoMigration() async throws {
        let mba = try rig.app("mba")
        mba.cfg = try userConfig()
        await mba.catalog.load()
        mba.home = .old("mini")
        do { let r = await mba.catalog.migrateLocal(); XCTAssertNil(r) }
        mba.home = .unknown
        do { let r = await mba.catalog.migrateLocal(); XCTAssertNil(r) }
        XCTAssertFalse(mba.cfg.agentsMigrated)
        XCTAssertEqual(mba.cfg.commands.count, 5)
        XCTAssertTrue(rig.rows.isEmpty)
    }

    func testSecretRowListedNoValueMoved() async throws {
        let mba = try rig.app("mba")
        mba.cfg.add("claude-key", cli: "claude")
        mba.cfg.env["claude-key"] = [EnvVar(key: "PLANE_API_TOKEN", secret: true), EnvVar(key: "PLANE_ITEM", value: "{KEY}")]
        mba.cfg.runsOn["claude-key"] = ["mba", "mini"]
        let plan = AgentMigration.plan(mba.cfg, shared: [], accounts: [], machine: "mba")
        XCTAssertEqual(plan.keys, ["claude-key": ["PLANE_API_TOKEN"]])

        await mba.catalog.load()
        await mba.catalog.migrateLocal()
        XCTAssertEqual(mba.cfg.localAgentsNote, ["Agent claude-key moved to mini. Give it the value of PLANE_API_TOKEN there."])
        let d = try XCTUnwrap(mba.catalog.sharedDef("claude-key"))
        XCTAssertEqual(d.env, [EnvVar(key: "PLANE_API_TOKEN", secret: true), EnvVar(key: "PLANE_ITEM", value: "{KEY}")])
        XCTAssertNil(d.env[0].value)
        XCTAssertEqual(d.runsOn, ["mba", "mini"], "a local runsOn stays")
    }

    func testParse() {
        let p = AgentMigration.parse(command: "claude -n {name} --effort=xhigh --model opus --permission-mode acceptEdits --add-dir ../x")
        XCTAssertTrue(p.readable)
        XCTAssertEqual([p.model, p.effort, p.mode?.rawValue], ["opus", "xhigh", "acceptEdits"])
        XCTAssertEqual(p.flags, ["--add-dir", "../x"])
        let w = AgentMigration.parse(command: "/usr/local/bin/claude-ocral -n {name}", wrappers: ["claude-ocral": AgentAccountDef(
            id: "claude:ocral", harness: "claude", provider: .anthropic, login: .oauth, secretKey: "CLAUDE_CODE_OAUTH_TOKEN", importedFrom: "claude-ocral")])
        XCTAssertEqual(w.account, "claude:ocral")
        XCTAssertTrue(AgentMigration.parse(command: "my-tool --x").unknownProgram)
    }
}
