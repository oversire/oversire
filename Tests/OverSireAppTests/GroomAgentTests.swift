import OverSireAI
import OverSireCore
import OverSireSync
import OverSireTestKit
import RuntimeDaemon
import XCTest
@testable import OverSireApp

/// Groom of a project: the plan, the record of the daemon, the session, Apply and the Enhance hand-off (OVERSIRE-339).
final class GroomAgentTests: XCTestCase {
    private final class Trackers: TrackerDirectory {
        let fake: FakeTracker
        init(_ fake: FakeTracker) { self.fake = fake }
        var trackerIds: [String] { [fake.account.id] }
        func tracker(_ id: String) -> (any Tracker)? { id == fake.account.id ? fake : nil }
    }

    struct Rig {
        let agent: GroomAgent
        let enhance: EnhanceAgent
        let daemon: FakeDaemon
        let host: LocalMachineRuntime
        let agents: AgentIndex
        let queue: WorkQueue
        let fake: FakeTracker
        let pk: String
        let hub: QuestionHub
        let snap: ProjectSnapshot
        let data: TestAppData
    }

    private var intakeAgent: Bool?

    override func tearDown() async throws {
        if let intakeAgent { AI_CFG.intakeAgent = intakeAgent }
    }

    /// FAKE-1 to FAKE-3 are Todo, FAKE-4 is in progress, FAKE-5 is done, FAKE-6 and FAKE-7 wait in the intake.
    func make(_ daemon: FakeDaemon = FakeDaemon()) async throws -> Rig {
        let fake = FakeTracker()
        fake.addStatus(StatusOption(id: "s-cancel", name: "Cancelled", color: "#9CA3AF", group: "cancelled"))
        for n in 1...3 { _ = try await fake.create(ItemDraft(title: "Item \(n)", bodyMarkdown: "Body \(n)", labels: n == 1 ? ["bug"] : []), in: fake.project) }
        _ = try await fake.create(ItemDraft(title: "Doing", status: "s-doing"), in: fake.project)
        _ = try await fake.create(ItemDraft(title: "Shipped", status: "s-done"), in: fake.project)
        for n in 6...7 { _ = try await fake.createIntake(ItemDraft(title: "Note \(n)", bodyMarkdown: "A note"), in: fake.project) }
        let summary = try await fake.projects()[0]
        let snap = ProjectSnapshot(summary: summary, statusOptions: try await fake.statuses(fake.project),
                                   items: try await fake.items(fake.project, since: nil, limit: 50), fetchedAt: Date(), me: "me",
                                   intake: try await fake.intake(fake.project))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oversire-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let writes = StoreWrites(store: LocalStore(dir: dir))
        let host = LocalMachineRuntime(machine: "mba", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: daemon), pause: { _ in })
        _ = try await host.refresh()
        let pk = fake.project.storeKey
        intakeAgent = AI_CFG.intakeAgent
        AI_CFG.intakeAgent = true
        return await MainActor.run {
            let data = TestAppData(trackers: Trackers(fake))
            let store = data.projectStore
            store.seed(snap)
            let agents = AgentIndex(writes: nil)
            agents.runtime = { host }
            agents.hold = true
            let hub = QuestionHub(agents: agents, writes: writes)
            hub.tellAfter = { nil }
            let queue = WorkQueue(writes: writes, store: store, agents: agents)
            let enhance = EnhanceAgent(store: store, questions: hub, agents: agents, actions: data.actions)
            enhance.host = { host }
            let agent = GroomAgent(store: store, questions: hub, agents: agents, queue: queue, enhance: enhance, actions: data.actions)
            agent.host = { host }
            agent.outputs = AIOutputBook(writes: writes)
            data.enhanceAgent = enhance
            data.groomAgent = agent
            return Rig(agent: agent, enhance: enhance, daemon: daemon, host: host, agents: agents, queue: queue, fake: fake, pk: pk, hub: hub, snap: snap,
                       data: data)
        }
    }

    private func absorb(_ r: Rig) async throws {
        let cards = try await r.host.workspaces()
        await MainActor.run { r.agents.absorb(cards) }
    }

    private func wait(_ r: Rig, until ok: @escaping (GroomAgent.State?) -> Bool, line: UInt = #line) async {
        let done = await Wait.until(timeout: .seconds(5)) { ok(r.agent.states[r.pk]) }
        XCTAssertTrue(done, String(describing: r.agent.states[r.pk]), line: line)
    }

    private final class Calls: @unchecked Sendable {
        var list: [MemberCallRequest] = []
        var writes: [MemberCallRequest] { list.filter { $0.action != "groom.last" } }
    }

    /// The actions of the daemon. Each call answers with `answer`.
    private func actions(_ r: Rig, answer: AppCallResult = AppCallResult(id: "m-1", status: .ok, summary: "ok")) -> Calls {
        let calls = Calls()
        r.data.actions.full = true
        r.data.actions.forward = { req in
            calls.list.append(req)
            return answer
        }
        return calls
    }

    /// The mirror gives the record that the daemon wrote.
    private func put(_ r: Rig, _ json: String) async throws {
        let body = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        await MainActor.run {
            r.agent.outputs?.put(.groomReview, r.pk, hash: "", body, at: Date(), keep: 50)
            NotificationCenter.default.post(name: AIOutputBook.changed, object: r.agent.outputs)
        }
    }

    private let head = #""keys":["FAKE-1","FAKE-2","FAKE-3","FAKE-6","FAKE-7"],"intake":{},"open":5,"scope":"all","skipped":["FAKE-4"],"rounds":1,"worked":0"#

    private func running(_ at: Date = Date()) -> String { "{\(head),\"at\":\"\(at.formatted(.iso8601))\",\"state\":\"running\"}" }

    private var reviewed: String {
        "{\(head),\"at\":\"2026-12-24T10:00:00Z\",\"result\":" + #"""
            {"proposals":[
              {"kind":"merge","keys":["FAKE-1","FAKE-2","FAKE-6"],"keep":"FAKE-1","title":"Same","reason":"Same cause.","confidence":"sure","description":"## New\nOne."},
              {"kind":"done","keys":["FAKE-3"],"reason":"Shipped.","evidence":["a41f9c2"],"confidence":"maybe"},
              {"kind":"obsolete","keys":["FAKE-4"],"reason":"Not in the input.","confidence":"sure"},
              {"kind":"vague","keys":["FAKE-7"],"reason":"Only a title.","confidence":"sure"}
            ]}}
            """#
    }

    /// The daemon starts a session with the key of the project. Waits until the app finds it.
    private func session(_ r: Rig) async throws -> SessionRef {
        _ = try await r.host.launch(LaunchRequest(repo: "/Users/ada/Projects/fake", agent: .claude, prompt: "x", inPlace: true, key: "groom:FAKE"))
        try await absorb(r)
        await wait(r) { $0?.run?.session != nil }
        return try XCTUnwrap(r.agent.states[r.pk]?.run?.session)
    }

    func testPlanCountsAndSkips() async throws {
        let r = try await make()
        await MainActor.run {
            r.queue.seed(QueueLane(project: r.pk, identifier: "FAKE", entries: [QueueEntry(key: "FAKE-2", title: "Two", added: Date())]))
        }
        let all = try XCTUnwrap(r.agent.plan(r.pk, .init()))
        XCTAssertEqual(all.backlog.map(\.key).sorted(), ["FAKE-1", "FAKE-3"])
        XCTAssertEqual(all.intake.count, 2)
        XCTAssertEqual(all.skipped, ["FAKE-2", "FAKE-4"], "a lane item and a started item; the done item is not open")
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(all.minutes, 1...3)
        XCTAssertFalse(all.tooMany)
        let intake = try XCTUnwrap(r.agent.plan(r.pk, .init(scope: .intake)))
        XCTAssertEqual(intake.count, 2)
        XCTAssertTrue(intake.backlog.isEmpty)
        let label = try XCTUnwrap(r.agent.plan(r.pk, .init(label: "BUG")))
        XCTAssertEqual(label.backlog.map(\.key), ["FAKE-1"])
    }

    func testStartRunsTheDaemonAction() async throws {
        let r = try await make()
        let calls = actions(r)
        await MainActor.run { r.agent.start(projectKey: r.pk, options: .init(stale: false, label: "bug")) }
        XCTAssertEqual(r.agent.states[r.pk], .starting("Reading 3 items…"))
        _ = await Wait.until(timeout: .seconds(2)) { !calls.writes.isEmpty }
        XCTAssertEqual(calls.writes.map(\.action), ["groom.start"])
        XCTAssertEqual(calls.writes.first?.args, .object(["project": .string("FAKE"), "intakeOnly": .bool(false), "label": .string("bug"),
                                                          "staleDays": .int(0)]))
        try await put(r, running())
        XCTAssertEqual(r.agent.states[r.pk]?.run?.open, 5)
        XCTAssertEqual(r.agent.pill(r.pk)?.text, "Grooming · 1m")

        _ = actions(r, answer: AppCallResult(id: "m-2", status: .failed, summary: "Groom runs for FAKE already."))
        await MainActor.run { r.agent.start(projectKey: r.pk, options: .init()) }
        await wait(r) { $0 == .failed("Groom runs for FAKE already.", kept: nil) }
    }

    func testOldDaemonAsksForAnUpdate() async throws {
        let d = FakeDaemon()
        d.runtime.runtimes = d.runtime.runtimes.map { var rt = $0; rt.capabilities.removeAll { $0 == "sessionKey" }; return rt }
        let r = try await make(d)
        let calls = actions(r)
        XCTAssertTrue(r.agent.available)
        XCTAssertFalse(r.agent.ready)
        await MainActor.run { r.agent.start(projectKey: r.pk, options: .init()) }
        XCTAssertEqual(r.agent.states[r.pk], .failed("Update the daemon on mba to use Groom.", kept: nil))
        XCTAssertTrue(calls.writes.isEmpty)
    }

    // OVERSIRE-1286: the app did not start this session.
    func testADaemonSessionThatAsksShowsTheCard() async throws {
        let r = try await make()
        let calls = actions(r)
        try await put(r, running())
        let s = try await session(r)
        let q = SessionQuestion(id: QuestionID(rawValue: "fake:g1"), session: s, origin: .session,
                                items: [QuestionItem(id: "q1", text: "Merge the two?", kind: .single, options: [.init(label: "Yes")])],
                                via: .form, askedAt: Date())
        await MainActor.run {
            r.hub.seed([QuestionBoard.Entry(question: q, state: .open, firstSeen: Date())], keys: [:])
            r.agent.sync()
        }
        XCTAssertEqual(r.hub.key(q), "FAKE", "the question is about the Groom of the project")
        guard case .asking(_, let n) = r.agent.states[r.pk] else { return XCTFail("\(String(describing: r.agent.states[r.pk]))") }
        XCTAssertEqual(n, 1)
        XCTAssertEqual(r.agent.pill(r.pk)?.text, "1 question")

        await MainActor.run { r.hub.seed([], keys: [:]) }
        try await put(r, reviewed)
        XCTAssertNil(r.hub.key(q), "the session is no longer tracked")
        XCTAssertEqual(r.agent.states[r.pk]?.run?.session, s, "Ask again needs the session")

        await MainActor.run { r.agent.askAgain(r.pk) }
        XCTAssertEqual(r.agent.states[r.pk]?.isLive, true)
        try await put(r, reviewed)
        XCTAssertEqual(r.agent.states[r.pk]?.isLive, true, "the old review does not come back")
        _ = await Wait.until(timeout: .seconds(2)) { !calls.writes.isEmpty }
        XCTAssertEqual(calls.writes.map(\.action), ["groom.askAgain"])
        try await put(r, running(Date().addingTimeInterval(1)))
        XCTAssertNotNil(r.agent.states[r.pk]?.run)
    }

    func testTheAppReadsTheRecordsOfTheDaemon() async throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Contract/fixtures/groom-review")
        for name in ["ready", "running", "failed"] {
            let r = try await make()
            try await put(r, String(decoding: Data(contentsOf: dir.appendingPathComponent(name + ".json")), as: UTF8.self))
            let state = r.agent.states[r.pk]
            switch name {
            case "ready":
                XCTAssertFalse(try XCTUnwrap(state?.review, "\(String(describing: state))").result.proposals.isEmpty)
            case "running":
                guard case .grooming(let run) = state else { XCTFail("\(String(describing: state))"); continue }
                XCTAssertEqual(run.earlier, 420)
            default:
                XCTAssertEqual(state, .failed("The agent gave no result.", kept: "I cannot read the file."))
                await MainActor.run { r.agent.dismiss(r.pk) }
                XCTAssertNil(r.agent.states[r.pk])
                XCTAssertEqual(r.agent.outputs?.contains(.groomReview, r.pk), false, "Dismiss removes the failed record")
            }
        }
    }

    func testReviewSelectsTheSureLinesOfTheInput() async throws {
        let r = try await make()
        try await put(r, reviewed)
        guard case .ready(let review, _) = r.agent.states[r.pk] else { return XCTFail("\(String(describing: r.agent.states[r.pk]))") }
        XCTAssertEqual(review.changes.map(\.kind), [.merge, .done], "FAKE-4 is not in the input")
        XCTAssertEqual(review.vague.map(\.keys), [["FAKE-7"]])
        XCTAssertEqual(r.agent.selected[r.pk], [review.changes[0].id], "a maybe line starts cleared")
        XCTAssertEqual(r.agent.pill(r.pk)?.text, "Groomed · 2 changes")
        r.agent.toggle(r.pk, review.changes[1])
        XCTAssertEqual(r.agent.selected[r.pk]?.count, 2)
        r.agent.toggle(r.pk, review.result.proposals[2])
        XCTAssertEqual(r.agent.selected[r.pk]?.count, 2, "a line that cannot apply has no check box")
    }

    func testApplyWritesThenEnhanceTakesTheVagueItems() async throws {
        let r = try await make()
        try await put(r, reviewed)
        _ = try await session(r)
        guard case .ready(let review, _) = r.agent.states[r.pk] else { return XCTFail() }
        let outcome = try MirrorCodec.body(GroomOutcome(written: [review.changes[0].id], vague: ["FAKE-7"]))
        let calls = actions(r, answer: AppCallResult(id: "m-1", status: .ok, summary: "ok",
                                                     data: .object(["outcome": outcome, "undoable": .bool(true)])))
        await MainActor.run { r.agent.apply(r.pk, enhance: true) }
        await wait(r) { $0?.isApplied == true }
        guard case .applied(_, let out) = r.agent.states[r.pk] else { return XCTFail() }
        XCTAssertEqual(out.written.count, 1)
        XCTAssertEqual(out.vague, ["FAKE-7"])
        XCTAssertTrue(r.agent.canUndo(r.pk))
        XCTAssertEqual(r.agent.pill(r.pk)?.text, "Written 1 of 1")
        // The stop is async.
        _ = await Wait.until(timeout: .seconds(2)) { !r.daemon.sessions.contains(where: { $0.key == "groom:FAKE" }) }
        XCTAssertFalse(r.daemon.sessions.contains { $0.key == "groom:FAKE" }, "Apply stops the Groom session")
        _ = await Wait.until(timeout: .seconds(2)) { calls.writes.count == 2 }
        XCTAssertEqual(calls.writes.map(\.action), ["groom.apply", "enhance.start"])
        XCTAssertEqual(calls.writes.first?.args["project"], .string(r.pk))
        XCTAssertEqual(calls.writes.first?.args["lines"]?.array?.count, 2, "the checked line and the vague line")
        XCTAssertEqual(calls.writes.first?.args["begin"], .bool(true))
        XCTAssertNotNil(calls.writes.first?.args["review"]?.string)
        XCTAssertEqual(calls.writes.last?.args["item"], .string("FAKE-7"))
        XCTAssertEqual(r.agent.outputs?.contains(.groomReview, r.pk), false, "the review goes after Apply")
    }

    func testTooManyItemsDoNotStart() async throws {
        let r = try await make()
        var plan = try XCTUnwrap(r.agent.plan(r.pk, .init()))
        plan.backlog = Array(repeating: plan.backlog[0], count: GroomInput.limit)
        XCTAssertTrue(plan.tooMany)
        XCTAssertTrue(GroomInput.TooMany(count: plan.count).description.contains("Select Intake only or a label"))
    }
}
