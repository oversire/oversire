import XCTest
@testable import OverSireApp

final class GlanceTabsTests: XCTestCase {
    func testLimitsIsTheLastTabWhenItShows() {
        XCTAssertEqual(GlanceVC.tabs(showLimits: true), [.now, .runs, .work, .limits])
        XCTAssertEqual(GlanceVC.tabs(showLimits: false), [.now, .runs, .work])
        XCTAssertEqual(GlanceVC.Tab.limits.title, "Limits")
    }

    func testAHiddenLimitsTabFallsBackToNow() {
        XCTAssertEqual(GlanceVC.shown(.limits, showLimits: false), .now)
        XCTAssertEqual(GlanceVC.shown(.limits, showLimits: true), .limits)
        XCTAssertEqual(GlanceVC.shown(.work, showLimits: false), .work)
    }
}
