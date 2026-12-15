import XCTest
import OverSireCore
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

/// Shared agents on the home daemon (OVERSIRE-937), agents of one Mac, the env of a start and the secrets on home (OVERSIRE-399).
@MainActor
final class AgentCatalogTests: XCTestCase {
    private var rig = CatalogRig()
    private typealias App = CatalogRig.App
    private let at = CatalogRig.at

    override func setUp() async throws {
        rig = CatalogRig()
        RuntimeConfig.shared = SharedAgents()
    }

    override func tearDown() async throws {
        RuntimeConfig.shared = SharedAgents()
        rig.cleanUp()
    }

    private func app(_ name: String, cache: Bool = false) throws -> App { try rig.app(name, cache: cache) }

    private func sync(_ from: App, _ to: App, until: @escaping () -> Bool) async throws { try await rig.sync(from, to, until: until) }

    private let maxDef = AgentDef(name: "claude-max", cli: "claude", model: "claude-opus-5-5", effort: "max",
                                  env: [EnvVar(key: "PLANE_ITEM", value: "{KEY}"), EnvVar(key: "PLANE_API_TOKEN", secret: true)])

    // MARK: Home

    func testASharedAgentReachesTheOtherMac() async throws {
        let mba = try app("mba"), mini = try app("mini")
        try await mba.catalog.save(maxDef, scope: .shared)
        XCTAssertTrue(mba.events.isEmpty, "home writes the event of a shared change")
        XCTAssertEqual(rig.rows.map(\.1), ["Agent claude-max created (shared)"])
        XCTAssertEqual(rig.daemon.agentDefs?.map(\.name), ["claude-max"])

        try await sync(mba, mini) { mini.catalog.shared.count == 1 }
        let got = try XCTUnwrap(mini.catalog.shared.first)
        XCTAssertEqual(got.def.model, "claude-opus-5-5")
        XCTAssertEqual(got.def.updatedBy, "app", "home stamps the record")
        XCTAssertEqual(got.def.updatedAt, at)
        XCTAssertNil(got.def.env[1].value, "a secret row has no value on home")
        XCTAssertTrue(mini.cfg.agents.contains("claude-max"), "the start menus list a shared agent")
        XCTAssertEqual(mini.cfg.profile("claude-max").model, "claude-opus-5-5")
        XCTAssertEqual(mini.catalog.status, .ok)
    }

    func testASaveWithNoChangeWritesNothing() async throws {
        let mba = try app("mba")
        try await mba.catalog.save(maxDef, scope: .shared)
        try await mba.catalog.save(maxDef, scope: .shared)
        XCTAssertEqual(rig.daemon.requests.filter { $0.httpMethod == "PUT" }.count, 1)
    }

    func testTheWriteCarriesTheActor() async throws {
        let mba = try app("mba")
        try await mba.catalog.save(maxDef, scope: .shared)
        let agent = EventActor(type: .agent, name: "claude/s1")
        var d = maxDef
        d.model = "claude-sonnet-5-5"
        try await mba.catalog.save(d, scope: .shared, by: agent)
        let puts = rig.daemon.requests.filter { $0.httpMethod == "PUT" }
        XCTAssertNil(puts[0].value(forHTTPHeaderField: DaemonClient.agentHeader), "a person sends no agent header")
        XCTAssertEqual(puts[1].value(forHTTPHeaderField: DaemonClient.agentHeader), "claude/s1")
        XCTAssertEqual(rig.rows.map(\.2), [.human, .agent])

        let e = await thrown { try await mba.catalog.remove("claude-max", scope: .shared, by: agent) }
        XCTAssertEqual(e?.localizedDescription, "Only a person removes an agent.")
        XCTAssertNotNil(mba.catalog.sharedDef("claude-max"), "a refused remove keeps the agent")
    }

