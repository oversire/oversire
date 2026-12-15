import XCTest
import OverSireAssistant
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

/// The agent and account actions (OVERSIRE-887).
@MainActor
final class AgentActionsTests: XCTestCase {
    private var rig = CatalogRig()
    private var app: CatalogRig.App!
    private var home = FakeDaemon(machine: "mini")
    private var specs: [ActionSpec] = []
    private var data = TestAppData()
    private let at = CatalogRig.at

    override func setUp() async throws {
        rig = CatalogRig()
        RuntimeConfig.shared = SharedAgents()
        app = try rig.app("mini")
        home = rig.daemon
        let client = DaemonClient(base: URL(string: "http://mini:7690")!, token: nil, http: home)
        data = TestAppData()
        data.agentCatalog = app.catalog
        data.agentSecrets = AgentSecrets(device: "app-tests") { .success((machine: "mini", client: client)) }
        specs = AgentActions(link: ActionLink(data), daemon: { client }).specs
    }

    override func tearDown() async throws {
        RuntimeConfig.shared = SharedAgents()
        rig.cleanUp()
    }

    private func run(_ id: String, _ args: [String: JSONValue] = [:], as caller: ActionCaller = .user) async -> ActionResult {
        guard let spec = specs.first(where: { $0.id == id }) else { XCTFail("no action \(id)"); return .failed("none") }
        return await spec.perform(ActionArgs(.object(args), caller: caller))
    }

    private func ok(_ r: ActionResult, line: UInt = #line) -> (summary: String, data: JSONValue?) {
        guard case .ok(let s, let d, _) = r else { XCTFail("\(r)", line: line); return ("", nil) }
        return (s, d)
    }

    private let zai = AgentAccountDef(id: "claude:zai", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN",
                                      models: ["opus": "glm-4.6"])

    private func seed() async throws {
        try await app.catalog.accounts.save(zai)
        try await app.catalog.save(AgentDef(name: "glm", cli: "claude", account: "claude:zai", model: "glm-4.6", mode: .skip, flags: ["--verbose"]), scope: .shared)
        try await app.catalog.save(AgentDef(name: "scratch", cli: "claude"), scope: .local)
    }

    func testEachActionHasASpec() {
        XCTAssertEqual(specs.map(\.id), ["agent.list", "agent.get", "agent.save", "agent.remove", "agent.test", "account.list", "account.get",
                                         "account.save", "account.remove", "account.check", "account.importScan", "account.import"])
    }

    func testListAndGet() async throws {
        try await seed()
        let list = ok(await run("agent.list"))
        XCTAssertEqual(list.summary, "2 agents.")
        XCTAssertEqual(list.data?.array?.compactMap { $0["scope"]?.string }.sorted(), ["local", "shared"])

        let got = ok(await run("agent.get", ["name": .string("glm")]))
        XCTAssertEqual(got.data?["command"], .string("claude -n {name} --dangerously-skip-permissions --verbose"))
        XCTAssertEqual(got.data?["accountLabel"], .string("Claude · Zai"))
        XCTAssertEqual(got.data?["scope"], .string("shared"))

        let none = await run("agent.get", ["name": .string("nope")])
        XCTAssertEqual(none, .notAllowed("No agent nope."))
    }

