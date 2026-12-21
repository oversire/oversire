import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// Plan N together (OVERSIRE-1088): one interactive session for many items of one project.
final class PlanTogetherTests: XCTestCase {
    private let ref = ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "CAR")
    private let epic = Epic(id: "e1", key: "DIS", title: "Discovery v0", state: .active, url: "",
                            project: ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1"))
    /// The keys as the map gives them: the order stays, the case does not matter.
    private let keys = ["car-165", "CAR-166", "Car-167", "CAR-168"]
    private var saved: ProjectsConfig!
    private var rt: FakeRuntime!
    private var agents: AgentIndex!
    private var cfg = ProjectsConfig()
    private var data: TestAppData!

    override func setUp() async throws {
        saved = PROJECTS_CFG
        PROJECTS_CFG = ProjectsConfig()
        rt = FakeRuntime()
        agents = AgentIndex(writes: nil)
        let rt = rt!
        agents.runtime = { rt }
        agents.hold = true
        cfg = ProjectsConfig()
        data = await MainActor.run { TestAppData() }
    }

    override func tearDown() async throws { PROJECTS_CFG = saved }

    private func item(_ n: Int, epic: EpicID? = nil) -> Item {
        Item(id: "i\(n)", key: "CAR-\(n)", title: "Item \(n)", url: "https://plane/CAR-\(n)", statusOptionId: nil, fields: [:], assignees: [], labels: [],
             author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false, epicId: epic)
    }

    private func snapshot(_ items: [Item]? = nil, epics: [Epic]? = nil) -> ProjectSnapshot {
        ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "CAR", title: "Carromator", url: "", closed: false), statusOptions: [],
                        items: items ?? (165...168).map { item($0) }, fetchedAt: Date(), epics: epics)
    }

    private func starter(root: String? = "/src/car") -> PlanTogetherStarter {
        var s = PlanTogetherStarter(agents, store: data.projectStore)
        let cfg = cfg
        s.root = { _ in root }
        s.cfg = { cfg }
        return s
    }

    private func request(_ keys: [String]? = nil, snap: ProjectSnapshot? = nil, root: String? = "/src/car", why: String? = nil) throws -> PlanTogetherRequest {
        try starter(root: root).request(keys: keys ?? self.keys, in: snap ?? snapshot(), why: why)
    }

    /// A Plan runbook of the project with step 1 for `agent`, then a review step.
    private func planRunbook(stepOne agent: String) {
        cfg.runtime.runbooks.append(Runbook(id: "together", name: "Plan together", steps: [
            RunbookStep(id: "talk", name: "Plan", agent: agent, prompt: "Plan {key}. {done}"),
            RunbookStep(id: "review-plan", name: "Review Plan", agent: "claude", prompt: "Review {key}. {done}", review: .init(fix: "plan-fixes")),
        ]))
        cfg.setLocal("CAR", { var l = ProjectLocalSettings(); l.planRunbook = "together"; return l }())
    }

    private func refuses(_ keys: [String]? = nil, snap: ProjectSnapshot? = nil, _ want: PlanTogetherError, line: UInt = #line) {
        XCTAssertThrowsError(try request(keys, snap: snap), line: line) { XCTAssertEqual($0 as? PlanTogetherError, want, line: line) }
    }

    private actor Outlet: EventOutlet {
        var rows: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { rows += drafts }
        func link(_ links: [ItemLink]) async {}
    }

    private func start(_ s: PlanTogetherStarter, _ r: PlanTogetherRequest, by actor: EventActor = .user) async throws -> Result<Launch, PlanTogetherError> {
        let done = expectation(description: "start")
        var result: Result<Launch, PlanTogetherError>?
        await MainActor.run { s.start(r, by: actor) { result = $0; done.fulfill() } }
        await fulfillment(of: [done], timeout: 5)
        return try XCTUnwrap(result)
    }

    func testRequestKeepsTheMapOrder() throws {
        let r = try request()
        XCTAssertEqual(r.keys, ["CAR-165", "CAR-166", "CAR-167", "CAR-168"])
        XCTAssertEqual(r.project.identifier, "CAR")
        XCTAssertEqual(r.root, "/src/car")
        XCTAssertEqual(r.runbook, "plan")
        XCTAssertEqual(r.step, "plan", "step 1")
        XCTAssertEqual(r.agent, "claude")
        XCTAssertFalse(r.fallback)
        XCTAssertEqual(try request(["CAR-165", "car-165", " CAR-166 "]).keys, ["CAR-165", "CAR-166"], "a key counts once")
    }

    func testRequestUsesStepOneAgentOfThePlanRunbook() throws {
        cfg.runtime.setProfile("claude-medium", AgentProfile(cli: "claude", model: "claude-sonnet-5", effort: "medium"))
        planRunbook(stepOne: "claude-medium")
        let r = try request()
        XCTAssertEqual(r.runbook, "together")
        XCTAssertEqual(r.step, "talk")
        XCTAssertEqual(r.agent, "claude-medium")
        XCTAssertFalse(r.fallback)
        XCTAssertEqual(r.launch.profile, "claude-medium")
        XCTAssertEqual(r.launch.model, "claude-sonnet-5")
    }

    func testRequestFallsBackForAnUnknownAgent() throws {
        planRunbook(stepOne: "claude-max")
        let r = try request()
        XCTAssertEqual(r.agent, "claude")
        XCTAssertTrue(r.fallback)
        XCTAssertEqual(r.launch.profile, "claude")
    }

    func testPaneTitleIsFirstKeyPlusTheRest() throws {
        XCTAssertEqual(try request().paneTitle, "Plan · CAR-165 +3")
        XCTAssertEqual(try request(["car-165"]).paneTitle, "Plan · CAR-165")
        XCTAssertEqual(try request().name, "plan-car-165-4")
        XCTAssertEqual(try request(["CAR-165"]).name, "plan-car-165", "one key: the name of the Plan session of the item")
    }

    func testTabIsTheEpicTabWhenAllKeysShareOneEpic() throws {
        let snap = snapshot((165...168).map { item($0, epic: epic.id) }, epics: [epic])
        let r = try request(snap: snap)
        XCTAssertEqual(r.tab, LaunchTab(key: "epic:e1", title: "DIS · Discovery v0"))
        XCTAssertTrue(r.inEpicTab)
        XCTAssertEqual(r.toast, "Plan · CAR-165 +3 runs in the tab of epic DIS · Discovery v0. One session plans 4 items; each plan comes to Work › Review.")
    }

    func testTabIsAnOwnTabForMixedEpics() throws {
        let other = Epic(id: "e2", key: "DEC", title: "Decode", state: .active, url: "", project: ref)
        let snap = snapshot([item(165, epic: epic.id), item(166, epic: other.id), item(167), item(168, epic: epic.id)], epics: [epic, other])
        let r = try request(snap: snap)
        XCTAssertEqual(r.tab, LaunchTab(key: "plan:CAR-165+CAR-166+CAR-167+CAR-168", title: "Plan · CAR-165 +3"), "the own tab has the start key")
        XCTAssertFalse(r.inEpicTab)
        XCTAssertEqual(r.toast, "Plan · CAR-165 +3 runs in its own tab Plan · CAR-165 +3. One session plans 4 items; each plan comes to Work › Review.")
        let one = try request(["CAR-165"], snap: snapshot([item(165)]))
        XCTAssertEqual(one.toast, "Plan · CAR-165 runs in its own tab Plan · CAR-165. One session plans 1 item; each plan comes to Work › Review.")
    }

    func testStartKeyHoldsAllKeys() throws {
        let r = try request()
        XCTAssertEqual(r.startKey, "plan:CAR-165+CAR-166+CAR-167+CAR-168")
        XCTAssertEqual(StartKey.planItems(r.startKey), r.keys)
        XCTAssertEqual(try request(["car-165"]).startKey, "plan:CAR-165", "one key: the key of the Plan session of the item")
    }

    func testPromptListsEachKeyAndEachReviewCommand() throws {
        let r = try request()
        XCTAssertEqual(r.prompt.components(separatedBy: "oversire review ready --key").count - 1, 4)
        for n in 165...168 {
            let k = "CAR-\(n)"
            XCTAssertTrue(r.prompt.contains("  \(k): Item \(n) https://plane/\(k)"), r.prompt)
            XCTAssertTrue(r.prompt.contains("oversire item edit \(k) --body-file <file>"), r.prompt)
            XCTAssertTrue(r.prompt.contains("oversire review ready --key \(k) --kind plan --plan .oversire/plans/\(k).md --note \"<one line>\""), r.prompt)
        }
        XCTAssertTrue(r.prompt.hasPrefix("Plan CAR-165, CAR-166, CAR-167 and CAR-168 together, in this order. Do not write code. Ask me when a decision is mine.\n"), r.prompt)
        XCTAssertTrue(r.prompt.contains("The items of Carromator, in the order of the plan:"), r.prompt)
        XCTAssertTrue(r.prompt.contains("Write one plan for each item to .oversire/plans/<KEY>.md"), r.prompt)
        XCTAssertTrue(r.prompt.contains("For each item, in this order:\nCAR-165:\n  Replace the description of CAR-165"), r.prompt)
        XCTAssertTrue(r.prompt.hasSuffix("Stop when each plan is handed off. The review of each item comes back to this session. "
                                         + "Answer each comment, change the plan, and run the same command again.\n"), r.prompt)
        let why = try request(why: "They are one chain on the critical path of carromator.")
        XCTAssertTrue(why.prompt.hasPrefix("Plan CAR-165, CAR-166, CAR-167 and CAR-168 together, in this order. They are one chain on the critical path of carromator. Do not write code."),
                      why.prompt)
        XCTAssertEqual(try request(why: "  ").prompt, r.prompt, "a blank reason leaves the line out")
    }

    func testRefusesEmptyTooManyOtherProjectAndLive() throws {
        refuses([], .empty)
        refuses((1...21).map { "CAR-\($0)" }, .tooMany(20))
        XCTAssertNoThrow(try request((1...20).map { "CAR-\($0)" }, snap: snapshot((1...20).map { item($0) })))
        refuses(keys + ["SLING-1"], .notInProject("SLING-1"))
        // A session that starts, works, asks or waits for its limit holds the key.
        for phase in [AgentSession.Phase.starting, .working, .waiting, .limited] {
            agents.seed("car-166", AgentSession(phase: phase, since: Date()))
            refuses(nil, .live("CAR-166"))
        }
        // A session that ended, or did not start, does not hold the key.
        for phase in [AgentSession.Phase.done, .failed] {
            agents.seed("car-166", AgentSession(phase: phase, since: Date()))
            XCTAssertNoThrow(try request(), "\(phase)")
        }
    }

    func testRefusesWithNoRoot() {
        for root: String? in [nil, ""] {
            XCTAssertThrowsError(try request(root: root)) { XCTAssertEqual($0 as? PlanTogetherError, .noRoot("CAR")) }
        }
    }

    func testRefusesWithNoPlanRunbook() {
        for books: [Runbook] in [[], [Runbook(id: Runbook.planID, name: "Plan", steps: [])]] {
            cfg.runtime.runbooks = books
            XCTAssertThrowsError(try request()) { XCTAssertEqual($0 as? PlanTogetherError, .noPlanRunbook("CAR")) }
        }
    }

    func testRefusesWithNoRuntime() {
        agents.runtime = { nil }
        XCTAssertThrowsError(try request()) { XCTAssertEqual($0 as? PlanTogetherError, .noRuntime) }
        XCTAssertEqual(PlanTogetherError.noRuntime.message, SessionStartError.noRuntime.errorDescription)
    }

    func testStartLaunchesOneSessionAndWritesOneEventForEachKey() async throws {
        let outlet = Outlet()
        var s = starter()
        s.events = EventDesk(outlet: outlet)
        let r = try request()
        let l = try await start(s, r).get()
        XCTAssertEqual(l.card, "w1")
        let sent = try XCTUnwrap(rt.launches.first)
        XCTAssertEqual(rt.launches.count, 1, "one session for all the items")
        XCTAssertEqual(sent.key, r.startKey)
        XCTAssertEqual(sent.title, "Plan · CAR-165 +3")
        XCTAssertEqual(sent.tab, r.tab)
        XCTAssertEqual(sent.repo, "/src/car")
        XCTAssertEqual(sent.prompt, r.prompt)
        XCTAssertEqual(sent.name, "CAR-165")
        XCTAssertEqual(sent.command, "claude -n plan-car-165-4")
        XCTAssertNil(sent.inPlace, "a tab and in place do not go together")
        XCTAssertNil(sent.workDir, "no work dir: the pane starts in the root")
        await s.events.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.map(\.kind), [.planStarted, .planStarted, .planStarted, .planStarted])
        XCTAssertEqual(rows.map(\.item), ["CAR-165", "CAR-166", "CAR-167", "CAR-168"])
        XCTAssertEqual(rows.map { $0.project }, ["car", "car", "car", "car"])
        XCTAssertEqual(rows.map(\.summary), Array(repeating: "Plan session plan-car-165-4 with 4 items", count: 4))
        XCTAssertEqual(rows.first?.payload?["keys"], .array(r.keys.map(JSONValue.string)))
        XCTAssertEqual(rows.first?.payload?["runbook"], .string("plan"))
        XCTAssertEqual(rows.first?.payload?["step"], .string("plan"))
        XCTAssertEqual(rows.map { EventCatalog.repo.problems($0) }, [[], [], [], []])
        XCTAssertEqual(rows.first?.actorType, .human)
    }

    /// The caller of the start is in the rows: a CLI on another Mac.
    func testStartNamesTheCallerInItsRows() async throws {
        let outlet = Outlet()
        var s = starter()
        s.events = EventDesk(outlet: outlet)
        _ = try await start(s, try request(["CAR-165"]), by: EventActor(type: .human, via: "cli@mini")).get()
        await s.events.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.map(\.item), ["CAR-165"])
        XCTAssertEqual(rows.first?.via, "cli@mini")
        XCTAssertEqual(rows.first?.summary, "Plan session plan-car-165 with 1 item")
    }

    func testStartFailureNamesTheLaunchErrorAndWritesNoRow() async throws {
        let outlet = Outlet()
        cfg.runtime.runsOn["claude"] = ["mba"]
        var s = starter()
        s.events = EventDesk(outlet: outlet)
        guard case .failure(let e) = try await start(s, try request()) else { return XCTFail("the start passed") }
        XCTAssertEqual(e, .launch("claude runs only on mba. Run sessions on is local."))
        XCTAssertTrue(rt.launches.isEmpty)
        await s.events.settled()
        let rows = await outlet.rows
        XCTAssertTrue(rows.isEmpty)
    }

    /// The Map menu (OVERSIRE-1086) calls the handler. A start shows the toast with Open.
    @MainActor
    func testMenuHandlerShowsTheToastWithOpen() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView()
        defer {
            PageToast.current?.dismiss()
            MapMany.planTogether = nil
        }
        var s = starter()
        s.events = EventDesk(outlet: Outlet())
        PlanTogetherStarter.installMenuHandler { s }
        let snap = snapshot()
        MapMany.planTogether?(["CAR-165", "car-166"], snap.summary, snap, window)
        let shown = await Wait.until { PageToast.current != nil }
        XCTAssertTrue(shown, "the toast shows")
        let t = try XCTUnwrap(PageToast.current)
        XCTAssertEqual(t.text, "Plan · CAR-165 +1 runs in its own tab Plan · CAR-165 +1. One session plans 2 items; each plan comes to Work › Review.")
        XCTAssertEqual(t.button?.title, "Open")
        XCTAssertEqual(rt.launches.count, 1)
        XCTAssertFalse(rt.launches[0].prompt.contains("They are"), "the menu gives no reason line")
    }
}