    func testAStaleSaveReadsAgain() async throws {
        let mba = try app("mba"), mini = try app("mini")
        try await mba.catalog.save(maxDef, scope: .shared)
        try await sync(mba, mini) { mini.catalog.shared.count == 1 }
        rig.daemon.now = { CatalogRig.at.addingTimeInterval(60) }
        var a = maxDef
        a.effort = "high"
        try await mba.catalog.save(a, scope: .shared)

        var b = maxDef
        b.model = "claude-haiku-5"
        let e = await thrown { try await mini.catalog.save(b, scope: .shared) }
        XCTAssertEqual(e?.localizedDescription, "The agent claude-max changed after you read it. Read it again. OverSire has the new copy now. Save once more.")
        XCTAssertEqual(mini.catalog.sharedDef("claude-max")?.effort, "high", "the catalog has the copy of home")
    }

    func testOfflineKeepsTheCacheAndTheCacheLoadsAtStart() async throws {
        let mba = try app("mba", cache: true)
        try await mba.catalog.save(maxDef, scope: .shared)
        await mba.catalog.load()
        XCTAssertEqual(mba.catalog.status, .ok)

        mba.online = false
        await mba.catalog.load()
        XCTAssertEqual(mba.catalog.status, .offline("mini"))
        XCTAssertEqual(mba.catalog.shared.map(\.name), ["claude-max"], "a failed read keeps the last records")
        XCTAssertEqual(mba.catalog.status.text, "The home daemon on mini does not answer. Try again when mini is online.")
        let e = await thrown { try await mba.catalog.save(AgentDef(name: "x", cli: "claude"), scope: .shared) }
        XCTAssertEqual(e?.localizedDescription, "The home daemon on mini does not answer. Try again when mini is online.")

        RuntimeConfig.shared = SharedAgents()
        let again = try app("mba", cache: true)
        again.online = false
        XCTAssertEqual(again.catalog.shared.map(\.name), ["claude-max"], "the cache gives the list at start")
        XCTAssertEqual(again.catalog.readAt, at)
        XCTAssertNotNil(RuntimeConfig.shared.defs["claude-max"], "the starts see the cached agent")
    }

    func testAnEventReadsAgain() async throws {
        let mba = try app("mba"), mini = try app("mini")
        await mini.catalog.load()
        try await mba.catalog.save(maxDef, scope: .shared)
        let changed = expectation(forNotification: AgentCatalog.changed, object: mini.catalog)
        mini.catalog.received(try XCTUnwrap(rig.daemon.rows.last))
        await fulfillment(of: [changed], timeout: 2)
        XCTAssertEqual(mini.catalog.shared.map(\.name), ["claude-max"])
    }

    func testTheEnvForAllAgentsGoesHome() async throws {
        let mba = try app("mba"), mini = try app("mini")
        try await mba.catalog.saveAllEnv([EnvVar(key: "GIT_AUTHOR_NAME", value: "Ada")])
        XCTAssertTrue(rig.daemon.requests.contains { $0.httpMethod == "PUT" && $0.url?.path == "/v1/agents/*" })
        try await sync(mba, mini) { mini.catalog.allEnv.map(\.key) == ["GIT_AUTHOR_NAME"] }
        XCTAssertTrue(mini.catalog.shared.isEmpty, "the env for all agents is not an agent")
    }

    func testNoHomeIsAClearErrorForAShare() async throws {
        let mba = try app("mba")
        mba.online = false
        try await mba.catalog.save(maxDef, scope: .local)
        let e = await thrown { try await mba.catalog.share("claude-max") }
        XCTAssertEqual(e?.localizedDescription, "The home daemon on mini does not answer. Try again when mini is online.")
        XCTAssertTrue(mba.cfg.isLocal("claude-max"), "a failed share keeps the local agent")
    }

    // MARK: Local and shared

