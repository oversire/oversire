import XCTest
import OverSireCore
import OverSireTestKit
@testable import RuntimeDaemon

/// The contract fixture Contract/fixtures/<type>/<name>.json.
func contract<T: Decodable>(_: T.Type, _ type: String, _ name: String, file: String = #filePath) throws -> T {
    let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try DaemonClient.decode(try Data(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json")))
}

final class MachineRuntimeTests: XCTestCase {
    let at = Date(timeIntervalSince1970: 1_792_400_000)
    let repo = "/Users/ada/Projects/towertail"

    /// Gives wo-1, wo-2 and so on.
    private final class IDs: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func next() -> String { lock.withLock { n += 1; return "wo-\(n)" } }
    }

    private func local(_ d: FakeDaemon) -> LocalMachineRuntime {
        let at = self.at
        let ids = IDs()
        return LocalMachineRuntime(machine: "mba", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: d),
                                   now: { at }, newID: ids.next, pause: { _ in })
    }

    private static func remote(_ d: FakeDaemon, token: String? = "t") -> MachineRuntime {
        MachineRuntime(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: token, http: d), pause: { _ in })
    }

    // MARK: Conformance

    func testRuntimeConformance() async {
        let d = FakeDaemon()
        let rt = local(d)
        let r = await RuntimeConformance.run(repo: repo, events: { try await rt.events($0) }) {
            try await rt.refresh()
            return rt
        }
        XCTAssertTrue(r.passed, r.description)
        XCTAssertEqual(d.runtime.reveals.count, 1)
        XCTAssertEqual(d.runtime.files.map { $0.map(\.name) }, [["conformance.txt"]])
    }

    func testProviderConformance() async {
        let r = await ProviderConformance.run { scenario in
            let rt = Self.remote(FakeDaemon(machine: "mbp", token: "t"), token: scenario == .unauthorized ? "bad" : "t")
            if scenario == .normal { try await rt.refresh() }
            return rt
        }
        XCTAssertTrue(r.passed, r.description)
    }

    func testQuestionChannelConformance() async throws {
        let d = FakeDaemon()
        let q = try contract(DaemonQuestion.self, "daemon-question", "form-hook")
        d.questions = [q]
        let rt = local(d)
        try await rt.refresh()
        let s = SessionRef(workspace: WorkspaceRef(account: rt.account, id: "wt-1"), id: q.terminal!)
        let r = await QuestionChannelConformance.run(sessions: [s]) { rt }
        XCTAssertTrue(r.passed, r.description)
    }

    // MARK: Keep going

    func testQuestionCarriesKeepGoing() throws {
        let rt = local(FakeDaemon())
        let q = try contract(DaemonQuestion.self, "daemon-question", "turn-keep-going")
        let s = SessionRef(workspace: WorkspaceRef(account: rt.account, id: "wt-1"), id: "term_1")
        let out = rt.question(q, session: s)
        XCTAssertEqual(out.keepGoing?.state, .planned)
        XCTAssertEqual(out.keepGoing?.reply, "Yes, continue.")
        XCTAssertNil(rt.question(try contract(DaemonQuestion.self, "daemon-question", "turn"), session: s).keepGoing)
    }

    func testHoldCallsTheRoute() async throws {
        let d = FakeDaemon()
        let q = try contract(DaemonQuestion.self, "daemon-question", "turn-keep-going")
        d.questions = [q]
        let rt = local(d)
        let s = SessionRef(workspace: WorkspaceRef(account: rt.account, id: "wt-1"), id: "term_1")
        let sq = rt.question(q, session: s)
        try await rt.holdKeepGoing(sq)
        XCTAssertEqual(d.questions.first?.keepGoing?.state, .held)
        do {
            try await rt.holdKeepGoing(SessionQuestion(id: "orca:other:1", session: s, origin: .session, items: [], via: .turn, askedAt: at))
            XCTFail("no error")
        } catch ProviderError.notFound {}
    }

    func testSetKeepGoingNeedsTheFeature() async throws {
        let d = FakeDaemon()
        var s = try contract(DaemonSession.self, "daemon-session", "keep-going")
        s.auto = DaemonSession.Auto(keepGoing: true, allowed: 1, answered: 0, inRow: 0)
        d.sessions = [s]
        let rt = local(d)
        do {
            _ = try await rt.setKeepGoing(session: s.id, on: false)
            XCTFail("no error")
        } catch ProviderError.vendor(let code, _) {
            XCTAssertEqual(code, MachineRuntime.noKeepGoing)
        }
        var info = d.info
        info.features = [DaemonInfo.keepGoing]
        d.info = info
        let auto = try await rt.setKeepGoing(session: s.id, on: false)
        XCTAssertFalse(auto.keepGoing)
        XCTAssertEqual(d.sessions.first?.auto?.keepGoing, false)
    }

    func testAgentSessionCarriesAuto() async throws {
        let d = FakeDaemon()
        d.runtime.workspaces = try contract(DaemonWorkspacesPage.self, "daemon-workspaces-page", "two").workspaces
        var s = try contract(DaemonSession.self, "daemon-session", "orca-working")
        s.workspace = "r-towertail::/Users/ada/orca/workspaces/towertail/TOWERTAIL-2"
        s.auto = DaemonSession.Auto(keepGoing: true, allowed: 41, answered: 2, inRow: 1)
        d.sessions = [s]
        let ws = try await local(d).workspaces()
        XCTAssertEqual(ws[0].agents.first?.auto, s.auto)
        XCTAssertEqual(ws[0].agents.first?.machine, "mba")
    }

    func testLimitedSessionKeepsItsLimit() async throws {
        let d = FakeDaemon()
        let workspaces = try contract(DaemonWorkspacesPage.self, "daemon-workspaces-page", "two").workspaces
        d.runtime.workspaces = workspaces
        var s = try contract(DaemonSession.self, "daemon-session", "opencode-limited")
        s.runtime = workspaces[0].runtime
        s.workspace = workspaces[0].id
        d.sessions = [s]
        let ws = try await local(d).workspaces()
        let a = try XCTUnwrap(ws[0].agents.first)
        XCTAssertEqual(a.phase, .limited)
        XCTAssertEqual(a.limit, s.limit)
        XCTAssertEqual(d.requests.last { $0.url?.path == "/v1/sessions" }?.url?.query, "schema=3")
        XCTAssertEqual(s.limit?.resume, .planned)
    }

    // MARK: Capabilities

    func testCapabilitiesComeFromTheReachableRuntimes() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        XCTAssertEqual(rt.capabilities, [.questions], "no read of /v1/runtimes yet")
        try await rt.refresh()
        XCTAssertEqual(rt.capabilities, [.questions, .sessionInput, .sessionTail, .sessionHistory, .hostFiles, .reveal, .removeWorkspace, .sessionKey, .runbooks,
                                        .agentKinds])

        d.runtime.runtimes = try contract(DaemonRuntimesPage.self, "daemon-runtimes-page", "orca-down").runtimes
        try await rt.refresh()
        XCTAssertEqual(rt.capabilities, [.questions])
        do {
            _ = try await rt.launch(LaunchRequest(repo: repo, name: "TOWERTAIL-9", agent: .claude, prompt: "Go"))
            XCTFail("no error")
        } catch ProviderError.transport(let text) {
            XCTAssertEqual(text, "mba has no agent runtime that runs")
        }
    }

    func testOnlyThisMacReveals() async throws {
        let d = FakeDaemon(machine: "mbp", token: "t")
        let rt = Self.remote(d)
        try await rt.refresh()
        XCTAssertFalse(rt is any Revealing)
        XCTAssertFalse(rt.capabilities.contains(.reveal))
        let there = try await rt.environments()
        let here = try await local(FakeDaemon()).environments()
        XCTAssertEqual(there, [RuntimeEnvironment(id: "mbp", name: "mbp", kind: .ssh)])
        XCTAssertEqual(here, [.local])
    }

    // MARK: Workspaces

    func testWorkspacesJoinTheSessions() async throws {
        let d = FakeDaemon()
        d.runtime.workspaces = try contract(DaemonWorkspacesPage.self, "daemon-workspaces-page", "two").workspaces
        var s = try contract(DaemonSession.self, "daemon-session", "orca-working")
        s.workspace = "r-towertail::/Users/ada/orca/workspaces/towertail/TOWERTAIL-2"
        s.id = "tab-3:leaf-1"
        var cli = s
        cli.id = "cli:1"
        cli.runtime = "cli"
        d.sessions = [s, cli]
        let rt = local(d)
        let ws = try await rt.workspaces()
        XCTAssertEqual(ws.map(\.id), ["r-towertail::/Users/ada/orca/workspaces/towertail/TOWERTAIL-2", "r-oversire::/Users/ada/Projects/oversire-workspace"])
        let w = ws[0]
        XCTAssertEqual([w.repo, w.name, w.branch, w.comment], ["towertail", "TOWERTAIL-2", "towertail-2", "https://app.plane.so/ocral/browse/TOWERTAIL-2/"])
        XCTAssertEqual(w.kind, .worktree)
        XCTAssertEqual(ws[1].kind, .folder)
        XCTAssertEqual(w.agents, [AgentSession(phase: .working, since: s.stateSince, card: w.id, paneKey: "tab-3:leaf-1",
                                               agent: AgentName(rawValue: s.harness), repo: "towertail", prompt: s.prompt, message: s.lastMessage,
                                               machine: "mba")],
                       "a session of another runtime is not an agent of the workspace")
        let terms = try await rt.sessions(WorkspaceRef(account: rt.account, id: w.id))
        XCTAssertEqual(terms, [RuntimeSession(ref: SessionRef(workspace: WorkspaceRef(account: rt.account, id: w.id), id: "term_7c1e"),
                                              title: "claude", paneKey: "tab-3:leaf-1", orphaned: false)])
    }

    func testTheViewAndTheHandoverOfAnOversireSession() async throws {
        let d = FakeDaemon()
        var ws = try contract(DaemonWorkspacesPage.self, "daemon-workspaces-page", "two").workspaces[0]
        ws.runtime = "oversire"
        d.runtime.workspaces = [ws]
        d.runtime.runtimes = [DaemonRuntime(id: "oversire", name: "OverSire", installed: true, reachable: true,
                                            capabilities: ["sessionInput", "sessionStream", "sessionHandover"])]
        var s = try contract(DaemonSession.self, "daemon-session", "oversire-waiting")
        s.workspace = ws.id
        s.view = nil
        d.sessions = [s]
        let rt = local(d)
        try await rt.refresh()
        var list = try await rt.workspaces()
        var a = try XCTUnwrap(list.first?.agents.first)
        let chatView = await rt.stream(of: a)?.view
        XCTAssertEqual(chatView, .chat, "no view: the default of the oversire runtime")
        let can = await rt.canHandover(a)
        XCTAssertTrue(can)

        try await rt.handover(a, to: .terminal)
        list = try await rt.workspaces()
        a = try XCTUnwrap(list.first?.agents.first)
        XCTAssertEqual(a.view, .terminal)
        let termView = await rt.stream(of: a)?.view
        XCTAssertEqual(termView, .terminal)

        d.runtime.runtimes[0].capabilities = ["sessionInput", "sessionStream"]
        try await rt.refresh()
        let cannot = await rt.canHandover(a)
        XCTAssertFalse(cannot)
        do {
            try await rt.handover(a, to: .chat)
            XCTFail("a runtime with no sessionHandover refuses")
        } catch {}
    }

    func testAllRuntimesFailing() async throws {
        let d = FakeDaemon()
        d.runtime.runtimes = []
        let rt = local(d)
        let none = try await rt.workspaces()
        XCTAssertEqual(none, [])
        // The two calls run at the same time. Answer by URL, not by order.
        let http = RecordedHTTP()
        http.on("GET", "http://127.0.0.1:7690/v1/workspaces", 200, #"{"workspaces":[],"errors":{"orca":"Orca is not running."}}"#)
        http.on("GET", "http://127.0.0.1:7690/v1/sessions?schema=3", 200, #"{"sessions":[]}"#)
        let down = MachineRuntime(machine: "mba", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: http))
        do {
            _ = try await down.workspaces()
            XCTFail("no error")
        } catch ProviderError.transport(let text) {
            XCTAssertEqual(text, "orca: Orca is not running.")
        }
    }

    // MARK: Work orders

    func testALaunchIsADirectOrderThatEnds() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        try await rt.refresh()
        let l = try await rt.launch(LaunchRequest(repo: repo, name: "TOWERTAIL-9", agent: .claude, prompt: "Go", environment: "mbp"))
        XCTAssertEqual(l, Launch(card: "r-1::/Users/ada/Projects/towertail-wt/TOWERTAIL-9", handle: "term_1", paneKey: "tab-1:leaf-1", turnStarted: true))
        let o = try XCTUnwrap(d.runtime.orders.first)
        XCTAssertEqual([o.id, o.runner, o.runtime.rawValue, o.suggestion], ["wo-1", "mba", "orca", "wo-1"], "a direct order names itself")
        XCTAssertEqual(o.createdAt, at)
        guard case .start(let r) = o.order else { return XCTFail("\(o.order)") }
        XCTAssertNil(r.environment, "the daemon runs the order on its own machine")
        XCTAssertEqual(d.calls.filter { $0.hasPrefix("GET /v1/orders/") }, ["GET /v1/orders/wo-1", "GET /v1/orders/wo-1"], "acked, then done")

        let s = SessionRef(workspace: WorkspaceRef(account: rt.account, id: l.card), id: l.handle)
        let started = try await rt.send(s, text: "More")
        XCTAssertTrue(started)
        guard case .send(let sent, "More", nil, nil, _) = d.runtime.orders.last!.order else { return XCTFail() }
        XCTAssertEqual(sent, SessionRef(workspace: WorkspaceRef(account: AccountID(provider: "orca", id: "local"), id: l.card), id: "term_1"))

        d.runtime.screen("term_1", ["a", "b", "c"])
        let tail = try await rt.tail(s, lines: 2)
        let output = try await rt.output(s, lines: 5)
        XCTAssertEqual(tail, ["b", "c"])
        XCTAssertEqual(output, ["a", "b", "c"])
        guard case .read(_, 5, true) = d.runtime.orders.last!.order else { return XCTFail() }
    }

    func testAKeyedLaunchSaysWhenItGivesTheLiveSession() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        try await rt.refresh()
        let req = LaunchRequest(repo: repo, name: "TOWERTAIL-9", agent: .claude, prompt: "Go", key: "work:TOWERTAIL-9")
        let first = try await rt.launch(req)
        XCTAssertFalse(first.reused)
        let again = try await rt.launch(req)
        XCTAssertTrue(again.reused)
        XCTAssertEqual([again.card, again.handle, again.paneKey], [first.card, first.handle, first.paneKey])
        XCTAssertEqual(d.runtime.workspaces.flatMap { $0.terminals ?? [] }.count, 1, "no second terminal")
    }

    func testALaunchSendsModelEffortAndProfile() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        try await rt.refresh()
        _ = try await rt.launch(LaunchRequest(repo: repo, name: "TOWERTAIL-9", agent: .claude, prompt: "Go",
                                              command: "claude -n TOWERTAIL-9", model: "claude-opus-5-5", effort: "max", profile: "claude-max"))
        let o = try XCTUnwrap(d.runtime.orders.first)
        guard case .start(let r) = o.order else { return XCTFail("\(o.order)") }
        XCTAssertEqual([r.agent.rawValue, r.model, r.effort, r.profile], ["claude", "claude-opus-5-5", "max", "claude-max"])
    }

    func testALaunchWithEnvAsksTheDaemonFeatures() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        try await rt.refresh()
        let plain = LaunchRequest(repo: repo, name: "TOWERTAIL-9", agent: .claude, prompt: "Go", env: ["A": "1"])
        let secret = LaunchRequest(repo: repo, name: "TOWERTAIL-9", agent: .claude, prompt: "Go",
                                   envSecrets: ["T": AgentSecretRef(agent: "claude", scope: "shared")])
        for (req, code) in [(plain, MachineRuntime.noLaunchEnv), (secret, MachineRuntime.noAgentSecrets)] {
            do {
                _ = try await rt.launch(req)
                XCTFail("an old daemon drops the env")
            } catch ProviderError.vendor(let c, let m) {
                XCTAssertEqual(c, code)
                XCTAssertTrue(m.contains("mba"), m)
            }
        }
        XCTAssertTrue(d.runtime.orders.isEmpty, "no start")

        d.info.features = [DaemonInfo.launchEnv]
        _ = try await rt.launch(plain)
        guard case .start(let r) = try XCTUnwrap(d.runtime.orders.last).order else { return XCTFail() }
        XCTAssertEqual(r.env, ["A": "1"])
        do { _ = try await rt.launch(secret); XCTFail() } catch ProviderError.vendor(let c, _) { XCTAssertEqual(c, MachineRuntime.noAgentSecrets) }

        d.info.features = [DaemonInfo.launchEnv, DaemonInfo.agentSecrets]
        _ = try await rt.launch(secret)
        guard case .start(let r2) = try XCTUnwrap(d.runtime.orders.last).order else { return XCTFail() }
        XCTAssertEqual(r2.envSecrets?["T"], AgentSecretRef(agent: "claude", scope: "shared"), "the order holds the ref, not the value")
    }

    func testALaunchWithNoEnvDoesNotAskTheFeatures() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        try await rt.refresh()
        _ = try await rt.launch(LaunchRequest(repo: repo, name: "TOWERTAIL-9", agent: .claude, prompt: "Go"))
        XCTAssertFalse(d.calls.contains("GET /v1/whoami"))
    }

    func testModelsReadTheAgentRoute() async throws {
        let d = FakeDaemon()
        d.models["claude"] = try contract(AgentModels.self, "agent-models", "claude")
        let rt = Self.remote(d, token: nil)
        let m = try await rt.models(agent: "claude")
        XCTAssertEqual(m.source, "wire")
        XCTAssertFalse(m.models.isEmpty)
        XCTAssertEqual(d.calls, ["GET /v1/agents/claude/models"])
        do {
            _ = try await rt.models(agent: "nope")
            XCTFail("an unknown agent is a 404")
        } catch {}
    }

    func testAFailedOrderThrowsItsError() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        d.runtime.fail(.sessionSend, "The terminal is gone.")
        do {
            try await rt.send(SessionRef(workspace: WorkspaceRef(account: rt.account, id: "wt-1"), id: "term_1"), text: "Hi")
            XCTFail("no error")
        } catch ProviderError.vendor(let code, let message) {
            XCTAssertEqual([code, message], ["failed", "The terminal is gone."])
        }
    }

    func testHistoryReadsTheTerminalOfThePane() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        try await rt.refresh()
        let l = try await rt.launch(LaunchRequest(repo: repo, name: "TOWERTAIL-9", agent: .claude, prompt: "Go"))
        let w = try await rt.workspaces().first { $0.id == l.card }!
        let digest = try await rt.history(of: w.agents[0], in: w, budget: HistoryBudget())
        XCTAssertEqual(digest.last.map(\.text), ["Hello."])
        guard case .history(let s, _) = d.runtime.orders.last!.order else { return XCTFail() }
        XCTAssertEqual(s.id, "term_1")
        do {
            _ = try await rt.history(of: AgentSession(phase: .done, since: at, paneKey: "tab-9:leaf-1"), in: w, budget: HistoryBudget())
            XCTFail("no error")
        } catch ProviderError.notFound {}
    }

    func testRemoveSendsTheRuntimeOfTheWorkspace() async throws {
        let d = FakeDaemon()
        d.runtime.workspaces = try contract(DaemonWorkspacesPage.self, "daemon-workspaces-page", "two").workspaces
        let rt = local(d)
        let w = try await rt.workspaces()[0]
        _ = try await rt.remove(w, force: true, runHooks: false)
        XCTAssertEqual(d.calls.last, "DELETE /v1/workspaces/r-towertail::/Users/ada/orca/workspaces/towertail/TOWERTAIL-2")
        XCTAssertTrue(d.requests.last!.url!.absoluteString.contains("%2FUsers%2Fada"), "the id is one path segment")
        XCTAssertEqual(d.body(of: d.calls.last!) as? [String: AnyHashable], ["runtime": "orca", "force": true, "runHooks": false])
    }

    // MARK: Files

    func testFileNamesAreSafeForTheDaemon() async throws {
        XCTAssertEqual(MachineRuntime.safeNames([".env", "a b.png", "a b.png", "...", "ü.txt"]), ["env", "a-b.png", "a-b-2.png", "file", "-.txt"])
        let d = FakeDaemon()
        let lock = NSLock()
        nonisolated(unsafe) var progress: [[Int]] = []
        let paths = try await local(d).writeFiles([HostFile(name: "shot 1.png", data: Data("abc".utf8))], workspacePath: repo, dir: "/tmp/x") { sent, total in
            lock.withLock { progress.append([sent, total]) }
        }
        XCTAssertEqual(paths, ["/Users/ada/.oversire/files/0000000000000001/shot-1.png"])
        XCTAssertEqual(progress, [[0, 3], [3, 3]])
        XCTAssertEqual(d.runtime.files.first?.first?.data, Data("abc".utf8))
    }

    // MARK: Poll

    func testPollGivesOneEventForEachChange() async throws {
        let d = FakeDaemon()
        var s = try contract(DaemonSession.self, "daemon-session", "orca-working")
        s.workspace = "wt-1"
        d.sessions = [s]
        let rt = local(d)
        let first = try await rt.poll(since: nil)
        XCTAssertEqual(first.events, [])
        XCTAssertTrue(first.busy)
        let same = try await rt.poll(since: first.cursor)
        XCTAssertEqual(same.events, [])
        s.state = .waiting
        s.stateSince = s.stateSince.addingTimeInterval(60)
        d.sessions = [s]
        let next = try await rt.poll(since: same.cursor)
        XCTAssertEqual(next.events.map(\.action), ["waiting"])
        XCTAssertEqual(next.events.first?.subject, .session(SessionRef(workspace: WorkspaceRef(account: rt.account, id: "wt-1"), id: s.id)))
        XCTAssertFalse(next.busy)
    }

    // MARK: Questions

    private func ref(_ rt: MachineRuntime, _ handle: String) -> SessionRef {
        SessionRef(workspace: WorkspaceRef(account: rt.account, id: "wt-1"), id: handle)
    }

    func testEachDaemonQuestionFixtureMaps() async throws {
        let names = ["form-hook", "form-screen-page", "permission-bash", "plan-approval", "turn", "waiting", "cli-not-answerable", "ask-reply"]
        let qs = try names.map { try contract(DaemonQuestion.self, "daemon-question", $0) }
        let d = FakeDaemon(machine: "mbp", token: "t")
        d.questions = qs
        let rt = Self.remote(d)
        let got = try await rt.openQuestions(in: Set(qs.compactMap(\.terminal)).map { ref(rt, $0) })
        // The turn question of s-4f8a2c1e and the CLI question have no terminal: the app does not know them.
        XCTAssertEqual(got.count, qs.filter { $0.terminal != nil }.count)
        for q in got {
            let src = qs.first { "daemon:mbp:" + $0.id.rawValue == q.id.rawValue }!
            XCTAssertEqual(q.session, ref(rt, src.terminal!))
            XCTAssertEqual(q.items, src.items)
            XCTAssertEqual(q.via.rawValue, src.via.rawValue)
            XCTAssertEqual(q.answerable, src.answerable)
        }
        XCTAssertTrue(rt.owns(got[0].id))
        XCTAssertFalse(rt.owns("daemon:mba:x"))
    }

    func testANotAnswerableQuestionShowsAsWaiting() throws {
        let q = try contract(DaemonQuestion.self, "daemon-question", "cli-not-answerable")
        let rt = Self.remote(FakeDaemon())
        let s = rt.question(q, session: ref(rt, "term"))
        XCTAssertEqual(s.via, .waiting)
        XCTAssertFalse(s.answerable)
    }

    func testAnswerMapsEachResult() async throws {
        let dq = try contract(DaemonQuestion.self, "daemon-question", "form-hook")
        let d = FakeDaemon(machine: "mbp", token: "t")
        let rt = Self.remote(d)
        let q = rt.question(dq, session: ref(rt, dq.terminal!))
        let a = QuestionAnswer(question: q.id, items: [.init(id: "q1", choices: ["D1"]), .init(id: "q2", choices: ["Event log"])], note: "go")
        let id = dq.id.rawValue
        for (name, want) in [("sent", AnswerResult.sent), ("already-answered", .alreadyAnswered)] {
            d.result(id, try contract(DaemonAnswerResult.self, "daemon-answer-result", name))
            let got = try await rt.answer(q, a)
            XCTAssertEqual(got, want, name)
        }
        d.result(id, try contract(DaemonAnswerResult.self, "daemon-answer-result", "form-changed"))
        do {
            _ = try await rt.answer(q, a)
            XCTFail("no error")
        } catch ProviderError.vendor(let code, _) {
            XCTAssertEqual(code, "form_changed")
        }
        XCTAssertEqual(d.answers.last?.answer, RunnerAnswer(id: id, items: a.items, note: "go"))
    }

    func testAnswerGivenReadsTheDaemon() async throws {
        let dq = try contract(DaemonQuestion.self, "daemon-question", "turn")
        let d = FakeDaemon(machine: "mbp", token: "t")
        let rt = Self.remote(d)
        let q = rt.question(dq, session: ref(rt, "term"))
        let none = try await rt.answerGiven(q)
        XCTAssertNil(none)
        d.given(dq.id.rawValue, RunnerAnswer(id: dq.id.rawValue, items: [.init(id: "reply", other: "Only questions.")]))
        let given = try await rt.answerGiven(q)
        XCTAssertEqual(given, QuestionAnswer(question: q.id, items: [.init(id: "reply", other: "Only questions.")]))
    }

    func testPushesWakeEachStream() async throws {
        let p = MachineRuntime.Pushes()
        let rt = MachineRuntime(machine: "mbp", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: FakeDaemon()), pushes: p)
        var first = rt.changes!.makeAsyncIterator()
        var second = rt.changes!.makeAsyncIterator()
        p.push()
        let a: Void? = await first.next()
        let b: Void? = await second.next()
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
    }

    // MARK: Runbooks

    func testRunbookRoutes() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        try await rt.refresh()
        XCTAssertTrue(rt.capabilities.contains(.runbooks))
        let start = try contract(RunbookStart.self, "runbook-start", "full")
        let run = try await rt.startRunbook(start)
        XCTAssertEqual(run.state, .running)
        XCTAssertEqual(run.current, "plan")
        XCTAssertEqual(d.body(of: "POST /v1/runbook-runs")?["repo"] as? String, start.repo)

        let open = try await rt.runbookRuns(item: "OVERSIRE-341", open: true)
        XCTAssertEqual(open.map(\.id), [run.id])
        XCTAssertEqual(d.requests.last?.url?.query, "item=OVERSIRE-341&open=1")
        let gone = try await rt.runbookRuns(item: "OVERSIRE-1", open: false)
        XCTAssertTrue(gone.isEmpty)

        let patched = try await rt.act(.patch(StepPatch(prompt: "Review {key}. Then run {done}.")), step: "review", on: run.id)
        XCTAssertEqual(patched.runbook.step("review")?.prompt, "Review {key}. Then run {done}.")
        XCTAssertEqual(d.calls.last, "PATCH /v1/runbook-runs/\(run.id)/steps/review")
        let paused = try await rt.act(.pause, on: run.id)
        XCTAssertEqual(paused.state, .paused)
        XCTAssertEqual(d.calls.last, "POST /v1/runbook-runs/\(run.id)/pause")
        let done = try await rt.act(.done(StepDone(verdict: .done, note: "Plan posted.")), step: "plan", on: run.id)
        XCTAssertEqual(done.last("plan")?.note, "Plan posted.")
        XCTAssertEqual(done.state, .paused, "a step done in a paused run does not go on")
        let again = try await rt.runbookRun(run.id)
        XCTAssertEqual(again, done)
    }

    func testRunbookRefusalsMap() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        var start = try contract(RunbookStart.self, "runbook-start", "full")
        start.runbook.steps[1].prompt = "Review {key} with {colour}."
        do {
            _ = try await rt.startRunbook(start)
            XCTFail("a runbook with problems starts")
        } catch let e as RunbookRefusal {
            XCTAssertEqual(e.problems.map(\.step), ["review-plan", "review-plan"])
        }
        start = try contract(RunbookStart.self, "runbook-start", "full")
        let run = try await rt.startRunbook(start)
        do {
            _ = try await rt.startRunbook(start)
            XCTFail("a second open run starts")
        } catch ProviderError.vendor(let code, _) {
            XCTAssertEqual(code, "409")
        }
        do {
            _ = try await rt.act(.approve, on: run.id)
            XCTFail("approve of a running run")
        } catch ProviderError.vendor(let code, _) {
            XCTAssertEqual(code, "409")
        }
        do {
            _ = try await rt.runbookRun("rb_00000000")
            XCTFail("an unknown run")
        } catch ProviderError.notFound {}
    }

    func testEachRunChangePushesAFrame() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        let frames = Frames()
        d.runbooks.observe { frames.add(FakeDaemon.frame($0)) }
        let run = try await rt.startRunbook(try contract(RunbookStart.self, "runbook-start", "full"))
        _ = try await rt.act(.stop, on: run.id)
        let runs = frames.all.compactMap { f -> RunbookRun? in
            struct Frame: Decodable { let type: String; let run: RunbookRun }
            return (try? DaemonClient.decode(Data(f.utf8)) as Frame).map(\.run)
        }
        XCTAssertEqual(runs.map(\.state), [.running, .stopped])
    }

    // MARK: Tabs (OVERSIRE-1073)

    func testLaunchWithTabNeedsTheFeature() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        let tab = LaunchTab(key: "item:TOWERTAIL-2", title: "TOWERTAIL-2")
        let inTab = LaunchRequest(repo: repo, name: "TOWERTAIL-2", agent: .claude, prompt: "work", key: "work:TOWERTAIL-2", tab: tab, workDir: repo + "/.wt/towertail-2")
        for r in [inTab, LaunchRequest(repo: repo, name: "TOWERTAIL-3", agent: .claude, prompt: "work", workDir: repo + "/.wt/towertail-3")] {
            do {
                _ = try await rt.launch(r)
                XCTFail("no error")
            } catch ProviderError.vendor(let code, let message) {
                XCTAssertEqual(code, MachineRuntime.noLaunchTabs)
                XCTAssertEqual(message, "Update oversire on mba to open sessions as tabs.")
            }
        }
        XCTAssertTrue(d.runtime.orders.isEmpty, "an old daemon gets no order with a tab or a work dir")
        // A request with neither goes to an old daemon as before.
        _ = try await rt.launch(LaunchRequest(repo: repo, name: "TOWERTAIL-4", agent: .claude, prompt: "work", key: "work:TOWERTAIL-4"))
        XCTAssertEqual(d.runtime.orders.count, 1)
        var info = d.info
        info.features = [DaemonInfo.launchTabs]
        d.info = info
        let l = try await rt.launch(inTab)
        XCTAssertEqual(l.card, "r-2::" + repo, "the pane is in the main workspace")
        XCTAssertEqual(d.sessions.first { $0.key == "work:TOWERTAIL-2" }?.cwd, inTab.workDir)
    }

    func testStartRunbookWithTabNeedsTheFeature() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        let s = try contract(RunbookStart.self, "runbook-start", "tab")
        do {
            _ = try await rt.startRunbook(s)
            XCTFail("no error")
        } catch ProviderError.vendor(let code, _) {
            XCTAssertEqual(code, MachineRuntime.noLaunchTabs)
        }
        XCTAssertTrue(d.runbooks.all.isEmpty, "an old daemon gets no run in a tab")
        var own = s
        own.place = .workspace
        own.tab = nil
        own.workDir = nil
        _ = try await rt.startRunbook(own)
        XCTAssertEqual(d.runbooks.all.count, 1, "a run in an own workspace goes to an old daemon")
        let d2 = FakeDaemon()
        var info = d2.info
        info.features = [DaemonInfo.launchTabs]
        d2.info = info
        let run = try await local(d2).startRunbook(s)
        XCTAssertEqual(run.place, .tab)
        XCTAssertEqual(run.tab, s.tab)
        XCTAssertEqual(run.workDir, s.workDir)
    }

    // MARK: Agent kinds (OVERSIRE-1077)

    func testCapabilitiesKeepAgentKinds() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        try await rt.refresh()
        XCTAssertTrue(rt is any RuntimeAgentListing, "the capability and the protocol go together")
        XCTAssertTrue(rt.capabilities.contains(.agentKinds))
        // A runtime that lists no kinds: the app does not say that it can.
        d.runtime.runtimes = [DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: true,
                                            capabilities: ["sessionInput", "workspaces", "runbooks"])]
        try await rt.refresh()
        XCTAssertFalse(rt.capabilities.contains(.agentKinds))
        do {
            _ = try await rt.runtimeAgents()
            XCTFail("no runtime lists kinds")
        } catch ProviderError.unsupported(let cap) {
            XCTAssertEqual(cap, .agentKinds)
        }
    }

    func testRuntimeAgentsReadsTheDaemon() async throws {
        let d = FakeDaemon()
        d.runtimeAgents["orca"] = try contract(RuntimeAgentsPage.self, "runtime-agents-page", "orca")
        let rt = local(d)
        let agents = try await rt.runtimeAgents()
        XCTAssertEqual(agents, [RuntimeAgent(id: "claude", name: "Claude Code"), RuntimeAgent(id: "opencode", name: "OpenCode"), RuntimeAgent(id: "omp", name: "Oh My Pi", isDefault: true)])
        XCTAssertEqual(d.calls, ["GET /v1/runtimes", "GET /v1/runtimes/orca/agents"], "the runtimes first, then the kinds of the runtime that lists them")
        // Orca is off: an empty page with its reason.
        d.runtimeAgents["orca"] = try contract(RuntimeAgentsPage.self, "runtime-agents-page", "empty")
        let none = try await rt.runtimeAgents()
        XCTAssertTrue(none.isEmpty)
    }

    func testModelsWithRuntime() async throws {
        let d = FakeDaemon()
        d.runtimeModels["orca/opencode"] = try contract(AgentModels.self, "agent-models", "orca-opencode")
        let rt = local(d)
        let m = try await rt.models(agent: "opencode", runtime: "orca", repo: "/Users/me/Projects/carromator")
        XCTAssertEqual(m.source, "orca")
        XCTAssertEqual(m.models.map(\.id), ["opencode-go/deepseek-v4.1-flash", "opencode-go/claude-sonnet-5-5"])
        XCTAssertEqual(m.models.first?.efforts, ["low", "high", "max", "default"], "the efforts that Orca lists come with the model")
        XCTAssertEqual(d.calls.last, "GET /v1/runtimes/orca/agents/opencode/models")
        XCTAssertEqual(d.requests.last?.url?.query, "repo=/Users/me/Projects/carromator", "the workspace goes in the query")
        _ = try await rt.models(agent: "opencode", runtime: "orca", repo: nil)
        XCTAssertNil(d.requests.last?.url?.query, "no workspace, no query")
        do {
            _ = try await rt.models(agent: "nope", runtime: "orca", repo: nil)
            XCTFail("an unknown kind is a 404")
        } catch {}
    }

    func testLaunchCopiesTheNote() async throws {
        let d = FakeDaemon()
        let rt = local(d)
        let r = LaunchRequest(repo: repo, name: "CAR-153", agent: AgentName(rawValue: "opencode"), prompt: "work", model: "opencode-go/deepseek-v4.1-flash",
                              effort: "high", profile: "orca:opencode", runtimeAgent: "opencode")
        d.runtime.startNote = "opencode opens in its own tab: OverSire cannot give it the effort high."
        let l = try await rt.launch(r)
        XCTAssertEqual(l.note, "opencode opens in its own tab: OverSire cannot give it the effort high.")
        guard case .start(let sent) = try XCTUnwrap(d.runtime.orders.first).order else { return XCTFail() }
        XCTAssertEqual([sent.agent.rawValue, sent.runtimeAgent, sent.profile, sent.model, sent.effort], ["opencode", "opencode", "orca:opencode", "opencode-go/deepseek-v4.1-flash", "high"])
        // A start with no note.
        d.runtime.startNote = nil
        let plain = try await rt.launch(r)
        XCTAssertNil(plain.note)
    }

    func testARuntimeAgentGoesToARuntimeWithAgentKinds() async throws {
        let d = FakeDaemon()
        d.runtime.runtimes = [DaemonRuntime(id: "first", name: "First", installed: true, reachable: true, capabilities: ["sessionInput", "workspaces"]),
                              DaemonRuntime(id: "kinds", name: "Kinds", installed: true, reachable: true, capabilities: ["sessionInput", "workspaces", "agentKinds"])]
        let rt = local(d)
        _ = try await rt.launch(LaunchRequest(repo: repo, name: "TOWERTAIL-2", agent: .claude, prompt: "work"))
        XCTAssertEqual(d.runtime.orders.last?.runtime.rawValue, "first", "a start of an OverSire agent takes the first runtime with workspaces")
        _ = try await rt.launch(LaunchRequest(repo: repo, name: "TOWERTAIL-3", agent: AgentName(rawValue: "omp"), prompt: "work", runtimeAgent: "omp"))
        XCTAssertEqual(d.runtime.orders.last?.runtime.rawValue, "kinds", "a start of a kind takes a runtime that lists kinds")
    }

    private final class Frames: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ f: String) { lock.withLock { list.append(f) } }
        var all: [String] { lock.withLock { list } }
    }
}
