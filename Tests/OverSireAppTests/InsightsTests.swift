import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class InsightsRouteTests: XCTestCase {
    func testInsightsPathsRoundTrip() {
        let routes: [(Route, String)] = [
            (.insights(.overview), "insights"), (.insights(.ci), "insights/ci"), (.insights(.ci, focus: "oversire/cli"), "insights/ci/oversire/cli"),
            (.insights(.load), "insights/load"), (.insights(.findings), "insights/findings"), (.insights(.usage), "insights/usage"),
            (.insights(.findings, focus: "vf_1"), "insights/findings/vf_1"),
        ]
        for (r, path) in routes {
            XCTAssertEqual(r.path, path)
            XCTAssertEqual(Route(path: path), r, path)
        }
    }

    func testInsightsTabsSameSidebarKey() {
        let keys = Set(Route.InsightsTab.allCases.map { Route.insights($0).sidebarKey } + [Route.insights(.findings, focus: "x").sidebarKey])
        XCTAssertEqual(keys, ["insights"])
        XCTAssertTrue(Route.insights(.ci).samePage(.insights(.findings, focus: "x")))
    }

    private func insightsLine(_ d: TestAppData) throws -> SidebarEntry {
        let lines = SidebarModel(data: d).lines()
        let entry = lines.compactMap { line -> SidebarEntry? in if case .entry(let e) = line, e.key == "insights" { return e }; return nil }.first
        return try XCTUnwrap(entry)
    }

    func testInsightsBadgeCountsNewFindings() throws {
        let d = TestAppData()
        let news = try (0..<6).map { try sampleFinding("n\($0)") }
        d.verify.set(findings: news + [try sampleFinding("o", state: .open)], runs: [], available: [DaemonInfo.verifyFindings])
        let e = try insightsLine(d)
        XCTAssertEqual(e.badge, "6")
        XCTAssertEqual(e.badgeTone, Palette.warn)
        XCTAssertEqual(e.badgeLabel, "6 new findings, ")
    }

    func testInsightsNoBadgeWithoutNew() throws {
        let d = TestAppData()
        d.verify.set(findings: [try sampleFinding("o", state: .open)], runs: [], available: [DaemonInfo.verifyFindings])
        let e = try insightsLine(d)
        XCTAssertNil(e.badge)
        XCTAssertNil(e.badgeTone)
    }
}

final class InsightsPageTests: XCTestCase {
    func testTabStripShowsFindingsCount() {
        let none = InsightsPage.tabs(newCount: 0)
        XCTAssertEqual(none.map(\.title), ["Overview", "CI", "Test load", "Findings", "Usage"])
        XCTAssertTrue(none[3].trail.isEmpty)
        let some = InsightsPage.tabs(newCount: 6)
        XCTAssertEqual(some[3].label, "Findings, 6 new findings")
        XCTAssertEqual((some[3].trail.first as? Pill).map { _ in true }, true)
        XCTAssertEqual(InsightsPage.tabs(newCount: 1)[3].label, "Findings, 1 new finding")
    }

    @MainActor
    func testUsageTabWithoutCIStats() {
        let d = TestAppData()
        let router = Router()
        let page = InsightsPage(.insights(.usage), data: d, router: router)
        let ids = page.sections()?.first { $0.id == "usage" }?.rows.map(\.id)
        XCTAssertEqual(ids?.count, 1)
        XCTAssertNotEqual(ids, ["legacy"])
        XCTAssertNotEqual(ids, ["loading"])
        XCTAssertEqual(page.sections()?.first { $0.id == "top" }?.rows.map(\.id), ["header", "tabs"])
    }

    @MainActor
    func testFallbackToDeployLogWithoutCIStats() {
        let d = TestAppData()
        let page = InsightsPage(.insights(.overview), data: d, router: Router())
        let ids = page.sections()?.first { $0.id == "overview" }?.rows.map(\.id)
        XCTAssertEqual(ids, ["legacy"])
        d.verify.set(findings: [], runs: [], available: [DaemonInfo.ciStats])
        XCTAssertEqual(page.sections()?.first { $0.id == "overview" }?.rows.map(\.id), ["loading"])
    }

