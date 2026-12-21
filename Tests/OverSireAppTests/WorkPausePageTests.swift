import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The header of Work › Items (OVERSIRE-1101): "Pause all ▾" in place of the old "Auto start" chip.
@MainActor
final class WorkPausePageTests: XCTestCase {
    private func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
    private func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
    /// The titles of the global autopilot control, and the label of the old chip.
    private func controls(_ v: NSView) -> [String] {
        let titled = buttons(v).map(\.title).filter { ["Pause all ▾", "Resume all", "Auto start"].contains($0) }
        let chip = v.descendant { $0.accessibilityLabel() == "Auto start" } == nil ? [] : ["Auto start"]
        return titled + chip
    }

    func testHeaderHasPauseAllAndNoAutoStart() throws {
        let r = AutopilotTestRig()
        defer { r.end() }
        let d = r.d
        let page = WorkPage(.work(.items), data: d, router: Router())
        func header() throws -> (hash: Int, view: NSView) {
            let row = try XCTUnwrap(page.sections()?.first?.rows.first { $0.id == "header" })
            return (row.hash, row.make())
        }

        let none = try header()
        XCTAssertEqual(controls(none.view), [], "no project is on and no pause holds: no control")

        let now = Date()
        d.pilot.seed(records: [r.record(r.over, at: now)], items: [r.item("OVERSIRE-1", r.over, state: .running, at: now)])
        let on = try header()
        XCTAssertNotEqual(on.hash, none.hash, "the header builds again when autopilot comes on")
        XCTAssertEqual(controls(on.view), ["Pause all ▾"], "Pause all when one project is on")
        XCTAssertEqual(buttons(on.view).first { $0.title == "Pause all ▾" }?.toolTip, "● Autopilot on in 1 project · 1 running")

        d.pilot.seed(records: [r.record(r.over, at: now)], items: [],
                     global: QueueAutopilotGlobal(pausedUntil: now.addingTimeInterval(3600), spec: "1h", by: "human", updatedAt: now))
        let paused = try header()
        XCTAssertNotEqual(paused.hash, on.hash, "the header builds again when the global pause comes")
        XCTAssertEqual(controls(paused.view), ["Resume all"], "Resume all during the global pause")
        XCTAssertTrue(texts(paused.view).contains { $0.hasPrefix("‖ All paused until") }, "the line of the global pause: \(texts(paused.view))")
    }
}