    func testTheLocalAgentWinsOnThisMac() async throws {
        let mba = try app("mba")
        try await mba.catalog.save(maxDef, scope: .shared)
        var mine = maxDef
        mine.model = "claude-sonnet-5-5"
        mine.env = []
        try await mba.catalog.save(mine, scope: .local)
        XCTAssertEqual(mba.events.last?.1["scope"], .string("local"), "the app writes the event of a local change")

        XCTAssertEqual(mba.catalog.shared.map(\.shadowed), [true])
        XCTAssertEqual(mba.catalog.local.map(\.name), ["claude-max"])
        let l = mba.cfg.launch("claude-max", name: "ENG-4", key: "ENG-4", title: "t", device: "app-1")
        XCTAssertEqual(l.model, "claude-sonnet-5-5")
        XCTAssertTrue(l.env.isEmpty, "the env of the shared agent does not apply")
        XCTAssertTrue(l.envSecrets.isEmpty)
    }

    func testABadEnvDoesNotSave() async throws {
        let mba = try app("mba")
        var d = maxDef
        d.env = [EnvVar(key: "OVERSIRE_SESSION", value: "x")]
        let e = await thrown { try await mba.catalog.save(d, scope: .shared) }
        XCTAssertEqual(e as? CatalogError, .env([.reserved("OVERSIRE_SESSION")]))
        XCTAssertTrue(mba.catalog.shared.isEmpty)
        XCTAssertTrue(rig.daemon.requests.isEmpty, "a refused save does not call home")
    }

    func testShareAndKeepLocalMoveTheAgent() async throws {
        let mba = try app("mba")
        try await mba.catalog.save(maxDef, scope: .local)
        XCTAssertTrue(mba.cfg.isLocal("claude-max"))

        let again = try await mba.catalog.share("claude-max")
        XCTAssertEqual(again, ["PLANE_API_TOKEN"], "a secret value stays under the scope of this Mac")
        XCTAssertFalse(mba.cfg.isLocal("claude-max"))
        XCTAssertEqual(mba.catalog.shared.map(\.name), ["claude-max"])
        XCTAssertEqual(rig.daemon.agentDefs?.map(\.name), ["claude-max"])

        try await mba.catalog.keepLocal("claude-max")
        XCTAssertTrue(mba.catalog.shared.isEmpty)
        XCTAssertEqual(rig.daemon.agentDefs?.map(\.name), [])
        XCTAssertEqual(mba.cfg.localDef("claude-max")?.env, maxDef.env)
        XCTAssertEqual(mba.cfg.localDef("claude-max")?.model, "claude-opus-5-5")
        XCTAssertEqual(mba.events.last?.1["action"], .string("moved"))
    }

    func testDuplicateAndRemove() async throws {
        let mba = try app("mba")
        try await mba.catalog.save(maxDef, scope: .shared)
        try await mba.catalog.duplicate("claude-max", scope: .shared, as: "claude-fast")
        XCTAssertEqual(mba.catalog.shared.map(\.name), ["claude-fast", "claude-max"])
        let e = await thrown { try await mba.catalog.duplicate("claude-max", scope: .shared, as: "claude-fast") }
        XCTAssertEqual(e as? CatalogError, .exists("claude-fast"))
        try await mba.catalog.remove("claude-fast", scope: .shared)
        XCTAssertEqual(mba.catalog.shared.map(\.name), ["claude-max"])
        XCTAssertEqual(rig.rows.last?.0, .agentRemoved)
        XCTAssertEqual(rig.rows.last?.1, "Agent claude-fast removed (shared)")
    }

    func testTheShareOffer() async throws {
        let mba = try app("mba")
        mba.cfg.setProfile("claude", AgentProfile(cli: "claude"))
        XCTAssertFalse(mba.catalog.needsShareOffer, "a built-in CLI at its defaults is not an offer")
        mba.cfg.add("pi-fast", cli: "pi")
        XCTAssertTrue(mba.catalog.needsShareOffer)
        _ = try await mba.catalog.share(mba.catalog.offerNames)
        XCTAssertEqual(mba.catalog.shared.map(\.name), ["pi-fast"])
        XCTAssertFalse(mba.catalog.needsShareOffer)
        XCTAssertTrue(mba.cfg.shareOfferClosed)
    }

    // MARK: Launch

