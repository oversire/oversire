import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// An app with two projects that can turn autopilot on: an Orca workspace, the default runbooks and a fake runtime.
/// The pilot writes no timer and reads no daemon. Use it on the main thread.
@MainActor
final class AutopilotTestRig {
    private actor Rows: EventOutlet {
        var all: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { all += drafts }
        func link(_ links: [ItemLink]) async {}
    }

    let d = TestAppData()
    private let saved = PROJECTS_CFG
    private let savedAgents = AGENTS
    let over: ProjectSummary
    let sling: ProjectSummary
    var key: String { over.ref.storeKey }
    var slingKey: String { sling.ref.storeKey }
    /// UTC, so that the texts of the end times are the same on each Mac.
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// Sunday 20 December 2026, 18:00 UTC. "Until Monday 09:00" is 15 hours later.
    var sunday: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 18))! }

    init() {
        PROJECTS_CFG = ProjectsConfig()
        AGENTS.slots = [:]
        d.agentIndex.runtime = { FakeRuntime() }
        let desk = EventDesk(outlet: Rows())
        desk.machine = { "mbp" }
        desk.email = { "fritz@example.com" }
        d.projectStore.events = desk
        over = Self.seed("OVERSIRE", id: "p1", title: "OverSire", in: d)
        sling = Self.seed("SLING", id: "p2", title: "Sling", in: d)
        // The actions find the project in the tracked projects, as the app does.
        d.projectStore.hold = true
        d.projectStore.track([over, sling], live: [])
        PROJECTS_CFG.setOrcaRoot(over, "/Users/fritz/Projects/oversire-workspace")
        PROJECTS_CFG.setOrcaRoot(sling, "/Users/fritz/Projects/sling-workspace")
        d.pilot.after = { _, _, _ in }
        d.pilot.order = { _ in [] }
        d.pilot.limits = { [] }
        d.pilot.rows = { _ in [] }
        d.pilot.calendar = calendar
    }

    func end() {
        PROJECTS_CFG = saved
        AGENTS = savedAgents
    }

    /// A project with the items `<ID>-1` to `<ID>-3`, all Todo.
    private static func seed(_ identifier: String, id: String, title: String, in d: TestAppData) -> ProjectSummary {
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

    /// A pilot on the same store with a fixed clock, for the pure texts.
    func pilot(at now: Date) -> QueuePilot {
        let p = QueuePilot(writes: d.writes, store: d.projectStore, queue: d.queue, reviews: d.reviews, agents: d.agentIndex, events: d.projectStore.events, now: { now })
        p.calendar = calendar
        return p
    }

    /// The switch of the project, on since `t`.
    func record(_ p: ProjectSummary, mode: QueueAutopilot.Mode = .on, pausedUntil: Date? = nil, at t: Date) -> QueueAutopilot {
        QueueAutopilot(project: p.ref.storeKey, identifier: p.identifier, mode: mode, pausedUntil: pausedUntil, since: t, by: "human", updatedAt: t)
    }

    /// An item that autopilot took.
    func item(_ key: String, _ p: ProjectSummary, state: QueueAutopilotItem.State, step: QueueAutopilotStep = .ship, stop: QueueAutopilotStop? = nil,
              note: String? = nil, at t: Date) -> QueueAutopilotItem {
        QueueAutopilotItem(key: key, project: p.ref.storeKey, step: step, state: state, stop: stop, note: note, startedAt: t.addingTimeInterval(-3600), updatedAt: t)
    }
}

/// The Autopilot control of the header of a project (OVERSIRE-1101): its texts, its menu and the actions it runs.
@MainActor
final class AutopilotSwitchTests: XCTestCase {
    private var r: AutopilotTestRig!

    override func setUp() async throws { r = AutopilotTestRig() }
    override func tearDown() async throws { r.end() }

