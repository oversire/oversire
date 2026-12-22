import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

extension Result {
    /// The failure of a result, or nil.
    var refusal: Failure? { if case .failure(let f) = self { return f }; return nil }
}

/// The autopilot engine of each project with fakes (OVERSIRE-1099).
@MainActor
final class QueuePilotTests: XCTestCase {
    private actor Rows: EventOutlet {
        var all: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { all += drafts }
        func link(_ links: [ItemLink]) async {}
        func send(_ kind: Event.Kind) -> [EventDraft] { all.filter { $0.kind == kind } }
    }

    /// What the fakes saw: the starts and the open runs.
    private final class Seen: @unchecked Sendable {
        var starts: [String] = []
        var runs: [RunbookRun] = []
    }

    /// Monday 21 December 2026, 09:20 UTC.
    private static let t0 = Date(timeIntervalSince1970: 1_797_844_800)
    private var d: TestAppData!
    private var rows: Rows!
    private var desk: EventDesk!
    private var timers: ManualTimers!
    private let clock = WallClock(t0)
    private let seen = Seen()
    private var pilot: QueuePilot!
    private var over: ProjectSummary!
    private var sling: ProjectSummary!
    private var saved = PROJECTS_CFG
    private var savedAgents = AGENTS

    private var key: String { over.ref.storeKey }
    private var slingKey: String { sling.ref.storeKey }

    override func setUp() async throws {
        saved = PROJECTS_CFG
        savedAgents = AGENTS
        PROJECTS_CFG = ProjectsConfig()
        AGENTS.slots = [:]
        d = TestAppData()
        d.agentIndex.runtime = { FakeRuntime() }
        rows = Rows()
        desk = EventDesk(outlet: rows)
        desk.machine = { "mbp" }
        desk.email = { "fritz@example.com" }
        timers = ManualTimers()
        desk.now = { [clock] in clock.now }
        d.projectStore.events = desk
        over = seed("OVERSIRE", id: "p1")
        sling = seed("SLING", id: "p2")
        PROJECTS_CFG.setOrcaRoot(over, "/no/such/workspace")
        PROJECTS_CFG.setOrcaRoot(sling, "/no/such/workspace")
        pilot = make(d.reviews)
    }

    override func tearDown() async throws {
        PROJECTS_CFG = saved
        AGENTS = savedAgents
        d = nil
    }

