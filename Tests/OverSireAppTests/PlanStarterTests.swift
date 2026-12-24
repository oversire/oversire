import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class PlanStarterTests: XCTestCase {
    private final class Trackers: TrackerDirectory {
        let fake: FakeTracker
        init(_ fake: FakeTracker) { self.fake = fake }
        var trackerIds: [String] { [fake.account.id] }
        func tracker(_ id: String) -> (any Tracker)? { id == fake.account.id ? fake : nil }
    }

    private var fake: FakeTracker!
    private var rt: FakeRuntime!
    private var agents: AgentIndex!
    private var cfg = ProjectsConfig()
    private var data: TestAppData!

    override func setUp() async throws {
        fake = FakeTracker()
        rt = FakeRuntime()
        agents = AgentIndex(writes: nil)
        let rt = rt!
        agents.runtime = { rt }
        cfg = ProjectsConfig()
        let fake = fake!
        data = await MainActor.run { TestAppData(trackers: Trackers(fake)) }
    }

    private func starter(_ store: ProjectStore? = nil) -> PlanStarter {
        var s = PlanStarter(agents, store: store ?? data.projectStore)
        let cfg = cfg
        s.root = { _ in "/src/fake" }
        s.cfg = { cfg }
        return s
    }

    /// Tracks the project in the home store, so that the store reads the fake tracker.
    private func track(_ summary: ProjectSummary) async {
        let store = data.projectStore
        let fake = fake!
        await MainActor.run { store.trackByDaemon([summary], trackers: Trackers(fake)) }
        let seen = await Wait.until { await MainActor.run { store.snapshot(summary.identifier) != nil } }
        XCTAssertTrue(seen, "timeout: the first snapshot")
    }

    private func start(_ t: PlanTarget, store: ProjectStore? = nil) async throws -> LaunchRequest {
        let summary = try await fake.projects()[0]
        if store == nil { await track(summary) }
        let done = expectation(description: "start")
        var err: String?
        let s = starter(store)
        await MainActor.run { s.start(t, in: summary) { err = $0; done.fulfill() } }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertNil(err)
        let launches = rt.launches
        XCTAssertEqual(launches.count, 1)
        return try XCTUnwrap(launches.first)
    }

    private func intake(_ title: String, body: String) async throws -> IntakeItem {
        try await fake.createIntake(ItemDraft(title: title, bodyMarkdown: body), in: fake.project).intake
    }

    func testIntakeRouteRoundTrips() {
        let r = Route.intakeItem("FAKE", "n-1")
        XCTAssertEqual(Route(url: r.url), r)
        XCTAssertEqual(Route(url: URL(string: "oversire://intake/fake/n-1")!), r)
        XCTAssertEqual(Route(url: URL(string: "oversire://intake/fake")!), .intake("FAKE"))
        XCTAssertTrue(r.samePage(.intakeItem("FAKE", "n-2")), "a step to the next item replaces the history entry")
        XCTAssertFalse(r.samePage(.intakeItem("SLING", "n-1")))
    }

    func testRouterAsksBeforeItLeavesADraft() {
        let router = Router()
        router.go(.intakeItem("FAKE", "n-1"))
        var proceed: (() -> Void)?
        router.holdLeave = { _, go in proceed = go; return true }
        router.go(.home)
        XCTAssertEqual(router.current, .intakeItem("FAKE", "n-1"), "the move waits for an answer")
        router.go(.intakeItem("FAKE", "n-2"))
        XCTAssertEqual(router.current, .intakeItem("FAKE", "n-2"), "the same page does not ask")
        router.go(.home)
        proceed?()
        XCTAssertEqual(router.current, .home)
    }

    func testIntakePlanOpensATerminalInTheFolder() async throws {
        let i = try await intake("Labels drop", body: "The sync drops labels.")
        let r = try await start(.intake(i, key: "FAKE-1", body: nil))
        XCTAssertEqual(r.repo, "/src/fake")
        XCTAssertEqual(r.inPlace, true)
        XCTAssertEqual(r.title, "plan-fake-1")
        XCTAssertEqual(r.key, "plan:FAKE-1", "plan comments go to this session")
        XCTAssertNil(r.item, "no worktree for an item")
        XCTAssertTrue(r.prompt.hasPrefix("Labels drop\n\nThe sync drops labels."), "the start reads the body: \(r.prompt)")
        XCTAssertTrue(r.prompt.contains("oversire intake accept FAKE-1"), r.prompt)
        XCTAssertTrue(r.prompt.contains("FAKE-1"), r.prompt)
        let accept = try XCTUnwrap(r.prompt.range(of: "oversire intake accept"))
        let ready = try XCTUnwrap(r.prompt.range(of: "oversire review ready --key FAKE-1 --kind plan --plan .oversire/plans/FAKE-1.md"), r.prompt)
        XCTAssertLessThan(accept.lowerBound, ready.lowerBound, "the plan accepts the intake item first")
        XCTAssertFalse(r.prompt.contains("attachment download"), "no files: no download line")
        let items = try await fake.items(fake.project, since: nil, limit: 10)
        XCTAssertEqual(items.count, 1, "Plan makes no item")
        XCTAssertTrue(fake.uploads.isEmpty)
        await MainActor.run { XCTAssertNotNil(starter().session("fake-1"), "the Plan button opens the session") }
    }

    func testIntakePlanWithFilesKeepsTheDownloadLine() async throws {
        let i = try await intake("Labels drop", body: "")
        let ref = ItemRef(project: fake.project, id: i.workItemId, key: "FAKE-1", url: URL(string: "https://tracker.fake/FAKE-1")!)
        _ = try await fake.attach(AttachmentUpload(name: "shot.png", mimeType: "image/png", data: Data("png".utf8)), to: ref)
        let r = try await start(.intake(i, key: "FAKE-1", body: "Known body"))
        XCTAssertTrue(r.prompt.hasPrefix("Labels drop\n\nKnown body"), r.prompt)
        XCTAssertTrue(r.prompt.contains("oversire vendor run --project FAKE -- wi attachment download \(i.workItemId) --dir .oversire/FAKE-1"), r.prompt)
    }

    func testItemPlanUsesTheEditedTemplate() async throws {
        let ref = try await fake.create(ItemDraft(title: "Fix the sync", bodyMarkdown: "It is slow."), in: fake.project)
        let item = try await fake.detail(ref).item
        cfg.runtime.refinePrompt = "Refine {key}: {text}"
        let r = try await start(.item(item))
        XCTAssertEqual(r.prompt, "Refine \(item.key): Fix the sync\n\nIt is slow.")
        XCTAssertEqual(r.note, item.url)
        XCTAssertEqual(r.key, StartKey.plan(item.key))
    }

    func testItemPlanEndsAtThePlanReview() async throws {
        let ref = try await fake.create(ItemDraft(title: "Fix the sync", bodyMarkdown: ""), in: fake.project)
        let item = try await fake.detail(ref).item
        let r = try await start(.item(item))
        XCTAssertTrue(r.prompt.contains("oversire review ready --key \(item.key) --kind plan"), r.prompt)
        XCTAssertFalse(r.prompt.contains("oversire intake accept"), "a work item has nothing to accept")
    }

    func testAPlanSessionIsTheAgentOfItsItem() {
        let g = AgentSession(phase: .working, since: Date(), card: "root", paneKey: "tab-1:leaf-1", key: StartKey.plan("fake-1"))
        let c = Workspace(id: "root", repo: "fake", path: "/src/fake", name: "fake", comment: nil, liveTerminals: 1, lastActivity: Date(), agents: [g], kind: .folder)
        let index = AgentIndex.index([c], launches: [:], tracked: { _ in true }, now: Date())
        XCTAssertEqual(index.keys.sorted(), ["FAKE-1"], "also after it accepts the intake item")
        XCTAssertEqual(StartKey.planItem("plan:FAKE-1"), "FAKE-1")
        XCTAssertNil(StartKey.planItem("work:FAKE-1"))
    }

    func testPlanSendsTheModelOfTheDefaultAgent() async throws {
        let ref = try await fake.create(ItemDraft(title: "Fix the sync", bodyMarkdown: ""), in: fake.project)
        let item = try await fake.detail(ref).item
        cfg.runtime.setProfile("claude", AgentProfile(cli: "claude", model: "claude-opus-5-5", effort: "high"))
        let r = try await start(.item(item))
        XCTAssertEqual(r.agent, .claude)
        XCTAssertEqual(r.profile, "claude")
        XCTAssertEqual(r.model, "claude-opus-5-5")
        XCTAssertEqual(r.effort, "high")
    }

    func testPlanPromptDecodesAndKeepsAnEdit() throws {
        let old = try JSONDecoder().decode(RuntimeConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(old.refinePrompt, SessionPrompt.refineDefault)
        let saved = try JSONSerialization.data(withJSONObject: ["refinePrompt": SessionPrompt.refineOld, "sessionIntakePrompt": SessionPrompt.intakeRefine])
        let moved = try JSONDecoder().decode(RuntimeConfig.self, from: saved)
        XCTAssertEqual(moved.refinePrompt, SessionPrompt.refineDefault, "the old Refine default becomes the Plan default")
        XCTAssertEqual(moved.sessionIntakePrompt, SessionPrompt.intakeDefault)
        var c = RuntimeConfig()
        c.refinePrompt = "Talk about {key}."
        let back = try JSONDecoder().decode(RuntimeConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.refinePrompt, "Talk about {key}.")
    }

    func testNoRootDoesNotStart() async throws {
        var s = starter()
        s.root = { _ in nil }
        let summary = try await fake.projects()[0]
        let i = try await intake("Labels drop", body: "")
        var err: String?
        await MainActor.run { s.start(.intake(i, key: "FAKE-1", body: ""), in: summary) { err = $0 } }
        XCTAssertNotNil(err)
        XCTAssertTrue(rt.launches.isEmpty)
    }

    func testDetailPageWritesBodyAndPriorityAsIntakeEdits() async throws {
        let i = try await intake("Labels drop", body: "old")
        let summary = try await fake.projects()[0]
        let calls = ForwardCalls()
        let d = await MainActor.run { () -> TestAppData in
            let d = TestAppData()
            d.projectStore = ProjectStore(trackers: Trackers(fake), notifier: ProjectNotifier(),
                                          statePath: d.tmp + "/s.json", activityPath: d.tmp + "/a.jsonl")
            d.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date(), intake: [i]))
            d.actions.forward = calls.forward
            return d
        }
        let page = await MainActor.run { IntakeDetailPage(.intakeItem("FAKE", i.id), data: d, router: Router()) }
        for (patch, what) in [(ItemPatch(bodyMarkdown: "## New body"), "body"), (ItemPatch(priority: "high"), "priority")] {
            let saved = expectation(description: what)
            await MainActor.run { page.update(i, patch, what: what) { _ in saved.fulfill() } }
            await fulfillment(of: [saved], timeout: 5)
        }
        XCTAssertEqual(calls.actions, ["intake.edit", "intake.edit"])
        XCTAssertEqual(calls.args.map { $0["body"] }, [.string("## New body"), nil])
        XCTAssertEqual(calls.args.map { $0["priority"] }, [nil, .string("high")])
    }

    // OVERSIRE-535
    func testIntakeBodyAndFilesComeFromTheStore() async throws {
        final class Seen: @unchecked Sendable { var whats: [String] = [] }
        let seen = Seen()
        let i = try await intake("Labels drop", body: "The tracker body.")
        let file = ItemAttachment(id: "a1", name: "shot.png", size: 3, mimeType: "image/png", createdAt: Date())
        let detail = try MirrorCodec.body(MirrorRows(rows: IntakeDetail(sequence: 1, body: "The remote body.", labels: [])))
        let files = try MirrorCodec.body(MirrorRows(rows: [file]))
        let store = await MainActor.run { () -> ProjectStore in
            let s = data.projectStore
            s.client = true
            s.remote = { what, _ in seen.whats.append(what); return what == "intakeDetail" ? detail : files }
            return s
        }
        let r = try await start(.intake(i, key: "FAKE-1", body: nil), store: store)
        XCTAssertTrue(r.prompt.hasPrefix("Labels drop\n\nThe remote body."), r.prompt)
        XCTAssertTrue(r.prompt.contains("attachment download"), r.prompt)
        XCTAssertEqual(seen.whats.sorted(), ["attachments", "intakeDetail"])
    }
}
