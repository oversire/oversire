import AppKit
import OverSireCore
import OverSireTestKit
import RuntimeDaemon
import XCTest
@testable import OverSireApp

final class AgentProfileTests: XCTestCase {
    private func config(_ json: String) throws -> RuntimeConfig {
        try JSONDecoder().decode(RuntimeConfig.self, from: Data(json.utf8))
    }

    func testAnOldAgentGetsItsCLIFromTheCommand() throws {
        let r = try config(#"{"agent":"work","commands":{"work":"claude --dangerously-skip-permissions","fast":"/opt/bin/codex --full-auto","wild":"my-tool"}}"#)
        XCTAssertTrue(r.profiles.isEmpty, "the decode does not change the config")
        XCTAssertEqual(r.profile("work"), AgentProfile(cli: "claude"))
        XCTAssertEqual(r.profile("fast").cli, "codex", "a path gives its last part")
        XCTAssertNil(r.profile("wild").cli, "an unknown program is terminal only")
        XCTAssertEqual(r.profile("gemini"), AgentProfile(cli: "gemini"), "a built-in CLI is its own agent")
        XCTAssertEqual(RuntimeConfig.baseCLI("cursor-agent"), "cursor")
        let again = try JSONDecoder().decode(RuntimeConfig.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(again, r)
    }

    func testABuiltInCLIAtAutoSavesNoEntry() {
        var r = RuntimeConfig()
        r.setProfile("claude", AgentProfile(cli: "claude", model: "claude-opus-5-5", effort: "high"))
        XCTAssertEqual(r.profiles["claude"]?.effort, "high")
        r.setProfile("claude", AgentProfile(cli: "claude"))
        XCTAssertNil(r.profiles["claude"])
        r.add("claude-max", cli: "claude")
        r.setProfile("claude-max", AgentProfile(cli: "claude"))
        XCTAssertNotNil(r.profiles["claude-max"], "an added agent keeps its entry")
    }

    func testDuplicateCopiesTheCommandModelAndEffort() {
        var r = RuntimeConfig()
        r.setCommand("claude", "claude --dangerously-skip-permissions")
        r.setProfile("claude", AgentProfile(cli: "claude", model: "claude-opus-5-5", effort: "high"))
        r.duplicate("claude", as: "claude-max")
        XCTAssertEqual(r.command(for: "claude-max").template, "claude --dangerously-skip-permissions")
        XCTAssertEqual(r.profile("claude-max"), AgentProfile(cli: "claude", model: "claude-opus-5-5", effort: "high"))
        r.remove("claude-max")
        XCTAssertNil(r.commands["claude-max"])
        XCTAssertNil(r.profiles["claude-max"])
        XCTAssertFalse(r.agents.contains("claude-max"))
    }

    func testAddStartsWithTheDefaultCommandOfTheCLI() {
        var r = RuntimeConfig()
        r.add("codex-deep", cli: "codex")
        XCTAssertEqual(r.command(for: "codex-deep").template, LaunchCommand.defaultFor(.codex).template)
        XCTAssertEqual(r.profile("codex-deep"), AgentProfile(cli: "codex"))
        r.add("gemini-work", cli: nil)
        XCTAssertEqual(r.command(for: "gemini-work").template, "gemini-work")
        XCTAssertNil(r.profile("gemini-work").cli)
        XCTAssertTrue(r.startAgents.contains("codex-deep"))
    }

    func testLaunchCarriesModelAndEffort() {
        var r = RuntimeConfig()
        r.add("claude-max", cli: "claude")
        r.setProfile("claude-max", AgentProfile(cli: "claude", model: "claude-opus-5-5", effort: "max"))
        let l = r.launch("claude-max", name: "x", key: "X-1", title: "t")
        XCTAssertEqual(l, AgentLaunch(profile: "claude-max", cli: "claude", model: "claude-opus-5-5", effort: "max",
                                      command: try? r.command(for: "claude-max").resolve(name: "x", key: "X-1", title: "t")))
        XCTAssertFalse(l.terminalOnly)

        let auto = r.launch("claude", name: "x", key: "X-1", title: "t")
        XCTAssertNil(auto.model)
        XCTAssertNil(auto.effort, "Auto sends no value")

        r.setProfile("opencode", AgentProfile(cli: "opencode", model: "kimi", effort: "high"))
        let oc = r.launch("opencode", name: "x", key: "X-1", title: "t")
        XCTAssertEqual(oc.model, "kimi")
        XCTAssertNil(oc.effort, "opencode has no effort")

        r.add("gemini-work", cli: nil)
        let term = r.launch("gemini-work", name: "x", key: "X-1", title: "t")
        XCTAssertEqual(term.cli, "gemini-work")
        XCTAssertNil(term.model)
        XCTAssertTrue(term.terminalOnly)
    }

    // MARK: Account and mode (OVERSIRE-887)

    private let glm = AgentDef(name: "glm", cli: "claude", account: "claude:zai", model: "glm-4.6", mode: .plan, flags: ["--verbose"])

    func testLaunchCarriesAccountAndMode() {
        RuntimeConfig.shared = SharedAgents([glm])
        defer { RuntimeConfig.shared = SharedAgents() }
        let r = RuntimeConfig()
        let l = r.launch("glm", name: "x", key: "X-1", title: "t")
        XCTAssertEqual(l.definedAccount, "claude:zai")
        XCTAssertEqual(l.mode, "plan")
        XCTAssertEqual(l.command, "claude -n x --permission-mode plan --verbose")
        XCTAssertEqual(l.model, "glm-4.6")

        var req = LaunchRequest(repo: "/r", agent: .claude, prompt: "p")
        req.apply(l)
        XCTAssertEqual([req.definedAccount, req.mode], ["claude:zai", "plan"])
        var env = LaunchRequest(repo: "/r", agent: .claude, prompt: "p", command: "claude -n x")
        env.applyEnv(l)
        XCTAssertEqual([env.definedAccount, env.mode], ["claude:zai", "plan"])
        XCTAssertEqual(env.command, "claude -n x", "applyEnv keeps the own command")
        let spec = l.spec(command: l.command)
        XCTAssertEqual([spec.definedAccount, spec.mode], ["claude:zai", "plan"])

        let plain = r.launch("claude", name: "x", key: "X-1", title: "t")
        XCTAssertNil(plain.definedAccount)
        XCTAssertNil(plain.mode)
        var none = LaunchRequest(repo: "/r", agent: .claude, prompt: "p")
        none.apply(plain)
        XCTAssertNil(none.definedAccount)
        let json = String(decoding: (try? JSONEncoder().encode(none)) ?? Data(), as: UTF8.self)
        XCTAssertFalse(json.contains("definedAccount") || json.contains("mode"), "an old daemon gets no new field")
    }

    func testDerivedCommandFixtures() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contract/fixtures/agent-command")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 6)
        struct Case: Decodable { var def: AgentDef; var command: String }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        defer { RuntimeConfig.shared = SharedAgents() }
        for name in names {
            let c = try dec.decode(Case.self, from: Data(contentsOf: dir.appendingPathComponent(name)))
            RuntimeConfig.shared = SharedAgents([c.def])
            XCTAssertEqual(RuntimeConfig().command(for: c.def.name).template, c.command, name)
        }
    }

    func testTheEffortListHasXhigh() {
        XCTAssertEqual(AgentProfile.efforts, ["", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(AgentProfile(cli: "claude", effort: "xhigh").flags(for: LaunchCommand("claude")), ["--effort", "xhigh"])
    }

    func testOldDaemonRefusesAccount() async throws {
        RuntimeConfig.shared = SharedAgents([glm, AgentDef(name: "planner", cli: "claude", mode: .plan)])
        defer { RuntimeConfig.shared = SharedAgents() }
        let d = FakeDaemon()
        let rt = MachineRuntime(machine: "mba", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: d), pause: { _ in })
        try await rt.refresh()
        let cfg = RuntimeConfig()
        func request(_ agent: String) -> LaunchRequest {
            var r = LaunchRequest(repo: "/r", name: "X-1", agent: .claude, prompt: "Go")
            r.apply(cfg.launch(agent, name: "X-1", key: "X-1", title: "t"))
            return r
        }

        do {
            _ = try await rt.launch(request("glm"))
            XCTFail("an old daemon drops the account")
        } catch ProviderError.vendor(let code, let message) {
            XCTAssertEqual(code, MachineRuntime.noAgentDefs)
            XCTAssertEqual(message, "Update the daemon on mba to start glm with the account claude:zai.")
        }
        XCTAssertTrue(d.runtime.orders.isEmpty, "no start")

        _ = try await rt.launch(request("planner"))
        guard case .start(let plain) = try XCTUnwrap(d.runtime.orders.last).order else { return XCTFail() }
        XCTAssertNil(plain.mode, "an old daemon gets no mode: the command has the flags")
        XCTAssertTrue(plain.command?.contains("--permission-mode plan") == true)

        d.info.features = [DaemonInfo.agentDefs]
        _ = try await rt.launch(request("glm"))
        guard case .start(let r) = try XCTUnwrap(d.runtime.orders.last).order else { return XCTFail() }
        XCTAssertEqual([r.definedAccount, r.mode], ["claude:zai", "plan"])
    }

    func testApplySetsTheLaunchRequest() {
        var req = LaunchRequest(repo: "/src/r", agent: .claude, prompt: "p")
        req.apply(AgentLaunch(profile: "codex-deep", cli: "codex", model: "gpt-5.5", effort: "high", command: "codex -c x"))
        XCTAssertEqual(req.agent, .codex)
        XCTAssertEqual(req.profile, "codex-deep")
        XCTAssertEqual(req.model, "gpt-5.5")
        XCTAssertEqual(req.effort, "high")
        XCTAssertEqual(req.command, "codex -c x")
        req.apply(AgentLaunch(profile: "claude", cli: "claude"))
        XCTAssertNil(req.model)
        XCTAssertEqual(req.command, "codex -c x", "a nil command keeps the request command")
    }

    func testFlagsFollowTheDaemonAndTheCommandWins() {
        let claude = AgentProfile(cli: "claude", model: "claude-opus-5-5", effort: "max")
        XCTAssertEqual(claude.flags(for: LaunchCommand("claude")), ["--model", "claude-opus-5-5", "--effort", "max"])
        XCTAssertEqual(claude.flags(for: LaunchCommand("claude --model=sonnet")), ["--effort", "max"], "the template wins")
        XCTAssertEqual(claude.flags(for: LaunchCommand("claude --effort low")), ["--model", "claude-opus-5-5"])
        let codex = AgentProfile(cli: "codex", model: "gpt-5.5", effort: "max")
        XCTAssertEqual(codex.flags(for: LaunchCommand("codex")), ["-m", "gpt-5.5", "-c", "model_reasoning_effort=xhigh"])
        XCTAssertEqual(codex.flags(for: LaunchCommand("codex -c 'model_reasoning_effort=low'")), ["-m", "gpt-5.5"])
        XCTAssertEqual(AgentProfile(cli: "gemini", model: "g", effort: "high").flags(for: LaunchCommand("gemini")), ["--model", "g"])
        XCTAssertEqual(AgentProfile(cli: nil, model: "g").flags(for: LaunchCommand("x")), [])
    }

    func testGroupsHoldEachCLIWithMoreAgents() {
        var r = RuntimeConfig()
        r.add("claude-max", cli: "claude")
        r.add("gemini-2", cli: "gemini")
        r.add("gemini-work", cli: nil)
        let g = r.agentGroups
        XCTAssertEqual(g.first?.cli, "claude")
        XCTAssertEqual(g.first?.agents, ["claude", "claude-max"])
        XCTAssertEqual(g.first { $0.cli == "codex" }?.agents, ["codex"], "codex has its own group")
        XCTAssertEqual(g.first { $0.cli == "gemini" }?.agents, ["gemini", "gemini-2"])
        let rest = try? XCTUnwrap(g.last)
        XCTAssertNil(rest?.cli)
        XCTAssertTrue(rest?.agents.contains("opencode") ?? false)
        XCTAssertEqual(rest?.agents.last, "gemini-work", "terminal-only agents go last")
    }

    func testProjectAgentIsTheStandardOfTheChip() {
        var cfg = SessionConfig()
        cfg.lastProject = "ocral/o"
        var m = NewSessionModel(choices: [.init(key: "OVERSIRE", name: "OverSire", store: "ocral/o", root: "/src/o", agent: "codex"),
                                          .init(key: "SLING", name: "Sling", store: "ocral/s", root: "/src/s")],
                                cfg: cfg, agent: "claude")
        XCTAssertEqual(m.standard, "codex")
        XCTAssertEqual(m.agent, "codex")
        m.pickAgent("claude-max")
        XCTAssertEqual(m.agent, "claude-max")
        m.pick("ocral/s")
        XCTAssertEqual(m.standard, "claude")
        XCTAssertEqual(m.agent, "claude-max", "the pick stays for this start")
        m.pickAgent("claude")
        XCTAssertNil(m.picked, "a pick of the standard agent follows the project again")
        XCTAssertEqual(m.termName.prefix(7), "claude-")
    }

    // MARK: Orca agents (OVERSIRE-1077)

    func testOrcaNameGivesRuntimeAgentLaunch() {
        let r = RuntimeConfig()
        XCTAssertEqual(r.profile("orca:opencode"), AgentProfile(cli: "opencode"))
        XCTAssertFalse(r.profile("orca:opencode").hasEffort, "opencode takes no effort")
        let l = r.launch("orca:opencode", name: "x", key: "X-1", title: "t")
        XCTAssertEqual(l, AgentLaunch(profile: "orca:opencode", cli: "opencode", runtimeAgent: "opencode"))
        XCTAssertNil(l.command, "the kind starts itself, so the daemon builds the command")
        XCTAssertFalse(l.hasEnv, "the kind takes no env")
        XCTAssertNil(l.refusal(on: "mbp"))
        var req = LaunchRequest(repo: "/r", agent: AgentName(rawValue: "opencode"), prompt: "p")
        req.apply(l)
        XCTAssertEqual([req.agent.rawValue, req.runtimeAgent, req.profile, req.command], ["opencode", "opencode", "orca:opencode", nil])
        let spec = l.spec(command: nil)
        XCTAssertEqual([spec.cli, spec.profile, spec.runtimeAgent, spec.command], ["opencode", "orca:opencode", "opencode", nil])
        // A profile of the config gives the model.
        var custom = RuntimeConfig()
        custom.profiles["orca:opencode"] = AgentProfile(cli: "opencode", model: "kimi")
        XCTAssertEqual(custom.launch("orca:opencode", name: "x", key: "X-1", title: "t").model, "kimi")
        // The launch of an OverSire agent has no kind.
        let plain = r.launch("opencode", name: "x", key: "X-1", title: "t")
        XCTAssertNil(plain.runtimeAgent)
        XCTAssertEqual(plain.command, "opencode")
        XCTAssertTrue(r.addedAgents.isEmpty, "the built-in CLIs are not agents that the user added")
        var added = RuntimeConfig()
        added.add("claude-max", cli: "claude")
        added.setProfile("claude", AgentProfile(cli: "claude", model: "claude-opus-5-5"))
        XCTAssertEqual(added.addedAgents, ["claude-max"], "a profile on a built-in CLI does not make it an added agent")
    }

    @MainActor
    func testModelBookReadsOrcaModels() async throws {
        let http = ScriptedHTTP()
        let rt = MachineRuntime(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: "t", http: http))
        let book = AgentModelBook(daemon: { rt }, local: { _ in [] }, schedule: { _, _ in })
        let flash = AgentModel(id: "opencode-go/deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", efforts: ["low", "high", "max", "default"])
        http.add(try ScriptedHTTP.Reply(body: JSONEncoder().encode(AgentModels(agent: "opencode", models: [flash], source: "orca"))))
        book.load("orca:opencode", repo: "/Users/me/Projects/carromator")
        await book.read("orca:opencode").settled()
        XCTAssertEqual(http.requests.first?.url?.path, "/v1/runtimes/orca/agents/opencode/models", "an Orca agent reads the route of the runtime")
        XCTAssertEqual(http.requests.first?.url?.query, "repo=/Users/me/Projects/carromator", "the workspace is one query value")
        XCTAssertEqual(book.lists["orca:opencode"]?.models, [flash])
        XCTAssertNil(book.lists["orca:opencode"]?.warning, "orca is a source that lists")
        let p = AgentProfile(cli: "opencode", model: flash.id)
        XCTAssertEqual(AgentModelBook.key("orca:opencode", p), "orca:opencode")
        XCTAssertEqual(AgentModelBook.key("claude-max", AgentProfile(cli: "claude")), "claude", "an OverSire agent reads the list of its CLI")
        XCTAssertEqual(book.detail(p, agent: "orca:opencode"), "DeepSeek V4.1 Flash")
        XCTAssertEqual(book.label("orca:opencode", p), "opencode (Orca) · DeepSeek V4.1 Flash")
        XCTAssertEqual(book.label("orca:opencode", AgentProfile(cli: "opencode")), "opencode (Orca) · Auto")
        XCTAssertEqual(book.title(flash), "DeepSeek V4.1 Flash (low, high, max, default)", "the title shows the efforts of Orca")
        XCTAssertEqual(book.title(AgentModel(id: "m", name: "M")), "M")
        XCTAssertNil(book.warning(p, agent: "orca:opencode"))
        var other = p
        other.model = "nope"
        XCTAssertEqual(book.warning(other, agent: "orca:opencode"), "The sessions machine does not list nope. The start still goes.")

        // An OverSire agent reads the route of its CLI, as before.
        http.add(try ScriptedHTTP.Reply(body: JSONEncoder().encode(AgentModels(agent: "opencode", models: [], source: "wire"))))
        book.load("opencode")
        await book.read("opencode").settled()
        XCTAssertEqual(http.requests.last?.url?.path, "/v1/agents/opencode/models")
    }

    func testModelBookWarnsWhenTheListIsNotFromTheSessionsMachine() {
        let book = AgentModelBook(daemon: { nil }, local: { _ in [] })
        book.seed(["claude": .init(models: [AgentModel(id: "claude-opus-5-5", name: "Opus 5.5")], warning: nil)])
        let p = AgentProfile(cli: "claude", model: "claude-opus-5-5", effort: "max")
        XCTAssertNil(book.warning(p))
        XCTAssertEqual(book.detail(p), "Opus 5.5 · Max")
        XCTAssertEqual(book.label("claude-max", p), "claude-max · Opus 5.5 · Max")
        XCTAssertEqual(book.detail(AgentProfile(cli: "opencode", effort: "high")), "Auto", "no effort for opencode")
        XCTAssertEqual(book.detail(AgentProfile(cli: nil)), "terminal only")
        var other = p
        other.model = "claude-old"
        XCTAssertEqual(book.warning(other), "The sessions machine does not list claude-old. The start still goes.")
        book.seed(["claude": .init(models: [AgentModel(id: "claude-opus-5-5", name: "Opus 5.5")], warning: "mbp gives no models for claude.")])
        XCTAssertEqual(book.warning(p), "mbp gives no models for claude.")
        XCTAssertNil(book.warning(AgentProfile(cli: "claude")), "Auto has no warning")
    }

    func testModelBookFallsBackToThisMac() async {
        let book = AgentModelBook(daemon: { nil }, local: { _ in [AgentModel(id: "default", name: "Default"), AgentModel(id: "m1", name: "M1")] })
        // The read posts a change when it starts too.
        let done = expectation(forNotification: AgentModelBook.changed, object: book) { _ in book.lists["claude"] != nil }
        book.load("claude")
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(book.lists["claude"]?.models.map(\.id), ["m1"], "the default entry drops")
        XCTAssertEqual(book.lists["claude"]?.warning, "No OverSire daemon runs on the sessions machine. The list is from this Mac.")
    }

    // MARK: A failed daemon read

    private struct ModelRig {
        let book: AgentModelBook
        let http: ScriptedHTTP
        let clock: ManualSchedule
    }

    private func modelRig() -> ModelRig {
        let http = ScriptedHTTP()
        let rt = MachineRuntime(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: "t", http: http))
        let clock = ManualSchedule()
        let book = AgentModelBook(daemon: { rt }, local: { _ in [AgentModel(id: "m1", name: "M1")] }, schedule: clock.schedule)
        return ModelRig(book: book, http: http, clock: clock)
    }