    /// Friday 18 December 2026, 15:45 UTC.
    private var now: Date { r.calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 15, minute: 45))! }
    private func at(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        r.calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testStateText() {
        let cal = r.calendar
        XCTAssertEqual(AutopilotSwitch.stateText(.on, slots: 2, now: now, calendar: cal), "● on · 2 slots")
        XCTAssertEqual(AutopilotSwitch.stateText(.on, slots: 1, now: now, calendar: cal), "● on · 1 slot")
        XCTAssertEqual(AutopilotSwitch.stateText(.paused(until: at(18, 16, 45), all: false), slots: 2, now: now, calendar: cal), "‖ paused · until 16:45")
        XCTAssertEqual(AutopilotSwitch.stateText(.paused(until: at(21, 9, 0), all: false), slots: 2, now: now, calendar: cal), "‖ paused · until Mon 09:00")
        XCTAssertEqual(AutopilotSwitch.stateText(.paused(until: at(21, 9, 0), all: true), slots: 2, now: now, calendar: cal), "‖ all paused · until Mon 09:00")
        XCTAssertEqual(AutopilotSwitch.stateText(.off, slots: 2, now: now, calendar: cal), "off")
        // The one format of the end times: the clock today, the day of the week in the next 6 days, then the date.
        XCTAssertEqual(AutopilotSwitch.timeText(at(18, 23, 5), now: now, calendar: cal), "23:05")
        XCTAssertEqual(AutopilotSwitch.timeText(at(24, 9, 0), now: now, calendar: cal), "Thu 09:00")
        XCTAssertEqual(AutopilotSwitch.timeText(at(25, 9, 0), now: now, calendar: cal), "Fri 25 Dec 09:00")
    }

    func testMenuTimes() {
        let rows = AutopilotSwitch.menuTimes(now: now, calendar: r.calendar)
        XCTAssertEqual(rows.map(\.spec), ["1h", "4h", "until tomorrow", "1d", "until mon"])
        XCTAssertEqual(rows.map(\.time), ["16:45", "19:45", "Sat 09:00", "Sat 15:45", "Mon 09:00"])
        XCTAssertEqual(rows.map(\.title), QueueAutopilotPause.menu.map(\.title))
    }

    func testSwitchCallsTheActions() throws {
        let p = r.over
        var calls: [String] = []
        let sw = AutopilotSwitch(project: p, phase: .off, slots: 2, now: now, set: { calls.append("set \($0)") }, pause: { calls.append("pause \($0)") },
                                 resume: { calls.append("resume") }, resumeAll: { calls.append("resumeAll") })
        XCTAssertEqual(sw.switchControl.accessibilityLabel(), "Autopilot for OverSire")
        XCTAssertEqual(sw.switchControl.state, .off)
        XCTAssertNil(sw.pauseButton, "off: no pause menu")
        XCTAssertNil(sw.resumeButton, "off: no resume")
        sw.switchControl.performClick(nil)
        XCTAssertEqual(calls, ["set true"], "a click on the switch turns autopilot on")

        let on = AutopilotSwitch(project: p, phase: .on, slots: 2, now: now, set: { _ in }, pause: { calls.append("pause \($0)") }, resume: {}, resumeAll: {})
        XCTAssertEqual(on.switchControl.state, .on)
        let menu = try XCTUnwrap(on.pauseButton).prepare()
        XCTAssertEqual(menu.items.map { $0.representedObject as? String }, ["1h", "4h", "until tomorrow", "1d", "until mon", nil, nil, nil],
                       "five times, then the separator and the two lines of the note")
        // As clicks on the menu items. The selector goes to each item itself.
        for item in menu.items where item.representedObject != nil { _ = item.target?.perform(item.action, with: item) }
        XCTAssertEqual(Array(calls.suffix(5)), ["pause 1h", "pause 4h", "pause until tomorrow", "pause 1d", "pause until mon"], "a menu item calls pause with its spec")
        XCTAssertEqual(menu.items.suffix(2).map(\.title), ["No new item starts. Running steps finish.", "Autopilot comes back at the time."])
        XCTAssertTrue(menu.items.suffix(2).allSatisfy { !$0.isEnabled }, "the note is disabled: it is no choice")

        let paused = AutopilotSwitch(project: p, phase: .paused(until: at(18, 16, 45), all: false), slots: 2, now: now, set: { _ in }, pause: { _ in },
                                     resume: { calls.append("resume") }, resumeAll: {})
        XCTAssertEqual(paused.resumeButton?.title, "Resume")
        XCTAssertNil(paused.pauseButton, "a pause holds: no pause menu")
        paused.resumeButton?.onClick?()
        XCTAssertEqual(calls.last, "resume", "Resume calls resume")

        let all = AutopilotSwitch(project: p, phase: .paused(until: at(21, 9, 0), all: true), slots: 2, now: now, set: { _ in }, pause: { _ in },
                                  resume: {}, resumeAll: { calls.append("resumeAll") })
        XCTAssertEqual(all.resumeButton?.title, "Resume all")
        XCTAssertEqual(all.switchControl.state, .on, "the switch stays on during the global pause")
        all.resumeButton?.onClick?()
        XCTAssertEqual(calls.last, "resumeAll", "Resume all calls resumeAll")
    }

    /// The controls of the app run the actions. `autopilot.set` is outward: it runs at once because the click is asked,
    /// so no confirm shows. A window is given, so a confirm would be a sheet that nobody answers.
    func testControlsRunTheActions() async throws {
        let d = r.d, p = r.over, key = r.key
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let off = AutopilotSwitch.controls(d, p, window: { win })
        XCTAssertEqual(off.switchControl.state, .off)
        off.switchControl.performClick(nil)
        let turnedOn = await Wait.until(timeout: .seconds(2)) { d.pilot.phase(key) == .on }
        XCTAssertTrue(turnedOn, "the switch runs autopilot.set with on: true, and no confirm shows")
        XCTAssertEqual(d.pilot.setting(key)?.by, "human", "the event row names the user")

        let on = AutopilotSwitch.controls(d, p, window: { win })
        XCTAssertEqual(on.switchControl.state, .on, "the switch shows the state of the record")
        let item = try XCTUnwrap(on.pauseButton?.prepare().items.first { $0.representedObject as? String == "1d" })
        _ = item.target?.perform(item.action, with: item)
        let paused = await Wait.until(timeout: .seconds(2)) { d.pilot.phase(key) != .on }
        XCTAssertTrue(paused, "a menu item runs autopilot.pause with its spec")
        XCTAssertEqual(d.pilot.setting(key)?.pausedUntil?.timeIntervalSinceNow ?? 0, 86_400, accuracy: 5, "the pause of 1 day")

        let pausedSwitch = AutopilotSwitch.controls(d, p, window: { win })
        XCTAssertEqual(pausedSwitch.resumeButton?.title, "Resume")
        pausedSwitch.resumeButton?.onClick?()
        let back = await Wait.until(timeout: .seconds(2)) { d.pilot.phase(key) == .on }
        XCTAssertTrue(back, "Resume runs autopilot.resume")
    }
}
