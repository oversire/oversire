import XCTest
import OverSireCore
import OverSireTestKit

final class DaemonClientEventTests: XCTestCase {
    private let base = "http://127.0.0.1:7690"

    private func body(_ type: String, _ name: String, file: String = #filePath) throws -> String {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"), encoding: .utf8)
    }

    private func client(_ http: RecordedHTTP) -> DaemonClient { DaemonClient(base: DaemonClient.loopback, token: nil, http: http) }

    func testEventRowsQuery() async throws {
        let kinds = ["queue.picked", "item.shipped"]
        let since = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-30T00:00:00Z"))
        let items = [URLQueryItem(name: "kinds", value: kinds.joined(separator: ",")), URLQueryItem(name: "project", value: "CAR"),
                     URLQueryItem(name: "since", value: "2026-10-30T00:00:00Z"), URLQueryItem(name: "after", value: "7"),
                     URLQueryItem(name: "limit", value: "100")]
        var want = URLComponents()
        want.queryItems = items
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/events/rows?" + (want.percentEncodedQuery ?? ""), 200, try body("event-page", "tree"))
        let page = try await client(http).eventRows(kinds: kinds, project: "CAR", since: since, after: 7, limit: 100)
        XCTAssertEqual(page.events.count, 4)
        XCTAssertEqual(page.head, 4120)
        let url = try XCTUnwrap(http.requests.last?.url)
        XCTAssertEqual(url.path, "/v1/events/rows")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, items)
    }

    func testEventRowsWithNoFilterSendsKindsOnly() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/events/rows?kinds=item.shipped", 200, try body("event-page", "empty"))
        let page = try await client(http).eventRows(kinds: ["item.shipped"])
        XCTAssertEqual(page.events, [])
        XCTAssertEqual(http.requests.last?.url?.query, "kinds=item.shipped")
    }

    func testABadSinceIsAVendor400() async throws {
        var q = URLComponents()
        q.queryItems = [URLQueryItem(name: "since", value: "1970-01-01T00:00:00Z")]
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/events/rows?" + (q.percentEncodedQuery ?? ""), 400, #"{"error":"since must be an RFC 3339 time"}"#)
        do {
            _ = try await client(http).eventRows(kinds: [], since: Date(timeIntervalSince1970: 0))
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "400", message: "since must be an RFC 3339 time"))
        }
    }
}
