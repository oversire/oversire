import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireSync

final class DaemonAskTests: XCTestCase {
    let base = "http://mbp:7690"

    private func client(_ http: RecordedHTTP) -> DaemonClient {
        DaemonClient(base: URL(string: base)!, token: "osd1.x", http: http)
    }

    private func fixture(_ type: String, _ name: String) throws -> String {
        String(decoding: try contractFixture(type, name), as: UTF8.self)
    }

    func testHintUpdateSendsTheQuery() async throws {
        let http = RecordedHTTP()
        http.on("POST", "\(base)/v1/update?hint=1", 202, #"{"ok":true}"#)
        try await client(http).hintUpdate()
        let r = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.path, "/v1/update")
        XCTAssertEqual(r.url?.query, "hint=1")
        XCTAssertEqual(r.timeoutInterval, 10)
    }

    func testWritesWithNoBodyAreJSON() async throws {
        let http = RecordedHTTP()
        http.on("POST", "\(base)/v1/runtimes/orca/retry", 200, #"{"id":"orca","name":"Orca","installed":true,"reachable":true,"capabilities":[]}"#)
        http.on("POST", "\(base)/v1/update", 200, #"{"checkedAt":"2026-11-01T10:00:00Z","latest":"0.3.1"}"#)
        let c = client(http)
        _ = try await c.retryRuntime("orca")
        _ = try await c.update()
        XCTAssertEqual(http.requests.count, 2)
        for r in http.requests {
            XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "application/json", r.url?.path ?? "")
            XCTAssertNil(r.httpBody)
        }
    }

    func testSessionByID() async throws {
        let http = RecordedHTTP()
        http.on("GET", "http://mbp:7690/v1/sessions/tab-1:leaf-3?schema=3", 200, try fixture("daemon-session", "orca-monitoring"))
        let s = try await client(http).session(id: "tab-1:leaf-3")
        XCTAssertEqual(s.id, "tab-1:leaf-3")
        XCTAssertEqual(s.machine, "mba")
        XCTAssertEqual(http.requests.first?.httpMethod, "GET")
        XCTAssertEqual(http.requests.first?.url?.path, "/v1/sessions/tab-1:leaf-3")
        XCTAssertEqual(http.requests.first?.url?.query, "schema=3")
    }

    func testSessionUnknownIsNotFound() async throws {
        let http = RecordedHTTP()
        http.on("GET", "http://mbp:7690/v1/sessions/nope?schema=3", 404, #"{"error":"no session"}"#)
        do {
            _ = try await client(http).session(id: "nope")
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? ProviderError, .notFound)
        }
    }

    func testOrderByID() async throws {
        let http = RecordedHTTP()
        http.on("GET", "http://mbp:7690/v1/orders/wo-1", 200, #"{"state":"done","result":{"lines":["ok","PASS"]}}"#)
        http.on("GET", "http://mbp:7690/v1/orders/wo-2", 200, #"{"state":"acked"}"#)
        let c = client(http)
        let done = try await c.order(id: "wo-1")
        XCTAssertEqual(done.state, .done)
        XCTAssertEqual(done.result?.lines, ["ok", "PASS"])
        let acked = try await c.order(id: "wo-2")
        XCTAssertEqual(acked, DaemonOrderState(state: .acked))
        XCTAssertEqual(http.requests.map(\.httpMethod), ["GET", "GET"])
        XCTAssertEqual(http.requests.map { $0.url?.path }, ["/v1/orders/wo-1", "/v1/orders/wo-2"])
    }

    func testRuntimeRoutesWaitLongerThanTheDefault() async throws {
        let http = RecordedHTTP()
        http.on("GET", "http://mbp:7690/v1/workspaces", 200, try fixture("daemon-workspaces-page", "two"))
        http.on("GET", "http://mbp:7690/v1/repos", 200, try fixture("daemon-repos-page", "two"))
        http.on("GET", "http://mbp:7690/v1/runtimes", 200, try fixture("daemon-runtimes-page", "orca-and-oversire"))
        let c = client(http)
        let page = try await c.workspaces()
        _ = try await c.repos()
        _ = try await c.runtimes()
        XCTAssertEqual(page.workspaces.count, 2)
        XCTAssertEqual(http.requests.map { $0.url?.path }, ["/v1/workspaces", "/v1/repos", "/v1/runtimes"])
        XCTAssertEqual(http.requests.map(\.timeoutInterval), [30, 30, 30])
    }
}
