import XCTest
import OverSireCore
import OverSireTestKit

final class VerifyClientTests: XCTestCase {
    private let base = "http://127.0.0.1:7690"

    private func body(_ type: String, _ name: String, file: String = #filePath) throws -> String {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"), encoding: .utf8)
    }

    private func client(_ http: RecordedHTTP) -> DaemonClient { DaemonClient(base: DaemonClient.loopback, token: nil, http: http) }

    func testReadsARun() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/verify/runs/vr_1b2c3d4e5f607182", 200, try body("verify-run", "failed"))
        let run = try await client(http).verifyRun("vr_1b2c3d4e5f607182")
        XCTAssertEqual(run.failedTests?.count, 2)
        XCTAssertEqual(run.dir, "/Users/dev/cli/wire")
    }

    func testAnUnknownRunIsNotFound() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/verify/runs/vr_x", 404, #"{"error":"no such run"}"#)
        do {
            _ = try await client(http).verifyRun("vr_x")
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .notFound)
        }
    }

    func testReadsTheLogFromAnOffsetWithAWait() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/verify/runs/vr_1/log?after=4096&wait=25s", 200, try body("verify-log", "done"))
        let log = try await client(http).verifyLog("vr_1", after: 4096, wait: 25)
        XCTAssertTrue(log.done)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(http.requests.last).timeoutInterval, 35)
    }

    func testTheWaitStopsAt30Seconds() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/verify/runs/vr_1/log?after=0&wait=30s", 200, try body("verify-log", "more"))
        _ = try await client(http).verifyLog("vr_1", after: 0, wait: 99)
        XCTAssertEqual(try XCTUnwrap(http.requests.last).timeoutInterval, 40)
    }
}
