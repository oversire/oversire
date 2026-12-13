import XCTest
import OverSireCore
import OverSireTestKit

final class AgentAccountsClientTests: XCTestCase {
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

    func testReadsThePage() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/agent-accounts", 200, try body("agent-accounts-page", "four"))
        let page = try await client(http).agentAccounts()
        XCTAssertEqual(page.accounts.count, 4)
        XCTAssertEqual(page.home, "mini")
    }

    func testRefreshSendsTheQueryAndALongTimeout() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/agent-accounts?refresh=1", 200, try body("agent-accounts-page", "empty"))
        _ = try await client(http).agentAccounts(refresh: true)
        XCTAssertEqual(http.requests.last?.url?.query, "refresh=1")
        XCTAssertEqual(http.requests.last?.timeoutInterval, 30)
    }

    func testAckPostsTheBody() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/agent-accounts/ack", 200, try body("agent-account-ack-result", "one"))
        let r = try await client(http).ackAgentAccounts(AgentAccountAckRequest(level: .high, via: "app@mbp"))
        XCTAssertEqual(r.acks.first?.window, "five_hour")
        let want = try JSONSerialization.jsonObject(with: Data(try body("agent-account-ack-request", "all").utf8)) as? NSDictionary
        XCTAssertEqual(try sent(http), want)
    }

    func testSetLevelsPuts() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/agent-accounts/levels", 200, #"{"warnAt":60,"highAt":85}"#)
        let l = try await client(http).setAgentLimitLevels(AgentLimitLevels(warnAt: 60, highAt: 85, via: "app@mbp"))
        XCTAssertEqual(l, AgentLimitLevels(warnAt: 60, highAt: 85))
        XCTAssertEqual(http.requests.last?.httpMethod, "PUT")
        XCTAssertEqual(try sent(http), ["warnAt": 60, "highAt": 85, "via": "app@mbp"] as NSDictionary)
    }

    func testAnOldHomeIsNotFound() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/agent-accounts", 404, #"{"error":"not_found"}"#)
        do {
            _ = try await client(http).agentAccounts()
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .notFound)
        }
    }

    func testAnUnknownAccountKeepsTheHomeText() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/agent-accounts/ack", 404, #"{"error":"No agent account claude-1."}"#)
        do {
            _ = try await client(http).ackAgentAccounts(AgentAccountAckRequest(account: "claude-1", level: .warn))
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "404", message: "No agent account claude-1."))
        }
    }

    func testABadLevelPairKeepsTheHomeText() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/agent-accounts/levels", 400, #"{"error":"warnAt must be below highAt"}"#)
        do {
            _ = try await client(http).setAgentLimitLevels(AgentLimitLevels(warnAt: 95, highAt: 90))
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "400", message: "warnAt must be below highAt"))
        }
    }

    func testAMemberNamesTheHome() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/agent-accounts", 409, #"{"error":"mini is home","home":"mini"}"#)
        do {
            _ = try await client(http).agentAccounts()
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "409", message: "mini is home"))
        }
    }
}