    @MainActor
    func testDetailOpensNewFinding() async throws {
        let text = String(decoding: try verifyFixtureData("verify-finding", "new"), as: UTF8.self)
            .replacingOccurrences(of: #""state": "new""#, with: #""state": "open""#)
        let http = ScriptedHTTP([.init(body: Data(text.utf8))])
        let c = DaemonClient(base: URL(string: "http://127.0.0.1:1")!, token: nil, http: http)
        let d = TestAppData()
        d.verify.client = { c }
        let f = try verifyFixture(VerifyFinding.self, "verify-finding", "new")
        d.verify.set(findings: [f], runs: [], available: [DaemonInfo.verifyFindings])
        let page = InsightsPage(.insights(.findings, focus: f.id), data: d, router: Router())
        page.reload(reason: "test")
        let ids = page.sections()?.first { $0.id == "findings" }?.rows.map(\.id) ?? []
        XCTAssertTrue(ids.contains("split"), "\(ids)")
        let done = await Wait.until { d.verify.findings.first?.state == .open }
        XCTAssertTrue(done)
        XCTAssertEqual(http.requests.count, 1)
    }

    @MainActor
    func testArrowKeysMoveAndReturnOpens() throws {
        let d = TestAppData()
        d.verify.set(findings: [try sampleFinding("a", minutes: 9), try sampleFinding("b", minutes: 5)], runs: [], available: [DaemonInfo.verifyFindings])
        let router = Router()
        let page = InsightsPage(.insights(.findings), data: d, router: router)
        XCTAssertTrue(page.key(125))
        XCTAssertEqual(page.cursor, "a")
        XCTAssertTrue(page.key(125))
        XCTAssertEqual(page.cursor, "b")
        XCTAssertTrue(page.key(126))
        XCTAssertEqual(page.cursor, "a")
        let other = InsightsPage(.insights(.ci), data: d, router: router)
        XCTAssertFalse(other.key(125))
    }
}

final class InsightsOverviewTests: XCTestCase {
    func testDeltaShapeAndWord() {
        let up = InsightsOverview.delta(118, was: 100, upIsBad: true, format: InsightsFormat.int)
        XCTAssertEqual(up.text, "▲ 18% · was 100")
        XCTAssertEqual(up.color, Palette.bad)
        XCTAssertEqual(up.spoken, "up 18%, was 100")
        let down = InsightsOverview.delta(80, was: 100, upIsBad: true, format: InsightsFormat.int)
        XCTAssertEqual(down.text, "▼ 20% · was 100")
        XCTAssertEqual(down.color, Palette.ok)
        let same = InsightsOverview.delta(100, was: 100, upIsBad: true, format: InsightsFormat.int)
        XCTAssertEqual(same.text, "= same · was 100")
        let points = InsightsOverview.delta(0.9, was: 0.95, upIsBad: false, change: .points, format: pct)
        XCTAssertTrue(points.text.hasPrefix("▼ 5 pts · was "), points.text)
        XCTAssertEqual(points.color, Palette.bad)
        XCTAssertEqual(InsightsOverview.delta(5, was: 3, upIsBad: nil, format: InsightsFormat.int).color, Palette.dim)
    }

    func testRepoRowOpensCIWithFocus() {
        func repo(_ name: String, _ minutes: Double) -> CIRepoStats {
            CIRepoStats(repo: "acme/\(name)", org: "acme", runs: 10, minutes: minutes, previousMinutes: 10, passRate: 0.9,
                        medianMinutes: 2, p90Minutes: 4, findings: 0)
        }
        var went: [Route] = []
        let lines = InsightsOverview.repoLines((1...6).map { repo("r\($0)", Double($0 * 10)) }) { went.append($0) }
        XCTAssertEqual(lines.count, 1 + InsightsOverview.shownRepos + 1)
        XCTAssertTrue(lines[0].group)
        XCTAssertNil(lines[0].onClick)
        XCTAssertNil(lines.last?.onClick, "the more row opens nothing")
        lines[1].onClick?()
        XCTAssertEqual(went, [.insights(.ci, focus: "acme/r6")])
    }
}

final class InsightsFindingsTests: XCTestCase {
    func testDefaultFilterIsOpenAndNew() throws {
        let all = [try sampleFinding("low", severity: .low, minutes: 900), try sampleFinding("high", severity: .high, minutes: 1),
                   try sampleFinding("prog", state: .inProgress, severity: .medium), try sampleFinding("open", state: .open, severity: .medium, minutes: 500),
                   try sampleFinding("fixed", state: .fixed), try sampleFinding("ign", state: .ignored)]
        XCTAssertEqual(InsightsFindings.shown(all, filter: nil).map(\.id), ["high", "open", "prog", "low"])
        XCTAssertEqual(InsightsFindings.shown(all, filter: .fixed).map(\.id), ["fixed"])
        XCTAssertEqual(InsightsFindings.shown(all, filter: .new).map(\.id), ["high", "low"])
    }

