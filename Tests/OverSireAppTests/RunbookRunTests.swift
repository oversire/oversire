import OverSireCore
import OverSireTestKit
import RuntimeDaemon
import XCTest
@testable import OverSireApp

final class RunbookRunTests: XCTestCase {
    private let summary = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE"),
                                         identifier: "OVERSIRE", title: "OverSire", url: "https://app.plane.so/ocral/projects/p1", closed: false)
    private let item = Item(id: "i341", key: "OVERSIRE-341", title: "Retry a failed sync", url: "https://app.plane.so/ocral/browse/OVERSIRE-341/",
                            statusOptionId: nil, fields: [:], assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(),
                            activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)

    private func starter(_ rt: FakeRuntime?, cfg: ProjectsConfig = ProjectsConfig(), root: String? = "/src/oversire-workspace") -> RunbookStarter {
        var s = RunbookStarter()
        s.runtime = { rt }
        s.root = { _ in root }
        s.cfg = { cfg }
        return s
    }

    private func config() -> ProjectsConfig {
        var cfg = ProjectsConfig()
        cfg.runtime.add("claude-max", cli: "claude")
        cfg.runtime.profiles["claude-max"]?.model = "claude-opus-5-5"
        cfg.runtime.runbooks = cfg.runtime.defaultRunbooks
        return cfg
    }

    // MARK: Starter

    func testTheStartResolvesEachAgentOfTheSteps() throws {
        let cfg = config()
        let full = try XCTUnwrap(cfg.runtime.runbook("ship"))
        let s = try starter(nil, cfg: cfg).request(full, item: item, in: summary)
        XCTAssertEqual(s.repo, "/src/oversire-workspace")
        XCTAssertEqual(s.item.key, "OVERSIRE-341")
        XCTAssertEqual(s.item.url.absoluteString, item.url)
        XCTAssertEqual(s.title, item.title)
        XCTAssertNil(s.startAt)
        XCTAssertEqual(Set(s.agents.keys), ["claude", "claude-max"])
        XCTAssertEqual(s.agents["claude-max"]?.model, "claude-opus-5-5")
        XCTAssertEqual(s.agents["claude-max"]?.profile, "claude-max")
        XCTAssertEqual(s.agents["claude"]?.command, "claude -n OVERSIRE-341", "the command name is the item key")
        XCTAssertEqual(s.runbook, full)
    }

    /// OVERSIRE-1147: the autopilot marks its starts. The daemon paces the steps of a marked run.
    func testRequestSetsTheOrigin() async throws {
        let cfg = config()
        let book = try XCTUnwrap(cfg.runtime.runbook("ship"))
        let marked = try starter(nil, cfg: cfg).request(book, item: item, in: summary, origin: "autopilot")
        XCTAssertEqual(marked.origin, "autopilot")
        XCTAssertNil(try starter(nil, cfg: cfg).request(book, item: item, in: summary).origin, "a start by hand has no origin")
        // The engine keeps the origin of the start on the run.
        let rt = FakeRuntime()
        let run = try await starter(rt, cfg: cfg).start(book, item: item, in: summary, origin: "autopilot")
        XCTAssertEqual(run.origin, "autopilot")
        XCTAssertEqual(rt.runbooks.all.map(\.origin), ["autopilot"])
    }

    func testTheStartRefusesABadRunbookAndNoRoot() throws {
        let cfg = config()
        var book = try XCTUnwrap(cfg.runtime.runbook("ship"))
        book.steps[1].review?.fix = "implement"
        XCTAssertThrowsError(try starter(nil, cfg: cfg).request(book, item: item, in: summary)) { e in
            XCTAssertEqual((e as? RunbookRefusal)?.problems.map(\.text), ["Review Implementation: the fix step must be a step after the review."])
        }
        XCTAssertThrowsError(try starter(nil, cfg: cfg, root: nil).request(cfg.runtime.runbooks[0], item: item, in: summary)) { e in
            XCTAssertEqual(e as? SessionStartError, .noRoot("OVERSIRE"))
        }
    }

    // OVERSIRE-1080: an unknown agent does not refuse the start. The daemon runs the default agent under the unknown name.
    func testStartRunsTheFallbackForAnUnknownAgent() throws {
        let cfg = config()
        var book = try XCTUnwrap(cfg.runtime.runbook("ship"))
        book.steps[0].agent = "clause-sonnet"
        let s = try starter(nil, cfg: cfg).request(book, item: item, in: summary)
        XCTAssertEqual(Set(s.agents.keys), ["clause-sonnet", "claude-max"])
        XCTAssertEqual(s.agents["clause-sonnet"]?.cli, "claude")
        XCTAssertEqual(s.agents["clause-sonnet"]?.profile, "claude", "the spec is the one of the default agent")
        XCTAssertEqual(s.agents["clause-sonnet"]?.command, "claude -n OVERSIRE-341")
        XCTAssertEqual(s.runbook, book, "the runbook keeps the name of the step")
    }

    func testStartStillRefusesAnError() throws {
        let cfg = config()
        var book = try XCTUnwrap(cfg.runtime.runbook("ship"))
        book.steps[0].agent = "clause-sonnet"
        book.steps[2].prompt = "Fix the gaps in {group}."
        XCTAssertThrowsError(try starter(nil, cfg: cfg).request(book, item: item, in: summary)) { e in
            let r = e as? RunbookRefusal
            XCTAssertEqual(r?.message, "Ship has problems.")
            XCTAssertEqual(r?.problems.map(\.text), ["Implement Fixes: the prompt has no {done}."], "the warning is not in the refusal")
        }
    }

    /// The machine check takes the agent that runs: the default agent for an unknown name.
    func testTheMachineCheckTakesTheResolvedAgent() async throws {
        var cfg = config()
        cfg.runtime.runsOn["claude"] = ["mini"]
        var book = try XCTUnwrap(cfg.runtime.runbook("ship"))
        book.steps[0].agent = "clause-sonnet"
        do {
            _ = try await starter(FakeRuntime(), cfg: cfg).start(book, item: item, in: summary)
            XCTFail("the default agent does not run on this machine")
        } catch {
            XCTAssertEqual(error as? SessionStartError, .runsOn("claude runs only on mini. Run sessions on is \(FakeRuntime().account.id)."))
        }
    }

    func testTheStartNeedsADaemonWithRunbooks() async throws {
        let cfg = config()
        let book = cfg.runtime.runbooks[0]
        do {
            _ = try await starter(nil, cfg: cfg).start(book, item: item, in: summary)
            XCTFail("a start with no runtime")
        } catch { XCTAssertEqual(error as? SessionStartError, .noRuntime) }
        do {
            _ = try await starter(FakeRuntime(capabilities: [.sessionInput]), cfg: cfg).start(book, item: item, in: summary)
            XCTFail("a start on an old daemon")
        } catch { XCTAssertEqual(error as? SessionStartError, .noRunbooks) }
    }

    func testAStartAtAStepSkipsTheStepsBefore() async throws {
        let cfg = config()
        let rt = FakeRuntime()
        let run = try await starter(rt, cfg: cfg).start(Runbook.planAndShip(cfg.runtime), item: item, in: summary, at: "implement")
        XCTAssertEqual(run.current, "implement")
        XCTAssertEqual(run.state, .running, "a start at a step that pauses before does not wait at the gate")
        XCTAssertEqual(run.steps.prefix(3).map(\.state), [.skipped, .skipped, .skipped])
        let shown = await MainActor.run { RUNBOOKS.run(for: "OVERSIRE-341") }
        XCTAssertEqual(shown?.id, run.id, "the start shows in the book at once")
    }

    // MARK: Book

    func testTheBookKeepsTheNewestRunOfEachItem() async throws {
        let rt = FakeRuntime()
        let clock = Ticks()
        rt.runbooks.now = { clock.next() }
        let cfg = config()
        let book = RunbookBook(runtime: { rt })
        let s = try starter(rt, cfg: cfg).request(cfg.runtime.runbooks[1], item: item, in: summary)
        let first = try rt.runbooks.start(s)
        await book.refresh()
        XCTAssertEqual(book.run(for: "OVERSIRE-341"), first)
        XCTAssertEqual(book.open.map(\.id), [first.id])
        XCTAssertTrue(book.waiting.isEmpty)

        let paused = try rt.runbooks.act(.pause, on: first.id)
        let changed = expectation(forNotification: RunbookBook.changed, object: book)
        book.apply(paused)
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertEqual(book.waiting.map(\.id), [first.id])
        book.apply(first)
        XCTAssertEqual(book.run(for: "OVERSIRE-341")?.state, .paused, "an older copy of the run does not win")

        let stopped = try rt.runbooks.act(.stop, on: first.id)
        book.apply(stopped)
        var later = try rt.runbooks.start(s)
        later.started = stopped.started.addingTimeInterval(60)
        book.apply(later)
        book.apply(stopped)
        XCTAssertEqual(book.run(for: "OVERSIRE-341")?.id, later.id, "a newer run of the item wins")
    }

    func testTheBookReadsNothingWithoutRunbooks() async throws {
        let rt = FakeRuntime(capabilities: [.sessionInput])
        let book = RunbookBook(runtime: { rt })
        let cfg = config()
        _ = try rt.runbooks.start(try starter(rt, cfg: cfg).request(cfg.runtime.runbooks[1], item: item, in: summary))
        await book.refresh()
        XCTAssertTrue(book.open.isEmpty)
    }

    // MARK: Tabs (OVERSIRE-1073)

    /// The snapshot of the item: it sits in one epic.
    private func snapshot() -> ProjectSnapshot {
        let epic = Epic(id: "e1", key: "DIS", title: "Discovery v0", state: .active, url: "", project: summary.ref)
        var it = item
        it.epicId = epic.id
        return ProjectSnapshot(summary: summary, statusOptions: [], items: [it], fetchedAt: Date(), epics: [epic])
    }

    private final class Notes: @unchecked Sendable { var machines: [String] = [] }

    func testTabStartSendsPlaceTabAndWorkDir() async throws {
        let cfg = config()
        let rt = FakeRuntime()
        let snap = snapshot()
        let ship = try XCTUnwrap(cfg.runtime.runbook("ship"))
        let run = try await starter(rt, cfg: cfg).start(ship, item: snap.items[0], in: summary, snap: snap)
        XCTAssertEqual(run.place, .tab, "tab is the default")
        XCTAssertEqual(run.tab, LaunchTab(key: "epic:e1", title: "DIS · Discovery v0"))
        XCTAssertEqual(run.workDir, "/src/oversire-workspace/.wt/oversire-341")
        XCTAssertTrue(rt.launches.isEmpty, "the app sends no launch: the daemon makes each step pane")
        // The setting of the project, or the `in` arg, gives an own workspace: the request of before.
        var own = cfg
        var l = own.local("OVERSIRE")
        l.sessionsIn = .workspace
        own.setLocal("OVERSIRE", l)
        let asBefore = try starter(nil, cfg: own).request(ship, item: snap.items[0], in: summary, snap: snap)
        XCTAssertNil(asBefore.place)
        XCTAssertNil(asBefore.tab)
        XCTAssertNil(asBefore.workDir)
        let arg = try starter(nil, cfg: cfg).request(ship, item: snap.items[0], in: summary, place: .workspace, snap: snap)
        XCTAssertNil(arg.place, "the arg wins over the setting")
        let noSnap = try starter(nil, cfg: cfg).request(ship, item: item, in: summary)
        XCTAssertNil(noSnap.place, "a start that knows no snapshot opens as before")
    }

    // MARK: Orca agents (OVERSIRE-1077)

    func testOrcaAgentStepIsValid() throws {
        let savedOrca = OrcaAgentBook.shared.agents()
        defer { OrcaAgentBook.shared.seed(savedOrca) }
        OrcaAgentBook.shared.seed([RuntimeAgent(id: "opencode", name: "OpenCode"), RuntimeAgent(id: "omp", name: "Oh My Pi")])
        let cfg = config()
        let names = cfg.runtime.runbookAgents
        XCTAssertTrue(names.contains("orca:opencode") && names.contains("orca:omp") && names.contains("claude-max"), "the Orca agents are names that a step can take")
        var book = try XCTUnwrap(cfg.runtime.runbook("ship"))
        book.steps[0].agent = "orca:opencode"
        XCTAssertEqual(book.validate(agents: names), [], "a step with an Orca agent is valid")
        let s = try starter(nil, cfg: cfg).request(book, item: item, in: summary)
        let spec = try XCTUnwrap(s.agents["orca:opencode"])
        XCTAssertEqual([spec.cli, spec.profile, spec.runtimeAgent].map { "\($0 ?? "nil")" }, ["opencode", "orca:opencode", "opencode"])
        XCTAssertNil(spec.command, "the kind starts itself, so the spec has no command")
        XCTAssertNil(spec.env)
        XCTAssertNil(spec.model, "no model of the project")
        // With no list from Orca, the step names an agent that is not there.
        OrcaAgentBook.shared.seed(nil)
        XCTAssertEqual(book.validate(agents: cfg.runtime.runbookAgents).map(\.text), ["Implement: there is no agent orca:opencode."])
    }

    func testPlanInATabHasNoWorkDir() throws {
        let cfg = config()
        let snap = snapshot()
        let plan = try XCTUnwrap(cfg.runtime.runbook("plan"))
        let s = try starter(nil, cfg: cfg).request(plan, item: snap.items[0], in: summary, snap: snap)
        XCTAssertEqual(s.place, .tab)
        XCTAssertEqual(s.tab?.key, "epic:e1")
        XCTAssertNil(s.workDir, "Plan reads the repo in place")
    }

    func testOldDaemonRunsInOwnWorkspace() async throws {
        let d = FakeDaemon()
        let rt = LocalMachineRuntime(machine: "mba", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: d), pause: { _ in })
        try await rt.refresh()
        let notes = Notes()
        var s = RunbookStarter()
        s.runtime = { rt }
        s.root = { _ in "/src/oversire-workspace" }
        s.cfg = { self.config() }
        s.noteNoTabs = { notes.machines.append($0) }
        let snap = snapshot()
        let ship = try XCTUnwrap(config().runtime.runbook("ship"))
        let run = try await s.start(ship, item: snap.items[0], in: summary, snap: snap)
        XCTAssertEqual(run.place, nil, "the run opens in an own workspace")
        XCTAssertNil(run.tab)
        XCTAssertNil(run.workDir)
        XCTAssertEqual(d.runbooks.all.count, 1)
        let starts = d.requests.filter { $0.httpMethod == "POST" && $0.url?.path == "/v1/runbook-runs" }
        XCTAssertEqual(starts.count, 1, "the daemon that refuses tabs gets one start, with no tab fields")
        XCTAssertEqual(notes.machines, ["mba"], "the user gets a note")
    }

    /// A time that moves 1 s on each read.
    private final class Ticks: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_792_400_000)
        func next() -> Date { lock.withLock { t += 1; return t } }
    }
}
