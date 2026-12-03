import AppKit
import XCTest
import OverSireCore
@testable import OverSireApp

final class StuckRunsTests: XCTestCase {
    /// 15 h after the queue time of #134.
    private let now = parseISO("2026-12-03T08:10:00Z")!
    private let repo = "trebi-ai/trebi-ui"

    private func run(_ number: Int, _ status: String, created: String, updated: String? = nil, conclusion: String? = nil) -> Run {
        Run(id: "\(number)id", name: "release", displayTitle: "t", status: status, conclusion: conclusion, headBranch: "main", headSha: "4be1d07a2c19",
            event: "push", url: "https://github.com/\(repo)/actions/runs/\(number)", updatedAt: updated ?? created, createdAt: created, startedAt: nil,
            number: number, workflowName: "release", actorLogin: "a", attempt: 1)
    }

    private var repro: [(String, [Run])] {
        [(repo, [run(136, "completed", created: "2026-12-02T17:17:00Z", updated: "2026-12-02T17:24:00Z", conclusion: "success"),
                 run(135, "queued", created: "2026-12-02T17:13:00Z"), run(134, "queued", created: "2026-12-02T16:58:00Z")])]
    }

    func testHasActiveSkipsStuckRuns() {
        XCTAssertFalse(hasActive(repro, now: now))
        let live = Run(id: "7", name: "ci", displayTitle: "t", status: "in_progress", conclusion: nil, headBranch: "main", headSha: "s", event: "push",
                       url: "u/7", updatedAt: "", createdAt: "", startedAt: nil, number: 7, workflowName: "ci", actorLogin: nil)
        XCTAssertTrue(hasActive([(repo, repro[0].1 + [live])], now: now))
    }

    func testOverallStatusIgnoresStuck() {
        let s = overallStatus(repro, now: now)
        XCTAssertEqual(s.color, C_SUCCESS)
        XCTAssertEqual(s.label, "All runs passing")
    }

    func testMenuIconStuck() {
        let k = MenuIconState(runs: repro, waitingAgents: 0, unread: 0, unreadDot: false, now: now)
        XCTAssertFalse(k.active)
        XCTAssertTrue(k.dot)
        XCTAssertEqual(k.stuck, 2)
        XCTAssertEqual(k.label, "All runs passing · 2 runs stuck")
        let one = MenuIconState(runs: [(repo, [repro[0].1[2]])], waitingAgents: 0, unread: 0, unreadDot: false, now: now)
        XCTAssertTrue(one.label.contains("1 run stuck"))
        XCTAssertFalse(MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, now: now).dot)
    }

    func testMenuIconVerifyWaitsLabel() {
        XCTAssertEqual(MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, verifyWaits: 1, now: now).label,
                       "No runs · 1 test waits > 2 min")
        XCTAssertTrue(MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, verifyWaits: 3, now: now).label
            .hasSuffix(" · 3 tests wait > 2 min"))
        XCTAssertEqual(MenuIconState(runs: [], waitingAgents: 0, unread: 0, unreadDot: false, now: now).verifyWaits, 0)
        let plain = statusBadgedIcon(NSImage(size: NSSize(width: 18, height: 18)), color: C_SUCCESS, badge: nil).tiffRepresentation
        XCTAssertNotEqual(statusBadgedIcon(NSImage(size: NSSize(width: 18, height: 18)), color: C_SUCCESS, badge: nil, wait: true).tiffRepresentation, plain, "the wait mark draws")
    }

    func testStuckRunsSkipsIgnored() {
        XCTAssertEqual(stuckRuns(repro, now: now, ignored: { _ in false }).count, 2)
        XCTAssertTrue(stuckRuns(repro, now: now, ignored: { _ in true }).isEmpty)
    }

    func testIgnoreKeyOfStuckRun() {
        let queued = run(134, "queued", created: "2026-12-02T16:58:00Z")
        XCTAssertTrue(IgnoredFailures.key(queued).hasSuffix("#stuck"))
        let failed = run(134, "completed", created: "2026-12-02T16:58:00Z", conclusion: "failure")
        XCTAssertEqual(IgnoredFailures.key(failed), "\(failed.url)#1")
    }

    func testStuckRankIsNotActive() {
        let r = run(1, "queued", created: "2026-12-03T06:00:00Z")
        XCTAssertTrue(r.queuedTooLong(now: now))
        XCTAssertTrue(r.queuedTooLong())
        XCTAssertFalse(r.activityRank.active)
        XCTAssertEqual(r.lastActivity, r.startDate)
        let fresh = run(2, "queued", created: isoFmt.string(from: Date().addingTimeInterval(-60)))
        XCTAssertTrue(fresh.activityRank.active)
    }

    func testSortedByRecentDoesNotLiftStuckRepo() {
        let stuck = (repo, [run(134, "queued", created: "2026-12-02T16:58:00Z")])
        let recent = ("o/other", [Run(id: "9", name: "ci", displayTitle: "t", status: "completed", conclusion: "success", headBranch: "main", headSha: "s",
                                       event: "push", url: "u/9", updatedAt: "2026-12-03T07:00:00Z", createdAt: "2026-12-03T06:50:00Z", startedAt: nil,
                                       number: 9, workflowName: "ci", actorLogin: nil)])
        XCTAssertEqual(sortedByRecent([stuck, recent]).map(\.0), ["o/other", repo])
    }

    func testActiveRunsSkipsStuck() {
        XCTAssertTrue(activeRuns(repro, now: now).isEmpty)
        let queued = run(140, "queued", created: "2026-12-03T08:00:00Z")
        XCTAssertEqual(activeRuns([(repo, [queued])], now: now).map(\.run.number), [140])
    }

    func testQueuedText() {
        XCTAssertEqual(queuedText(59 * 60), "queued 59 min")
        XCTAssertEqual(queuedText(15 * 3600), "queued 15 h")
        XCTAssertEqual(queuedText(50 * 3600), "queued 2 d")
    }

    func testStuckLines() {
        let s = stuckRuns(repro, now: now, ignored: { _ in false })[0].stuck
        let lines = GlanceVC.stuckLines(repo: repo, s, now: now)
        XCTAssertEqual(lines.title, "release #134")
        XCTAssertEqual(lines.subtitle, "trebi-ai/trebi-ui · main · queued 15 h")
        let end = clockFmt.string(from: parseISO("2026-12-02T17:24:00Z")!)
        let when = Calendar.current.isDate(parseISO("2026-12-02T17:24:00Z")!, inSameDayAs: now) ? end : timestampFmt.string(from: parseISO("2026-12-02T17:24:00Z")!)
        XCTAssertEqual(lines.note, "A newer run, release #136, finished at \(when). This run did not start.")
        let plain = stuckRuns([(repo, [run(5, "queued", created: "2026-12-02T16:58:00Z")])], now: now, ignored: { _ in false })[0].stuck
        XCTAssertNil(GlanceVC.stuckLines(repo: repo, plain, now: now).note)
    }
}
