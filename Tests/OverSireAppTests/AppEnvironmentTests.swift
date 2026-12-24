import XCTest
import OverSireCore
@testable import OverSireApp

final class AppEnvironmentTests: XCTestCase {
    func testTrackerNames() {
        let env = AppEnvironment()
        XCTAssertEqual(env.trackerNames(), "your tracker")
        let projects = [ProviderID.plane, .bigtimer, .plane].enumerated().map { n, id in
            CatalogProject(summary: ProjectSummary(ref: ProjectRef(account: AccountID(provider: id, id: "ws"), id: "p\(n)"),
                                                   identifier: "P", title: "P", url: "", closed: false), capabilities: [])
        }
        env.mirrored = ClientCatalog(projects: projects, capabilities: [:], trackers: ["ws"])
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
        env.mirrored = ClientCatalog(projects: [], capabilities: ["ci": [.rerun], "tracker": [.links]], trackers: ["ws"])
        XCTAssertTrue(env.has(.rerun))
        XCTAssertTrue(env.capabilities(.tracker).contains(.links))
        XCTAssertFalse(env.capabilities(.ci).contains(.links))
        env.mirrored = ClientCatalog(projects: [], capabilities: [:], trackers: [])
        XCTAssertFalse(env.has(.rerun))
    }
}
