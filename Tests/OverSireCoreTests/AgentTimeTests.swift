import Foundation
import OverSireCore
import XCTest

final class AgentTimeTests: XCTestCase {
    private let span = Data("""
        {"id": "claude:msg_1", "start": "2026-12-13T19:31:05.874Z", "end": "2026-12-13T19:31:08.128Z", "machine": "mini",
         "harness": "claude", "session": "s1", "kind": "model", "source": "transcript"}
        """.utf8)

    func testActiveAddsTheFiveKinds() {
        let t = AgentTimeSplit(model: 1, machine: 2, remote: 3, you: 4, tool: 5)
        XCTAssertEqual(t.active, 15)
        XCTAssertEqual(t[.remote], 3)
        XCTAssertEqual(t[.subagent], 0)
        XCTAssertEqual(t["made-up"], 0)
    }

    func testSpanKeepsTheMilliseconds() throws {
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .iso8601
        for dec in [JSONDecoder(), iso] {
            let s = try dec.decode(AgentSpan.self, from: span)
            XCTAssertEqual(s.end.timeIntervalSince(s.start), 2.254, accuracy: 0.0005)
            for enc in [JSONEncoder(), { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()] {
                let text = String(decoding: try enc.encode(s), as: UTF8.self)
                XCTAssertTrue(text.contains("\"2026-12-13T19:31:05.874Z\""), text)
                XCTAssertTrue(text.contains("\"2026-12-13T19:31:08.128Z\""), text)
            }
        }
        XCTAssertThrowsError(try JSONDecoder().decode(AgentSpan.self, from: Data(String(decoding: span, as: UTF8.self)
            .replacingOccurrences(of: "2026-12-13T19:31:05.874Z", with: "yesterday").utf8)))
    }

    func testTieRequestOmitsAbsentFields() throws {
        let untie = AgentSpanTieRequest(session: "9e4b2d61", untie: true)
        let text = String(decoding: try JSONEncoder().encode(untie), as: UTF8.self)
        XCTAssertFalse(text.contains("item"), text)
        XCTAssertFalse(text.contains("since"), text)
        XCTAssertEqual(try JSONDecoder().decode(AgentSpanTieRequest.self, from: Data(text.utf8)), untie)
        let tie = AgentSpanTieRequest(item: "OVERSIRE-901", session: "9e4b2d61", since: Date(timeIntervalSince1970: 1.5))
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(tie), as: UTF8.self).contains("\"1970-01-01T00:00:01.500Z\""))
    }

    func testApproxIsOptional() throws {
        let plain = try JSONDecoder().decode(AgentSpan.self, from: span)
        XCTAssertNil(plain.approx)
        var s = plain
        s.approx = true
        let back = try JSONDecoder().decode(AgentSpan.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.approx, true)
        XCTAssertEqual(back, s)
    }
}
