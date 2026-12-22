import XCTest
@testable import OverSireApp

final class SettingsIndexTests: XCTestCase {
    private let sample = [
        SettingsIndex.Entry("Hide Done items", .runs),
        SettingsIndex.Entry("Poll every", .live, "polling"),
        SettingsIndex.Entry("Théme", .appearance),
        SettingsIndex.Entry("Explain failures", .use, "ci"),
    ]

    func testRanking() {
        let titles = { (q: String) in SettingsIndex.search(q, in: self.sample).map(\.title) }
        XCTAssertEqual(titles("poll"), ["Poll every"], "title prefix")
        XCTAssertEqual(titles("done"), ["Hide Done items"], "word prefix")
        XCTAssertEqual(titles("ail"), ["Explain failures"], "contains")
        let ranked = SettingsIndex.search("e", in: [SettingsIndex.Entry("Hide", .runs), SettingsIndex.Entry("Model engine", .engine), SettingsIndex.Entry("Endpoint", .engine)])
        XCTAssertEqual(ranked.map(\.title), ["Endpoint", "Model engine", "Hide"])
        XCTAssertTrue(titles("  ").isEmpty)
    }

    func testCaseAndAccentFolding() {
        XCTAssertEqual(SettingsIndex.search("THEME", in: sample).map(\.title), ["Théme"])
        XCTAssertEqual(SettingsIndex.search("théme", in: sample).map(\.title), ["Théme"])
    }

    func testEachPageAndAnchorHasEntries() {
        let anchors = Set(SettingsIndex.entries.map(\.anchor))
        XCTAssertEqual(anchors, Set(SettingsAnchor.allCases))
        XCTAssertEqual(Set(SettingsIndex.entries.map(\.anchor.page)), Set(Route.SettingsPage.allCases))
        for a in SettingsAnchor.allCases where a.page == .projects { XCTAssertNotNil(a.tab, a.rawValue) }
    }

    func testAnchorRoutesRoundTrip() {
        for a in SettingsAnchor.allCases {
            XCTAssertEqual(Route(path: a.route.path), a.route, a.rawValue)
        }
    }

    func testCISettingsAreFound() {
        XCTAssertEqual(SettingsAnchor.agentCI.page, .agents)
        for q in ["cancel runs", "approve deployments"] {
            XCTAssertEqual(SettingsIndex.search(q).first?.anchor, .agentCI, q)
        }
    }

    func testLimitsAreFound() {
        XCTAssertEqual(SettingsAnchor.limits.page, .agents)
        XCTAssertEqual(SettingsIndex.search("warn").first?.anchor, .limits)
        XCTAssertEqual(SettingsIndex.search("limit steps").first?.anchor, .limits)
        XCTAssertTrue(SettingsIndex.search("limits").contains { $0.anchor == .limits })
        XCTAssertTrue(SettingsIndex.entries.contains { $0.title == "Tabs" && $0.keywords.contains("limits") })
    }

    func testMovedAnchors() {
        XCTAssertEqual(SettingsAnchor.worktrees.path, "Agents › Queue › Worktrees")
        XCTAssertEqual(SettingsAnchor.planner.path, "Agents › Queue › Intake and planner")
        XCTAssertEqual(SettingsAnchor.limits.path, "Agents › Accounts › Limit steps")
        XCTAssertEqual(SettingsAnchor.importAccounts.tab, .accounts)
        XCTAssertEqual(SettingsAnchor.agentsList.tab, nil)
        XCTAssertEqual(SettingsIndex.search("intake agent").first?.anchor, .planner)
    }

    // OVERSIRE-1146
    func testPacingIsFound() {
        XCTAssertEqual(SettingsAnchor.pacing.route, .settings(.agents, tab: .pacing, anchor: "pacing"))
        XCTAssertEqual(SettingsAnchor.paceAccounts.route, .settings(.agents, tab: .pacing, anchor: "pace-accounts"))
        XCTAssertEqual(SettingsAnchor.paceAccounts.path, "Agents › Pacing › Accounts")
        XCTAssertEqual(SettingsAnchor.pacing.path, "Agents › Pacing")
        for q in ["reserve", "pace", "keep for you", "park"] { XCTAssertEqual(SettingsIndex.search(q).first?.anchor, .pacing, q) }
        XCTAssertEqual(SettingsIndex.search("pace accounts").first?.anchor, .paceAccounts)
    }

    func testKeepGoingFindsTheAnchor() {
        XCTAssertEqual(SettingsAnchor.keepGoing.route, .settings(.agents, tab: .approvals, anchor: "keep-going"))
        for q in ["keep going", "go on", "continue"] {
            XCTAssertEqual(SettingsIndex.search(q).first?.anchor, .keepGoing, q)
        }
        XCTAssertEqual(SettingsIndex.search("deploy").first?.anchor, .alwaysAsk)
        XCTAssertEqual(SettingsIndex.search("approve").first?.anchor, .approvals)
    }

    // OVERSIRE-1081: the search opens the Runbooks page, and the page has its own path.
    func testRunbookSearchOpensTheRunbooksPage() {
        let steps = SettingsIndex.entries.first { $0.title == "Runbook steps" }
        XCTAssertEqual(steps?.anchor.route, .settings(.runbooks, anchor: "runbooks"))
        XCTAssertEqual(steps?.anchor.path, "Runbooks")
        for q in ["runbook", "gate"] { XCTAssertEqual(SettingsIndex.search(q).first?.anchor, .runbooks, q) }
        XCTAssertEqual(SettingsIndex.search("plan and ship").first?.anchor, .projects)
        XCTAssertFalse(SettingsIndex.entries.contains { $0.title == "Default runbook of a project" })
    }

    func testVendorSearch() {
        XCTAssertEqual(SettingsAnchor.vendors.page, .accounts)
        XCTAssertEqual(SettingsIndex.search("plane-cli").first?.title, "Install a vendor CLI")
        XCTAssertEqual(SettingsIndex.search("plane-cli").first?.anchor, .vendors)
    }

    func testCommonSearches() {
        for (q, a) in [("webhook", SettingsAnchor.live), ("theme", .appearance), ("poll", .live), ("quiet", .queue)] {
            XCTAssertEqual(SettingsIndex.search(q).first?.anchor, a, q)
        }
    }

    func testStartupRowsAreFound() {
        for (q, title) in [("login", "Open OverSire at login"), ("agent calls", "Open OverSire for agent calls")] {
            let hit = SettingsIndex.search(q).first
            XCTAssertEqual(hit?.anchor, .startup, q)
            XCTAssertEqual(hit?.title, title, q)
        }
    }
}
