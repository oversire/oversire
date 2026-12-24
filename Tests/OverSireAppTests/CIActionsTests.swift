import XCTest
import OverSireCore
@testable import OverSireApp

final class CIActionsTests: XCTestCase {
    func testSpecKinds() {
        let spec = Dictionary(uniqueKeysWithValues: CIActions.specs.map { ($0.id, $0) })
        XCTAssertEqual(Set(spec.keys), ["ci.log", "ci.jobs", "ci.workflows", "ci.refresh", "ci.explain", "run.explain", "ci.rerun", "ci.rerunJob", "ci.cancel", "ci.dispatch", "ci.approve"])
        for id in ["ci.log", "ci.jobs", "ci.workflows", "ci.refresh", "ci.explain", "run.explain"] { XCTAssertEqual(spec[id]?.kind, .read, id) }
        XCTAssertEqual(spec["ci.log"]?.capability, .logs)
    }
}