    func testSeverityHasShapeAndWord() throws {
        let looks = [VerifySeverity.high, .medium, .low].map(VerifyLook.severity)
        XCTAssertEqual(looks.map(\.word), ["High", "Medium", "Low"])
        XCTAssertEqual(Set(looks.map(\.shape)).count, 3, "each severity has its own shape")
        XCTAssertEqual(VerifyLook.label(looks[0]).stringValue, "▲ High")
        let states = try [VerifyFindingState.new, .open, .inProgress, .fixed, .ignored].map { VerifyLook.state(try sampleFinding("x", state: $0)) }
        XCTAssertEqual(Set(states.map(\.shape)).count, 5)
        XCTAssertFalse(states.contains { $0.word.isEmpty })
        XCTAssertEqual(VerifyLook.detector("fullSuite"), "Full suite")
        XCTAssertEqual(VerifyLook.detector("noTimeout"), "No timeout")
    }

    func testDetailHasEmptyActionsRow() throws {
        let card = InsightsFindings.detail(try sampleFinding("a"))
        func find(_ v: NSView) -> NSStackView? {
            if v.identifier?.rawValue == InsightsFindings.actionsID { return v as? NSStackView }
            return v.subviews.lazy.compactMap(find).first
        }
        let actions = try XCTUnwrap(find(card))
        XCTAssertTrue(actions.arrangedSubviews.isEmpty)
    }
}

final class InsightsLoadTests: XCTestCase {
    func testHourHeatHasTwentyFourAccessibleCells() {
        let heat = HourHeat([3, 1])
        XCTAssertEqual(heat.cells.count, 24)
        XCTAssertEqual(heat.cells[0].accessibilityLabel(), "0 h: 3 requests")
        XCTAssertEqual(heat.cells[1].accessibilityLabel(), "1 h: 1 request")
        XCTAssertEqual(heat.cells[23].accessibilityLabel(), "23 h: 0 requests")
        XCTAssertEqual(heat.accessibilityChildren()?.count, 24)
    }

    func testSelectedAndMapText() throws {
        var r = try verifyFixture(VerifyStats.self, "verify-stats", "seven-days").repos.first!
        r.targets = 11
        r.selected = 3
        XCTAssertEqual(InsightsLoad.selected(r), "3 of 11 targets")
        r.selected = 11
        XCTAssertEqual(InsightsLoad.selected(r), "all")
        r.targets = nil
        XCTAssertEqual(InsightsLoad.selected(r), "—")
        r.mapState = "draft"
        XCTAssertEqual(InsightsLoad.mapText(r).text, "● AI draft, not approved")
    }

    func testBypassFactsAndShare() throws {
        var b = try XCTUnwrap(try verifyFixture(VerifyStats.self, "verify-stats", "bypass").bypass)
        XCTAssertEqual(InsightsLoad.verifyShare(b), "18 of 113 · 16%")
        let facts = InsightsLoad.bypassFacts(b)
        XCTAssertEqual(facts.map(\.0), ["Through Verify", "Local runs", "With OVERSIRE_VERIFY=off", "Git hooks skipped", "Refused by the gate", "Turns the hooks did not see"])
        XCTAssertEqual(facts.map(\.1), ["18 of 113 · 16%", "95", "7", "3", "12", "▲ 31"])
        b.unseenTurns = 0
        b.verified = 0
        b.local = 0
        XCTAssertEqual(InsightsLoad.verifyShare(b), "—")
        XCTAssertEqual(InsightsLoad.bypassFacts(b).last?.1, "0")
    }

    func testNoBypassRowForAnOldDaemon() throws {
        let old = try verifyFixture(VerifyStats.self, "verify-stats", "seven-days")
        XCTAssertFalse(InsightsLoad.rows(stats: old).map(\.id).contains("bypass"))
        let ids = InsightsLoad.rows(stats: try verifyFixture(VerifyStats.self, "verify-stats", "bypass")).map(\.id)
        XCTAssertEqual(ids.filter { $0 == "bypass" }.count, 1)
        XCTAssertEqual(ids.prefix(2), ["tiles", "bypass"])
    }
}