    private func modelReply(_ ids: [String]) throws -> ScriptedHTTP.Reply {
        let body = AgentModels(agent: "claude", models: ids.map { AgentModel(id: $0, name: $0) }, source: "wire")
        return ScriptedHTTP.Reply(body: try JSONEncoder().encode(body))
    }

    @MainActor
    func testModelBookReadsAgainAfterADaemonFailure() async throws {
        let r = modelRig()
        r.book.load("claude")
        await r.book.read("claude").settled()
        guard case .stale = r.book.part("claude").state else { return XCTFail("the state is stale") }
        XCTAssertEqual(r.book.part("claude").retry?.k, 1)

        r.http.add(try modelReply(["daemon-1"]))
        r.book.part("claude").refresh()
        await r.book.read("claude").settled()
        XCTAssertEqual(r.book.lists["claude"]?.models.map(\.id), ["daemon-1"])
        XCTAssertNil(r.book.lists["claude"]?.warning)
        guard case .fresh = r.book.part("claude").state else { return XCTFail("the state is fresh") }
    }

    @MainActor
    func testModelBookKeepsTheLocalListWhileTheDaemonFails() async throws {
        let r = modelRig()
        r.book.load("claude")
        await r.book.read("claude").settled()
        let first = r.book.lists["claude"]
        XCTAssertEqual(first?.models.map(\.id), ["m1"])
        XCTAssertTrue(first?.warning?.hasPrefix("mbp cannot list the models: ") == true)
        XCTAssertTrue(first?.warning?.hasSuffix("The list is from this Mac.") == true)

        r.clock.advance(5)
        await r.book.read("claude").settled()
        XCTAssertEqual(r.http.requests.count, 2, "the plan reads again by itself")
        XCTAssertEqual(r.book.lists["claude"], first, "the list stays")
        XCTAssertEqual(r.book.part("claude").retry?.k, 2)
    }