    func testSaveAsAnAgent() async throws {
        try await seed()
        let r = ok(await run("agent.save", ["name": .string("glm-big"), "cli": .string("claude"), "account": .string("claude:zai"),
                                            "model": .string("glm-5"), "mode": .string("plan"), "flags": .array([.string("--verbose")]),
                                            "runsOn": .array([.string("mba"), .string("mini")])], as: .cli(agent: "claude/s1")))
        XCTAssertEqual(r.summary, "Agent glm-big created.")
        let saved = try XCTUnwrap(app.catalog.agent("glm-big", scope: .shared))
        XCTAssertEqual([saved.account, saved.model, saved.mode?.rawValue, saved.flags?.first], ["claude:zai", "glm-5", "plan", "--verbose"])
        XCTAssertEqual(saved.runsOn, ["mba", "mini"])
        XCTAssertEqual(rig.rows.last?.0, .agentChanged)
        XCTAssertEqual(rig.rows.last?.2, .agent, "home makes the agent the actor")
        XCTAssertEqual(home.requests.last { $0.httpMethod == "PUT" }?.value(forHTTPHeaderField: DaemonClient.agentHeader), "claude/s1")

        let again = ok(await run("agent.save", ["name": .string("glm-big"), "mode": .string(""), "flags": .array([])]))
        XCTAssertEqual(again.summary, "Agent glm-big saved.")
        let cleared = try XCTUnwrap(app.catalog.agent("glm-big", scope: .shared))
        XCTAssertNil(cleared.mode)
        XCTAssertNil(cleared.flags)
        XCTAssertEqual(cleared.model, "glm-5", "only the given fields change")

        let noAccount = await run("agent.save", ["name": .string("x"), "cli": .string("claude"), "account": .string("claude:none")])
        guard case .notAllowed = noAccount else { return XCTFail("\(noAccount)") }
        let noHarness = await run("agent.save", ["name": .string("x"), "cli": .string("nope")])
        XCTAssertEqual(noHarness, .notAllowed("Unknown harness nope."))
        let noName = await run("agent.save", ["name": .string("")])
        XCTAssertEqual(noName, .notAllowed("Give the name of the agent."))
        XCTAssertNil(app.catalog.agent("x", scope: .shared))
    }

    func testSaveOnAnOldHome() async throws {
        app.home = .old("mini")
        let r = await run("agent.save", ["name": .string("a"), "cli": .string("claude"), "mode": .string("plan")])
        XCTAssertEqual(r, .notAllowed("Update the daemon on mini."))
        let plain = ok(await run("agent.save", ["name": .string("a"), "cli": .string("claude"), "model": .string("opus")]))
        XCTAssertEqual(plain.summary, "Agent a created.")

        app.home = .unknown
        var asked = 0
        app.catalog.refreshHome = { [unowned self] in
            asked += 1
            app.home = .yes
        }
        _ = ok(await run("agent.save", ["name": .string("b"), "cli": .string("claude"), "mode": .string("plan")]))
        XCTAssertEqual(asked, 1)
    }

    func testRemoveAnAgent() async throws {
        try await seed()
        let r = ok(await run("agent.remove", ["name": .string("glm")]))
        XCTAssertEqual(r.summary, "Agent glm removed.")
        XCTAssertEqual(rig.rows.last?.0, .agentRemoved)
        let again = await run("agent.remove", ["name": .string("glm")])
        XCTAssertEqual(again, .notAllowed("No agent glm."))
        _ = ok(await run("agent.remove", ["name": .string("scratch"), "scope": .string("local")]))
        XCTAssertNil(app.catalog.agent("scratch", scope: .local))
    }

