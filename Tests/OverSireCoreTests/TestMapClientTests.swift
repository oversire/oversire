import XCTest
import OverSireCore
import OverSireTestKit

final class TestMapClientTests: XCTestCase {
    private let base = "http://127.0.0.1:7690"

    private func body(_ type: String, _ name: String, file: String = #filePath) throws -> String {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"), encoding: .utf8)
    }

    private func client(_ http: RecordedHTTP) -> DaemonClient { DaemonClient(base: DaemonClient.loopback, token: nil, http: http) }

    private func sent(_ http: RecordedHTTP) throws -> [String: Any] {
        let data = try XCTUnwrap(http.requests.last?.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testReadsTheMapsOfARepo() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/test-maps?repo=oversire/cli", 200, try body("test-maps-page", "one"))
        http.on("GET", base + "/v1/test-maps?prefix=oversire/", 200, #"{"maps":[]}"#)
        let page = try await client(http).testMaps(repo: "oversire/cli")
        XCTAssertEqual(page.maps.first?.map.repo, "oversire/cli")
        let none = try await client(http).testMaps(prefix: "oversire/")
        XCTAssertTrue(none.maps.isEmpty)
    }

    func testSavesAMapWithItsBase() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/test-maps?repo=oversire/cli", 200, try body("test-map", "go-adapter"))
        let suite = TestMapSuite(id: "go:.", kind: .go, root: ".")
        let map = try await client(http).saveTestMap(repo: "oversire/cli", base: 3, state: .active, suites: [suite], project: "OVERSIRE")
        XCTAssertEqual(map.repo, "oversire/cli")
        let b = try sent(http)
        XCTAssertEqual(b["base"] as? Int, 3)
        XCTAssertEqual(b["project"] as? String, "OVERSIRE")
        XCTAssertEqual(http.requests.last?.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    func testAStaleSaveKeepsTheDaemonText() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/test-maps?repo=oversire/cli", 409, #"{"error":"The map is at revision 4."}"#)
        do {
            _ = try await client(http).saveTestMap(repo: "oversire/cli", base: 3, state: .active, suites: [], project: nil)
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "409", message: "The map is at revision 4."))
        }
    }

    func testEscapesTheRepoInTheQuery() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/test-maps/outline?repo=a%26b/c%2Bd", 200, try body("test-map-outline", "basic"))
        let outline = try await client(http).testMapOutline(repo: "a&b/c+d")
        XCTAssertEqual(outline.repo, "fritz/site")
    }

    func testReadsTheHistoryAndARevision() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/test-maps/history?repo=oversire/oversire&limit=20", 200, try body("test-map-history", "two"))
        http.on("GET", base + "/v1/test-maps/revision?repo=oversire/oversire&rev=2", 200, try body("test-map-revision", "restored"))
        let revs = try await client(http).testMapHistory(repo: "oversire/oversire", limit: 20)
        XCTAssertEqual(revs.count, 2)
        let rev = try await client(http).testMapRevision(repo: "oversire/oversire", revision: 2)
        XCTAssertEqual(rev.action, .restored)
    }

    func testRestoresProposesAndDecides() async throws {
        let http = RecordedHTTP()
        let map = try body("test-map", "ai-pending")
        http.on("POST", base + "/v1/test-maps/restore?repo=oversire/cli", 200, map)
        http.on("POST", base + "/v1/test-maps/proposal?repo=oversire/cli", 200, map)
        http.on("POST", base + "/v1/test-maps/decide?repo=oversire/cli", 200, map)
        let c = client(http)
        _ = try await c.restoreTestMap(repo: "oversire/cli", revision: 1, base: 2, project: nil)
        XCTAssertEqual(try sent(http)["revision"] as? Int, 1)
        let p = TestMapProposal(mode: .check, base: 1, suites: [], at: Date(timeIntervalSince1970: 0))
        let proposed = try await c.proposeTestMap(repo: "oversire/cli", p)
        XCTAssertNotNil(proposed.pending)
        XCTAssertEqual(try sent(http)["mode"] as? String, "check")
        _ = try await c.decideTestMap(repo: "oversire/cli", base: 1, approve: false, suites: nil, project: "OVERSIRE")
        let d = try sent(http)
        XCTAssertEqual(d["approve"] as? Bool, false)
        XCTAssertNil(d["suites"])
    }

    func testRefreshWithNoCheckoutKeepsTheText() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/test-maps/refresh?repo=fritz/site", 404, #"{"error":"There is no checkout of fritz/site on mini."}"#)
        http.on("POST", base + "/v1/test-maps/refresh?repo=oversire/oversire", 200, try body("test-map-view", "swiftpm"))
        do {
            _ = try await client(http).refreshTestMap(repo: "fritz/site")
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "404", message: "There is no checkout of fritz/site on mini."))
        }
        let view = try await client(http).refreshTestMap(repo: "oversire/oversire")
        XCTAssertEqual(view.unmapped?.files, 212)
    }

    func testExplainsATestCommand() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/test-maps/explain", 200, try body("verify-selection", "some"))
        let s = try await client(http).explainTest(dir: "/src/oversire", argv: ["swift", "test"])
        XCTAssertEqual(s.mode, .some)
        XCTAssertEqual(try sent(http)["argv"] as? [String], ["swift", "test"])
    }

    func testReadsAndWritesTheVerifySettings() async throws {
        let http = RecordedHTTP()
        let warn = try body("verify-repo-settings", "warn")
        http.on("GET", base + "/v1/verify/settings?repo=oversire/cli", 200, warn)
        http.on("PUT", base + "/v1/verify/settings?repo=oversire/cli&project=OVERSIRE", 200, warn)
        let c = client(http)
        var s = try await c.verifySettings(repo: "oversire/cli")
        XCTAssertEqual(s.pushCheck, .warn)
        s.pushCheck = .block
        _ = try await c.setVerifySettings(s, project: "OVERSIRE")
        XCTAssertEqual(try sent(http)["pushCheck"] as? String, "block")
    }

    func testReadsTheCIWorkflows() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/ci/workflows?repo=oversire/cli", 200,
                #"{"repo":"oversire/cli","workflows":[{"id":"1","name":"ci"}],"asOf":"2026-12-03T09:00:00Z","source":"poll","stale":false,"degraded":false}"#)
        let wf = try await client(http).ciWorkflows(repo: "oversire/cli")
        XCTAssertEqual(wf.workflows.map(\.name), ["ci"])
    }
}
