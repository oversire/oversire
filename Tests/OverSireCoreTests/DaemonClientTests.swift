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

    func testRuntimeAgentsPath() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/runtimes/orca/agents", 200, try fixture("runtime-agents-page", "orca"))
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: http)
        let page = try await c.runtimeAgents(runtime: "orca")
        XCTAssertEqual(page, RuntimeAgentsPage(runtime: "orca", agents: [
            RuntimeAgent(id: "claude", name: "Claude Code"), RuntimeAgent(id: "opencode", name: "OpenCode"),
            RuntimeAgent(id: "omp", name: "Oh My Pi", isDefault: true),
        ]))
        let r = try XCTUnwrap(http.requests.last)
        XCTAssertEqual(r.httpMethod, "GET")
        XCTAssertEqual(r.url?.path, "/v1/runtimes/orca/agents")
        XCTAssertNil(r.url?.query)

        // The id of the runtime is one path segment. An empty list keeps its reason.
        http.on("GET", base + "/v1/runtimes/my%20orca/agents", 200, try fixture("runtime-agents-page", "empty"))
        let empty = try await c.runtimeAgents(runtime: "my orca")
        XCTAssertEqual(empty.agents, [])
        XCTAssertEqual(empty.reason, "Orca is not running.")
        XCTAssertEqual(http.requests.last?.url?.absoluteString, base + "/v1/runtimes/my%20orca/agents")
    }

    func testModelsWithRuntimePath() async throws {
        let http = RecordedHTTP()
        let path = base + "/v1/runtimes/orca/agents/opencode/models"
        // URLComponents leaves "/" in a query value as it is.
        http.on("GET", path + "?repo=/Users/me/Projects/carromator", 200, try fixture("agent-models", "orca-opencode"))
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: http)
        let list = try await c.models(agent: "opencode", runtime: "orca", repo: "/Users/me/Projects/carromator")
        XCTAssertEqual(list.source, "orca")
        XCTAssertEqual(list.models.map(\.id), ["opencode-go/deepseek-v4.1-flash", "opencode-go/claude-sonnet-5-5"])
        XCTAssertEqual(list.models.map(\.efforts), [["low", "high", "max", "default"], ["low", "high"]])
        let r = try XCTUnwrap(http.requests.last)
        XCTAssertEqual(r.httpMethod, "GET")
        XCTAssertEqual(r.url?.path, "/v1/runtimes/orca/agents/opencode/models")
        XCTAssertEqual(r.url?.query, "repo=/Users/me/Projects/carromator")

        // No repo: no query.
        http.on("GET", path, 200, try fixture("agent-models", "orca-opencode"))
        _ = try await c.models(agent: "opencode", runtime: "orca", repo: nil)
        XCTAssertEqual(http.requests.last?.url?.absoluteString, path)
    }

    /// OVERSIRE-1144: the pace page of home. `account` goes in the query. An old home gives 404; a member keeps the home text.
    func testPaceReadsThePageAndSendsTheAccount() async throws {
        let http = RecordedHTTP()
        let page = try fixture("pace-page", "mixed")
        http.on("GET", base + "/v1/pace", 200, page)
        http.on("GET", base + "/v1/pace?account=opencode-9c4e7a1b3d5f2ad8", 200, page)
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: http)
        let all = try await c.pace()
        XCTAssertEqual(all.accounts.map(\.state), [.atReserve, .ahead, .ahead, .unread])
        XCTAssertEqual(all.settings, PaceSettings.defaults)
        XCTAssertNil(http.requests.last?.url?.query)
        _ = try await c.pace(account: "opencode-9c4e7a1b3d5f2ad8")
        XCTAssertEqual(http.requests.last?.url?.query, "account=opencode-9c4e7a1b3d5f2ad8")

        var out = PaceSettings.defaults
        out.on = false
        out.revision = 1
        out.via = "app@mbp"
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        http.on("PUT", base + "/v1/pace/settings", 200, String(decoding: try enc.encode(out), as: UTF8.self))
        let saved = try await c.setPaceSettings(out)
        XCTAssertEqual(saved, out)
        XCTAssertEqual(try DaemonClient.decode(http.requests.last!.httpBody!) as PaceSettings, out)

        for (status, body, check) in [(404, "", { (e: ProviderError) in e == .notFound }),
                                      (409, #"{"error":"mini is home"}"#, { (e: ProviderError) in e == .vendor(code: "409", message: "mini is home") })] {
            http.on("GET", base + "/v1/pace", status, body)
            do {
                _ = try await c.pace()
                XCTFail("no error for \(status)")
            } catch let e as ProviderError {
                XCTAssertTrue(check(e), "\(e)")
            }
        }
    }

    /// OVERSIRE-1099: the log of autopilot reads the `autopilot.*` rows of the home daemon. A cursor of 0 sends no `after`.
    func testEventRowsReadsTheAutopilotKinds() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/events/rows?kinds=autopilot.*&limit=500", 200, try fixture("event-page", "tree"))
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: http)
        let page = try await c.eventRows(kinds: ["autopilot.*"], project: nil, since: nil, after: 0, limit: 500)
        XCTAssertEqual(page.events.count, 4)
        XCTAssertEqual(page.head, 4120)
        let r = try XCTUnwrap(http.requests.last)
        XCTAssertEqual(r.httpMethod, "GET")
        XCTAssertEqual(r.url?.path, "/v1/events/rows")
        XCTAssertEqual(URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems?.map { "\($0.name)=\($0.value ?? "")" }, ["kinds=autopilot.*", "limit=500"])
    }
}
