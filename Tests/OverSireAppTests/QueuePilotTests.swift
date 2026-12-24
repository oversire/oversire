import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

extension Result {
    /// The failure of a result, or nil.
    var refusal: Failure? { if case .failure(let f) = self { return f }; return nil }
}

/// What the pages read of the Autopilot switch of each project, with fakes (OVERSIRE-1099).
@MainActor
final class QueuePilotTests: XCTestCase {
    /// Monday 21 December 2026, 09:20 UTC.
    private static let t0 = Date(timeIntervalSince1970: 1_797_844_800)
    private var d: TestAppData!
    private let clock = WallClock(t0)
    private var pilot: QueuePilot!
    private var over: ProjectSummary!
    private var sling: ProjectSummary!
    private var saved = PROJECTS_CFG
    private var savedAgents = AGENTS

    private var key: String { over.ref.storeKey }

    override func setUp() async throws {
        saved = PROJECTS_CFG
        savedAgents = AGENTS
        PROJECTS_CFG = ProjectsConfig()
        AGENTS.slots = [:]
        d = TestAppData()
        d.agentIndex.runtime = { FakeRuntime() }
        over = seed("OVERSIRE", id: "p1")
        sling = seed("SLING", id: "p2")
        PROJECTS_CFG.setOrcaRoot(over, "/no/such/workspace")
        PROJECTS_CFG.setOrcaRoot(sling, "/no/such/workspace")
        pilot = QueuePilot(writes: d.writes, store: d.projectStore, agents: d.agentIndex, now: { [clock] in clock.now })
        pilot.order = { _ in [] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        pilot.calendar = cal
    }

    override func tearDown() async throws {
        PROJECTS_CFG = saved
        AGENTS = savedAgents
        d = nil
    }

    /// A project with the items `<ID>-1` to `<ID>-3`, all Todo.
    private func seed(_ identifier: String, id: String) -> ProjectSummary {
        let ref = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: id, key: identifier.uppercased())
        let items = (1...3).map { n in
            Item(id: "i\(n)", key: "\(identifier)-\(n)", title: "Item \(n)", url: "", statusOptionId: "t", fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        let summary = ProjectSummary(ref: ref, identifier: identifier, title: identifier.capitalized, url: "", closed: false)
        let snap = ProjectSnapshot(summary: summary, statusOptions: [StatusOption(id: "t", name: "Todo", color: "", group: "unstarted"),
                                                                     StatusOption(id: "d", name: "Done", color: "", group: "completed")],
                                   items: items, fetchedAt: Date())
        d.projectStore.seed(snap)
        return summary
    }

    private func row(_ n: Int, project: String = "OVERSIRE", spec: Bool = true) -> QueueAutopilotCandidate {
        QueueAutopilotCandidate(key: "\(project)-\(n)", hasSpec: spec, why: "critical")
    }

    private func onRecord(_ p: ProjectSummary) -> QueueAutopilot {
        QueueAutopilot(project: p.ref.storeKey, identifier: p.identifier, mode: .on, since: clock.now, by: "human", updatedAt: clock.now)
    }

    // MARK: Refusals

    func testRefusal() {
        XCTAssertNil(pilot.refusal(over))
        var l = PROJECTS_CFG.local("OVERSIRE")
        l.review.mode = .pr
        PROJECTS_CFG.setLocal("OVERSIRE", l)
        XCTAssertEqual(pilot.refusal(over)?.text, "oversire reviews code in pull requests. Autopilot merges only on the home.")
        PROJECTS_CFG.setOrcaRoot(over, nil)
        XCTAssertEqual(pilot.refusal(over)?.text, "oversire has no Orca workspace. Set it in Settings › Projects.")
    }

    // MARK: The home

    func testTheHomeGivesTheHoldsAndWhatAMergeWas() async throws {
        let until = clock.now.addingTimeInterval(3600)
        var answer = QueueAutopilotStatus(project: "OVERSIRE", state: .on, slots: 1,
                                          limited: [.init(agent: "claude", resetsAt: until, why: .ahead)],
                                          holds: [.init(step: .ship, agents: ["claude"], until: until)],
                                          mergedToday: [.init(key: "OVERSIRE-1", what: .planCode)])
        var asked: [String] = []
        pilot.read = { project in
            asked.append(project)
            return answer
        }
        let merged = QueueAutopilotItem(key: "OVERSIRE-1", project: key, step: .merge, state: .merged, startedAt: clock.now.addingTimeInterval(-60), updatedAt: clock.now)
        pilot.seed(records: [onRecord(over)], items: [merged])
        var posts = 0
        let o = NotificationCenter.default.addObserver(forName: QueuePilot.changed, object: pilot, queue: .main) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(o) }
        XCTAssertNil(pilot.status(over).limited, "no answer yet")
        let read = await Wait.until(timeout: .seconds(2)) { posts == 1 }
        XCTAssertTrue(read, "the answer publishes")
        let st = pilot.status(over)
        XCTAssertEqual(st.limited, answer.limited)
        XCTAssertEqual(st.mergedToday?.map(\.what), [.planCode])
        XCTAssertEqual(pilot.holds(), answer.holds)
        XCTAssertEqual(asked, ["OVERSIRE"], "one read for each minute")

        answer.holds = nil
        clock.advance(61)
        _ = pilot.holds()
        let again = await Wait.until(timeout: .seconds(2)) { posts == 2 }
        XCTAssertTrue(again)
        XCTAssertEqual(pilot.holds(), [])
    }

    // MARK: Live reload

    func testARemoteGlobalPauseReloadsLive() async throws {
        try await d.writes.store.put(onRecord(over))
        var posts = 0
        let o = NotificationCenter.default.addObserver(forName: QueuePilot.changed, object: pilot, queue: .main) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(o) }
        let until = clock.now.addingTimeInterval(3600)
        try await d.writes.store.put(QueueAutopilotGlobal(pausedUntil: until, spec: "until mon", by: "human", updatedAt: clock.now))
        NotificationCenter.default.post(name: StoreWrites.remoteChanged, object: d.writes, userInfo: ["collection": QueueAutopilotGlobal.collection])
        XCTAssertEqual(pilot.phase(key), .paused(until: until, all: true))
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(pilot.global()?.spec, "until mon")
    }