    private func make(_ book: ReviewBook) -> QueuePilot {
        let p = QueuePilot(writes: d.writes, store: d.projectStore, queue: d.queue, reviews: book, agents: d.agentIndex, events: desk, now: { [clock] in clock.now })
        let timers = self.timers!
        p.after = { timers.after($0, $1, $2) }
        p.order = { _ in [] }
        p.limits = { [] }
        p.rows = { _ in [] }   // no read of a daemon
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        p.calendar = cal
        p.runs = { [seen] in seen.runs }
        p.startRun = { [seen] book, item, _ in
            // As the real starter: the run shows in the open runs before the start returns.
            let r = Self.run(item.key, book: book)
            seen.starts.append("\(item.key):\(book.id)")
            seen.runs.append(r)
            return r
        }
        return p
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

    /// An open run of the key for the runbook.
    private static func run(_ key: String, book: Runbook, id: String = "rb_0d5e77b1") -> RunbookRun {
        let ref = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE")
        return RunbookRun(id: RunbookRunID(rawValue: "\(id)-\(book.id)-\(key.lowercased())"), item: ItemRef(project: ref, id: "i1", key: key, url: URL(string: "https://x/\(key)")!),
                          machine: "mbp", runtime: "orca", repo: "/w", runbook: book, agents: [:], state: .running, current: book.steps.first?.id, steps: [],
                          started: t0, updated: t0)
    }

    private static func review(_ key: String, _ kind: ReviewKind, conflict: [String]? = nil) -> ReviewSummary {
        ReviewSummary(key: key, kind: kind, machine: "mbp", state: .ready, root: "/w", group: ".wt/\(key.lowercased())",
                      repos: [ReviewRepo(name: "app", branch: key.lowercased(), base: "main", ahead: 2, merge: conflict == nil ? .fastForward : .conflict, conflictFiles: conflict)],
                      readyAt: t0, updatedAt: t0)
    }

    /// A book that holds the review, on a fake daemon.
    private func book(_ summary: ReviewSummary, tracker: FakeTracking = FakeTracking()) -> (ReviewBook, FakeReviewSource, FakeTracking) {
        let src = FakeReviewSource(machine: "mbp")
        src.seed([ReviewDetail(summary: summary)])
        let book = ReviewBook(sources: { [src] }, bus: ChangeBus(schedule: { _, _ in }))
        book.tracker = tracker
        book.reads = false
        book.set(["mbp": ReviewsPage(reviews: [summary])])
        return (book, src, tracker)
    }

    private func turnOn(_ p: ProjectSummary, _ options: QueueAutopilotOptions = QueueAutopilotOptions()) {
        let r = pilot.turnOn(p, options: options, by: .user, asked: false)
        XCTAssertNil(r.refusal, "\(r.refusal.map(\.text) ?? "")")
    }

    private func track(_ key: String) -> QueueAutopilotItem? { pilot.items(self.key).first { $0.key == key } }

    /// Waits until the item record of the key has its run.
    private func started(_ key: String) async -> Bool { await Wait.until(timeout: .seconds(2)) { self.track(key)?.run != nil } }

    private func startedKeys() -> [String] { seen.starts.map { String($0.split(separator: ":")[0]) } }

    // MARK: Switch

    func testTurnOnWritesTheRecordAndOneRow() async throws {
        turnOn(over)
        XCTAssertEqual(pilot.setting(key)?.mode, .on)
        XCTAssertEqual(pilot.phase(key), .on)
        XCTAssertEqual(pilot.setting(key)?.by, "human")
        await desk.settled()
        let rows = await self.rows.send(.autopilotTurnedOn)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].actorType, .human)
        XCTAssertEqual(rows[0].project, "oversire")
        XCTAssertEqual(rows[0].payload?["slots"], .int(3))
        XCTAssertEqual(rows[0].summary, "Autopilot of OVERSIRE on, 3 slots")
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
        turnOn(over)
        await desk.settled()
        let again = await self.rows.send(.autopilotTurnedOn)
        XCTAssertEqual(again.count, 1, "the same values write no row")
        turnOn(over, QueueAutopilotOptions(slots: 1, plans: .review))
        XCTAssertEqual(pilot.setting(key)?.plans, .review)
        XCTAssertEqual(AGENTS.slots(key), 1, "the slots apply as queue.setSlots does")
        await desk.settled()
        let changed = await self.rows.send(.autopilotTurnedOn)
        XCTAssertEqual(changed.count, 2, "a change writes one row")
        XCTAssertEqual(changed[1].payload?["plans"], .string("review"))
        XCTAssertTrue(pilot.turnOff(over, by: .user))
        XCTAssertFalse(pilot.turnOff(over, by: .user), "it was off")
        XCTAssertEqual(pilot.phase(key), .off)
        await desk.settled()
        let off = await self.rows.send(.autopilotTurnedOff)
        XCTAssertEqual(off.count, 1)
        XCTAssertEqual(off[0].summary, "Autopilot of OVERSIRE off")
    }

    func testAnAgentAskNamesTheAsk() async throws {
        let actor = EventActor(type: .agent, name: "claude s1", via: "cli@mbp")
        _ = pilot.turnOn(over, options: QueueAutopilotOptions(slots: 2), by: actor, asked: true, confirmed: true)
        XCTAssertEqual(pilot.setting(key)?.by, "claude s1")
        await desk.settled()
        let rows = await self.rows.send(.autopilotTurnedOn)
        XCTAssertEqual(rows[0].actorType, .agent)
        XCTAssertEqual(rows[0].actor, "claude s1")
        XCTAssertEqual(rows[0].via, "cli@mbp")
        XCTAssertEqual(rows[0].payload?["asked"], .bool(true))
        XCTAssertEqual(rows[0].payload?["confirmed"], .bool(true))
        XCTAssertEqual(rows[0].summary, "Autopilot of OVERSIRE on, 2 slots (the agent asked, you confirmed)")
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
    }

    func testRefusesAProjectInPullRequestMode() {
        var l = PROJECTS_CFG.local("OVERSIRE")
        l.review.mode = .pr
        PROJECTS_CFG.setLocal("OVERSIRE", l)
        XCTAssertEqual(pilot.turnOn(over, options: QueueAutopilotOptions(), by: .user, asked: false).refusal, .prMode("OVERSIRE"))
        XCTAssertEqual(QueueAutopilotRefusal.prMode("OVERSIRE").text, "oversire reviews code in pull requests. Autopilot merges only on this Mac.")
        XCTAssertNil(pilot.setting(key), "no record")
        XCTAssertEqual(pilot.turnOn(over, options: QueueAutopilotOptions(epic: "e1", keys: ["OVERSIRE-1"]), by: .user, asked: false).refusal, .badScope("Give an epic or keys, not both."))
    }

    func testRefusesAProjectWithNoOrcaWorkspace() {
        PROJECTS_CFG.setOrcaRoot(over, nil)
        XCTAssertEqual(pilot.refusal(over), .noRoot("OVERSIRE"))
        XCTAssertEqual(pilot.turnOn(over, options: QueueAutopilotOptions(), by: .user, asked: false).refusal, .noRoot("OVERSIRE"))
        XCTAssertEqual(QueueAutopilotRefusal.noRoot("OVERSIRE").text, "oversire has no Orca workspace. Set it in Settings › Projects.")
    }

    func testPauseRefusesWhenOff() {
        XCTAssertEqual(pilot.pause(over, until: clock.now.addingTimeInterval(3600), spec: "1h", by: .user).refusal, .off("OVERSIRE"))
        XCTAssertEqual(QueueAutopilotRefusal.off("OVERSIRE").text, "Autopilot is off for oversire.")
        XCTAssertFalse(pilot.resume(over, by: .user), "nothing to resume")
        XCTAssertEqual(QueueAutopilotRefusal.noDaemon.text, "No daemon answers on this Mac.")
        XCTAssertEqual(QueueAutopilotRefusal.noRunbook("OVERSIRE").text, "oversire has no Ship runbook. Set it in Settings › Runbooks.")
    }

    // MARK: Starts

    func testTickStartsTheShipRunbookThroughTheStarter() async throws {
        AGENTS.slots[key] = 1
        pilot.order = { _ in [self.row(1), self.row(2)] }
        var got: [String] = []
        let ship = PROJECTS_CFG.runbook(for: "OVERSIRE", use: .ship)!
        pilot.startRun = { [seen] book, item, _ in
            got.append(book.id)
            seen.starts.append(item.key)
            let r = Self.run(item.key, book: book)
            seen.runs.append(r)
            return r
        }
        turnOn(over)
        let ok = await started("OVERSIRE-1")
        XCTAssertTrue(ok, "the item record is running with its run")
        await desk.settled()
        XCTAssertEqual(got, ["ship"], "the OVERSIRE-1078 Ship runbook")
        XCTAssertEqual(ship.id, "ship")
        let rec = track("OVERSIRE-1")
        XCTAssertEqual(rec?.state, .running)
        XCTAssertEqual(rec?.step, .ship)
        XCTAssertEqual(rec?.run, "rb_0d5e77b1-ship-oversire-1")
        XCTAssertEqual(rec?.startedAt, Self.t0)
        let rows = await self.rows.send(.autopilotItemStarted)
        XCTAssertEqual(rows.count, 1, "one slot: only the first row starts")
        XCTAssertEqual(rows[0].id, "autopilot:OVERSIRE-1:started:ship:rb_0d5e77b1-ship-oversire-1")
        XCTAssertEqual(rows[0].actorType, .system)
        XCTAssertEqual(rows[0].actor, "autopilot")
        XCTAssertEqual(rows[0].via, "app@mbp")
        XCTAssertEqual(rows[0].onBehalf, "fritz@example.com")
        XCTAssertEqual(rows[0].project, "oversire")
        XCTAssertEqual(rows[0].payload?["step"], .string("ship"))
        XCTAssertEqual(rows[0].payload?["runbook"], .string("ship"))
        XCTAssertEqual(rows[0].payload?["run"], .string("rb_0d5e77b1-ship-oversire-1"))
        XCTAssertEqual(rows[0].payload?["why"], .string("critical"))
        XCTAssertEqual(rows[0].payload?["slots"], .int(1))
        XCTAssertEqual(rows[0].summary, "Autopilot started OVERSIRE-1 at Ship (critical)")
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
        let st = pilot.status(over)
        XCTAssertEqual(st.state, .on)
        XCTAssertEqual(st.busy, 1)
        XCTAssertEqual(st.running?.first?.key, "OVERSIRE-1")
        XCTAssertEqual(st.running?.first?.step, .ship)
        XCTAssertEqual(st.running?.first?.since, Self.t0)
        XCTAssertEqual(st.next?.map(\.key), ["OVERSIRE-2"], "the other row waits for a slot")
        XCTAssertEqual(st.ready, 1)
    }

    func testNoWriteWithoutTheLease() async throws {
        pilot.order = { _ in [self.row(1)] }
        pilot.mayAct = { false }
        turnOn(over)
        pilot.tick(workstreams: WorkstreamIndex())
        await desk.settled()
        XCTAssertTrue(seen.starts.isEmpty, "no start")
        XCTAssertTrue(pilot.items(key).isEmpty, "no item record")
        let rows = await self.rows.send(.autopilotItemStarted)
        XCTAssertTrue(rows.isEmpty, "no row")
    }

    func testAFailedStartStopsTheItem() async throws {
        AGENTS.slots[key] = 1
        pilot.order = { _ in [self.row(1)] }
        pilot.startRun = { _, _, _ in throw ProviderError.vendor(code: "409", message: "mbp has no Orca workspace") }
        turnOn(over)
        let ok = await Wait.until(timeout: .seconds(2)) { self.track("OVERSIRE-1")?.state == .stopped }
        XCTAssertTrue(ok)
        await desk.settled()
        let rec = track("OVERSIRE-1")
        XCTAssertEqual(rec?.stop, .startFailed)
        XCTAssertEqual(rec?.note, "mbp has no Orca workspace", "the note has the error text")
        XCTAssertEqual(rec?.step, .ship)
        let rows = await self.rows.send(.autopilotItemStopped)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, "autopilot:OVERSIRE-1:stopped:start-failed:\(Int(Self.t0.timeIntervalSince1970))")
        XCTAssertEqual(rows[0].payload?["reason"], .string("start-failed"))
        XCTAssertEqual(rows[0].payload?["note"], .string("mbp has no Orca workspace"))
        XCTAssertEqual(rows[0].summary, "Autopilot stopped OVERSIRE-1 at Ship: a failed start")
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
        let st = pilot.status(over)
        XCTAssertEqual(st.needsYou?.map(\.key), ["OVERSIRE-1"])
        XCTAssertEqual(st.needsYou?.first?.reason, .startFailed)
    }

    func testSkipStopsFollowingTheItem() async throws {
        turnOn(over)
        XCTAssertEqual(pilot.skip("oversire-1", by: .user).refusal, nil)
        XCTAssertEqual(track("OVERSIRE-1")?.state, .skipped)
        XCTAssertEqual(pilot.skip("OVERSIRE-99", by: .user).refusal, .unknownKey("OVERSIRE-99"))
        await desk.settled()
        let rows = await self.rows.send(.autopilotItemSkipped)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].item, "OVERSIRE-1")
        XCTAssertEqual(rows[0].actorType, .human)
        XCTAssertEqual(rows[0].payload?["project"], .string("OVERSIRE"))
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
        pilot.order = { _ in [self.row(1), self.row(2)] }
        pilot.tick(workstreams: WorkstreamIndex())
        _ = await Wait.until(timeout: .seconds(2)) { !self.seen.starts.isEmpty }
        XCTAssertEqual(startedKeys(), ["OVERSIRE-2"], "the skipped item does not start")
        XCTAssertTrue(pilot.turnOff(over, by: .user))
        turnOn(over)
        XCTAssertTrue(pilot.items(key).filter { $0.state == .skipped }.isEmpty, "a new period forgets the skips")
    }

    // MARK: Review

    func testMergesAndSetsDone() async throws {
        AGENTS.slots[key] = 1
        let summary = Self.review("OVERSIRE-1", .code)
        let (book, src, tracker) = book(summary)
        pilot = make(book)
        pilot.order = { _ in [self.row(1)] }
        var results: [MergeResult] = []
        let merge = pilot.merge
        pilot.merge = { d, p in
            let r = try await merge(d, p)
            results.append(r)
            return r
        }
        turnOn(over)
        let started = await self.started("OVERSIRE-1")
        XCTAssertTrue(started)
        seen.runs = []   // the run ended with the review ready
        pilot.tick(workstreams: WorkstreamIndex())
        let ok = await Wait.until(timeout: .seconds(2)) { self.track("OVERSIRE-1")?.state == .merged }
        XCTAssertTrue(ok, "the item merged")
        await book.desk(summary)!.settledWrites()
        XCTAssertEqual(src.mergeItems, [nil], "merge called with items nil")
        XCTAssertEqual(src.calls.filter { $0.hasPrefix("merge") }, ["merge OVERSIRE-1"])
        XCTAssertEqual(tracker.moves, ["OVERSIRE-1 done"], "setDone: true")
        XCTAssertEqual(results.first?.removed, true, "the group goes with the review setting of the project")
        XCTAssertEqual(track("OVERSIRE-1")?.step, .merge)
        await desk.settled()
        let rows = await self.rows.send(.autopilotItemMerged)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, "autopilot:OVERSIRE-1:merged:\(Int(Self.t0.timeIntervalSince1970))")
        XCTAssertEqual(rows[0].payload?["repos"], .array([.string("app")]))
        XCTAssertEqual(rows[0].payload?["commits"], .int(2))
        XCTAssertEqual(rows[0].summary, "Autopilot merged OVERSIRE-1: app")
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
        let st = pilot.status(over)
        XCTAssertEqual(st.mergedToday?.map(\.key), ["OVERSIRE-1"])
        XCTAssertEqual(st.mergedToday?.first?.what, .code)
        XCTAssertEqual(st.next, [], "the merged item is no candidate")
    }

    func testAConflictStopsTheItemAndTheNextStarts() async throws {
        AGENTS.slots[key] = 1
        let (book, _, _) = book(Self.review("OVERSIRE-1", .code, conflict: ["cli/store/shape.go"]))
        pilot = make(book)
        pilot.order = { _ in [self.row(1), self.row(2)] }
        turnOn(over)
        let started = await self.started("OVERSIRE-1")
        XCTAssertTrue(started)
        seen.runs = []
        pilot.tick(workstreams: WorkstreamIndex())
        let ok = await Wait.until(timeout: .seconds(2)) { self.seen.starts.count == 2 }
        XCTAssertTrue(ok, "the conflict stops the item, and the next row starts")
        await desk.settled()
        XCTAssertEqual(track("OVERSIRE-1")?.state, .stopped)
        XCTAssertEqual(track("OVERSIRE-1")?.stop, .mergeConflict)
        XCTAssertEqual(track("OVERSIRE-1")?.note, "cli/store/shape.go")
        XCTAssertEqual(startedKeys(), ["OVERSIRE-1", "OVERSIRE-2"])
        let rows = await self.rows.send(.autopilotItemStopped)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, "autopilot:OVERSIRE-1:stopped:merge-conflict:rb_0d5e77b1-ship-oversire-1")
        XCTAssertEqual(rows[0].payload?["step"], .string("merge"))
        XCTAssertEqual(rows[0].payload?["reason"], .string("merge-conflict"))
        XCTAssertEqual(rows[0].payload?["note"], .string("cli/store/shape.go"))
        XCTAssertEqual(rows[0].summary, "Autopilot stopped OVERSIRE-1 at Merge: a merge conflict")
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
    }

    func testApprovesAPassedPlanThenShipsIt() async throws {
        AGENTS.slots[key] = 1
        let summary = Self.review("OVERSIRE-1", .plan)
        let (book, src, tracker) = book(summary)
        pilot = make(book)
        pilot.order = { _ in [self.row(1, spec: false)] }
        turnOn(over)
        let started = await self.started("OVERSIRE-1")
        XCTAssertTrue(started)
        XCTAssertEqual(track("OVERSIRE-1")?.step, .plan, "an item with no spec plans first")
        // The plan run ended and the plan review is ready.
        seen.runs = []
        pilot.tick(workstreams: WorkstreamIndex())
        let ok = await Wait.until(timeout: .seconds(2)) { self.track("OVERSIRE-1")?.step == .ship && self.track("OVERSIRE-1")?.run?.contains("-ship-") == true }
        XCTAssertTrue(ok, "the approve starts Ship")
        await book.desk(summary)!.settledWrites()
        await desk.settled()
        XCTAssertEqual(src.calls.filter { $0.hasPrefix("submit") }, ["submit OVERSIRE-1"], "one approve")
        XCTAssertEqual(tracker.moves, ["OVERSIRE-1 todo"], "the approved plan goes to Todo")
        XCTAssertEqual(seen.starts.map { String($0.split(separator: ":").last!) }, ["plan", "ship"])
        XCTAssertEqual(track("OVERSIRE-1")?.startedAt, Self.t0, "the item keeps its first start")
        XCTAssertEqual(pilot.status(over).mergedToday, [], "nothing merged yet")
        let rows = await self.rows.send(.autopilotItemStarted)
        XCTAssertEqual(rows.map { $0.payload?["step"]?.string }, ["plan", "ship"])
    }

    func testAPlanStopsForYouWhenTheProjectSaysReview() async throws {
        AGENTS.slots[key] = 1
        let (book, src, _) = book(Self.review("OVERSIRE-1", .plan))
        pilot = make(book)
        pilot.order = { _ in [self.row(1, spec: false)] }
        turnOn(over, QueueAutopilotOptions(plans: .review))
        let started = await self.started("OVERSIRE-1")
        XCTAssertTrue(started)
        seen.runs = []
        pilot.tick(workstreams: WorkstreamIndex())
        let ok = await Wait.until(timeout: .seconds(2)) { self.track("OVERSIRE-1")?.state == .stopped }
        XCTAssertTrue(ok)
        await desk.settled()
        XCTAssertEqual(track("OVERSIRE-1")?.stop, .planReview)
        XCTAssertFalse(src.calls.contains { $0.hasPrefix("submit") }, "no approve")
        let rows = await self.rows.send(.autopilotItemStopped)
        XCTAssertEqual(rows.last?.payload?["reason"], .string("plan-review"))
        XCTAssertEqual(pilot.status(over).needsYou?.first?.reason, .planReview)
    }

    // MARK: Pauses

    func testPauseEndsAtTheTime() async throws {
        AGENTS.slots[key] = 1
        turnOn(over)
        pilot.order = { _ in [self.row(1)] }
        let until = clock.now.addingTimeInterval(3600)
        XCTAssertEqual(pilot.pause(over, until: until, spec: "1h", by: .user), .success(until))
        XCTAssertEqual(pilot.phase(key), .paused(until: until, all: false))
        pilot.tick(workstreams: WorkstreamIndex())
        XCTAssertTrue(seen.starts.isEmpty, "no start during the pause")
        XCTAssertEqual(timers.pending, 1, "one timer ends the pause")
        let st = pilot.status(over)
        XCTAssertEqual(st.state, .paused)
        XCTAssertEqual(st.pausedBy, .project)
        XCTAssertEqual(st.until, until)
        XCTAssertEqual(st.note, "Paused until 10:20. The running step finishes. No new item starts.")
        clock.advance(3600)
        timers.fireAll()
        let started = await self.started("OVERSIRE-1")
        XCTAssertTrue(started, "the pause ended: the next tick starts")
        await desk.settled()
        XCTAssertEqual(pilot.setting(key)?.pausedUntil, until, "the record keeps its time")
        XCTAssertEqual(pilot.phase(key), .on)
        let rows = await self.rows.send(.autopilotResumed)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, "autopilot:oversire:resumed:\(Int(until.timeIntervalSince1970))")
        XCTAssertEqual(rows[0].actorType, .system)
        XCTAssertEqual(rows[0].actor, "autopilot")
        XCTAssertEqual(rows[0].payload, ["project": .string("OVERSIRE"), "reason": .string("pause-ended")])
        XCTAssertEqual(rows[0].summary, "Autopilot of OVERSIRE resumed: the pause ended")
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
        let paused = await self.rows.send(.autopilotPaused)
        XCTAssertEqual(paused.count, 1)
        XCTAssertEqual(paused[0].payload?["spec"], .string("1h"))
        XCTAssertEqual(paused[0].payload?["until"], JSONValue(encoding: until))
    }

    func testResumeEndsThePauseNow() async throws {
        AGENTS.slots[key] = 1
        turnOn(over)
        _ = pilot.pause(over, until: clock.now.addingTimeInterval(3600), spec: "1h", by: .user)
        pilot.order = { _ in [self.row(1)] }
        XCTAssertTrue(pilot.resume(over, by: .user))
        XCTAssertFalse(pilot.resume(over, by: .user), "it was not paused")
        let started = await self.started("OVERSIRE-1")
        XCTAssertTrue(started, "the resume ticks")
        await desk.settled()
        let resumed = await self.rows.send(.autopilotResumed)
        XCTAssertEqual(resumed.count, 1, "one row of the user, none of the timer")
        timers.fireAll()
        await desk.settled()
        let rows = await self.rows.send(.autopilotResumed)
        XCTAssertEqual(rows.count, 1, "the old timer writes no row: the record changed")
    }

    func testPauseAllHoldsEachProjectAndEndsAtTheTime() async throws {
        AGENTS.slots[key] = 1
        AGENTS.slots[slingKey] = 1
        turnOn(over)
        turnOn(sling)
        pilot.order = { k in k == self.slingKey ? [self.row(1, project: "SLING")] : [self.row(1)] }
        let until = clock.now.addingTimeInterval(3600)
        XCTAssertEqual(pilot.pauseAll(until: until, spec: "1h", by: .user), until)
        await desk.settled()
        let paused = await self.rows.send(.autopilotPausedAll)
        XCTAssertEqual(paused.count, 1)
        XCTAssertNil(paused[0].project, "no project")
        XCTAssertNil(paused[0].item)
        XCTAssertEqual(paused[0].payload?["spec"], .string("1h"))
        XCTAssertEqual(paused[0].payload?["until"], JSONValue(encoding: until))
        XCTAssertEqual(paused[0].summary, "All projects paused until 10:20")
        XCTAssertEqual(EventCatalog.repo.problems(paused[0]), [])
        XCTAssertEqual(pilot.setting(key)?.mode, .on, "a project that is on stays on")
        XCTAssertEqual(pilot.setting(slingKey)?.mode, .on)
        XCTAssertEqual(pilot.phase(key), .paused(until: until, all: true))
        XCTAssertEqual(pilot.phase(slingKey), .paused(until: until, all: true))
        pilot.tick(workstreams: WorkstreamIndex())
        XCTAssertTrue(seen.starts.isEmpty, "no start in either project")
        XCTAssertEqual(pilot.status(over).note, "All projects are paused until 10:20. The switch stays on.")
        clock.advance(3600)
        timers.fireAll()
        let ok = await Wait.until(timeout: .seconds(2)) { self.seen.starts.count == 2 }
        XCTAssertTrue(ok, "both start")
        await desk.settled()
        XCTAssertEqual(pilot.global()?.pausedUntil, until, "the global record keeps its time")
        let rows = await self.rows.send(.autopilotResumedAll)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, "autopilot:all:resumed:\(Int(until.timeIntervalSince1970))")
        XCTAssertEqual(rows[0].payload, ["reason": .string("pause-ended")])
        XCTAssertEqual(rows[0].actor, "autopilot")
        XCTAssertEqual(rows[0].actorType, .system)
        XCTAssertNil(rows[0].project)
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
    }

    func testResumeAllKeepsTheProjectPause() async throws {
        AGENTS.slots[key] = 1
        AGENTS.slots[slingKey] = 1
        let tomorrow = clock.now.addingTimeInterval(86400)
        turnOn(over)
        turnOn(sling)
        _ = pilot.pause(over, until: tomorrow, spec: "1d", by: .user)
        _ = pilot.pauseAll(until: clock.now.addingTimeInterval(3600), spec: "1h", by: .user)
        XCTAssertTrue(pilot.resumeAll(by: .user))
        XCTAssertEqual(pilot.phase(key), .paused(until: tomorrow, all: false), "A stays paused")
        XCTAssertEqual(pilot.phase(slingKey), .on, "B is on again")
        XCTAssertNil(pilot.global()?.pausedUntil)
        XCTAssertFalse(pilot.resumeAll(by: .user), "no global pause holds")
        pilot.order = { k in k == self.slingKey ? [self.row(1, project: "SLING")] : [self.row(1)] }
        pilot.tick(workstreams: WorkstreamIndex())
        let ok = await Wait.until(timeout: .seconds(2)) { !self.seen.starts.isEmpty }
        XCTAssertTrue(ok)
        XCTAssertEqual(startedKeys(), ["SLING-1"], "B starts, A does not")
    }

    // MARK: Live reload

    func testARemoteGlobalPauseReloadsLive() async throws {
        turnOn(over)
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

    // MARK: Limits

    func testLimitResetStartsTheHeldItem() async throws {
        AGENTS.slots[key] = 1
        let reset = clock.now.addingTimeInterval(7200)
        var limits: [QueueAutopilotLimit] = [QueueAutopilotLimit(agent: "claude", resetsAt: reset)]
        pilot.limits = { limits }
        pilot.refreshLimits = { limits = [] }
        pilot.runbookAgents = { _, _ in ["claude"] }
        pilot.order = { _ in [self.row(1)] }
        turnOn(over)
        pilot.tick(workstreams: WorkstreamIndex())
        XCTAssertTrue(seen.starts.isEmpty, "the Ship start waits for the reset")
        XCTAssertEqual(pilot.held[key]?[.ship]?.agents, ["claude"])
        XCTAssertEqual(pilot.held[key]?[.ship]?.until, reset)
        XCTAssertEqual(pilot.status(over).note, "claude is at its account limit until 11:20. A new start that uses it waits for the reset.")
        XCTAssertEqual(timers.pending, 1, "one timer at the reset")
        clock.advance(7200)
        timers.fireAll()
        let started = await self.started("OVERSIRE-1")
        XCTAssertTrue(started, "the timer reads the limits again, then the reset starts the held item")
    }

    /// The map from an account to its agents: a defined account names its agents; a login of a Mac gives the agents with no account on its harness.
    func testLimitsMapAnAccountToItsAgents() {
        let claudeBtd = AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)
        let defined = AgentAccount(id: "btd-1", harness: "claude", login: .subscription, origins: [], machines: ["mbp"],
                                   limits: AgentLimits(rejected: false, windows: [
                                       AgentLimitWindow(key: .fiveHour, minutes: 300, usedPercent: 100, resetsAt: Date(timeIntervalSince1970: 100), level: .reached),
                                       AgentLimitWindow(key: .weekly, minutes: 0, usedPercent: 100, resetsAt: Date(timeIntervalSince1970: 50), level: .reached),
                                       AgentLimitWindow(key: .daily, minutes: 1440, usedPercent: 40, resetsAt: Date(timeIntervalSince1970: 10), level: .ok),
                                   ]), level: .reached, readAt: Date(), source: .probe, defined: "claude:btd")
        let login = AgentAccount(id: "login-1", harness: "codex", login: .subscription, origins: [], machines: ["mbp"], level: .reached, readAt: Date(), source: .probe)
        let ok = AgentAccount(id: "ok-1", harness: "claude", login: .apiKey, origins: [], machines: [], level: .ok, readAt: Date(), source: .probe)
        var rt = RuntimeConfig()
        rt.add("claude-max", cli: "claude")
        let shared = RuntimeConfig.shared
        RuntimeConfig.shared = SharedAgents()
        defer { RuntimeConfig.shared = shared }
        let page = AgentAccountsPage(accounts: [defined, login, ok], acks: [], levels: .defaults,
                                     defined: [AgentAccountView(def: claudeBtd, agents: ["claude-max", "reviewer"], observed: ["btd-1"])])
        let limits = QueuePilot.limits(page: page, runtime: rt)
        XCTAssertEqual(limits, [QueueAutopilotLimit(agent: "claude-max", resetsAt: Date(timeIntervalSince1970: 50)),
                                QueueAutopilotLimit(agent: "reviewer", resetsAt: Date(timeIntervalSince1970: 50)),
                                QueueAutopilotLimit(agent: "codex", resetsAt: nil)],
                   "the earliest reset of the reached windows; the Mac login gives codex; the ok account gives nothing")
        XCTAssertEqual(QueuePilot.limits(page: nil, runtime: rt), [])
    }

    // MARK: Pace (OVERSIRE-1145)

    private func paceState(_ id: AgentAccountID, _ harness: String, _ level: PaceLevel, until: Date? = nil, worst: String? = nil) -> PaceState {
        PaceState(account: id, harness: harness, machines: ["mbp"], state: level, worst: worst, until: until, reserve: PaceSettings.defaults.reserve, windows: [])
    }

    /// The page of the limits with a defined account of two agents, the login of the Mac for codex, and an API key of opencode.
    /// The pace page has the first account ahead, the second at the reserve, the third failed.
    private func paceRig() -> (page: AgentAccountsPage, pace: PacePage, rt: RuntimeConfig) {
        let claudeBtd = AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)
        let defined = AgentAccount(id: "btd-1", harness: "claude", login: .subscription, origins: [], machines: ["mbp"], level: .ok, readAt: clock.now, source: .probe, defined: "claude:btd")
        let codex = AgentAccount(id: "login-1", harness: "codex", login: .subscription, origins: [], machines: ["mbp"], level: .ok, readAt: clock.now, source: .probe)
        let opencode = AgentAccount(id: "oc-1", harness: "opencode", login: .apiKey, origins: [], machines: [], level: .ok, readAt: clock.now, source: .probe)
        var rt = RuntimeConfig()
        rt.add("claude-max", cli: "claude")
        rt.add("codex", cli: "codex")
        rt.add("glm", cli: "opencode")
        let shared = RuntimeConfig.shared
        RuntimeConfig.shared = SharedAgents()
        addTeardownBlock { RuntimeConfig.shared = shared }
        let page = AgentAccountsPage(accounts: [defined, codex, opencode], acks: [], levels: .defaults,
                                     defined: [AgentAccountView(def: claudeBtd, agents: ["claude-max", "reviewer"], observed: ["btd-1"])])
        let pace = PacePage(settings: .defaults, accounts: [
            paceState("btd-1", "claude", .ahead, until: clock.now.addingTimeInterval(3600), worst: "five_hour"),
            paceState("login-1", "codex", .atReserve, until: clock.now.addingTimeInterval(8 * 3600), worst: "weekly"),
            paceState("oc-1", "opencode", .failed),
        ], home: "mbp", at: clock.now)
        return (page, pace, rt)
    }

    func testPaceHoldsMapAnAccountToItsAgents() {
        let (page, pace, rt) = paceRig()
        let ahead = clock.now.addingTimeInterval(3600), reserve = clock.now.addingTimeInterval(8 * 3600)
        XCTAssertEqual(QueuePilot.paceHolds(pace: pace, page: page, runtime: rt, now: clock.now), [
            QueueAutopilotLimit(agent: "claude-max", resetsAt: ahead, why: .ahead, account: "btd-1", harness: "claude", window: "five_hour"),
            QueueAutopilotLimit(agent: "reviewer", resetsAt: ahead, why: .ahead, account: "btd-1", harness: "claude", window: "five_hour"),
            QueueAutopilotLimit(agent: "codex", resetsAt: reserve, why: .reserve, account: "login-1", harness: "codex", window: "weekly"),
            QueueAutopilotLimit(agent: "opencode", resetsAt: nil, why: .failed, account: "oc-1", harness: "opencode"),
            QueueAutopilotLimit(agent: "glm", resetsAt: nil, why: .failed, account: "oc-1", harness: "opencode"),
        ], "ahead, at the reserve and failed hold each agent of the account until its time")
        let quiet = PacePage(settings: pace.settings, accounts: [paceState("btd-1", "claude", .onPace), paceState("login-1", "codex", .unread)], home: "mbp", at: pace.at)
        XCTAssertEqual(QueuePilot.paceHolds(pace: quiet, page: page, runtime: rt, now: clock.now), [], "on pace and unread hold nothing")
        var off = pace.settings
        off.applies.autopilot = false
        XCTAssertEqual(QueuePilot.paceHolds(pace: PacePage(settings: off, accounts: pace.accounts, home: "mbp", at: pace.at), page: page, runtime: rt, now: clock.now), [],
                       "the settings do not hold autopilot")
        XCTAssertEqual(QueuePilot.paceHolds(pace: nil, page: page, runtime: rt, now: clock.now), [], "no pace page: nothing")
    }

    func testAStalePacePageHoldsEachAccount() {
        let (page, pace, rt) = paceRig()
        let stale = PacePage(settings: pace.settings, accounts: pace.accounts, home: "mbp", at: clock.now.addingTimeInterval(-31 * 60))
        XCTAssertEqual(QueuePilot.paceHolds(pace: stale, page: page, runtime: rt, now: clock.now), [
            QueueAutopilotLimit(agent: "claude-max", resetsAt: nil, why: .failed, account: "btd-1", harness: "claude"),
            QueueAutopilotLimit(agent: "reviewer", resetsAt: nil, why: .failed, account: "btd-1", harness: "claude"),
            QueueAutopilotLimit(agent: "codex", resetsAt: nil, why: .failed, account: "login-1", harness: "codex"),
            QueueAutopilotLimit(agent: "opencode", resetsAt: nil, why: .failed, account: "oc-1", harness: "opencode"),
            QueueAutopilotLimit(agent: "glm", resetsAt: nil, why: .failed, account: "oc-1", harness: "opencode"),
        ], "a page of 31 min old holds each account as failed, with no time")
    }

    func testPacingOffKeepsTheLimitHold() {
        let (page, pace, rt) = paceRig()
        var reached = page.accounts[0]
        let reset = clock.now.addingTimeInterval(7200)
        reached.level = .reached
        reached.limits = AgentLimits(rejected: false, windows: [AgentLimitWindow(key: .fiveHour, minutes: 300, usedPercent: 100, resetsAt: reset, level: .reached)])
        let limited = AgentAccountsPage(accounts: [reached, page.accounts[1], page.accounts[2]], acks: [], levels: .defaults, defined: page.defined)
        let hard = [QueueAutopilotLimit(agent: "claude-max", resetsAt: reset), QueueAutopilotLimit(agent: "reviewer", resetsAt: reset)]
        var off = pace.settings
        off.on = false
        XCTAssertEqual(QueuePilot.holds(page: limited, pace: PacePage(settings: off, accounts: pace.accounts, home: "mbp", at: pace.at), runtime: rt, now: clock.now), hard,
                       "pacing off: the limit hold stays, and the pace holds nothing")
        XCTAssertEqual(QueuePilot.holds(page: limited, pace: pace, runtime: rt, now: clock.now),
                       hard + [QueueAutopilotLimit(agent: "codex", resetsAt: clock.now.addingTimeInterval(8 * 3600), why: .reserve, account: "login-1", harness: "codex", window: "weekly"),
                               QueueAutopilotLimit(agent: "opencode", resetsAt: nil, why: .failed, account: "oc-1", harness: "opencode"),
                               QueueAutopilotLimit(agent: "glm", resetsAt: nil, why: .failed, account: "oc-1", harness: "opencode")],
                       "with pacing on, a limit wins over the pace of the same agent")
    }

    func testPaceAheadHoldsTheStartUntilTheTime() async throws {
        AGENTS.slots[key] = 1
        let until = clock.now.addingTimeInterval(3600)
        var limits: [QueueAutopilotLimit] = [QueueAutopilotLimit(agent: "claude", resetsAt: until, why: .ahead, account: "claude-0a1b", harness: "claude", window: "five_hour")]
        pilot.limits = { limits }
        var refreshed = 0
        pilot.refreshLimits = { refreshed += 1; limits = [] }
        pilot.runbookAgents = { _, _ in ["claude"] }
        pilot.order = { _ in [self.row(1)] }
        turnOn(over)
        pilot.tick(workstreams: WorkstreamIndex())
        XCTAssertTrue(seen.starts.isEmpty, "the Ship start waits for the pace")
        let st = pilot.status(over)
        XCTAssertEqual(st.note, "claude is ahead of the pace until 10:20. A new start that uses it waits.")
        XCTAssertEqual(st.limited, [QueueAutopilotStatus.Limited(agent: "claude", resetsAt: until, why: .ahead)])
        XCTAssertEqual(timers.pending, 1, "one timer at the time of the pace")
        clock.advance(3600)
        timers.fireAll()
        let started = await self.started("OVERSIRE-1")
        XCTAssertTrue(started, "the timer reads the pace again, then the start goes")
        XCTAssertEqual(refreshed, 1, "the timer reads the limits before the tick")
    }

    func testAPaceHoldWritesOnePaceHeldRow() async throws {
        let until = clock.now.addingTimeInterval(23 * 3600 + 52 * 60)
        let ahead = QueueAutopilotLimit(agent: "claude", resetsAt: until, why: .ahead, account: "claude-0a1b", harness: "claude", window: "five_hour")
        pilot.limits = { [ahead] }
        pilot.runbookAgents = { _, _ in ["claude"] }
        pilot.order = { _ in [self.row(1)] }
        pilot.mayAct = { false }
        turnOn(over)
        pilot.tick(workstreams: WorkstreamIndex())
        await desk.settled()
        var rows = await self.rows.send(.paceHeld)
        XCTAssertEqual(rows, [], "with no lease, no row")
        pilot.mayAct = { true }
        pilot.tick(workstreams: WorkstreamIndex())
        pilot.tick(workstreams: WorkstreamIndex())
        await desk.settled()
        rows = await self.rows.send(.paceHeld)
        XCTAssertEqual(rows.count, 1, "two ticks write one row")
        XCTAssertEqual(rows[0].id, "pace:held:OVERSIRE-1:claude-0a1b:\(Int(until.timeIntervalSince1970))")
        XCTAssertEqual(rows[0].item, "OVERSIRE-1")
        XCTAssertEqual(rows[0].project, "oversire")
        XCTAssertEqual(rows[0].actorType, .system)
        XCTAssertEqual(rows[0].actor, "autopilot")
        XCTAssertEqual(rows[0].summary, "Autopilot held the start of OVERSIRE-1 at Ship: claude is ahead of the pace until Tue 09:12. A new start that uses it waits.")
        XCTAssertEqual(rows[0].payload, ["account": .string("claude-0a1b"), "harness": .string("claude"), "work": .string("autopilot"), "state": .string("ahead"),
                                         "window": .string("five_hour"), "until": JSONValue(encoding: until) ?? .null, "project": .string("OVERSIRE")])
        XCTAssertEqual(EventCatalog.repo.problems(rows[0]), [])
    }

    // MARK: Overview and settings

    func testOverviewListsEachProject() {
        turnOn(over)
        turnOn(sling)
        _ = pilot.pauseAll(until: clock.now.addingTimeInterval(3600), spec: "1h", by: .user)
        let o = pilot.overview(here: nil)
        XCTAssertEqual(o.projects.map(\.project), ["OVERSIRE", "SLING"])
        XCTAssertTrue(o.projects.allSatisfy { $0.state == .paused && $0.pausedBy == .all && $0.until == clock.now.addingTimeInterval(3600) })
        XCTAssertEqual(o.allPausedUntil, clock.now.addingTimeInterval(3600))
        XCTAssertEqual(o.allPauseSpec, "1h")
        XCTAssertEqual(o.allPausedBy, "human")
        XCTAssertNil(o.here)
        let here = pilot.overview(here: over)
        XCTAssertEqual(here.here?.project, "OVERSIRE")
        XCTAssertEqual(here.here?.state, .paused)
        XCTAssertEqual(here.here?.pausedBy, .all)
        XCTAssertEqual(here.here?.slots, 3)
    }

    func testSettingsWriteOneRow() async throws {
        turnOn(over)
        XCTAssertTrue(pilot.setAgentsMay(true, project: over, by: .user))
        XCTAssertFalse(pilot.setAgentsMay(true, project: over, by: .user), "the value stays")
        XCTAssertTrue(pilot.setPlans(.review, project: over, by: .user))
        XCTAssertEqual(pilot.setting(key)?.agentsMay, true)
        XCTAssertEqual(pilot.setting(key)?.plans, .review)
        await desk.settled()
        let rows = await self.rows.send(.projectSettingsChanged)
        XCTAssertEqual(rows.map { $0.payload?["fields"]?.array?.compactMap(\.string) ?? [] }, [["autopilotAgents"], ["autopilotPlans"]])
        XCTAssertEqual(rows.map { EventCatalog.repo.problems($0) }, [[], []])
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
        XCTAssertEqual(pilot.preview(over, options: QueueAutopilotOptions()).refusal, "oversire reviews code in pull requests. Autopilot merges only on this Mac.")
    }
}
