import AppKit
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

    /// The first page shows the head line of the run, or the note of a run that the home does not have.
    @MainActor
    func testPageShowsTheHeadLineOrTheNote() throws {
        Page.deferBuilds = false
        defer { Page.deferBuilds = true }
        var held = try verifyFixture(ConductRun.self, "conduct-run", "held")
        CONDUCT.apply(held)
        defer { held.state = .stopped; held.updated = held.updated.addingTimeInterval(60); CONDUCT.apply(held) }
        let data = TestAppData()
        func page(_ id: String) -> ConductRunPage {
            let p = ConductRunPage(.conductRun(id), data: data, router: Router())
            p.view.layoutSubtreeIfNeeded()
            return p
        }
        func texts(_ v: NSView) -> [String] { (v as? NSTextField).map { [$0.stringValue] } ?? [] + v.subviews.flatMap(texts) }
        let shown = page("r-4a44bd")
        XCTAssertEqual(shown.titleBar?.title, "Epic 4a44bd")
        XCTAssertEqual(shown.titleBar?.subtitle, "Critical path, agent tabs and autopilot")
        XCTAssertTrue(texts(shown.view).contains { $0.hasPrefix("r-4a44bd · epic 4a44bd · 1 of 7 merged · 3 working · conductor opencode glm-5.4 on mbp · started ") })
        XCTAssertTrue(texts(page("r-none").view).contains("The home daemon has no run r-none."))
    }
}
