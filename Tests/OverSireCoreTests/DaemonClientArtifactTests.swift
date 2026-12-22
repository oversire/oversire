import XCTest
import OverSireCore
import OverSireTestKit

final class DaemonClientArtifactTests: XCTestCase {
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

    private func fixture(_ type: String, _ name: String) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try body(type, name).utf8)) as? NSDictionary)
    }

    func testArtifactsSendsTheItemFilter() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/artifacts?item=ACME-142", 200, try body("artifacts-page", "two"))
        let page = try await client(http).artifacts(item: "ACME-142")
        XCTAssertEqual(page.artifacts.count, 2)
        XCTAssertEqual(http.requests.last?.url?.query, "item=ACME-142")
    }

    func testArtifactsSendsTheProjectFilter() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/artifacts?project=ACME", 200, try body("artifacts-page", "two"))
        _ = try await client(http).artifacts(project: "ACME")
        XCTAssertEqual(http.requests.last?.url?.query, "project=ACME")
    }

    func testArtifactSendsThePath() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/artifacts/ui-preview-7k2q", 200, try body("artifact-detail", "three-versions"))
        let det = try await client(http).artifact("ui-preview-7k2q")
        XCTAssertEqual(det.artifact.name, "ui-preview")
        XCTAssertEqual(det.versions.count, 3)
    }

    func testPublishPostsToTheArtifact() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/artifacts/ui-preview-7k2q/publish", 200, try body("artifact-answer", "done"))
        let ans = try await client(http).publishArtifact("ui-preview-7k2q")
        XCTAssertEqual(ans.next.next, "done")
        XCTAssertEqual(http.requests.last?.httpMethod, "POST")
    }

    func testMovePostsTheBody() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/artifacts/move", 200, try body("artifact-move-result", "mixed"))
        let r = try await client(http).moveArtifacts(ArtifactMove(to: "mac", project: "ACME"))
        XCTAssertEqual(r.moved.count, 1)
        XCTAssertEqual(r.kept.count, 1)
        XCTAssertEqual(try sent(http), try fixture("artifact-move", "project"))
    }

    func testSharedPostsToTheArtifact() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/artifacts/flow-9x3m/shared", 200, try body("artifact-row", "claude-static"))
        let row = try await client(http).artifactShared("flow-9x3m")
        XCTAssertEqual(row.name, "plan")
        XCTAssertEqual(http.requests.last?.httpMethod, "POST")
    }

    func testTicketsRoute() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/artifacts/ui-preview-7k2q/tickets", 200, try body("artifact-row", "mac-published"))
        let row = try await client(http).setArtifactTickets("ui-preview-7k2q", ArtifactTickets(add: ["A-1"]))
        XCTAssertEqual(row.id, "ui-preview-7k2q")
        XCTAssertEqual(http.requests.last?.httpMethod, "POST")
        XCTAssertEqual(try sent(http), ["add": ["A-1"]] as NSDictionary)
    }

    func testSharesRoutes() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/artifacts/ui-preview-7k2q/shares", 200, try body("artifact-shares-page", "two"))
        let page = try await client(http).artifactShares("ui-preview-7k2q")
        XCTAssertEqual(page.shares.count, 2)
        XCTAssertEqual(http.requests.last?.httpMethod, "GET")

        http.on("POST", base + "/v1/artifacts/ui-preview-7k2q/shares", 201, try body("artifact-share", "latest"))
        let share = try await client(http).makeArtifactShare("ui-preview-7k2q", ArtifactShareNew(scope: .tailnet, reuse: true))
        XCTAssertEqual(share.url, "http://mbp.tail8ed2.ts.net:7690/share/s-1a2b3c4d")
        XCTAssertEqual(try sent(http), ["scope": "tailnet", "reuse": true] as NSDictionary)

        http.on("POST", base + "/v1/artifacts/ui-preview-7k2q/shares/s-1a2b3c4d/revoke", 200, try body("artifact-share", "version-revoked"))
        let revoked = try await client(http).revokeArtifactShare("ui-preview-7k2q", share: "s-1a2b3c4d")
        XCTAssertNotNil(revoked.revokedAt)
    }

    func testArtifactsSendsTheLimit() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/artifacts?limit=100", 200, try body("artifacts-page", "two"))
        _ = try await client(http).artifacts(limit: 100)
        XCTAssertEqual(http.requests.last?.url?.query, "limit=100")
    }

    func testTargetsGetAndPut() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/artifact-targets", 200, try body("artifact-targets", "projects"))
        let t = try await client(http).artifactTargets()
        XCTAssertEqual(t.projects["ACME"], "claude:btd")
        http.on("PUT", base + "/v1/artifact-targets", 200, try body("artifact-targets", "projects"))
        let back = try await client(http).putArtifactTargets(t)
        XCTAssertEqual(back, t)
        XCTAssertEqual(http.requests.last?.httpMethod, "PUT")
        XCTAssertEqual(try sent(http), try fixture("artifact-targets", "projects"))
    }

    /// OVERSIRE-1124: GET reads the link page. POST sends one of session, here or clear. A 409 keeps the message of the daemon.
    func testSessionRoutes() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/artifacts/ui-preview-7k2q/session", 200, try body("artifact-session-page", "linked-live"))
        let page = try await client(http).artifactSession("ui-preview-7k2q")
        XCTAssertEqual(page.link.state, .live)
        XCTAssertEqual(page.sessions.count, 2)

        http.on("POST", base + "/v1/artifacts/ui-preview-7k2q/session", 200, try body("artifact-session-page", "linked-live"))
        _ = try await client(http).setArtifactSession("ui-preview-7k2q", ArtifactSessionSet(session: "tab-1:leaf-1"))
        XCTAssertEqual(http.requests.last?.httpMethod, "POST")
        XCTAssertEqual(try sent(http), try fixture("artifact-session-set", "set"))

        http.on("POST", base + "/v1/artifacts/ui-preview-7k2q/session", 409, #"{"error":"The session s-1 ended. Link a running session."}"#)
        do {
            _ = try await client(http).setArtifactSession("ui-preview-7k2q", ArtifactSessionSet(clear: true))
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "409", message: "The session s-1 ended. Link a running session."))
        }
    }

    func testAnOldDaemonIsNotFound() async throws {
        let reads: [(String, (DaemonClient) async throws -> Void)] = [
            ("/v1/artifacts", { _ = try await $0.artifacts() }),
            ("/v1/artifacts/ui-preview-7k2q/session", { _ = try await $0.artifactSession("ui-preview-7k2q") }),
        ]
        for (path, read) in reads {
            let http = RecordedHTTP()
            http.on("GET", base + path, 404, #"{"error":"not_found"}"#)
            do {
                try await read(client(http))
                XCTFail("no error")
            } catch let e as ProviderError {
                XCTAssertEqual(e, .notFound)
            }
        }
    }
}
