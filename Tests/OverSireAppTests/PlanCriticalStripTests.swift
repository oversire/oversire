import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class PlanCriticalStripTests: XCTestCase {
    override class func setUp() {
        _ = NSApplication.shared
        super.setUp()
    }

    /// The demo schedule: the keys of one start day sit side by side, then "→" joins the next start day.
    func testStripTextAndKeyOrder() {
        let plan = PlanMapSample.shared.plan
        let path = plan.schedule.criticalPath(in: plan.graph)
        XCTAssertEqual(path, [[431, 440], [432], [435], [436]].map { $0.map(PlanMapSample.key) })
        let strip = PlanCriticalStrip(path: path, days: plan.schedule.end, end: plan.endText(plan.schedule.end) ?? "", onPick: { _ in })
        XCTAssertEqual(strip.text, "◆ Critical path · 10 days · ends \(plan.date(9))")
        XCTAssertEqual(strip.keys, [431, 440, 432, 435, 436].map(PlanMapSample.key), "the buttons in group order")
        let row = strip.descendant { $0 is Wrap } as? Wrap
        let chips = row?.subviews.compactMap { $0 as? Chiplet } ?? []
        XCTAssertEqual(chips.map { $0.accessibilityLabel() ?? "" }, strip.keys)
        XCTAssertEqual(row?.subviews.filter { ($0 as? NSTextField)?.stringValue == "→" }.count, 3, "one arrow between two start days")
        XCTAssertEqual(strip.accessibilityLabel(), "Critical path, 10 days, ends \(plan.date(9))")
        for c in chips {
            XCTAssertEqual(c.accessibilityRole(), .button)
            XCTAssertTrue(c.acceptsFirstResponder, "Tab reaches each key of the chain")
        }
    }

    func testClickPicksTheKey() {
        var picked: [String] = []
        let strip = PlanCriticalStrip(path: [["OVERSIRE-431", "OVERSIRE-440"], ["OVERSIRE-432"], ["OVERSIRE-435"]], days: 10, end: "Nov 27") { picked.append($0) }
        XCTAssertTrue(strip.press("OVERSIRE-435"))
        XCTAssertEqual(picked, ["OVERSIRE-435"])
        XCTAssertTrue(strip.press("OVERSIRE-440"))
        XCTAssertEqual(picked, ["OVERSIRE-435", "OVERSIRE-440"])
        XCTAssertFalse(strip.press("OVERSIRE-999"), "a key that is not on the path does nothing")
        XCTAssertEqual(picked.count, 2)
        // The chip of each selected key tells it also to VoiceOver.
        strip.selected = ["OVERSIRE-432", "OVERSIRE-440"]
        let chip = strip.descendant { ($0 as? Chiplet)?.accessibilityLabel() == "OVERSIRE-432" } as? Chiplet
        XCTAssertEqual(chip?.accessibilityValue() as? String, "selected")
        let other = strip.descendant { ($0 as? Chiplet)?.accessibilityLabel() == "OVERSIRE-435" } as? Chiplet
        XCTAssertNil(other?.accessibilityValue() as? String, "a key that is not selected has no value")
        strip.selected = []
        XCTAssertNil(chip?.accessibilityValue() as? String)
    }

    func testOneDayAndNoArrow() {
        let strip = PlanCriticalStrip(path: [["OVERSIRE-431"]], days: 1, end: "Nov 18") { _ in }
        XCTAssertEqual(strip.text, "◆ Critical path · 1 day · ends Nov 18")
        XCTAssertEqual(strip.keys, ["OVERSIRE-431"])
        XCTAssertEqual(strip.subviews.first?.subviews.filter { ($0 as? NSTextField)?.stringValue == "→" }.count, 0)
    }
}
