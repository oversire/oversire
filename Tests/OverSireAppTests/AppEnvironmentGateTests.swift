import XCTest
import OverSireCore
import TrackerBigTimer
@testable import OverSireApp

/// The first Plane adapter of an account makes its rate gate. The gate reads the budget, which takes the same lock.
final class AppEnvironmentGateTests: XCTestCase {
    func testTheFirstPlaneGateDoesNotDeadlock() {
        let env = AppEnvironment()
        let made = expectation(description: "io")
        Thread.detachNewThread {
            _ = env.io(.plane, account: AccountID(provider: .plane, id: "ocral"))
            _ = env.io(.plane, account: AccountID(provider: .plane, id: "ocral"))
            made.fulfill()
        }
        wait(for: [made], timeout: 5)
    }

    private let plane = AccountConfig(account: AccountID(provider: .plane, id: "ocral"), values: ["workspace": "ocral"])
    private let timer = AccountConfig(account: AccountID(provider: .bigtimer, id: "bt.example.com"), values: ["server": "https://bt.example.com"])

    func testPlaneBudget() async {
        for (leads, daemonReads, perMinute) in [(true, false, 40), (true, true, 15), (false, false, 15)] {
            let env = AppEnvironment()
            // With no group the app leads. Before the first read of the group it does not.
            let owner = AutomationOwner(home: { _ in leads ? .none : .unreachable("") }, device: "app", name: { "mbp" })
            await owner.refresh()
            owner.daemonReads = daemonReads
            env.automationOwner = owner
            XCTAssertEqual(env.planePerMinute, perMinute, "leads=\(leads) daemonReads=\(daemonReads)")
        }
    }

    func testBigTimerIsRegistered() throws {
        let d = try XCTUnwrap(AppEnvironment().registry.descriptor(.bigtimer))
        XCTAssertEqual(d.layer, .tracker)
        XCTAssertEqual(d.displayName, "Big Timer")
    }

    func testBigTimerGetsAStreamingTransport() {
        let env = AppEnvironment()
        XCTAssertNotNil(env.io(.bigtimer, account: timer.account).streaming)
        XCTAssertNil(env.io(.plane, account: plane.account).streaming)
        XCTAssertTrue(env.hasLiveFeed(timer.account))
        XCTAssertFalse(env.hasLiveFeed(plane.account))
    }

    func testTrackerNames() {
        let env = AppEnvironment()
        XCTAssertEqual(env.trackerNames(), "your tracker")
        env.load([plane])
        XCTAssertEqual(env.trackerNames(), "Plane")
        env.load([plane, timer])
        XCTAssertEqual(env.trackerNames(), "Plane or Big Timer")
        XCTAssertEqual(env.trackerName(timer.account), "Big Timer")
        env.load([plane, timer, AccountConfig(account: AccountID(provider: .plane, id: "other"))])
        XCTAssertEqual(env.trackerNames(), "Plane or Big Timer", "each name shows once")
    }

    func testFeedFilterMapsPlaneSource() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "oversire-feed-filter-\(UUID().uuidString)"))
        d.set(["Plane", "GitHub"], forKey: "activity.filter.sources")
        XCTAssertEqual(FeedFilter.load(d).sources, ["Tracker", "GitHub"])
    }

    func testMirroredCapabilities() {
        let env = AppEnvironment()
        XCTAssertFalse(env.has(.rerun))
        let summary = ProjectSummary(ref: ProjectRef(account: AccountID(provider: .plane, id: "ws"), id: "p"), identifier: "P", title: "P", url: "", closed: false)
        env.mirrored = ClientCatalog(projects: [CatalogProject(summary: summary, capabilities: [.links])],
                                     capabilities: ["ci": [.rerun], "tracker": [.links]], trackers: ["ws"])
        XCTAssertTrue(env.has(.rerun))
        XCTAssertTrue(env.capabilities(.tracker).contains(.links))
        XCTAssertFalse(env.capabilities(.ci).contains(.links))
        env.mirrored = ClientCatalog(projects: [], capabilities: [:], trackers: [])
        XCTAssertFalse(env.has(.rerun))
    }
}