    func testALaunchHasTheMergedEnvAndTheSecretRefs() async throws {
        let mba = try app("mba")
        try await mba.catalog.saveAllEnv([EnvVar(key: "GIT_AUTHOR_NAME", value: "Ada"), EnvVar(key: "PLANE_ITEM", value: "all"),
                                          EnvVar(key: "GH_TOKEN", secret: true)])
        try await mba.catalog.save(maxDef, scope: .shared)
        XCTAssertEqual(mba.catalog.shared.map(\.name), ["claude-max"], "the env for all agents is not an agent")

        let l = mba.cfg.launch("claude-max", name: "ENG-4", key: "ENG-4", title: "Fix it", device: "app-1")
        XCTAssertEqual(l.env, ["GIT_AUTHOR_NAME": "Ada", "PLANE_ITEM": "ENG-4"])
        XCTAssertEqual(l.envSecrets, ["PLANE_API_TOKEN": AgentSecretRef(agent: "claude-max", scope: "shared"),
                                      "GH_TOKEN": AgentSecretRef(agent: "*", scope: "shared")])
        var req = LaunchRequest(repo: "/r", agent: .claude, prompt: "p")
        req.apply(l)
        XCTAssertEqual(req.env?["PLANE_ITEM"], "ENG-4")
        XCTAssertEqual(req.envSecrets?.count, 2)

        let spec = l.spec(command: "claude")
        XCTAssertEqual(spec.env, l.env)
        XCTAssertEqual(spec.envSecrets, l.envSecrets)
    }

    func testALocalAgentKeepsItsSecretsUnderTheDevice() async throws {
        let mba = try app("mba")
        try await mba.catalog.save(maxDef, scope: .local)
        let l = mba.cfg.launch("claude-max", name: "ENG-4", key: "ENG-4", title: "t", device: "app-1")
        XCTAssertEqual(l.envSecrets["PLANE_API_TOKEN"], AgentSecretRef(agent: "claude-max", scope: "app-1"))
    }

    func testAnAgentWithNoEnvSendsNone() {
        let l = RuntimeConfig().launch("claude", name: "ENG-4", key: "ENG-4", title: "t", device: "app-1")
        var req = LaunchRequest(repo: "/r", agent: .claude, prompt: "p")
        req.apply(l)
        XCTAssertNil(req.env)
        XCTAssertNil(req.envSecrets)
        XCTAssertFalse(l.hasEnv)
    }

    func testRunsOnRefusesOtherMachines() async throws {
        let mba = try app("mba")
        var d = maxDef
        d.runsOn = ["mini"]
        try await mba.catalog.save(d, scope: .shared)
        let l = mba.cfg.launch("claude-max", name: "ENG-4", key: "ENG-4", title: "t", device: "app-1")
        XCTAssertNil(l.refusal(on: "mini"))
        XCTAssertEqual(l.refusal(on: "mba"), "claude-max runs only on mini. Run sessions on is mba.")
        XCTAssertNil(l.withoutEnv.refusal(on: "mini"))
        XCTAssertFalse(l.withoutEnv.hasEnv)
        XCTAssertEqual(mba.cfg.refusal("claude-max", on: "mba"), "claude-max runs only on mini. Run sessions on is mba.")
        mba.cfg.add("pi-fast", cli: "pi")
        mba.cfg.runsOn["pi-fast"] = ["mba"]
        XCTAssertNil(mba.cfg.refusal("pi-fast", on: "mba"))
        XCTAssertNotNil(mba.cfg.refusal("pi-fast", on: "mini"))
    }

    func testShareSomeNames() async throws {
        let mba = try app("mba")
        try await mba.catalog.save(maxDef, scope: .local)
        mba.cfg.add("pi-fast", cli: "pi")
        let again = try await mba.catalog.share(["claude-max"])
        XCTAssertEqual(again, ["claude-max": ["PLANE_API_TOKEN"]])
        XCTAssertEqual(mba.catalog.shared.map(\.name), ["claude-max"])
        XCTAssertTrue(mba.cfg.isLocal("pi-fast"), "an agent that was not picked stays on this Mac")
        XCTAssertFalse(mba.catalog.needsShareOffer, "a pick closes the offer")
    }

