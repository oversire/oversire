import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class PlanControlsTests: XCTestCase {
    func testHashChangesWithGroupingAndCriticalOnly() {
        let c = PlanControls()
        XCTAssertEqual(c.grouping, .epicLanes, "epic lanes is the default")
        XCTAssertFalse(c.criticalOnly)
        let base = c.hash
        c.grouping = .oneGraph
        let oneGraph = c.hash
        XCTAssertNotEqual(oneGraph, base)
        c.criticalOnly = true
        XCTAssertNotEqual(c.hash, base)
        XCTAssertNotEqual(c.hash, oneGraph)
        c.grouping = .epicLanes
        c.criticalOnly = false
        XCTAssertEqual(c.hash, base)
    }
}
