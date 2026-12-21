import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The footer of the menu bar popover (OVERSIRE-1101): a line for the global state of autopilot, above the problem line.
final class FooterTests: XCTestCase {
    private func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
    private func buttons(_ v: NSView) -> [String] { ((v as? NSButton).map { [$0.title] } ?? []) + v.subviews.flatMap(buttons) }

    func testAutopilotLineAddsARow() {
        let plain = Footer(660, updated: Date())
        XCTAssertEqual(plain.frame.height, FTR_H, "no line: the height stays")
        XCTAssertEqual(buttons(plain), ["Refresh", "Ask", "Button", "Quit"], "the settings gear has the default title")

        let on = AutopilotPauseAll.Line(text: "● Autopilot on in 2 projects · 3 running", paused: false, label: "Autopilot is on in 2 projects, 3 running")
        let withLine = Footer(660, updated: Date(), autopilot: on)
        XCTAssertEqual(withLine.frame.height, FTR_H + Footer.problemH, "a line adds one row")
        XCTAssertTrue(texts(withLine).contains { $0.contains("Autopilot on in 2 projects · 3 running") }, "the line has the text")
        XCTAssertEqual(buttons(withLine), ["Pause all ▾", "Refresh", "Ask", "Button", "Quit"], "Pause all opens the pause menu")

        let paused = AutopilotPauseAll.Line(text: "‖ All paused until Mon 09:00", paused: true, label: "All projects are paused until Mon 09:00")
        let both = Footer(660, updated: Date(), problems: [Problem(key: "k", area: .sync, job: "HTTP", host: nil, subject: nil, message: "timeout", count: 1,
                                                                   first: Date(), last: Date())], autopilot: paused)
        XCTAssertEqual(both.frame.height, FTR_H + 2 * Footer.problemH, "the line sits above the problem line")
        XCTAssertTrue(texts(both).contains { $0.contains("All paused until Mon 09:00") })
        XCTAssertEqual(buttons(both).filter { $0 == "Resume all" }, ["Resume all"], "Resume all ends the global pause")
        let line = both.descendant { ($0 as? NSTextField)?.accessibilityLabel() == "All projects are paused until Mon 09:00" }?.superview
        XCTAssertEqual(line?.frame.minY, FTR_H + Footer.problemH, "the autopilot line is above the problem line")
    }
}