    func testTheSharedCommandIsUsed() async throws {
        let mba = try app("mba")
        try await mba.catalog.save(AgentDef(name: "pi-fast", cli: "pi", command: "pi --fast -n {name}"), scope: .shared)
        let l = mba.cfg.launch("pi-fast", name: "ENG-4", key: "ENG-4", title: "t", device: "app-1")
        XCTAssertEqual(l.cli, "pi")
        XCTAssertEqual(l.command, "pi --fast -n ENG-4")
    }

    // MARK: Accounts, mode and flags (OVERSIRE-887)

    private let zai = AgentAccountDef(id: "claude:zai", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN",
                                      models: ["default": "glm-4.6"], env: [EnvVar(key: "API_TIMEOUT_MS", value: "3000000")])
    private let glm = AgentDef(name: "glm", cli: "claude", account: "claude:zai", model: "glm-4.6", mode: .skip, flags: ["--verbose"])

    func testSaveKeepsAccountModeFlags() async throws {
        let mba = try app("mba"), mini = try app("mini")
        try await mba.catalog.accounts.save(zai)
        try await mba.catalog.save(glm, scope: .shared)
        XCTAssertEqual(rig.rows.map(\.0), [.accountChanged, .agentChanged])

        try await sync(mba, mini) { mini.catalog.shared.count == 1 && mini.catalog.accounts.accounts.count == 1 }
        let got = try XCTUnwrap(mini.catalog.shared.first).def
        XCTAssertEqual([got.account, got.mode?.rawValue, got.flags?.first], ["claude:zai", "skip", "--verbose"])
        let l = mini.cfg.launch("glm", name: "ENG-4", key: "ENG-4", title: "t", device: "app-1")
        XCTAssertEqual(l.command, "claude -n ENG-4 --dangerously-skip-permissions --verbose")
        XCTAssertEqual(l.definedAccount, "claude:zai")
        XCTAssertEqual(l.mode, "skip")
        XCTAssertEqual(l.model, "glm-4.6")
    }

    func testSaveRefusesABadAccountOrFlag() async throws {
        let mba = try app("mba")
        try await mba.catalog.accounts.save(zai)
        func refuses(_ d: AgentDef, _ want: CatalogError, scope: CatalogAgent.Scope = .shared, line: UInt = #line) async {
            let e = await thrown({ try await mba.catalog.save(d, scope: scope) }, line: line)
            XCTAssertEqual(e as? CatalogError, want, line: line)
        }
        await refuses(AgentDef(name: "a", cli: "claude", account: "claude:none"), .noAccount("claude:none"))
        await refuses(AgentDef(name: "a", cli: "codex", account: "claude:zai"), .accountHarness(account: "claude:zai", harness: "codex"))
        await refuses(AgentDef(name: "a", cli: "claude", account: "claude:zai", env: [EnvVar(key: "ANTHROPIC_BASE_URL", value: "x")]),
                      .accountKey(key: "ANTHROPIC_BASE_URL", account: "claude:zai"))
        await refuses(AgentDef(name: "a", cli: "claude", flags: ["--x; rm"]), .flags(["The flag --x; rm has the shell operator ;."]))
        await refuses(AgentDef(name: "a", cli: "claude", mode: "later"), .mode("later"))
        await refuses(AgentDef(name: "a", cli: "claude", account: "claude:zai"), .localFields, scope: .local)
        XCTAssertEqual(rig.rows.map(\.0), [.accountChanged], "no refused agent reached home")
        try await mba.catalog.save(AgentDef(name: "a", cli: "claude", flags: []), scope: .shared)
        XCTAssertNil(mba.catalog.shared.first?.def.flags, "an empty list is no list")
    }

