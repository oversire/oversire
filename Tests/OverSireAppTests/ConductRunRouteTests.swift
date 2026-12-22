import OverSireCore
import XCTest
@testable import OverSireApp

final class ConductRunRouteTests: XCTestCase {
    func testPathRoundTrip() {
        let r = Route.conductRun("r-4a44bd")
        XCTAssertEqual(r.path, "run/conduct/r-4a44bd")
        XCTAssertEqual(Route(path: "run/conduct/r-4a44bd"), r)
        XCTAssertEqual(Route(url: r.url), r)
        XCTAssertEqual(r.samePage(.conductRun("r-4a44bd")), true)
        XCTAssertEqual(r.samePage(.conductRun("r-other")), false)
    }

    func testCIRunRouteStays() {
        XCTAssertEqual(Route(path: "run/o/a/12"), .run(repo: "o/a", id: "12"))
        XCTAssertEqual(Route(path: "run/verify/v6"), .verifyRun("v6"))
        XCTAssertNil(Route(path: "run/conduct"))
        XCTAssertNil(Route(path: "run/conduct/r-4a44bd/x"))
    }

    func testSidebarCrumbsAndTitle() {
        let r = Route.conductRun("r-4a44bd")
        XCTAssertEqual(r.sidebarKey, "work")
        XCTAssertEqual(r.crumbs, ["Work"])
        XCTAssertEqual(r.title, "Run")
        XCTAssertTrue(Route.samples.contains(.conductRun(UIShots.runID)))
        XCTAssertEqual(r.actionSubject.domains, ["conduct"])
        XCTAssertEqual(r.actionSubject.args, ["run": .string("r-4a44bd")])
        XCTAssertEqual(Route.epic("OVERSIRE", "e1", .overview).actionSubject.domains, ["epic", "conduct"])
    }
}
