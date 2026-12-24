import XCTest
import OverSireCore
import OverSireAI
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

@MainActor
final class StatusJobTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private var dir: URL!
    private var agents: AgentIndex!
    private var job: StatusJob!
    private var clock: Date!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("status-job-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        AGENTS.aiMode = .ask
        AI_CFG.agentChecks = true
        clock = t0
        let writes = StoreWrites(store: LocalStore(dir: dir))
        let projects = ProjectStore(trackers: ENV, notifier: ProjectNotifier(),
                                    statePath: dir.path + "/state.json", activityPath: dir.path + "/activity.jsonl")
        agents = AgentIndex(writes: nil)
        agents.hold = true
        agents.now = { [unowned self] in self.clock }
        job = StatusJob(path: dir.path + "/status.json", agents: agents,
                        queue: WorkQueue(writes: writes, store: projects, agents: agents))
        job.now = { [unowned self] in self.clock }
        job.ai = { nil }
        world = (WorkstreamIndex(), projects)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private var world: (WorkstreamIndex, ProjectStore)!

    private func seed(_ phase: AgentSession.Phase, message: String?, fingerprint: String = "f1", same: TimeInterval = 0) {
        let a = AgentSession(phase: phase, since: t0, card: "c1", paneKey: "p1", message: message)
        var w = SessionWatch(at: clock.addingTimeInterval(-same))
        w.fingerprint = fingerprint
        w.readAt = clock
        agents.seed("A-1", a, watch: w)
    }

    private func tick() { job.tick(workstreams: world.0, store: world.1) }

    private func made(_ state: StatusReply.State, next: [String] = [], needsYou: [StatusReply.Step] = []) -> SessionStatus {
        let s = SessionStatus(id: "s-\(state)", key: "A-1", reply: StatusReply(state: state, headline: "h", next: next, needsYou: needsYou),
                              ticks: needsYou.map { _ in false }, at: clock, trigger: .turnEnd, byAI: true,
                              message: agents.agent("A-1")?.messageHash, read: "Read 1 turn")
        job.seed(s)
        return s
    }

    // Session done does not mean the item is done. A Completed or Cancelled item gets no status.
    func testAClosedItemGetsNoStatus() throws {
        world = (WorkstreamIndex(), try projects(group: "cancelled"))
        seed(.done, message: "I need you to set the API key.")
        tick()
        XCTAssertNil(job.status("A-1"))
        XCTAssertEqual(job.refreshable, [])

        world = (WorkstreamIndex(), try projects(group: "started"))
        tick()
        XCTAssertEqual(job.status("A-1")?.state, .blocked)
        XCTAssertEqual(job.refreshable, ["A-1"])
    }

    // With AI, the home daemon reads each session. Refresh asks it and shows the record of the contract fixture.
    func testRefreshAsksTheDaemon() throws {
        job.ai = { AIClient(cfg: AIConfig(), forward: FakeAIEngine().forward) }
        seed(.done, message: "I need you to set the API key.")
        tick()
        XCTAssertNil(job.status("OVERSIRE-153"))
        XCTAssertTrue(job.statuses.isEmpty, "the app makes no status with AI")

        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Contract/fixtures/session-status/blocked.json").standardized
        let record = JSONValue(any: try JSONSerialization.jsonObject(with: Data(contentsOf: file)))
        var sent: MemberCallRequest?
        job.daemon = { req in
            sent = req
            return AppCallResult(id: "c1", status: .ok, summary: "Read the status of 1 sessions.", data: .array([record]))
        }
        let done = expectation(forNotification: StatusJob.changed, object: job) { [unowned self] _ in
            self.job.status("OVERSIRE-153") != nil && self.job.reading.isEmpty
        }
        job.refresh(keys: ["oversire-153"])
        wait(for: [done], timeout: 5)
        XCTAssertEqual(sent, MemberCallRequest(action: "status.refresh", args: .object(["keys": .array([.string("OVERSIRE-153")])])))
        let s = try XCTUnwrap(job.status("OVERSIRE-153"))
        XCTAssertEqual(s.state, .blocked)
        XCTAssertEqual(s.reply.needsYou.map(\.kind), ["manual-check", "secret"])
        XCTAssertEqual(s.ticks, [true, false])
        XCTAssertNotNil(s.snoozedUntil)
        XCTAssertNil(job.errors["OVERSIRE-153"])
    }

    private func projects(group: String) throws -> ProjectStore {
        let ref = ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ws"), id: "p1", key: "A")
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "A", title: "A", url: "https://plane/a", closed: false),
                                   statusOptions: [StatusOption(id: "s1", name: group, color: "#000", group: group)],
                                   items: [Item(id: "i1", key: "A-1", title: "Page", url: "https://plane/A-1", statusOptionId: "s1", fields: [:],
                                                assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: t0, activityAt: t0,
                                                commentCount: 0, lastComment: nil, mentionsMe: false)],
                                   fetchedAt: t0)
        let path = dir.path + "/state-\(group).json"
        let disk: [String: AnyEncodable] = ["snapshots": AnyEncodable([ref.storeKey: snap]), "readActivity": AnyEncodable([String]()),
                                            "readItems": AnyEncodable([String]())]
        try JSONEncoder().encode(disk).write(to: URL(fileURLWithPath: path))
        let store = ProjectStore(trackers: ENV, notifier: ProjectNotifier(),
                                 statePath: path, activityPath: dir.path + "/activity.jsonl")
        XCTAssertNotNil(store.item(key: "A-1"))
        return store
    }

    func testWithoutAIOnlyTheBlockedHeuristicsRun() {
        seed(.done, message: "Released.\n\nI need you for the manual check:\n- Take a capture on 2 displays\n- Send it to Orca")
        tick()
        let s = job.status("A-1")
        XCTAssertEqual(s?.state, .blocked)
        XCTAssertEqual(s?.byAI, false)
        XCTAssertEqual(s?.reply.needsYou.map(\.text), ["Take a capture on 2 displays", "Send it to Orca"])
        XCTAssertEqual(agents.state("A-1"), .blocked, "the status feeds the session state")
        XCTAssertEqual(job.blocking.map(\.key), ["A-1"])
        seed(.done, message: "Released.", fingerprint: "f2")
        XCTAssertNotNil(job.outOfDate(s!), "a screen change puts the status out of date")
        seed(.done, message: "Released.\n\nI need you for the manual check:\n- Take a capture on 2 displays\n- Send it to Orca")

        agents.tracked = { _ in true }
        agents.open = { _ in false }
        XCTAssertEqual(job.outOfDate(s!), "Out of date: the item is done", "the user closed the item after the read")
        XCTAssertNotEqual(agents.state("A-1"), .blocked)
        XCTAssertTrue(job.blocking.isEmpty)
        XCTAssertNotEqual(job.item("A-1")?.text, "Blocked on you")
        agents.open = { _ in true }

        job.toggle(s!.id, step: 1)
        XCTAssertEqual(job.status("A-1")?.report, "Manual check: 1 of 2 pass.\n- [ ] Take a capture on 2 displays\n- [x] Send it to Orca")

        // The daemon has no record of this result, so the call takes it along.
        let call = job.withResult(MemberCallRequest(action: "status.snooze", args: .object(["id": .string(s!.id)])))
        XCTAssertEqual(call.args["result"]?["key"]?.string, "A-1")
        var snoozed = s!
        snoozed.snoozedUntil = clock.addingTimeInterval(86400)
        job.absorb(answer: JSONValue(encoding: snoozed))
        XCTAssertTrue(job.blocking.isEmpty, "a snoozed status leaves the list")
    }

    func testTheAnswerOfTheDaemonChangesTheStatus() {
        seed(.done, message: "I stop here.")
        let s = made(.unfinished, next: ["Add the tests"])
        XCTAssertEqual(job.pending.map(\.state), [.unfinished])
        let call = MemberCallRequest(action: "status.markBlocked", args: .object(["id": .string(s.id)]))
        XCTAssertEqual(job.withResult(call), call, "the daemon has each result of the AI")

        var blocked = s
        blocked.reply.state = .blocked
        blocked.reply.needsYou = [.init(text: "Add the tests")]
        blocked.ticks = [false]
        job.absorb(answer: JSONValue(encoding: blocked))
        XCTAssertEqual(job.status("A-1")?.reply.needsYou.map(\.text), ["Add the tests"])
        XCTAssertTrue(job.pending.isEmpty)

        blocked.handled = .held
        job.absorb(answer: JSONValue(encoding: blocked))
        job.absorb(answer: JSONValue(encoding: s))
        XCTAssertEqual(job.status("A-1")?.handled, .held, "an older record changes nothing back")
        XCTAssertEqual(job.statuses.count, 1)
    }

    private func row(_ id: String, _ kind: Event.Kind, _ at: Date, item: String = "A-1", actor: ActorType = .human) -> Event {
        Event(seq: 0, seenAt: at, draft: EventDraft(id: id, at: at, kind: kind, item: item, actorType: actor, actor: "u", via: "app",
                                                     summary: kind == .reviewApproved ? "You approved the plan" : "You answered: Which source?"))
    }

    func testDecisionsAreTheOnesAfterTheLastTurn() {
        let rows = [row("q1", .questionAnswered, t0), row("t1", .turnEnded, t0.addingTimeInterval(60), actor: .agent),
                    row("r1", .reviewApproved, t0.addingTimeInterval(120)), row("x1", .reviewApproved, t0.addingTimeInterval(130), item: "A-2"),
                    row("a1", .questionAnswered, t0.addingTimeInterval(140), actor: .agent)]
        XCTAssertEqual(StatusJob.decisions(rows, key: "a-1").map(\.id), ["r1"], "only human answers and approvals of the key after its last turn")
        XCTAssertEqual(StatusJob.decisions(Array(rows.prefix(1)), key: "A-1").map(\.id), ["q1"], "no turn row: each decision counts")
    }

    func testAnUnapproveIsAHumanDecision() {
        let rows = [row("t1", .turnEnded, t0, actor: .agent), row("u1", .reviewUnapproved, t0.addingTimeInterval(60)),
                    row("u2", .reviewUnapproved, t0.addingTimeInterval(70), actor: .system)]
        XCTAssertEqual(StatusJob.decisions(rows, key: "A-1").map(\.id), ["u1"])
    }

    // OVERSIRE-410: a plan approval after a Blocked on you status puts it out of date.
    func testADecisionPutsTheStatusOutOfDate() {
        var rows: [Event] = []
        job.rows = { _ in rows }
        seed(.done, message: "The plan is ready. Approve it.")
        let s = made(.blocked, needsYou: [.init(text: "Approve the plan", kind: "approval")])
        XCTAssertEqual(job.blocking.map(\.key), ["A-1"])
        XCTAssertNil(job.outOfDate(s))

        clock = clock.addingTimeInterval(60)
        rows = [row("r1", .reviewApproved, clock)]
        XCTAssertEqual(job.outOfDate(s)?.hasPrefix("Out of date: you decided at"), true)
        XCTAssertTrue(job.blocking.isEmpty, "the user acted, so the session does not wait for them")
        XCTAssertNotEqual(agents.state("A-1"), .blocked)
    }

    func testTheStatusesStayOnDisk() {
        seed(.done, message: "I need you to set the API key.")
        tick()
        let again = StatusJob(path: dir.path + "/status.json", agents: AgentIndex(writes: nil),
                              queue: WorkQueue(writes: StoreWrites(store: LocalStore(dir: dir)), store: world.1, agents: agents))
        XCTAssertEqual(again.status("A-1")?.state, .blocked)
    }
}

private struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ value: any Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
