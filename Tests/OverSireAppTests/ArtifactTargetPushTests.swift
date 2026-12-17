import XCTest
import OverSireCore
@testable import OverSireApp

/// The push of the project artifact targets to the daemons (OVERSIRE-700).
@MainActor
final class ArtifactTargetPushTests: XCTestCase {
    private var saved: ProjectsConfig!

    override func setUp() async throws {
        saved = PROJECTS_CFG
        var cfg = ProjectsConfig()
        cfg.setLocal("ACME", { var l = cfg.local("ACME"); l.artifacts = "claude:btd"; return l }())
        cfg.setLocal("WEB", { var l = cfg.local("WEB"); l.artifacts = "trebi"; return l }())
        PROJECTS_CFG = cfg
    }

    override func tearDown() async throws { PROJECTS_CFG = saved }

    private func clients(_ http: ArtifactFakeHTTP) -> [DaemonClient] {
        [DaemonClient(base: URL(string: "http://mba:7690")!, token: nil, http: http),
         DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: http)]
    }

    /// Waits until `cond` holds.
    private func until(_ cond: @autoclosure () -> Bool) async {
        for _ in 0..<200 {
            if cond() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testAChangePushesTheTargetsToEachClient() async {
        let http = ArtifactFakeHTTP()
        let p = ArtifactTargetPush(clients: { self.clients(http) }, triggers: [ArtifactTargetPush.changed])
        p.delay = 0
        p.owner = { true }
        NotificationCenter.default.post(name: ArtifactTargetPush.changed, object: nil)
        await until(http.puts().count == 2)
        let puts = http.puts()
        XCTAssertEqual(puts.count, 2)
        for t in puts {
            XCTAssertEqual(t.projects, ["ACME": "claude:btd", "WEB": "trebi"], "only the project targets, no account list")
            let raw = String(decoding: http.calls.first { $0.method == "PUT" && $0.url.contains("mba") }?.body ?? Data(), as: UTF8.self)
            XCTAssertFalse(raw.contains("accounts"), raw)
        }
        // The same targets go once.
        NotificationCenter.default.post(name: ArtifactTargetPush.changed, object: nil)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(http.puts().count, 2)
    }

    func testAFailedClientGetsARetryAtTheNextChange() async {
        let http = ArtifactFakeHTTP()
        http.putStatus["mbp"] = 500
        let p = ArtifactTargetPush(clients: { self.clients(http) }, triggers: [])
        p.owner = { true }
        p.push()
        await until(http.puts().count == 2)
        http.putStatus["mbp"] = nil
        p.push()
        await until(http.puts().count == 3)
        let hosts = http.calls.filter { $0.method == "PUT" }.map { URL(string: $0.url)!.host! }
        XCTAssertEqual(hosts.sorted(), ["mba", "mbp", "mbp"], "the client that failed gets the targets at the next change")
    }

    func testAClientDoesNotPush() async {
        let http = ArtifactFakeHTTP()
        let p = ArtifactTargetPush(clients: { self.clients(http) }, triggers: [])
        p.owner = { false }
        p.push()
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(http.calls.isEmpty, "a client has the shared settings of home and sends nothing")
    }
}