    func testAccountSaveGetListRemove() async throws {
        let saved = ok(await run("account.save", ["id": .string("claude:zai"), "provider": .string("zai"), "secretKey": .string("ANTHROPIC_AUTH_TOKEN"),
                                                  "models": .object(["opus": .string("glm-4.6")]), "env": .object(["API_TIMEOUT_MS": .string("3000000")])]))
        XCTAssertEqual(saved.summary, "Account claude:zai created.")
        let a = try XCTUnwrap(app.catalog.accounts.account("claude:zai"))
        XCTAssertEqual(a.login, .apiKey, "a secret key makes an api_key login")
        XCTAssertEqual(a.baseUrl, "https://api.z.ai/api/anthropic")
        XCTAssertEqual(rig.rows.last?.0, .accountChanged)

        try await DaemonClient(base: URL(string: "http://mini:7690")!, token: nil, http: home)
            .setAgentSecret(scope: "account", agent: "claude:zai", key: "ANTHROPIC_AUTH_TOKEN", value: "sk-never-shown")
        let got = ok(await run("account.get", ["id": .string("zai")]))
        let json = String(decoding: try JSONEncoder().encode(got.data), as: UTF8.self)
        XCTAssertFalse(json.contains("sk-never-shown"), "a secret shows only as a key")
        XCTAssertTrue(json.contains("ANTHROPIC_AUTH_TOKEN"))

        let s1 = ok(await run("account.list")).summary
        XCTAssertEqual(s1, "1 account.")
        let missing = await run("account.get", ["id": .string("none")])
        XCTAssertEqual(missing, .notAllowed("No account none."))
        let bad = await run("account.save", ["id": .string("zai")])
        guard case .notAllowed = bad else { return XCTFail("\(bad)") }

        try await app.catalog.save(AgentDef(name: "glm", cli: "claude", account: "claude:zai"), scope: .shared)
        let busy = await run("account.remove", ["id": .string("claude:zai")])
        guard case .notAllowed(let why) = busy else { return XCTFail("\(busy)") }
        XCTAssertTrue(why.contains("glm"), why)
        try await app.catalog.remove("glm", scope: .shared)
        let s2 = ok(await run("account.remove", ["id": .string("claude:zai")])).summary
        XCTAssertEqual(s2, "Account claude:zai removed.")
        XCTAssertEqual(rig.rows.last?.0, .accountRemoved)
        XCTAssertTrue(home.secrets.isEmpty, "the secrets of the account go too")
    }

    func testTestCheckAndImport() async throws {
        let none = await run("agent.test", ["name": .string("glm")])
        XCTAssertEqual(none, .failed("The daemon has no agent test yet. Update oversire."))

        home.agentTest = AgentTestResult(agent: "glm", account: "claude:zai", machine: "mini", ok: true, text: "ok", ms: 840)
        let s3 = ok(await run("agent.test", ["name": .string("glm"), "machine": .string("mini")])).summary
        XCTAssertEqual(s3, "Agent glm answered on mini in 840 ms.")
        XCTAssertEqual(home.body(of: "POST /v1/agents/glm/test")?["machine"] as? String, "mini")

        home.agentTest = AgentTestResult(agent: "glm", machine: "mini", ok: false, ms: 10, error: "401")
        let failed = await run("agent.test", ["name": .string("glm")])
        XCTAssertEqual(failed, .failed("Agent glm failed on mini: 401."))

        home.agentCheck = AgentAccountCheck(account: "claude:zai", machine: "mini", ok: true, at: at)
        let s4 = ok(await run("account.check", ["id": .string("claude:zai")])).summary
        XCTAssertEqual(s4, "claude:zai works on mini.")
        home.agentCheck = AgentAccountCheck(account: "claude:zai", machine: "mini", ok: false, error: AgentAccountError(code: .failed, message: "bad key"), at: at)
        let bad = await run("account.check", ["id": .string("claude:zai")])
        XCTAssertEqual(bad, .failed("claude:zai failed on mini: bad key."))

        let script = ImportScript(script: "claudez", path: "~/.local/bin/claudez", account: "claude:zai", provider: .zai, login: .apiKey,
                                  secretKey: "ANTHROPIC_AUTH_TOKEN", envKeys: ["API_TIMEOUT_MS"])
        home.agentImport = AgentAccountImportResult(plan: AgentAccountImportPlan(scripts: [script]), accounts: ["claude:zai"], agents: ["glm"],
                                                    secrets: ["account/claude:zai/ANTHROPIC_AUTH_TOKEN"])
        let s5 = ok(await run("account.importScan", ["agents": .bool(true)])).summary
        XCTAssertEqual(s5, "1 script found.")
        XCTAssertEqual(home.body(of: "POST /v1/agent-accounts/import")?["dryRun"] as? Bool, true)

        let imp = ok(await run("account.import", ["from": .array([.string("claudez")])]))
        XCTAssertEqual(imp.summary, "Imported 1 account, 1 agent and 1 secret.")
        let body = try XCTUnwrap(home.body(of: "POST /v1/agent-accounts/import"))
        XCTAssertEqual(body["dryRun"] as? Bool, false)
        XCTAssertEqual(body["from"] as? [String], ["claudez"])
    }
}
