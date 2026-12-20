import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class MenuIconLimitTests: XCTestCase {
    private func state(_ mark: AgentLimitLevel?, _ text: String? = nil) -> MenuIconState {
        MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, limitMark: mark, limitText: text, now: LimitsFixture.t0)
    }

    func testHighAddsTheTextToTheLabel() {
        XCTAssertTrue(state(.high, "Codex week high").label.hasSuffix(" · Codex week high"))
        XCTAssertFalse(state(nil).label.contains("·"))
    }

    func testStalledVerifyRunsAddTheCountAndTheDot() {
        let one = MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, verifyStalls: 1, now: LimitsFixture.t0)
        XCTAssertTrue(one.label.hasSuffix(" · 1 test stalled"))
        XCTAssertTrue(one.dot)
        let two = MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, verifyStalls: 2, now: LimitsFixture.t0)
        XCTAssertTrue(two.label.hasSuffix(" · 2 tests stalled"))
        XCTAssertNotEqual(one, two)
    }

    func testTheMarkChangesTheState() {
        XCTAssertNotEqual(state(.high), state(nil))
        XCTAssertNotEqual(state(.high), state(.reached))
        XCTAssertEqual(state(.high), state(.high))
    }

    func testHighAndReachedDrawDifferentIcons() {
        let base = loadGHIcon()
        func tiff(_ l: AgentLimitLevel?) -> Data? { statusBadgedIcon(base, color: C_SUCCESS, badge: "checkmark", limit: l).tiffRepresentation }
        let none = tiff(nil), high = tiff(.high), reached = tiff(.reached)
        XCTAssertNotNil(none)
        XCTAssertNotEqual(high, none)
        XCTAssertNotEqual(reached, none)
        XCTAssertNotEqual(high, reached)
        XCTAssertEqual(tiff(.warn), none)
    }

    func testLimitedWithoutPlanShowsTheDot() {
        let k = MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, limitedAgents: 1, now: LimitsFixture.t0)
        XCTAssertTrue(k.dot)
        XCTAssertTrue(k.label.hasSuffix(" · 1 session limited"), k.label)
        let two = MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, limitedAgents: 2, now: LimitsFixture.t0)
        XCTAssertTrue(two.label.hasSuffix(" · 2 sessions limited"), two.label)
    }

    func testPlannedLimitHasNoDot() {
        let k = MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, limitedAgents: 0, now: LimitsFixture.t0)
        XCTAssertFalse(k.dot)
        XCTAssertFalse(k.label.contains("limited"))
    }
}