    func testOldHomeRefusesNewFields() async throws {
        let mba = try app("mba")
        try await mba.catalog.accounts.save(zai)
        try await mba.catalog.save(glm, scope: .shared)
        mba.home = .old("mini")
        let e = await thrown {
            try await mba.catalog.accounts.save(AgentAccountDef(id: "claude:btd", harness: "claude", provider: .anthropic, login: .oauth,
                                                                secretKey: "CLAUDE_CODE_OAUTH_TOKEN"))
        }
        XCTAssertEqual(e?.localizedDescription, "Update the daemon on mini.")
        var changed = glm
        changed.mode = .plan
        let e2 = await thrown { try await mba.catalog.save(changed, scope: .shared) }
        XCTAssertEqual(e2 as? CatalogError, .oldHome("mini"))
        XCTAssertEqual(mba.catalog.shared.first?.def.mode, .skip)

        changed = glm
        changed.model = "glm-5"
        try await mba.catalog.save(changed, scope: .shared)
        try await mba.catalog.save(AgentDef(name: "plain", cli: "codex", model: "gpt-5.5"), scope: .shared)

        mba.home = .unknown
        let e3 = await thrown { try await mba.catalog.save(AgentDef(name: "x", cli: "claude", mode: .plan), scope: .shared) }
        XCTAssertEqual(e3 as? CatalogError, .homeUnknown)
    }

    func testAnOldHomeWithNoRoutes() async throws {
        let mba = try app("mba")
        rig.daemon.agentDefs = nil
        await mba.catalog.load()
        XCTAssertEqual(mba.catalog.status, .oldHome("mini"))
        let e = await thrown { try await mba.catalog.save(AgentDef(name: "plain", cli: "codex"), scope: .shared) }
        XCTAssertEqual(e?.localizedDescription, "Update the daemon on mini.")
    }

    func testRemoveGoesHome() async throws {
        let mba = try app("mba")
        try await mba.catalog.accounts.save(zai)
        try await mba.catalog.save(glm, scope: .shared)
        try await mba.catalog.remove("glm", scope: .shared, by: EventActor(type: .human, name: "ada", via: "cli"))
        XCTAssertEqual(rig.rows.last?.0, .agentRemoved)
        XCTAssertEqual(rig.rows.last?.1, "Agent glm removed (shared)")
        XCTAssertTrue(mba.catalog.shared.isEmpty)
        XCTAssertEqual(rig.daemon.agentDefs?.map(\.name), [])
    }

    func testTheStampOfAWriteIsTheReadStamp() {
        let read = Date(timeIntervalSince1970: 1_793_650_000.714522)
        XCTAssertEqual(AgentCatalog.stamp(read), Date(timeIntervalSince1970: 1_793_650_001), "a stamp with fractions rounds up, so home does not refuse it")
        XCTAssertEqual(AgentCatalog.stamp(at), at)
    }

    // MARK: Secrets

    func testSecretsGoToHomeAndNeverComeBack() async throws {
        let home = FakeDaemon(machine: "mini")
        let client = DaemonClient(base: URL(string: "http://mini:7690")!, token: nil, http: home)
        let s = AgentSecrets(device: "app-1") { .success(("mini", client)) }
        try await s.set("claude-max", scope: .shared, key: "PLANE_API_TOKEN", value: "line1\n\"q\" $X")
        try await s.set("mine", scope: .local, key: "T", value: "v")
        XCTAssertEqual(home.secrets["shared/claude-max/PLANE_API_TOKEN"], "line1\n\"q\" $X")
        XCTAssertEqual(home.secrets["app-1/mine/T"], "v")

        let list = try await s.list()
        XCTAssertEqual(list.machine, "mini")
        XCTAssertEqual(list.keys.map(\.key), ["T", "PLANE_API_TOKEN"])
        try await s.remove("mine", scope: .local, key: "T")
        XCTAssertNil(home.secrets["app-1/mine/T"])
        XCTAssertFalse(home.requests.contains { $0.url?.absoluteString.contains("line1") ?? false }, "the value is not in the URL")
    }

    func testNoHomeIsAClearError() async {
        let s = AgentSecrets(device: "app-1") { .failure(.homeOffline("mini")) }
        do {
            try await s.set("a", scope: .shared, key: "K", value: "v")
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "The home daemon on mini does not answer. Try again when mini is online.")
        }
    }
}
