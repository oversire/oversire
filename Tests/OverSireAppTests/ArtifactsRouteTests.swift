import XCTest
@testable import OverSireApp

/// The route of the Artifacts page (OVERSIRE-977).
final class ArtifactsRouteTests: XCTestCase {
    func testPathRoundTrip() {
        let plain = Route.artifacts(nil)
        XCTAssertEqual(plain.path, "artifacts")
        XCTAssertEqual(Route(path: "artifacts"), plain)
        XCTAssertEqual(Route(url: plain.url), plain)
        let filtered = Route.artifacts(ArtifactsFilter(project: "ACME"))
        XCTAssertEqual(filtered.path, "artifacts/ACME")
        XCTAssertEqual(Route(path: "artifacts/ACME"), filtered)
        XCTAssertEqual(Route(url: filtered.url), filtered)
        XCTAssertEqual(Route(path: "artifacts/acme"), filtered, "the project is upper case")
    }

    func testEmptyFilterIsNil() {
        XCTAssertNil(ArtifactsFilter().orNil)
        XCTAssertEqual(Route(path: "artifacts"), .artifacts(nil))
        XCTAssertNotNil(ArtifactsFilter(ticket: "ACME-1").orNil)
        XCTAssertNotNil(ArtifactsFilter(state: .published).orNil)
    }

    func testSidebarKey() {
        XCTAssertEqual(Route.artifacts(nil).sidebarKey, "artifacts")
        XCTAssertEqual(Route.artifacts(ArtifactsFilter(project: "ACME")).sidebarKey, "artifacts")
    }

    func testTitle() {
        XCTAssertEqual(Route.artifacts(nil).title, "Artifacts")
    }
}
