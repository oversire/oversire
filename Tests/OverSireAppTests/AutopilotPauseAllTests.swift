import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The global control of autopilot (OVERSIRE-1101): the line of the Work page header and of the popover, and its actions.
@MainActor
final class AutopilotPauseAllTests: XCTestCase {
    private var r: AutopilotTestRig!

    override func setUp() async throws { r = AutopilotTestRig() }
    override func tearDown() async throws { r.end() }

    func testLine() {
        let now = r.sunday, cal = r.calendar, pilot = r.pilot(at: now)
        func line() -> AutopilotPauseAll.Line? { AutopilotPauseAll.line(pilot, now: now, calendar: cal) }
        XCTAssertNil(line(), "no project is on and no global pause holds")

        pilot.seed(records: [r.record(r.over, at: now), r.record(r.sling, at: now)],
                   items: [r.item("OVERSIRE-1", r.over, state: .running, at: now), r.item("OVERSIRE-2", r.over, state: .running, at: now),
                           r.item("OVERSIRE-3", r.over, state: .stopped, stop: .decision, at: now), r.item("SLING-1", r.sling, state: .running, at: now)])
        XCTAssertEqual(line()?.text, "● Autopilot on in 2 projects · 3 running", "the stopped item takes no slot")
        XCTAssertEqual(line()?.paused, false)
        XCTAssertEqual(line()?.label, "Autopilot is on in 2 projects, 3 running")

        let until = r.calendar.date(byAdding: .hour, value: 15, to: now)!
        let global = QueueAutopilotGlobal(pausedUntil: until, spec: "until mon", by: "human", updatedAt: now)
        pilot.seed(records: [r.record(r.over, at: now), r.record(r.sling, at: now)], items: [], global: global)
        XCTAssertEqual(line()?.text, "‖ All paused until Mon 09:00", "the global pause wins over the switches")
        XCTAssertEqual(line()?.paused, true)
        XCTAssertEqual(line()?.label, "All projects are paused until Mon 09:00")

        pilot.seed(records: [], items: [], global: global)
        XCTAssertEqual(line()?.text, "‖ All paused until Mon 09:00", "a global pause with no project on gives the paused line")

        let after = r.pilot(at: until.addingTimeInterval(60))
        after.seed(records: [], items: [], global: global)
        XCTAssertNil(AutopilotPauseAll.line(after, now: until.addingTimeInterval(60), calendar: cal), "the pause ended: no line")
    }

    func testControlCallsTheActions() async throws {
        let d = r.d, key = r.key
        XCTAssertNil(AutopilotPauseAll.control(d), "no project is on: no control")
        d.actions.click("autopilot.set", ["project": .string("OVERSIRE"), "on": .bool(true)], in: nil, asked: true)
        let on = await Wait.until(timeout: .seconds(2)) { d.pilot.phase(key) == .on }
        XCTAssertTrue(on)

        let pauseAll = try XCTUnwrap(AutopilotPauseAll.control(d) as? PauseMenuButton, "one project is on: Pause all")
        XCTAssertEqual(pauseAll.title, "Pause all ▾")
        XCTAssertEqual(pauseAll.accessibilityLabel(), "Pause all")
        let item = try XCTUnwrap(pauseAll.prepare().items.first { $0.representedObject as? String == "4h" })
        // As a click on the menu item. The selector goes to the item itself.
        _ = item.target?.perform(item.action, with: item)
        let paused = await Wait.until(timeout: .seconds(2)) { d.pilot.global()?.pausedUntil(at: Date()) != nil }
        XCTAssertTrue(paused, "a menu item runs autopilot.pauseAll with its spec")
        XCTAssertEqual(d.pilot.global()?.spec, "4h")
        XCTAssertEqual(d.pilot.setting(key)?.mode, .on, "the switch of the project stays on")
        XCTAssertEqual(AutopilotPauseAll.line(d.pilot, now: Date(), calendar: d.pilot.calendar)?.paused, true)

        let row = try XCTUnwrap(AutopilotPauseAll.control(d) as? NSStackView, "the global pause holds: the line and Resume all")
        let until = try XCTUnwrap(d.pilot.global()?.pausedUntil)
        XCTAssertEqual(row.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }, ["‖ All paused until \(AutopilotSwitch.timeText(until, now: Date(), calendar: d.pilot.calendar))"])
        let resumeAll = try XCTUnwrap(row.arrangedSubviews.first { ($0 as? NSButton)?.title == "Resume all" } as? ActionButton)
        resumeAll.onClick?()
        let back = await Wait.until(timeout: .seconds(2)) { d.pilot.global()?.pausedUntil(at: Date()) == nil }
        XCTAssertTrue(back, "Resume all runs autopilot.resumeAll")
        XCTAssertEqual(d.pilot.phase(key), .on, "the switch still stands")
    }
}
