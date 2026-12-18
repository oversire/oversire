import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireSync

final class GroupJoinTests: XCTestCase {
    func testFramesParse() throws {
        let result = DaemonFrame.parse(#"{"type":"joinResult","host":"100.97.81.23:7690","request":"r-1","status":"denied"}"#)
        XCTAssertEqual(result, .joinResult(JoinResultFrame(host: "100.97.81.23:7690", request: "r-1", status: .denied)))
        XCTAssertNil(DaemonFrame.parse(#"{"type":"poke"}"#))
        XCTAssertNil(DaemonFrame.parse("pong"))
        guard case .lease(let l)? = DaemonFrame.parse(#"{"type":"lease","lease":{"name":"automations","holder":"dev-1","holderName":"mbp","epoch":2,"until":"2026-10-24T22:30:00Z"}}"#) else {
            return XCTFail("no lease frame")
        }
        XCTAssertEqual(l.holderName, "mbp")
        XCTAssertEqual(l.epoch, 2)
        let run = String(decoding: try contractFixture("runbook-run", "gate"), as: UTF8.self)
        guard case .runbookRun(let r)? = DaemonFrame.parse(#"{"type":"runbookRun","run":"# + run + "}") else {
            return XCTFail("no runbookRun frame")
        }
        XCTAssertEqual(r.state, .gate)
        XCTAssertEqual(r.current, "implement")
    }

    func testParsesVerifyFindingFrame() throws {
        let frame = String(decoding: try contractFixture("verify-finding-frame", "new"), as: UTF8.self)
        guard case .verifyFinding(let f)? = DaemonFrame.parse(frame) else { return XCTFail("no verifyFinding frame") }
        XCTAssertEqual(f.state, .new)
        let run = String(decoding: try contractFixture("verify-frame", "run"), as: UTF8.self)
        guard case .verifyRun(let r)? = DaemonFrame.parse(run) else { return XCTFail("no verify frame") }
        XCTAssertFalse(r.id.isEmpty)
    }

    func testParsesVerifyPlacementFrame() throws {
        let frame = String(decoding: try contractFixture("verify-placement-frame", "changed"), as: UTF8.self)
        guard case .verifyPlacement(let p)? = DaemonFrame.parse(frame) else { return XCTFail("no verifyPlacement frame") }
        XCTAssertEqual(p.order, ["mini", "mbp", "mba"])
        XCTAssertEqual(p.place, .all)
        XCTAssertNil(DaemonFrame.parse(#"{"type":"verifyPlacement"}"#))
    }

    func testParsesArtifactFrame() throws {
        let frame = String(decoding: try contractFixture("artifact-frame", "changed"), as: UTF8.self)
        guard case .artifact(let f)? = DaemonFrame.parse(frame) else { return XCTFail("no artifact frame") }
        XCTAssertEqual(f, ArtifactFrame(id: "ui-preview-7k2q", tickets: ["ACME-142"]))
        XCTAssertNil(DaemonFrame.parse(#"{"type":"artifact"}"#), "a frame with no key is bad")
        XCTAssertNil(DaemonFrame.parse(#"{"type":"artifact","key":"ACME-142"}"#), "a frame with no name is bad")
    }

    func testMirrorFrameParses() throws {
        let frame = String(decoding: try contractFixture("mirror-frame", "frame"), as: UTF8.self)
        guard case .mirror(let m)? = DaemonFrame.parse(frame) else { return XCTFail("no mirror frame") }
        XCTAssertEqual(m.head, 14)
        XCTAssertEqual(m.epoch, "e7c1a9f04b2d4c58")
    }

    func testParseCIFrame() throws {
        let frame = String(decoding: try contractFixture("ci-frame", "watches"), as: UTF8.self)
        guard case .ci(let f)? = DaemonFrame.parse(frame) else { return XCTFail("no ci frame") }
        XCTAssertEqual(f.watches.count, 2)
        XCTAssertEqual(f.watches.first?.pr, 86)
        XCTAssertNil(DaemonFrame.parse(#"{"type":"ci","event":"later","watches":[]}"#))
        XCTAssertNil(DaemonFrame.parse(#"{"type":"ci","event":"watches"}"#))
    }

    func testDecodeAppCall() throws {
        let call = String(decoding: try contractFixture("app-call", "call"), as: UTF8.self)
        guard case .appCall(let c)? = DaemonFrame.parse(#"{"type":"appCall","call":"# + call + "}") else {
            return XCTFail("no appCall frame")
        }
        XCTAssertEqual(c.action, "epic.addItems")
        XCTAssertEqual(c.agent, "codex")
        XCTAssertEqual(c.args["keys"], .array([.string("OVERSIRE-484"), .string("OVERSIRE-485")]))
        XCTAssertNil(DaemonFrame.parse(#"{"type":"appCall","call":{"id":"x"}}"#))
    }

    func testAnOpenRouteFrameParsesAndAFrameWithoutAPathGivesNil() throws {
        let frame = String(decoding: try contractFixture("open-route-frame", "frame"), as: UTF8.self)
        guard case .openRoute(let o)? = DaemonFrame.parse(frame) else { return XCTFail("no openRoute frame") }
        XCTAssertEqual(o.path, "item/OVERSIRE-400/changes")
        XCTAssertEqual(o.focus, "OVERSIRE-402")
        XCTAssertEqual(o.source, .web)
        XCTAssertEqual(o.daemon, "mbp")
        XCTAssertNil(DaemonFrame.parse(#"{"type":"openRoute","open":{"id":"o-1","source":"cli","daemon":"mbp"}}"#))
    }

    func testDecodeMemberCall() throws {
        let call = String(decoding: try contractFixture("member-call", "status"), as: UTF8.self)
        guard case .memberCall(let c)? = DaemonFrame.parse(#"{"type":"memberCall","call":"# + call + "}") else {
            return XCTFail("no memberCall frame")
        }
        XCTAssertEqual(c.action, "item.setStatus")
        XCTAssertEqual(c.from.machine, "mba")
        XCTAssertNil(DaemonFrame.parse(#"{"type":"memberCall","call":{"id":"x"}}"#))
    }

    func testReasonUsesTheErrorOfTheBody() {
        XCTAssertEqual(DaemonClient.reason(DaemonClient.refusal(409, Data(#"{"error":"group: this machine is in a group"}"#.utf8))),
                       "This machine is in a group.")
        XCTAssertEqual(DaemonClient.reason(ProviderError.forbidden), "The code is not valid or was used.")
    }

    func testRefusalKeepsTheDaemonText() {
        let allow = DaemonClient.refusal(403, Data(#"{"error":"The allow list has no repo /src/a."}"#.utf8))
        XCTAssertEqual(allow, .vendor(code: "forbidden", message: "The allow list has no repo /src/a."))
        XCTAssertEqual(allow.message, "The allow list has no repo /src/a.")
        XCTAssertEqual(DaemonClient.refusal(403, Data()), .forbidden)
        XCTAssertEqual(DaemonClient.refusal(500, Data("boom".utf8)), .vendor(code: "500", message: "boom"))
    }

    func testGroupRoutes() async throws {
        let mbp = MachineName("mbp"), mba = MachineName("mba")
        let d = FakeDaemon(machine: "mbp", group: Group(id: "g", name: "My machines", home: mbp, version: 1,
            members: [GroupMember(machine: mbp, host: "mbp", addrs: [], port: 7690, roles: [], joinedAt: Date()),
                      GroupMember(machine: mba, host: "mba", addrs: [], port: 7690, roles: [], joinedAt: Date())], devices: []))
        d.hooks = [HarnessHooks(name: "claude", hooks: .missing)]
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: d)
        let invite = try await c.invite()
        XCTAssertEqual(invite.code, "K7Q2-M9XD")
        let move = try await c.setHome("mba")
        XCTAssertNil(move.warning)
        XCTAssertEqual(d.body(of: "POST /v1/group/home")?["machine"] as? String, "mba")
        try await c.remove("mba")
        XCTAssertEqual(d.calls.last, "DELETE /v1/group/members/mba")
        let added = try await c.hooks(install: ["claude"])
        XCTAssertEqual(added.first?.hooks, .installed)
        let removed = try await c.removeHooks(["claude"])
        XCTAssertEqual(removed.first?.hooks, .missing)
        XCTAssertEqual(d.body(of: "DELETE /v1/hooks/install")?["harnesses"] as? [String], ["claude"])
    }

    func testHookSettings() async throws {
        let d = FakeDaemon(machine: "mbp")
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: d)
        let first = try await c.hookSettings()
        XCTAssertTrue(first.ciRedirect)
        let set = try await c.setHookSettings(HookSettings(ciRedirect: false))
        XCTAssertFalse(set.ciRedirect)
        XCTAssertEqual(d.body(of: "PUT /v1/hooks/settings")?["ciRedirect"] as? Bool, false)
        let again = try await c.hookSettings()
        XCTAssertFalse(again.ciRedirect)
        d.hookSettings = nil
        do {
            _ = try await c.hookSettings()
            XCTFail("an old daemon has no settings route")
        } catch ProviderError.notFound {}
    }
}
