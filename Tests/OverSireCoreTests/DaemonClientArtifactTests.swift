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
        http.on("GET", base + "/v1/artifacts/ACME-142/ui-preview", 200, try body("artifact-detail", "three-versions"))
        let det = try await client(http).artifact("ACME-142", name: "ui-preview")
        XCTAssertEqual(det.artifact.name, "ui-preview")
        XCTAssertEqual(det.versions.count, 3)
    }

    func testPublishPostsToTheArtifact() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/artifacts/ACME-142/ui-preview/publish", 200, try body("artifact-answer", "done"))
        let ans = try await client(http).publishArtifact("ACME-142", name: "ui-preview")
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
        http.on("POST", base + "/v1/artifacts/ACME-142/plan/shared", 200, try body("artifact-row", "claude-static"))
        let row = try await client(http).artifactShared("ACME-142", name: "plan")
        XCTAssertEqual(row.name, "plan")
        XCTAssertEqual(http.requests.last?.httpMethod, "POST")
    }

    func testTargetsGetAndPut() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/artifact-targets", 200, try body("artifact-targets", "projects"))
        let t = try await client(http).artifactTargets()
        XCTAssertEqual(t.projects["ACME"], "claude:btd")
        XCTAssertEqual(t.trebi, false)
        http.on("PUT", base + "/v1/artifact-targets", 200, try body("artifact-targets", "projects"))
        let back = try await client(http).putArtifactTargets(t)
        XCTAssertEqual(back, t)
        XCTAssertEqual(http.requests.last?.httpMethod, "PUT")
        XCTAssertEqual(try sent(http), try fixture("artifact-targets", "projects"))
    }

    func testAnOldDaemonIsNotFound() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/artifacts", 404, #"{"error":"not_found"}"#)
        do {
            _ = try await client(http).artifacts()
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .notFound)
        }
    }
}
