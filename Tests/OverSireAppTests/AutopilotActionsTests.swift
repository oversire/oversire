import OverSireCore
import OverSireAssistant
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// An answer that was not ok, for a test that reads data.
private struct NotOK: Error {
    let result: ActionResult
}

/// The autopilot actions with fakes (OVERSIRE-1100): the switch, the confirm for an agent, and the global pause.
@MainActor
final class AutopilotActionsTests: XCTestCase {
    private actor Rows: EventOutlet {
        var all: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { all += drafts }
        func link(_ links: [ItemLink]) async {}
        func send(_ kind: Event.Kind) -> [EventDraft] { all.filter { $0.kind == kind } }
        func kinds() -> [Event.Kind] { all.map(\.kind) }
    }

    /// Monday 21 December 2026, 09:20 UTC.
    private static let t0 = Date(timeIntervalSince1970: 1_797_844_800)
    private var d: TestAppData!
    private var rows: Rows!
    private var desk: EventDesk!
    private var timers: ManualTimers!
    private let clock = WallClock(t0)
    private var asks: AutopilotAsks!
    private var catalog: ActionList!
    private var over: ProjectSummary!
    private var sling: ProjectSummary!
    private var car: ProjectSummary!
    private var saved = PROJECTS_CFG
    private var savedAgents = AGENTS
    /// The sheets that the fake showed, and the closure that answers each.
    private var shown: [AutopilotConfirm.Content] = []
    private var answers: [(Bool, Bool) -> Void] = []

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
        desk.now = { [clock] in clock.now }
        d.projectStore.events = desk
        over = seed("OVERSIRE", id: "p1", title: "OverSire")
        sling = seed("SLING", id: "p2", title: "Sling")
        car = seed("CAR", id: "p3", title: "Carromator")
        // The actions find the project in the tracked projects, as the app does.
        d.projectStore.hold = true
        d.projectStore.track([over, sling, car], live: [])
        PROJECTS_CFG.setOrcaRoot(over, "/Users/fritz/Projects/oversire-workspace")
        PROJECTS_CFG.setOrcaRoot(sling, "/Users/fritz/Projects/sling-workspace")
        PROJECTS_CFG.setOrcaRoot(car, "/Users/fritz/Projects/carromator")
        timers = ManualTimers()
        let pilot = d.pilot
        pilot.now = { [clock] in clock.now }
        pilot.after = { [timers] in timers!.after($0, $1, $2) }
        pilot.order = { _ in [] }
        pilot.limits = { [] }
        pilot.rows = { _ in [] }   // no read of a daemon
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        pilot.calendar = cal
        asks = AutopilotAsks(data: { [d] in d })
        asks.now = { [clock] in clock.now }
        asks.after = { [timers] in timers!.after($0, $1, $2) }
        asks.present = { [unowned self] c, answer in
            self.shown.append(c)
            self.answers.append(answer)
        }
        pilot.ask = { [asks] in asks!.current($0)?.status }
        catalog = ActionList(AutopilotActions(link: ActionLink(d), asks: { [asks] in asks! }, now: { [clock] in clock.now }).specs)
    }

    override func tearDown() async throws {
        PROJECTS_CFG = saved
        AGENTS = savedAgents
        d = nil
    }

    /// A project with the items `<ID>-1` to `<ID>-3`, all Todo.
    private func seed(_ identifier: String, id: String, title: String) -> ProjectSummary {
        let ref = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: id, key: identifier.uppercased())
        let items = (1...3).map { n in
            Item(id: "i\(n)", key: "\(identifier)-\(n)", title: "Item \(n)", url: "", statusOptionId: "t", fields: [:], assignees: [], labels: [],
                  author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        let summary = ProjectSummary(ref: ref, identifier: identifier, title: title, url: "", closed: false)
        let snap = ProjectSnapshot(summary: summary, statusOptions: [StatusOption(id: "t", name: "Todo", color: "", group: "unstarted"),
                                                                      StatusOption(id: "d", name: "Done", color: "", group: "completed")],
                                    items: items, fetchedAt: Date())
        d.projectStore.seed(snap)
        return summary
    }

    private func run(_ id: String, _ args: [String: JSONValue] = [:], caller: ActionCaller = .user) async -> ActionResult {
        await catalog.run(id, ActionArgs(.object(args), caller: caller))
    }

    private func on(_ p: ProjectSummary) { _ = d.pilot.turnOn(p, options: QueueAutopilotOptions(), by: .user, asked: false) }

    /// Starts the call of an agent. The sheet opens while the call waits.
    private func asking(_ args: [String: JSONValue] = ["project": .string("OVERSIRE"), "on": .bool(true)], caller: ActionCaller = .cli(agent: "claude s1")) async -> Task<ActionResult, Never> {
        var early: ActionResult?
        let t = Task { @MainActor in
            let r = await self.run("autopilot.set", args, caller: caller)
            early = r
            return r
        }
        let opened = await Wait.until(timeout: .seconds(2)) { self.answers.count == 1 }
        XCTAssertTrue(opened, "the sheet opens: early \(early.map { "\($0)" } ?? "none"), callers \(asks.callers("OVERSIRE")), sheets \(shown.count), phase \(d.pilot.phase(key))")
        return t
    }

    /// Answers the open sheet.
    private func answer(_ yes: Bool, letAgents: Bool = false) {
        guard let a = answers.first else { XCTFail("no sheet to answer"); timers.fireAll(); return }
        a(yes, letAgents)
    }

    private func data(_ r: ActionResult) throws -> JSONValue {
        guard case .ok(_, let data?, _) = r else { throw NotOK(result: r) }
        return data
    }

    /// The date of an ISO field of the data.
    private func date(_ v: JSONValue?) -> Date? { v.flatMap { try? MirrorCodec.value(Date.self, from: $0) } }

    // MARK: Reads

    func testGetGivesTheStatusOfTheFolderProject() async throws {
        let r = await run("autopilot.get", ["dirs": .array([.string("/Users/fritz/Projects/carromator/.wt/oversire-1071/oversire")])])
        let st = try data(r)
        XCTAssertEqual(st["project"], .string("CAR"))
        XCTAssertEqual(st["state"], .string("off"))
        XCTAssertEqual(r.summary, "Autopilot off · Carromator")
        on(over)
        let named = await run("autopilot.get", ["project": .string("oversire")])
        XCTAssertEqual(try data(named)["state"], .string("on"))
        XCTAssertEqual(named.summary, "Autopilot on · OverSire · 0 of 3 slots busy")
    }

    func testGetWithNoProjectAndNoMatchingFolderIsNotAllowed() async {
        let none = await run("autopilot.get")
        XCTAssertEqual(none, .notAllowed("Give --project. No project has this folder as your workspace."))
        let elsewhere = await run("autopilot.get", ["dirs": .array([.string("/no/such/folder")])])
        XCTAssertEqual(elsewhere, .notAllowed("Give --project. No project has this folder as your workspace."))
        let unknown = await run("autopilot.get", ["project": .string("NOPE")])
        XCTAssertEqual(unknown, .notAllowed("OverSire has no loaded project NOPE."))
    }

    func testPreviewWritesNothing() async throws {
        d.pilot.order = { _ in [QueueAutopilotCandidate(key: "OVERSIRE-1", hasSpec: true, why: "critical", unblocks: 2)] }
        let r = await run("autopilot.preview", ["project": .string("OVERSIRE"), "slots": .int(2)])
        let pv = try data(r)
        XCTAssertEqual(pv["slots"], .int(2))
        XCTAssertEqual(pv["order"]?.array?.first?["key"], .string("OVERSIRE-1"))
        XCTAssertEqual(r.summary, "Dry run for OverSire: 2 slots, 1 ready item now.")
        XCTAssertNil(d.pilot.setting(key), "a preview writes no record")
        let both = await run("autopilot.preview", ["project": .string("OVERSIRE"), "epic": .string("e1"), "keys": .array([.string("OVERSIRE-1")])])
        XCTAssertEqual(both, .notAllowed("Give --epic or --keys, not both."))
        let bad = await run("autopilot.preview", ["project": .string("OVERSIRE"), "keys": .array([.string("OVERSIRE-99")])])
        XCTAssertEqual(bad, .notAllowed("OverSire has no loaded item OVERSIRE-99."))
        let plans = await run("autopilot.preview", ["project": .string("OVERSIRE"), "plans": .string("later")])
        XCTAssertEqual(plans, .notAllowed("plans is auto or review."))
    }

    // MARK: On

    func testHumanTurnsOnWithNoQuestion() async throws {
        for caller in [ActionCaller.user, .cli(agent: nil), .remoteCLI(machine: "mba", agent: nil)] {
            _ = d.pilot.turnOff(over, by: .user)
            let r = await run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(true)], caller: caller)
            XCTAssertEqual(r.summary, "Autopilot of OverSire is on.", "\(caller)")
            XCTAssertEqual(try data(r)["state"], .string("on"))
            XCTAssertEqual(d.pilot.phase(key), .on)
        }
        XCTAssertTrue(shown.isEmpty, "no sheet")
        await desk.settled()
        let turned = await rows.send(.autopilotTurnedOn)
        XCTAssertEqual(turned.count, 3)
        XCTAssertTrue(turned.allSatisfy { $0.actorType == .human && $0.payload?["asked"] == nil })
    }

    func testAgentTurnOnAsksAndYesTurnsOn() async throws {
        let t = await asking()
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown[0].title, "Turn on autopilot for OverSire?")
        answer(true)
        let r = await t.value
        XCTAssertEqual(r.summary, "Autopilot of OverSire is on.")
        XCTAssertEqual(d.pilot.phase(key), .on)
        XCTAssertEqual(d.pilot.setting(key)?.by, "claude s1")
        await desk.settled()
        let turned = await rows.send(.autopilotTurnedOn)
        XCTAssertEqual(turned.count, 1)
        XCTAssertEqual(turned[0].actorType, .agent)
        XCTAssertEqual(turned[0].actor, "claude s1")
        XCTAssertEqual(turned[0].payload?["asked"], .bool(true))
        XCTAssertEqual(turned[0].payload?["confirmed"], .bool(true))
        XCTAssertEqual(EventCatalog.repo.problems(turned[0]), [])
        XCTAssertEqual(d.pilot.status(over).ask?.state, .confirmed, "the status keeps the answer")
    }

    func testAgentTurnOnNoGivesNotAllowedAndOneDeclinedRow() async throws {
        let t = await asking()
        answer(false)
        let r = await t.value
        XCTAssertEqual(r, .notAllowed("You said no in OverSire."))
        XCTAssertEqual(d.pilot.phase(key), .off)
        XCTAssertNil(d.pilot.setting(key), "no record")
        await desk.settled()
        let declined = await rows.send(.autopilotDeclined)
        XCTAssertEqual(declined.count, 1)
        XCTAssertEqual(declined[0].actorType, .human)
        XCTAssertEqual(declined[0].project, "oversire")
        XCTAssertEqual(declined[0].payload, ["project": .string("OVERSIRE"), "agent": .string("claude s1")])
        XCTAssertEqual(declined[0].summary, "Autopilot of OVERSIRE declined for claude s1")
        XCTAssertEqual(EventCatalog.repo.problems(declined[0]), [])
        XCTAssertEqual(d.pilot.status(over).ask?.state, .declined)
    }

    func testAgentTurnOnWithNoAnswerReturnsWaits() async throws {
        let t = await asking()
        timers.fireAll()
        let r = await t.value
        let st = try data(r)
        XCTAssertEqual(st["state"], .string("off"))
        XCTAssertEqual(st["ask"]?["state"], .string("waits"))
        XCTAssertEqual(st["ask"]?["agent"], .string("claude s1"))
        XCTAssertEqual(r.summary, "Autopilot of OverSire waits for your yes in OverSire.")
        XCTAssertEqual(d.pilot.phase(key), .off)
        // The question stays open. A later yes turns autopilot on.
        answer(true)
        XCTAssertEqual(d.pilot.phase(key), .on)
        XCTAssertEqual(d.pilot.status(over).ask?.state, .confirmed)
        await desk.settled()
        let turned = await rows.send(.autopilotTurnedOn)
        XCTAssertEqual(turned.count, 1)
        XCTAssertEqual(turned[0].payload?["asked"], .bool(true))
        XCTAssertEqual(turned[0].payload?["confirmed"], .bool(true))
    }

    func testAnAnswerStaysTenMinutes() async throws {
        let t = await asking()
        answer(false)
        _ = await t.value
        XCTAssertEqual(asks.current("oversire")?.state, .declined, "the key is not case-sensitive")
        XCTAssertEqual(asks.current("oversire")?.agent, "claude s1")
        clock.advance(599)
        XCTAssertEqual(asks.current("OVERSIRE")?.state, .declined)
        clock.advance(2)
        XCTAssertNil(asks.current("OVERSIRE"), "the answer goes after 10 minutes")
        XCTAssertNil(d.pilot.status(over).ask)
    }

    func testASecondAskJoinsTheFirst() async throws {
        let first = await asking()
        let second = Task { @MainActor in await self.run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(true)], caller: .remoteCLI(machine: "mba", agent: "codex s1")) }
        let joined = await Wait.until(timeout: .seconds(2)) { self.asks.callers("OVERSIRE") == 2 }
        XCTAssertTrue(joined, "the second call waits for the same sheet")
        XCTAssertEqual(shown.count, 1, "one sheet for the project")
        answer(true)
        let a = await first.value, b = await second.value
        XCTAssertEqual([a.summary, b.summary], ["Autopilot of OverSire is on.", "Autopilot of OverSire is on."])
        XCTAssertEqual(d.pilot.setting(key)?.by, "claude s1", "the first ask applies")
        await desk.settled()
        let turned = await rows.send(.autopilotTurnedOn)
        XCTAssertEqual(turned.count, 1)
        XCTAssertEqual(asks.callers("OVERSIRE"), 0)
    }

    func testLetAgentsSkipsTheQuestion() async throws {
        XCTAssertTrue(d.pilot.setAgentsMay(true, project: over, by: .user))
        let r = await run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(true), "slots": .int(2)], caller: .cli(agent: "codex"))
        XCTAssertEqual(r.summary, "Autopilot of OverSire is on.")
        XCTAssertEqual(d.pilot.phase(key), .on)
        XCTAssertEqual(AGENTS.slots(key), 2)
        XCTAssertTrue(shown.isEmpty)
        await desk.settled()
        let turned = await rows.send(.autopilotTurnedOn)
        XCTAssertEqual(turned.count, 1)
        XCTAssertEqual(turned[0].payload?["asked"], .bool(true))
        XCTAssertEqual(turned[0].payload?["confirmed"], .bool(false))
    }

    func testTheCheckBoxSetsLetAgents() async throws {
        let t = await asking()
        answer(true, letAgents: true)
        _ = await t.value
        XCTAssertEqual(d.pilot.setting(key)?.agentsMay, true)
        XCTAssertEqual(d.pilot.phase(key), .on)
        await desk.settled()
        let settings = await rows.send(.projectSettingsChanged)
        XCTAssertEqual(settings.count, 1)
        XCTAssertEqual(settings[0].payload?["fields"], .array([.string("autopilotAgents")]))
        XCTAssertEqual(settings[0].actorType, .human, "the box is your change")
        // The next ask of an agent needs no sheet.
        XCTAssertTrue(d.pilot.turnOff(over, by: .user))
        let again = await run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(true)], caller: .cli(agent: "codex"))
        XCTAssertEqual(again.summary, "Autopilot of OverSire is on.")
        XCTAssertEqual(shown.count, 1)
    }

    func testTheAssistantAsksToo() async throws {
        let t = await asking(caller: .assistant(thread: "t1"))
        XCTAssertEqual(shown[0].from, "The Assistant session in OverSire asks for it.")
        answer(false)
        let r = await t.value
        XCTAssertEqual(r, .notAllowed("You said no in OverSire."))
    }

    func testSetRefusesEpicWithKeys() async {
        let r = await run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(true), "epic": .string("e1"), "keys": .array([.string("OVERSIRE-1")])],
                          caller: .cli(agent: "claude s1"))
        XCTAssertEqual(r, .notAllowed("Give --epic or --keys, not both."))
        let unknown = await run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(true), "keys": .array([.string("OVERSIRE-99")])])
        XCTAssertEqual(unknown, .notAllowed("OverSire has no loaded item OVERSIRE-99."))
        let missing = await run("autopilot.set", ["project": .string("OVERSIRE")])
        XCTAssertEqual(missing, .notAllowed("Give on: true or false."))
        XCTAssertTrue(shown.isEmpty, "a refusal comes before the sheet")
        XCTAssertNil(d.pilot.setting(key))
    }

    func testSetRefusesAProjectInPullRequestMode() async {
        var l = PROJECTS_CFG.local("OVERSIRE")
        l.review.mode = .pr
        PROJECTS_CFG.setLocal("OVERSIRE", l)
        let r = await run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(true)], caller: .cli(agent: "claude s1"))
        XCTAssertEqual(r, .notAllowed("oversire reviews code in pull requests. Autopilot merges only on this Mac."))
        XCTAssertTrue(shown.isEmpty, "a refusal comes before the sheet")
        XCTAssertNil(d.pilot.setting(key))
    }

    func testSetTakesTheScopeAndPlans() async throws {
        let r = await run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(true), "epic": .string("OVERSIRE-1097"), "plans": .string("review")])
        XCTAssertEqual(r.summary, "Autopilot of OverSire is on.")
        let st = try data(r)
        XCTAssertEqual(st["scope"], .object(["epic": .string("OVERSIRE-1097")]))
        XCTAssertEqual(st["plans"], .string("review"))
        let off = await run("autopilot.set", ["dirs": .array([.string("/Users/fritz/Projects/oversire-workspace/cli")]), "on": .bool(false)])
        XCTAssertEqual(off.summary, "Autopilot of OverSire is off.")
        XCTAssertEqual(d.pilot.phase(key), .off)
        let again = await run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(false)])
        XCTAssertEqual(again.summary, "Autopilot of OverSire was off.")
    }

    // MARK: Pause, resume, skip

    func testOffPauseResumeNeedNoConfirm() async throws {
        on(over)
        _ = d.pilot.pause(over, until: clock.now.addingTimeInterval(3600), spec: "1h", by: .user)
        let agent = ActionCaller.cli(agent: "claude s1")
        let resumed = await run("autopilot.resume", ["project": .string("OVERSIRE")], caller: agent)
        XCTAssertEqual(resumed.summary, "Autopilot of OverSire is resumed.")
        XCTAssertEqual(try data(resumed)["state"], .string("on"))
        let paused = await run("autopilot.pause", ["project": .string("OVERSIRE"), "for": .string("4h")], caller: agent)
        XCTAssertEqual(paused.summary, "Autopilot of OverSire is paused.")
        let st = try data(paused)
        XCTAssertEqual(st["state"], .string("paused"))
        XCTAssertEqual(st["pausedBy"], .string("project"))
        XCTAssertEqual(date(st["until"]), clock.now.addingTimeInterval(4 * 3600))
        XCTAssertEqual(d.pilot.phase(key), .paused(until: clock.now.addingTimeInterval(4 * 3600), all: false))
        let got = await run("autopilot.get", ["project": .string("OVERSIRE")])
        XCTAssertEqual(got.summary, "Autopilot paused until 13:20 · OverSire")
        let off = await run("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(false)], caller: agent)
        XCTAssertEqual(off.summary, "Autopilot of OverSire is off.")
        XCTAssertEqual(d.pilot.phase(key), .off)
        let idle = await run("autopilot.resume", ["project": .string("OVERSIRE")], caller: agent)
        XCTAssertEqual(idle.summary, "Autopilot of OverSire was not paused.")
        XCTAssertTrue(shown.isEmpty, "no confirm")
        await desk.settled()
        let kinds = await rows.kinds()
        XCTAssertEqual(kinds.filter { $0 == .autopilotTurnedOn }.count, 1, "only the turn on of the test")
        XCTAssertEqual(kinds.filter { $0 == .autopilotResumed }.count, 1)
        XCTAssertEqual(kinds.filter { $0 == .autopilotPaused }.count, 2)
        XCTAssertEqual(kinds.filter { $0 == .autopilotTurnedOff }.count, 1)
        XCTAssertEqual(kinds.contains(.autopilotDeclined), false)
    }

    func testPauseRefusesWhenOffAndABadSpec() async {
        let off = await run("autopilot.pause", ["project": .string("OVERSIRE"), "for": .string("4h")])
        XCTAssertEqual(off, .notAllowed("Autopilot is off for oversire."))
        on(over)
        let bad = await run("autopilot.pause", ["project": .string("OVERSIRE"), "for": .string("soon")])
        XCTAssertEqual(bad, .notAllowed(QueueAutopilotPause.BadSpec().errorDescription ?? "?"))
        let none = await run("autopilot.pause", ["project": .string("OVERSIRE")])
        XCTAssertEqual(none, .notAllowed(QueueAutopilotPause.BadSpec().errorDescription ?? "?"))
        XCTAssertNil(d.pilot.setting(key)?.pausedUntil, "a bad spec pauses nothing")
    }

    func testSkipMarksTheItem() async throws {
        let r = await run("autopilot.skip", ["key": .string("oversire-1")], caller: .cli(agent: "codex"))
        XCTAssertEqual(r, .ok(summary: "OVERSIRE-1 is skipped until the next turn on."))
        XCTAssertEqual(d.pilot.items(key).map(\.key), ["OVERSIRE-1"])
        XCTAssertEqual(d.pilot.items(key).first?.state, .skipped)
        let unknown = await run("autopilot.skip", ["key": .string("OVERSIRE-99")])
        XCTAssertEqual(unknown, .notAllowed("OverSire has no loaded item OVERSIRE-99."))
        let missing = await run("autopilot.skip")
        XCTAssertEqual(missing, .notAllowed("Give the key of an item, for example OVERSIRE-12."))
        await desk.settled()
        let skipped = await rows.send(.autopilotItemSkipped)
        XCTAssertEqual(skipped.count, 1)
        XCTAssertEqual(skipped[0].actorType, .agent)
        XCTAssertEqual(skipped[0].actor, "codex")
    }

    // MARK: All projects

    func testAgentPausesAllWithNoConfirm() async throws {
        on(over)
        on(sling)
        let r = await run("autopilot.pauseAll", ["for": .string("4h")], caller: .cli(agent: "claude s1"))
        let o = try data(r)
        XCTAssertEqual(r.summary, "All projects are paused until Mon 13:20.")
        XCTAssertEqual(date(o["allPausedUntil"]), clock.now.addingTimeInterval(4 * 3600))
        XCTAssertEqual(o["projects"]?.array?.count, 2)
        XCTAssertEqual(d.pilot.global()?.pausedUntil, clock.now.addingTimeInterval(4 * 3600))
        XCTAssertEqual(d.pilot.global()?.spec, "4h")
        XCTAssertEqual(d.pilot.setting(key)?.mode, .on, "the switch stays on")
        XCTAssertEqual(d.pilot.setting(slingKey)?.mode, .on)
        XCTAssertEqual(d.pilot.phase(key), .paused(until: clock.now.addingTimeInterval(4 * 3600), all: true))
        XCTAssertTrue(shown.isEmpty, "no confirm")
        await desk.settled()
        let paused = await rows.send(.autopilotPausedAll)
        XCTAssertEqual(paused.count, 1)
        XCTAssertEqual(paused[0].actorType, .agent)
        XCTAssertEqual(paused[0].actor, "claude s1")
        XCTAssertEqual(paused[0].payload?["spec"], .string("4h"))
        XCTAssertEqual(EventCatalog.repo.problems(paused[0]), [])
        let resumed = await run("autopilot.resumeAll", caller: .cli(agent: "claude s1"))
        XCTAssertEqual(resumed.summary, "All projects are resumed.")
        XCTAssertEqual(d.pilot.phase(key), .on)
        XCTAssertEqual(d.pilot.phase(slingKey), .on)
        XCTAssertTrue(shown.isEmpty)
    }

    func testResumeAllWithNoPauseIsOk() async throws {
        let r = await run("autopilot.resumeAll")
        XCTAssertEqual(r.summary, "No global pause.")
        XCTAssertEqual(try data(r)["projects"], .array([]))
        await desk.settled()
        let all = await rows.kinds()
        XCTAssertFalse(all.contains(.autopilotResumedAll), "no row")
    }

    func testListGivesEachProjectAndHere() async throws {
        on(over)
        on(sling)
        let here = await run("autopilot.list", ["dirs": .array([.string("/Users/fritz/Projects/carromator/.wt/car-1/cli")])])
        let o = try data(here)
        XCTAssertEqual(o["projects"]?.array?.compactMap { $0["project"]?.string }, ["OVERSIRE", "SLING"])
        XCTAssertEqual(o["here"]?["project"], .string("CAR"))
        XCTAssertEqual(o["here"]?["state"], .string("off"))
        XCTAssertEqual(here.summary, "Autopilot on in 2 projects")
        _ = await run("autopilot.pauseAll", ["for": .string("until tomorrow")])
        let all = await run("autopilot.list", ["project": .string("SLING")])
        XCTAssertEqual(all.summary, "Autopilot on in 2 projects · all paused until Tue 09:00")
        XCTAssertEqual(try data(all)["here"]?["project"], .string("SLING"))
        XCTAssertEqual(try data(all)["here"]?["pausedBy"], .string("all"))
        let nowhere = await run("autopilot.list", ["dirs": .array([.string("/no/such/folder")])])
        XCTAssertNil(try data(nowhere)["here"], "no match is not an error")
        let none = await run("autopilot.list")
        XCTAssertNil(try data(none)["here"])
        XCTAssertEqual(none.summary, "Autopilot on in 2 projects · all paused until Tue 09:00")
    }

    func testPauseAllRefusesABadSpec() async {
        let r = await run("autopilot.pauseAll", ["for": .string("soon")])
        XCTAssertEqual(r, .notAllowed(QueueAutopilotPause.BadSpec().errorDescription ?? "?"))
        let none = await run("autopilot.pauseAll")
        XCTAssertEqual(none, .notAllowed(QueueAutopilotPause.BadSpec().errorDescription ?? "?"))
        XCTAssertNil(d.pilot.global())
        await desk.settled()
        let kinds = await rows.kinds()
        XCTAssertFalse(kinds.contains(.autopilotPausedAll), "no row")
    }
}
