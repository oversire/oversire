import XCTest
@testable import OverSireApp

final class VerifyRunRouteTests: XCTestCase {
    func testPathRoundTrip() {
        let r = Route.verifyRun("vr_1b2c")
        XCTAssertEqual(r.path, "run/verify/vr_1b2c")
        XCTAssertEqual(Route(path: "run/verify/vr_1b2c"), r)
        XCTAssertEqual(Route(url: r.url), r)
    }

    func testGitHubRunRouteStays() {
        XCTAssertEqual(Route(path: "run/o/a/12"), .run(repo: "o/a", id: "12"))
        XCTAssertNil(Route(path: "run/verify/12/x"))
        XCTAssertNil(Route(path: "run/verify"))
    }

    func testSidebarKeyCrumbsAndTitle() {
        let r = Route.verifyRun("vr_1")
        XCTAssertEqual(r.sidebarKey, "runs")
        XCTAssertEqual(r.crumbs, ["Runs"])
        XCTAssertEqual(r.title, "Verify run")
    }
}
