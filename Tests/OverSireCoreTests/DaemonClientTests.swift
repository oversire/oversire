import XCTest
import OverSireCore
import OverSireTestKit

final class DaemonClientTests: XCTestCase {
    private let base = "http://127.0.0.1:7690"

    private func fixture(_ type: String, _ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"), encoding: .utf8)
    }

    func testResumePostsAt() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/sessions/cli:zai-5f6a/resume", 200, try fixture("daemon-session", "opencode-limited"))
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: http)
        let at = ISO8601DateFormatter().date(from: "2026-12-20T17:50:00Z")!
        let s = try await c.resume(session: "cli:zai-5f6a", at: at)
        XCTAssertEqual(s.id, "cli:zai-5f6a")
        XCTAssertEqual(s.limit?.resume, .planned)
        let r = try XCTUnwrap(http.requests.last)
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.path, "/v1/sessions/cli:zai-5f6a/resume")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let data = try XCTUnwrap(r.httpBody)
        let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(body?["at"] as? String, "2026-12-20T17:50:00Z")

        http.on("POST", base + "/v1/sessions/cli:zai-5f6a/resume", 409, #"{"error":"the session is not limited"}"#)
        do {
            _ = try await c.resume(session: "cli:zai-5f6a", at: nil)
            XCTFail("no error")
        } catch ProviderError.vendor(let code, _) {
            XCTAssertEqual(code, "409")
        }
    }
}
