import OverSireCore
import XCTest

final class ProjectLinksTests: XCTestCase {
    func testNormalize() {
        XCTAssertEqual(ProjectLinks.normalize(" trebi-ai/agent-wire/ "), "trebi-ai/agent-wire")
        XCTAssertEqual(ProjectLinks.normalize("org"), "org")
        for bad in ["a/b/c", "a b", "", "a/b c", "/", "a//b"] { XCTAssertNil(ProjectLinks.normalize(bad), bad) }
    }

    func testCoversOwnerAndRepo() {
        XCTAssertTrue(ProjectLinks.covers(["Fake"], repo: "fake/app"))
        XCTAssertTrue(ProjectLinks.covers(["fake/app"], repo: "FAKE/app"))
        XCTAssertFalse(ProjectLinks.covers(["fake/app"], repo: "fake/other"))
    }
}
