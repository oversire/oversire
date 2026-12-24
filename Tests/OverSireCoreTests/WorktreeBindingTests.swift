import XCTest
@testable import OverSireCore

final class WorktreeBindingTests: XCTestCase {
    func testDirJoinsARelativeGroupToTheRoot() {
        let rel = WorktreeBinding(key: "X-1", machine: "mbp", root: "/w", group: ".wt/x-1")
        XCTAssertEqual(rel.dir, "/w/.wt/x-1")
        let abs = WorktreeBinding(key: "X-1", machine: "mbp", root: "/w", group: "/tmp/quick")
        XCTAssertEqual(abs.dir, "/tmp/quick")
    }

    func testTheIdIsTheUpperCaseKey() {
        XCTAssertEqual(WorktreeBinding(key: "x-1", machine: "m", root: "/w", group: "g").id, "X-1")
    }
}
