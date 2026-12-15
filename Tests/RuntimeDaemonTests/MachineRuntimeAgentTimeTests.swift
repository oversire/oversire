import Foundation
import OverSireCore
import OverSireTestKit
import RuntimeDaemon
import XCTest

final class MachineRuntimeAgentTimeTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func daemon(features: [String]) -> (FakeDaemon, MachineRuntime) {
        let fake = FakeDaemon(machine: "mini")
        fake.info.features = features
        return (fake, MachineRuntime(machine: "mini", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: fake)))
    }

    func testAgentTimeForwards() async throws {
        let (fake, rt) = daemon(features: [DaemonInfo.agentTime])
        let want: AgentTimePage = try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("Contract/fixtures/agent-time-page/item.json")))
        var asked: AgentTimeQuery?
        fake.agentTime = { q in asked = q; return want }
        let since = Date(timeIntervalSince1970: 1_793_000_000.123)
        let got = try await rt.agentTime(AgentTimeQuery(key: "OVERSIRE-862", tree: true, agent: "main", since: since))
        XCTAssertEqual(got, want)
        XCTAssertEqual(fake.calls, ["GET /v1/whoami", "GET /v1/items/OVERSIRE-862/time"])
        XCTAssertEqual(fake.timeQueries.first?.queryItems?.map(\.name), ["tree", "agent", "since"])
        XCTAssertEqual(fake.timeQueries.first?.queryItems?.last?.value, "2026-10-26T07:33:20.123Z")
        XCTAssertEqual(asked?.tree, true)
        XCTAssertEqual(asked?.agent, "main")
    }

    func testAgentSpansSendsAfter() async throws {
        let (fake, rt) = daemon(features: [DaemonInfo.agentTime])
        let want: AgentSpanPage = try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("Contract/fixtures/agent-span-page/turn.json")))
        var after: Int?
        fake.agentSpans = { _, a in after = a; return want }
        let got = try await rt.agentSpans(AgentSpanQuery(key: "OVERSIRE-862"), after: 3)
        XCTAssertEqual(got, want)
        XCTAssertEqual(after, 3)
        XCTAssertEqual(fake.timeQueries.first?.queryItems?.map(\.name), ["after", "limit"])
    }

    func testNoFeatureIsNotFound() async throws {
        let (fake, rt) = daemon(features: [])
        fake.agentTime = { q in AgentTimePage(key: q.key, total: AgentTimeSplit(), activeMs: 0, idleMs: 0, openMs: 0) }
        do {
            _ = try await rt.agentTime(AgentTimeQuery(key: "K-1"))
            XCTFail("no feature gives a page")
        } catch ProviderError.notFound {}
        XCTAssertEqual(fake.calls, ["GET /v1/whoami"])

        let (old, rt2) = daemon(features: [DaemonInfo.agentTime])
        do {
            _ = try await rt2.agentSpans(AgentSpanQuery(key: "K-1"), after: nil)
            XCTFail("a 404 gives spans")
        } catch ProviderError.notFound {}
        XCTAssertEqual(old.calls.last, "GET /v1/items/K-1/spans")
    }

    func testTieTimeNeedsTheFeature() async throws {
        let req = AgentSpanTieRequest(item: "K-1", session: "9e4b2d61", agent: "main")
        let (none, rt) = daemon(features: [DaemonInfo.agentTime])
        none.timeTie = { r in AgentSpanTieResult(item: r.item, session: r.session, spans: 1, usage: 0) }
        do {
            _ = try await rt.tieTime(req)
            XCTFail("no feature ties")
        } catch ProviderError.notFound {}
        XCTAssertEqual(none.calls, ["GET /v1/whoami"])
        let ready = try await rt.timeTieReady()
        XCTAssertFalse(ready)

        let (fake, rt2) = daemon(features: [DaemonInfo.agentTime, DaemonInfo.agentTimeTie])
        fake.timeTie = { r in AgentSpanTieResult(item: r.item, session: r.session + "-full", spans: 3, usage: 2) }
        let got = try await rt2.tieTime(req)
        XCTAssertEqual(got, AgentSpanTieResult(item: "K-1", session: "9e4b2d61-full", spans: 3, usage: 2))
        XCTAssertEqual(fake.calls, ["GET /v1/whoami", "POST /v1/spans/ties"])
        XCTAssertEqual(fake.timeTieRequests, [req])
    }
}
