import XCTest
import OverSireCore
import OverSireAI
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

/// Each automatic action asks mayAct after its own checks. False: no start, no write, no AI call (OVERSIRE-325).
@MainActor
final class AutomationGatesTests: XCTestCase {
    private var dir: URL!
    private var writes: StoreWrites!
    private var projects: ProjectStore!
    private var agents: AgentIndex!
    private var asked = 0
    private var savedAgents = AGENTS
    private var savedAI = AI_CFG

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        savedAgents = AGENTS
        savedAI = AI_CFG
        writes = StoreWrites(store: LocalStore(dir: dir))
        projects = ProjectStore(trackers: ENV, notifier: ProjectNotifier(),
                                statePath: dir.path + "/state.json", activityPath: dir.path + "/activity.jsonl")
        agents = AgentIndex(writes: nil)
        let rt = FakeRuntime()
        agents.runtime = { rt }
        asked = 0
    }

    override func tearDown() async throws {
        AGENTS = savedAgents
        AI_CFG = savedAI
        try? FileManager.default.removeItem(at: dir)
    }

    private func no() -> Bool {
        asked += 1
        return false
    }

    /// A desk that keeps its rows, so no row goes to a daemon.
    private actor NoRows: EventOutlet {
        func append(_ drafts: [EventDraft]) async {}
        func link(_ links: [ItemLink]) async {}
    }

    /// The held rows need the lease, as the start did before OVERSIRE-1099.
    func testQueueAsksBeforeItStarts() {
        let q = WorkQueue(writes: writes, store: projects, agents: agents)
        q.mayAct = { [unowned self] in self.no() }
        q.tick(workstreams: WorkstreamIndex())
        XCTAssertEqual(asked, 1)
    }

    /// OVERSIRE-1099: the start gate moved from the queue to the pilot.
    func testPilotAsksBeforeItStarts() async throws {
        try await writes.store.put(QueueAutopilot(project: "plane:ocral:p1", identifier: "OVERSIRE", mode: .on, updatedAt: Date()))
        let q = WorkQueue(writes: writes, store: projects, agents: agents)
        let p = QueuePilot(writes: writes, store: projects, queue: q, reviews: ReviewBook(sources: { [] }, bus: ChangeBus(schedule: { _, _ in })),
                           agents: agents, events: EventDesk(outlet: NoRows()))
        p.mayAct = { [unowned self] in self.no() }
        p.tick(workstreams: WorkstreamIndex())
        XCTAssertEqual(asked, 1)
    }

    func testEpicAutoCloseAsksBeforeItCloses() {
        let c = EpicAutoClose(path: nil, store: projects)
        c.enabled = { _ in true }
        c.mayAct = { [unowned self] in self.no() }
        c.check([Self.readyEpicSnapshot()])
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(c.memory.closed.isEmpty)
        XCTAssertTrue(c.inFlight.isEmpty)
    }

    /// One epic with one done item.
    private static func readyEpicSnapshot() -> ProjectSnapshot {
        let ref = ProjectRef(workspace: "w", id: "p")
        let item = Item(id: "i1", key: "ENG-1", title: "One", url: "u", statusOptionId: "d", fields: [:], assignees: [], labels: [], author: nil,
                        updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false, body: nil,
                        parentId: nil, epicId: "e1", otherEpicIds: nil)
        return ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "ENG", title: "Board", url: "", closed: false),
                               statusOptions: [StatusOption(id: "d", name: "Done", color: "", group: "completed")],
                               items: [item], fetchedAt: Date(),
                               epics: [Epic(id: "e1", title: "Epic", state: .active, url: "u", project: ref)])
    }

    func testCleanerAsksBeforeItRemoves() {
        AGENTS.cleanup.auto = true
        let c = Cleaner(defaults: UserDefaults(suiteName: "oversire-tests")!)
        c.mayAct = { [unowned self] in self.no() }
        c.sweep(TestAppData())
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(c.running.isEmpty)
    }

    func testWriteBackAsksBeforeItWrites() {
        AGENTS.writeBack.enabled = true
        let w = PlaneWriteBack(path: dir.path + "/writeback.json", store: projects, trackers: ENV)
        w.mayAct = { [unowned self] in self.no() }
        w.sync([])
        XCTAssertEqual(asked, 1)
    }

    func testSessionNotesAskBeforeTheComment() {
        AI_CFG.sessionSummary = true
        AGENTS.writeBack.enabled = true
        AGENTS.writeBack.sessionComment = true
        let w = PlaneWriteBack(path: dir.path + "/writeback.json", store: projects, trackers: ENV)
        let n = SessionNotes(path: dir.path + "/sessions.json", agents: agents, store: projects, writeBack: w)
        n.mayAct = { [unowned self] in self.no() }
        n.tick()
        XCTAssertEqual(asked, 1)
    }

    func testCIDigestWaitsForTheOwner() {
        AI_CFG.digest = true
        AI_CFG.digestHour = 0
        let cia = CIAssist(path: dir.path + "/ci-assist.json", ai: { nil })
        cia.mayAct = { false }
        XCTAssertFalse(cia.digestDue())
        cia.mayAct = { true }
        XCTAssertTrue(cia.digestDue())
    }

    // OVERSIRE-524: a client turns off each gate, also with no owner.
    func testClientTurnsOffEachGate() {
        XCTAssertTrue(ClientMode.mayAct(.full, owner: nil), "Full with no group acts")
        XCTAssertTrue(ClientMode.mayAct(.full, owner: true))
        XCTAssertFalse(ClientMode.mayAct(.full, owner: false))
        XCTAssertFalse(ClientMode.mayAct(.client, owner: nil))
        XCTAssertFalse(ClientMode.mayAct(.client, owner: true))

        let gate = { ClientMode.mayAct(.client, owner: nil) }
        let q = WorkQueue(writes: writes, store: projects, agents: agents)
        q.mayAct = { [unowned self] in self.asked += 1; return gate() }
        q.tick(workstreams: WorkstreamIndex())
        let p = QueuePilot(writes: writes, store: projects, queue: q, reviews: ReviewBook(sources: { [] }, bus: ChangeBus(schedule: { _, _ in })),
                           agents: agents, events: EventDesk(outlet: NoRows()))
        p.mayAct = { [unowned self] in self.asked += 1; return gate() }
        p.tick(workstreams: WorkstreamIndex())
        AGENTS.cleanup.auto = true
        let c = Cleaner(defaults: UserDefaults(suiteName: "oversire-tests")!)
        c.mayAct = { [unowned self] in self.asked += 1; return gate() }
        c.sweep(TestAppData())
        AGENTS.writeBack.enabled = true
        let w = PlaneWriteBack(path: dir.path + "/writeback.json", store: projects, trackers: ENV)
        w.mayAct = { [unowned self] in self.asked += 1; return gate() }
        w.sync([])
        AI_CFG.digest = true
        AI_CFG.digestHour = 0
        let cia = CIAssist(path: dir.path + "/ci-assist.json", ai: { nil })
        cia.mayAct = gate
        XCTAssertFalse(cia.digestDue())
        let e = EpicAutoClose(path: nil, store: projects)
        e.enabled = { _ in true }
        e.mayAct = { [unowned self] in self.asked += 1; return gate() }
        e.check([Self.readyEpicSnapshot()])
        XCTAssertEqual(asked, 5)
        XCTAssertTrue(e.inFlight.isEmpty)
        XCTAssertTrue(c.running.isEmpty)
    }
}
