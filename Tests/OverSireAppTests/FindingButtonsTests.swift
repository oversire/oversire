import Cocoa
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class FindingButtonsTests: XCTestCase {
    private func buttons(_ v: NSView) -> [NSButton] {
        v.subviews.flatMap { s -> [NSButton] in (s as? NSButton).map { [$0] } ?? buttons(s) }
    }

    private func titles(_ v: NSView) -> [String] { buttons(v).map(\.title) }

    func testNewFindingShowsFixButtons() throws {
        let row = FindingButtons.row(try sampleFinding("f1"), run: nil) { _ in }
        XCTAssertEqual(titles(row), ["Fix in a session", "Ask the assistant", "Make item only", "Copy prompt", "Ignore…"])
        let fix = try XCTUnwrap(buttons(row).first)
        XCTAssertEqual(fix.keyEquivalent, "\r")
        XCTAssertEqual(fix.keyEquivalentModifierMask, [.command])
    }

    func testMapChangeShowsOpenTestMap() throws {
        var f = try sampleFinding("f1")
        f.fix = .mapChange
        var got: [FindingButtons.Action] = []
        let row = FindingButtons.row(f, run: nil) { got.append($0) }
        XCTAssertEqual(titles(row).first, "Open the test map")
        buttons(row).first?.performClick(nil)
        XCTAssertEqual(got, [.openMap])
    }

    func testInProgressShowsLinksNotFix() throws {
        var f = try sampleFinding("f1", state: .inProgress)
        f.item = "TREBI-88"
        f.pr = "https://github.com/trebi-ai/trebi/pull/9"
        let t = titles(FindingButtons.row(f, run: nil) { _ in })
        XCTAssertEqual(t, ["Open item", "Ask the assistant"])
        XCTAssertFalse(t.contains("Fix in a session"))
        XCTAssertEqual(FindingButtons.progress(f, run: nil), "TREBI-88")
    }
}

@MainActor
final class IgnoreFindingSheetTests: XCTestCase {
    func testIgnoreDisabledWithoutReason() throws {
        var got: [(String, Int?)] = []
        let s = IgnoreFindingSheet(try sampleFinding("f1")) { got.append(($0, $1)) }
        _ = s.view
        XCTAssertFalse(s.ignoreButton.isEnabled)
        s.confirm()
        XCTAssertTrue(got.isEmpty)
        s.reason.stringValue = "  The release must run long. "
        s.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertTrue(s.ignoreButton.isEnabled)
        s.period.selectItem(at: 1)
        s.confirm()
        XCTAssertEqual(got.first?.0, "The release must run long.")
        XCTAssertEqual(got.count, 1)
        XCTAssertNil(got.first?.1, "Always")
    }
}