    @MainActor
    func testAFailedModelReadDoesNotReadOnEachLoad() async throws {
        let r = modelRig()
        for _ in 0..<4 {
            r.book.load("claude")
            await r.book.read("claude").settled()
        }
        XCTAssertEqual(r.http.requests.count, 1)
    }

    @MainActor
    func testReloadFailedReadsOnlyTheFailedLists() async throws {
        let r = modelRig()
        r.book.load("claude")
        await r.book.read("claude").settled()
        r.book.seed(["codex": .init(models: [], warning: nil)])
        r.book.load("claude")
        await r.book.read("claude").settled()
        XCTAssertEqual(r.http.requests.count, 2)

        r.http.add(try modelReply(["daemon-1"]))
        r.book.reloadFailed()
        await r.book.read("claude").settled()
        await r.book.read("codex").settled()
        XCTAssertEqual(r.http.requests.count, 3, "the fresh list of codex does not read again")
        XCTAssertEqual(r.book.lists["claude"]?.models.map(\.id), ["daemon-1"])
    }

    @MainActor
    func testTheSettingsRowShowsTryAgainWhereTheWarningShows() async throws {
        let r = modelRig()
        r.book.load("claude")
        await r.book.read("claude").settled()
        let part = r.book.part("claude")
        XCTAssertTrue(part.state.didFail)
        let accessory = ReadAccessory(part, compact: !part.state.didFail)
        func buttons(_ v: NSView) -> [NSButton] { (v as? NSButton).map { [$0] } ?? v.subviews.flatMap(buttons) }
        XCTAssertTrue(buttons(accessory).contains { $0.title == "Try again" })
    }
}
