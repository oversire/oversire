import XCTest
import OverSireCore
import OverSireTestKit

final class ApprovalsClientTests: XCTestCase {
    private let base = "http://127.0.0.1:7690"

    private func body(_ type: String, _ name: String, file: String = #filePath) throws -> String {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"), encoding: .utf8)
    }

    private func client(_ http: RecordedHTTP) -> DaemonClient { DaemonClient(base: DaemonClient.loopback, token: nil, http: http) }

    private func sent(_ http: RecordedHTTP) throws -> NSDictionary {
        let data = try XCTUnwrap(http.requests.last?.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    func testSettingsGetAndPut() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/approvals/settings", 200, try body("approval-settings", "on"))
        http.on("PUT", base + "/v1/approvals/settings", 200, try body("approval-settings", "on"))
        let c = client(http)
        var s = try await c.approvalSettings()
        XCTAssertEqual(s.revision, 7)
        XCTAssertTrue(s.autoApprove)
        XCTAssertTrue(s.isOn(.allBash))
        XCTAssertFalse(s.asks(.system))
        s.autoApprove = false
        _ = try await c.setApprovalSettings(s)
        let put = try XCTUnwrap(http.requests.last)
        XCTAssertEqual(put.httpMethod, "PUT")
        XCTAssertEqual(put.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let json = try sent(http)
        XCTAssertEqual(json["autoApprove"] as? Bool, false)
        XCTAssertEqual(json["revision"] as? Int, 7)
        XCTAssertEqual((json["keepGoing"] as? NSDictionary)?["afterSec"] as? Int, 300)
    }

    func testPutConflictThrowsApprovalConflict() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/approvals/settings", 409, try body("approval-settings", "on"))
        do {
            _ = try await client(http).setApprovalSettings(.defaults)
            XCTFail("no error")
        } catch let e as ApprovalConflict {
            XCTAssertEqual(e.current?.revision, 7)
        }
    }

    func testPutRefusalKeepsTheDaemonText() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/approvals/settings", 400, #"{"error":"bad limit"}"#)
        do {
            _ = try await client(http).setApprovalSettings(.defaults)
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "400", message: "bad limit"))
        }
    }

    func testAnOldDaemonIsNotFound() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/approvals/settings", 404, #"{"error":"not_found"}"#)
        do {
            _ = try await client(http).approvalSettings()
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .notFound)
        }
    }

    func testActivityQuery() async throws {
        let http = RecordedHTTP()
        let url = base + "/v1/approvals/activity?since=2026-12-13T00:00:00Z&limit=20"
        http.on("GET", url, 200, try body("approval-activity", "recent"))
        let a = try await client(http).approvalActivity(since: Date(timeIntervalSince1970: 1_797_120_000))
        XCTAssertEqual(http.requests.last?.url?.query, "since=2026-12-13T00:00:00Z&limit=20")
        XCTAssertEqual(a.counts[ApprovalRule.worktreeBash.rawValue], 41)
        XCTAssertEqual(a.answered, 2)
        XCTAssertEqual(a.recent.count, 4)
    }

    func testHoldPath() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/questions/turn:s1:1/hold", 200, #"{"state":"held","reason":"held"}"#)
        let p = try await client(http).holdKeepGoing(question: "turn:s1:1")
        XCTAssertEqual(p, KeepGoingPlan(state: .held, reason: .held))
        XCTAssertEqual(http.requests.last?.httpMethod, "POST")
    }

    func testHoldOfAGoneQuestionIsNotFound() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/questions/turn:s1:1/hold", 404, #"{"error":"not_found"}"#)
        do {
            _ = try await client(http).holdKeepGoing(question: "turn:s1:1")
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .notFound)
        }
    }

    func testSetKeepGoing() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/sessions/tab-1:leaf-1/keep-going", 200, #"{"keepGoing":false,"allowed":41}"#)
        let a = try await client(http).setKeepGoing(session: "tab-1:leaf-1", on: false)
        XCTAssertEqual(a, DaemonSession.Auto(keepGoing: false, allowed: 41))
        XCTAssertEqual(try sent(http), ["on": false] as NSDictionary)
    }

    func testFakeDaemonRoutes() async throws {
        let fake = FakeDaemon(info: DaemonInfo(machine: "mbp", version: "0.3.75", contract: 2, roles: ["serve"], runtimes: [],
                                               harnesses: [], listen: .init(loopback: "127.0.0.1:7690")))
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: fake)
        do {
            _ = try await c.approvalSettings()
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .notFound)
        }
        fake.approvals = .defaults
        var s = try await c.approvalSettings()
        s.autoApprove = true
        let saved = try await c.setApprovalSettings(s)
        XCTAssertEqual(saved.revision, 1)
        do {
            _ = try await c.setApprovalSettings(s)
            XCTFail("no error")
        } catch let e as ApprovalConflict {
            XCTAssertEqual(e.current?.revision, 1)
        }
    }
}
