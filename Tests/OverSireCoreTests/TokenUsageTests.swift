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

    func testTieIsOptional() throws {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let row = #"{"id":"claude:m1","at":"2026-12-10T08:52:31Z","machine":"mbp","harness":"claude","model":"m","session":"s1","phase":"work","#
            + #""tokens":{"input":1,"output":2,"cacheRead":0,"cacheWrite5m":0,"cacheWrite1h":0,"reasoning":0}}"#
        var u = try dec.decode(TokenUsage.self, from: Data(row.utf8))
        XCTAssertNil(u.tie)
        XCTAssertFalse(String(decoding: try enc.encode(u), as: UTF8.self).contains("tie"))
        u.tie = "action"
        XCTAssertEqual(try dec.decode(TokenUsage.self, from: enc.encode(u)).tie, "action")
    }
}