    func testARemoteWriteReloadsLive() async throws {
        var posts = 0
        let o = NotificationCenter.default.addObserver(forName: QueuePilot.changed, object: pilot, queue: .main) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(o) }
        XCTAssertEqual(pilot.phase(key), .off, "no record")
        try await d.writes.store.put(QueueAutopilot(project: key, identifier: "OVERSIRE", mode: .on, since: clock.now, by: "human", updatedAt: clock.now))
        NotificationCenter.default.post(name: StoreWrites.remoteChanged, object: d.writes, userInfo: ["collection": QueueAutopilot.collection])
        XCTAssertEqual(pilot.phase(key), .on)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(pilot.setting(key)?.by, "human")
    }

    // MARK: Accounts

    /// A defined account names its agents. A login of a Mac gives the agents with no account on its harness.
    func testAnAccountMapsToItsAgents() {
        let def = AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)
        let defined = AgentAccount(id: "btd-1", harness: "claude", login: .subscription, origins: [], machines: ["mbp"], level: .ok, readAt: Date(), source: .probe, defined: "claude:btd")
        let login = AgentAccount(id: "login-1", harness: "codex", login: .subscription, origins: [], machines: ["mbp"], level: .ok, readAt: Date(), source: .probe)
        var rt = RuntimeConfig()
        rt.add("claude-max", cli: "claude")
        let shared = RuntimeConfig.shared
        RuntimeConfig.shared = SharedAgents()
        defer { RuntimeConfig.shared = shared }
        let page = AgentAccountsPage(accounts: [defined, login], acks: [], levels: .defaults,
                                     defined: [AgentAccountView(def: def, agents: ["claude-max", "reviewer"], observed: ["btd-1"])])
        XCTAssertEqual(QueuePilot.agents(of: defined, page: page, runtime: rt), ["claude-max", "reviewer"])
        XCTAssertEqual(QueuePilot.agents(of: login, page: page, runtime: rt), ["codex"])
    }

    // MARK: Overview and preview

    func testOverviewListsEachProject() {
        let until = clock.now.addingTimeInterval(3600)
        pilot.seed(records: [onRecord(over), onRecord(sling)], global: QueueAutopilotGlobal(pausedUntil: until, spec: "1h", by: "human", updatedAt: clock.now))
        let o = pilot.overview()
        XCTAssertEqual(o.projects.map(\.project), ["OVERSIRE", "SLING"])
        XCTAssertTrue(o.projects.allSatisfy { $0.state == .paused && $0.pausedBy == .all && $0.until == until })
        XCTAssertEqual(o.allPausedUntil, until)
    }

    func testPreviewWritesNothing() {
        pilot.order = { _ in [self.row(1), self.row(2), self.row(3, spec: false)] }
        let pv = pilot.preview(over, options: QueueAutopilotOptions(slots: 2))
        XCTAssertEqual(pv.project, "OVERSIRE")
        XCTAssertEqual(pv.slots, 2)
        XCTAssertEqual(pv.plans, .auto)
        XCTAssertEqual(pv.order.map(\.key), ["OVERSIRE-1", "OVERSIRE-2", "OVERSIRE-3"])
        XCTAssertEqual(pv.order.map(\.run), [.ship, .ship, .planShip])
        XCTAssertEqual(pv.runbooks?.ship?.id, "ship")
        XCTAssertEqual(pv.merge?.mode, .local)
        XCTAssertEqual(pv.stops?.first, "A decision at a gate")
        XCTAssertNil(pv.refusal)
        XCTAssertNil(pilot.setting(key), "a preview writes no record")
        var l = PROJECTS_CFG.local("OVERSIRE")
        l.review.mode = .pr
        PROJECTS_CFG.setLocal("OVERSIRE", l)
        XCTAssertEqual(pilot.preview(over, options: QueueAutopilotOptions()).refusal, "oversire reviews code in pull requests. Autopilot merges only on the home.")
    }
}
