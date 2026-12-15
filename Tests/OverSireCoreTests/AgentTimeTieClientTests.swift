import XCTest
import OverSireCore
import OverSireTestKit

final class AgentTimeTieClientTests: XCTestCase {
    private let url = "http://127.0.0.1:7690/v1/spans/ties"

    private func body(_ type: String, _ name: String, file: String = #filePath) throws -> String {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"), encoding: .utf8)
    }

    private func client(_ http: RecordedHTTP) -> DaemonClient { DaemonClient(base: DaemonClient.loopback, token: nil, http: http) }

    func testTieTimePostsTheRequest() async throws {
        let http = RecordedHTTP()
        http.on("POST", url, 200, try body("agent-span-tie-result", "tie"))
        let req = AgentSpanTieRequest(item: "OVERSIRE-901", session: "9e4b2d61", agent: "main", since: parseISO("2026-12-11T14:30:00.124Z"),
                                      until: parseISO("2026-12-11T15:59:59.887Z"))
        let r = try await client(http).tieTime(req)
        XCTAssertEqual(r, AgentSpanTieResult(item: "OVERSIRE-901", session: "9e4b2d61-0a7c-4f3e-8d15-c6b3a2f9e870", spans: 184, usage: 61))
        XCTAssertEqual(http.requests.last?.httpMethod, "POST")
        XCTAssertEqual(http.requests.last?.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let sent = try JSONSerialization.jsonObject(with: XCTUnwrap(http.requests.last?.httpBody)) as? NSDictionary
        let want = try JSONSerialization.jsonObject(with: Data(try body("agent-span-tie-request", "tie").utf8)) as? NSDictionary
        XCTAssertEqual(sent, want, "the dates keep their milliseconds")
    }

    func testTieTimeOldDaemonIsNotFound() async throws {
        let http = RecordedHTTP()
        http.on("POST", url, 404, "404 page not found")
        do {
            _ = try await client(http).tieTime(AgentSpanTieRequest(item: "K-1", session: "9e4b2d61"))
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .notFound)
        }
    }

    func testTieTimeKeepsTheDaemonText() async throws {
        for (status, text) in [(404, "no such session: no span of session 9e4b2d61"), (400, "bad tie: since is not before until")] {
            let http = RecordedHTTP()
            http.on("POST", url, status, #"{"error":"\#(text)"}"#)
            do {
                _ = try await client(http).tieTime(AgentSpanTieRequest(item: "K-1", session: "9e4b2d61"))
                XCTFail("no error")
            } catch let e as ProviderError {
                XCTAssertEqual(e, .vendor(code: String(status), message: text))
            }
        }
    }
}
