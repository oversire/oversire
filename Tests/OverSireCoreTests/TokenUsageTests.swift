import XCTest
@testable import OverSireCore

final class TokenUsageTests: XCTestCase {
    func testTotalDoesNotAddReasoning() {
        let t = TokenCounts(input: 1, output: 2, cacheRead: 3, cacheWrite5m: 4, cacheWrite1h: 5, reasoning: 6)
        XCTAssertEqual(t.total, 15)
    }

    func testPhaseKeepsAnUnknownValueAndShowsOther() throws {
        let p = try JSONDecoder().decode(UsagePhase.self, from: Data(#""triage""#.utf8))
        XCTAssertEqual(p.rawValue, "triage")
        XCTAssertEqual(p.shown, .other)
        XCTAssertEqual(UsagePhase.specCheck.shown, .specCheck)
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(p), as: UTF8.self), #""triage""#)
    }
}
