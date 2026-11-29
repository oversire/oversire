import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class TrailViewTests: XCTestCase {
    func testSeparatorsAreNotAccessible() {
        let trail = TrailView([Chiplet("ENG", onClick: {}), Chiplet("Epics", onClick: {}), Chiplet.copying("bec97f", label: "Copy epic ID bec97f", tip: "Copy")])
        let seps = trail.arrangedSubviews.compactMap { $0 as? NSTextField }.filter { $0.stringValue == "›" }
        XCTAssertEqual(seps.count, 2)
        for s in seps { XCTAssertFalse(s.isAccessibilityElement()) }
        XCTAssertEqual(trail.accessibilityRole(), .group)
        XCTAssertEqual(trail.accessibilityLabel(), "Breadcrumb")
    }

    func testPartsTakeKeyFocus() {
        let copy = Chiplet.copying("bec97f", label: "Copy epic ID bec97f", tip: "Copy")
        let trail = TrailView([Chiplet("ENG", onClick: {}), copy])
        for chip in trail.arrangedSubviews.compactMap({ $0 as? Chiplet }) { XCTAssertTrue(chip.acceptsFirstResponder) }
        XCTAssertEqual(copy.accessibilityRole(), .button)
        XCTAssertEqual(copy.accessibilityLabel(), "Copy epic ID bec97f")
    }

    private func epicPage(_ id: String) -> EpicPage {
        let data = TestAppData()
        var snap = EpicFixture.snap()
        snap.epics = snap.epics?.map { e in
            guard e.title == "Review desk" else { return e }
            return Epic(id: EpicID(rawValue: id), title: e.title, state: e.state, url: e.url, project: e.project)
        }
        data.projectStore.seed(snap)
        let p = EpicPage(.epic("ENG", id, .overview), data: data, router: Router())
        _ = p.view
        return p
    }

    func testEpicPageTitleBar() {
        let p = epicPage("4dc93800-c1e5-4c38-9cb2-49b367bec97f")
        let bar = p.titleBar
        XCTAssertEqual(bar?.title, "Epic bec97f")
        XCTAssertEqual(bar?.subtitle, "ENG › Epics")
    }

    func testMissingEpicKeepsTheRouteTitle() {
        let data = TestAppData()
        let p = EpicPage(.epic("ENG", "nope", .overview), data: data, router: Router())
        _ = p.view
        XCTAssertNil(p.titleBar)
    }

    func testEpicPageCopiesShortIDOnCopy() {
        let p = epicPage("4dc93800-c1e5-4c38-9cb2-49b367bec97f")
        NSPasteboard.general.clearContents()
        p.copy(nil)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "bec97f")
    }

    func testTitleBarHookRunsAfterBuild() {
        let p = epicPage("4dc93800-c1e5-4c38-9cb2-49b367bec97f")
        var calls = 0
        p.titleBarChanged = { calls += 1 }
        p.reload()
        XCTAssertEqual(calls, 1)
    }
}
