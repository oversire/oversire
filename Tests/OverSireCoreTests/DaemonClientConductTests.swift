import XCTest
import OverSireCore
import OverSireTestKit

/// The /v1/runs routes of the client, on the fixtures of conduct.json.
final class DaemonClientConductTests: XCTestCase {
    private let base = "http://127.0.0.1:7690"
    private let id = ConductRunID(rawValue: "r-4a44bd")

    private func body(_ type: String, _ name: String, file: String = #filePath) throws -> String {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"), encoding: .utf8)
    }

    private func fixture<T: Decodable>(_: T.Type, _ type: String, _ name: String) throws -> T { try DaemonClient.decode(Data(try body(type, name).utf8)) }

    private func client(_ http: any HTTPTransport) -> DaemonClient { DaemonClient(base: DaemonClient.loopback, token: nil, http: http) }

    private func sent(_ http: RecordedHTTP) throws -> [String: Any] {
        let data = try XCTUnwrap(http.requests.last?.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRunsReadsOpenRuns() async throws {
        let daemon = FakeDaemon(machine: "mbp")
        var done = try fixture(ConductRun.self, "conduct-run", "done")
        done.id = "r-done"
        daemon.conductRuns = [done, try fixture(ConductRun.self, "conduct-run", "held")]
        let c = client(daemon)
        let open = try await c.conductRuns(open: true)
        XCTAssertEqual(open.map(\.id.rawValue), [id.rawValue])
        XCTAssertEqual(daemon.requests.last?.url?.query, "open=1")
        let all = try await c.conductRuns(open: false)
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(daemon.requests.last?.url?.query, nil)
        let one = try await c.conductRun(id)
        XCTAssertEqual(one.tickets?.count, 7)
        XCTAssertEqual(daemon.calls.suffix(2), ["GET /v1/runs", "GET /v1/runs/\(id.rawValue)"])
        daemon.conductRuns = nil
        do {
            _ = try await c.conductRun("r-none")
            XCTFail("an old home gives 404")
        } catch let e as ProviderError { XCTAssertEqual(e, .notFound) }
    }

    func testPreviewStartsNothing() async throws {
        let daemon = FakeDaemon(machine: "mbp")
        daemon.conductRuns = []
        daemon.conductPreview = try fixture(ConductPreview.self, "conduct-preview", "with-forecast")
        let c = client(daemon)
        let p = try await c.previewRun(try fixture(ConductStart.self, "conduct-start", "subagents"))
        XCTAssertEqual(p.allowed, 4)
        XCTAssertEqual(p.lines?.count, 7)
        let b = try XCTUnwrap(daemon.body(of: "POST /v1/runs"))
        XCTAssertEqual(b["dryRun"] as? Bool, true)
        XCTAssertNil(b["launch"])
        XCTAssertEqual(daemon.conductRuns, [], "a dry run makes no run")
    }

    func testLaunchSendsLaunch() async throws {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/runs", 202, headers: [:], try body("conduct-launched", "opencode"))
        let l = try await client(http).launchRun(try fixture(ConductStart.self, "conduct-start", "subagents"))
        XCTAssertEqual(l.key, "conduct:r-4a44bd")
        XCTAssertEqual(l.machine, "mbp")
        let b = try sent(http)
        XCTAssertEqual(b["launch"] as? Bool, true)
        XCTAssertNil(b["dryRun"])
    }

    func testActPostsTheAction() async throws {
        let daemon = FakeDaemon(machine: "mbp")
        daemon.conductRuns = [try fixture(ConductRun.self, "conduct-run", "held")]
        let c = client(daemon)
        let paused = try await c.act(.pause, on: id)
        XCTAssertEqual(paused.state, .paused)
        XCTAssertEqual(daemon.calls.last, "POST /v1/runs/\(id.rawValue)/pause")
        let resumed = try await c.act(.resume, on: id)
        XCTAssertEqual(resumed.state, .running)
        let stopped = try await c.act(.stop, on: id)
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertEqual(daemon.conductRuns?.map(\.id.rawValue), ["r-4a44bd"], "the three actions change the one run")
    }

    func testAWrongStateIsAConflict() async throws {
        let daemon = FakeDaemon(machine: "mbp")
        daemon.conductRuns = [try fixture(ConductRun.self, "conduct-run", "done")]
        do {
            _ = try await client(daemon).act(.pause, on: id)
            XCTFail("a done run cannot pause")
        } catch let e as ProviderError { XCTAssertEqual(e, .vendor(code: "409", message: "Only a running run can pause. The run is done.")) }
    }
}
