import XCTest
import OverSireCore

final class DaemonSessionTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: root.appendingPathComponent("Contract/fixtures/daemon-session/\(name).json"))
    }

    private func decode(_ data: Data) throws -> DaemonSession {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(DaemonSession.self, from: data)
    }

    func testUnknownStateDecodesAsDone() throws {
        let base = try fixture("orca-working")
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: base) as? [String: Any])
        obj["state"] = "reviewing"
        obj["reason"] = "later"
        let s = try decode(JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(s.state, .done)
        XCTAssertNil(s.reason, "an unknown reason is no reason, not an error")
    }

    func testLimitDecodes() throws {
        let planned = try decode(try fixture("opencode-limited"))
        XCTAssertEqual(planned.state, .limited)
        let l = try XCTUnwrap(planned.limit)
        XCTAssertEqual(l.provider, "zai-coding-plan")
        XCTAssertEqual(l.code, "1308")
        XCTAssertEqual(l.resume, .planned)
        XCTAssertEqual(l.resetsAt, ISO8601DateFormatter().date(from: "2026-12-20T17:44:03Z"))
        XCTAssertEqual(l.resumeAt, ISO8601DateFormatter().date(from: "2026-12-20T17:45:03Z"))
        XCTAssertEqual(l.inRow, 0)
        XCTAssertEqual(l.cap, 3)

        let unknown = try decode(try fixture("opencode-limited-unknown"))
        XCTAssertEqual(unknown.state, .limited)
        XCTAssertNil(unknown.limit?.resetsAt)
        XCTAssertEqual(unknown.limit?.resume, .unknownReset)
    }
}
