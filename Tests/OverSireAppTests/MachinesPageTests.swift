import Cocoa
import XCTest
import OverSireCore
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

private let now = Date(timeIntervalSince1970: 2_000_000)

private func member(_ m: MachineName, _ ip: String, roles: [String] = ["serve"], seen: TimeInterval? = 0, version: String? = nil) -> GroupMember {
    GroupMember(machine: m, host: m.rawValue, addrs: [ip], port: 7690, roles: roles, joinedAt: now.addingTimeInterval(-86400),
                lastSeen: seen.map { now.addingTimeInterval(-$0) }, version: version)
}

private func group(_ members: [GroupMember], home: MachineName = "mbp") -> Group {
    Group(id: "g-1", name: "My machines", home: home, version: 2, members: members, devices: [])
}

private func info(_ m: MachineName, _ ip: String? = nil, roles: [String] = ["serve"]) -> DaemonInfo {
    DaemonInfo(machine: m, version: "0.4.0", contract: 1, roles: roles, runtimes: ["orca"], harnesses: [],
               listen: .init(loopback: "127.0.0.1:7690", tailscale: ip.map { $0 + ":7690" }))
}

private func client(_ d: FakeDaemon) -> DaemonClient { DaemonClient(base: DaemonClient.loopback, token: nil, http: d) }

// MARK: JoinFlow

@MainActor
final class JoinFlowTests: XCTestCase {
    private func flow(local: FakeDaemon, remote: [String: FakeDaemon] = [:]) -> JoinFlow {
        let f = JoinFlow(local: client(local), machines: nil, http: local, thisMachine: "mba") { host in
            let d = remote[host] ?? { let x = FakeDaemon(machine: host); x.online = false; return x }()
            return DaemonClient(base: URL(string: "http://\(host):7690")!, token: nil, http: d)
        }
        f.pollEvery = .milliseconds(20)
        return f
    }

    func testFoundPathGoesFromWaitingToJoined() async {
        let local = FakeDaemon(machine: "mba", group: group([member("mba", "100.71.4.12")], home: "mba"))
        local.asked = JoinPending(request: "r-1", confirm: "4821", expiresAt: now.addingTimeInterval(300))
        let f = flow(local: local)
        var joined = 0
        f.onJoined = { _ in joined += 1 }
        await f.join(found: info("mbp", "100.97.81.23"))
        XCTAssertEqual(f.phase, .waiting(confirm: "4821", host: "mbp"))
        XCTAssertEqual(local.body(of: "POST /v1/group/ask")?["host"] as? String, "100.97.81.23:7690")
        f.received(JoinResultFrame(host: "mbp", request: "other", status: .approved))
        XCTAssertEqual(f.phase, .waiting(confirm: "4821", host: "mbp"), "a frame of another request does nothing")
        f.received(JoinResultFrame(host: "mbp", request: "r-1", status: .approved))
        XCTAssertEqual(f.phase, .joined(machine: "mbp"))
        XCTAssertEqual(joined, 1)
    }

    func testWithoutAFrameTheGroupTellsTheEnd() async throws {
        let local = FakeDaemon(machine: "mba", group: group([member("mba", "100.71.4.12")], home: "mba"))
        local.asked = JoinPending(request: "r-1", confirm: "4821", expiresAt: Date().addingTimeInterval(300))
        let f = flow(local: local)
        await f.join(found: info("mbp", "100.97.81.23"))
        local.group = group([member("mbp", "100.97.81.23"), member("mba", "100.71.4.12")])
        _ = await Wait.until(timeout: .seconds(1)) { f.phase == .joined(machine: "mbp") }
        XCTAssertEqual(f.phase, .joined(machine: "mbp"))
    }

    func testDeniedAndExpiredGiveAReason() async {
        let local = FakeDaemon(machine: "mba")
        local.asked = JoinPending(request: "r-1", confirm: "4821", expiresAt: now.addingTimeInterval(300))
        let f = flow(local: local)
        await f.join(found: info("mbp"))
        f.received(JoinResultFrame(host: "mbp", request: "r-1", status: .denied))
        XCTAssertEqual(f.phase, .failed("mbp denied the request."))

        await f.join(found: info("mbp"))
        f.received(JoinResultFrame(host: "mbp", request: "r-1", status: .expired))
        guard case .failed(let why) = f.phase else { return XCTFail("\(f.phase)") }
        XCTAssertTrue(why.hasPrefix("The request expired."))
    }

    func testCancelStopsTheWait() async {
        let local = FakeDaemon(machine: "mba")
        local.asked = JoinPending(request: "r-1", confirm: "4821", expiresAt: now.addingTimeInterval(300))
        let f = flow(local: local)
        await f.join(found: info("mbp"))
        f.cancel()
        XCTAssertEqual(f.phase, .idle)
        f.received(JoinResultFrame(host: "mbp", request: "r-1", status: .approved))
        XCTAssertEqual(f.phase, .idle, "a late frame does not join")
    }

    func testAHostThatDoesNotAnswer() async {
        let local = FakeDaemon(machine: "mba")
        let f = flow(local: local)
        await f.join(found: info("mbp"))
        guard case .failed = f.phase else { return XCTFail("\(f.phase)") }
    }

    func testCodeWithTheDaemonEntersTheGroup() async {
        let local = FakeDaemon(machine: "mba", group: group([member("mbp", "100.97.81.23"), member("mba", "100.71.4.12")]))
        local.codes = ["K7Q2-M9XD"]
        let f = flow(local: local)
        var app: Bool?
        f.onJoined = { app = $0 }
        await f.join(host: "100.97.81.23", code: " k7q2-m9xd ")
        XCTAssertEqual(f.phase, .joined(machine: "mbp"))
        XCTAssertEqual(app, false, "the daemon of this Mac joined")
        XCTAssertEqual(local.body(of: "POST /v1/group/enter")?["code"] as? String, "K7Q2-M9XD")
    }

    func testCodeWithoutADaemonJoinsAsAnApp() async throws {
        let local = FakeDaemon(machine: "mba")
        local.online = false
        let mbp = FakeDaemon(machine: "mbp", group: group([member("mbp", "100.97.81.23")]))
        mbp.codes = ["K7Q2-M9XD"]
        let f = flow(local: local, remote: ["mbp": mbp])
        var app: Bool?
        f.onJoined = { app = $0 }
        await f.join(host: "mbp", code: "K7Q2-M9XD")
        XCTAssertEqual(f.phase, .joined(machine: "mbp"))
        XCTAssertEqual(app, true, "the hub then adopts a sessions machine")
        let body = try XCTUnwrap(mbp.body(of: "POST /v1/group/join"))
        XCTAssertEqual(body["kind"] as? String, "app")
        XCTAssertEqual(body["machine"] as? String, "mba")
        XCTAssertGreaterThanOrEqual((body["nonce"] as? String)?.count ?? 0, 8)
    }

    func testABadCodeAndAWrongHost() async {
        let local = FakeDaemon(machine: "mba")
        local.online = false
        let mbp = FakeDaemon(machine: "mbp", group: group([member("mbp", "100.97.81.23")]))
        mbp.codes = ["K7Q2-M9XD"]
        let f = flow(local: local, remote: ["mbp": mbp])
        await f.join(host: "mbp", code: "AAAA-BBBB")
        XCTAssertEqual(f.phase, .failed("The code is not valid or was used."))
        await f.join(host: "mba-typo", code: "K7Q2-M9XD")
        guard case .failed(let why) = f.phase else { return XCTFail("\(f.phase)") }
        XCTAssertTrue(why.hasPrefix("Cannot reach mba-typo"), why)
        await f.join(host: "", code: "K7Q2-M9XD")
        XCTAssertEqual(f.phase, .failed("Enter the machine and the code."))
    }
}

// MARK: ApproveCenter

private final class RecordingNotifier: JoinNotifying {
    var posted: [(String, String)] = []
    var withdrawn: [String] = []
    func post(_ r: JoinRequestFrame, group: String) { posted.append((r.request, group)) }
    func withdraw(_ request: String) { withdrawn.append(request) }
}

@MainActor
final class ApproveCenterTests: XCTestCase {
    private let request = JoinRequestFrame(request: "r-1", machine: "mba", host: "100.71.4.12", confirm: "4821",
                                           expiresAt: Date().addingTimeInterval(300))

    func testAFrameNotifiesAndTheDecisionCallsLoopback() async throws {
        let d = FakeDaemon(machine: "mbp")
        d.pending = [request]
        let n = RecordingNotifier()
        let c = ApproveCenter(local: client(d), notifier: n)
        c.groupName = { "Home lab" }
        var shown: [String] = []
        c.onShow = { shown.append($0.request) }
        guard case .joinRequest(let r)? = DaemonFrame.parse(#"{"type":"joinRequest","request":"r-1","machine":"mba","host":"100.71.4.12","kind":"daemon","confirm":"4821","expiresAt":"2099-01-01T00:00:00Z"}"#) else {
            return XCTFail("frame")
        }
        c.handle(r)
        c.handle(r)
        XCTAssertEqual(n.posted.map(\.0), ["r-1"], "a second frame of the same request does not notify again")
        XCTAssertEqual(n.posted.first?.1, "Home lab")
        XCTAssertEqual(shown, ["r-1"])
        XCTAssertEqual(ApproveCenter.title(r, group: "Home lab"), "mba wants to join Home lab")

        try await c.decide("r-1", approve: true)
        XCTAssertEqual(d.calls.last, "POST /v1/group/requests/r-1/approve")
        XCTAssertEqual(d.decisions.map(\.approve), [true])
        XCTAssertEqual(n.withdrawn, ["r-1"])
        XCTAssertTrue(c.open.isEmpty)
    }

    func testDenyAndAGoneRequest() async throws {
        let d = FakeDaemon(machine: "mbp")
        d.pending = [request]
        let c = ApproveCenter(local: client(d), notifier: RecordingNotifier())
        c.handle(request)
        try await c.decide("r-1", approve: false)
        XCTAssertEqual(d.calls.last, "POST /v1/group/requests/r-1/deny")
        c.handle(JoinRequestFrame(request: "r-2", machine: "mba", host: "h", confirm: "1", expiresAt: Date().addingTimeInterval(60)))
        try await c.decide("r-2", approve: true)
        XCTAssertTrue(c.open.isEmpty, "an expired request on the daemon is not an error")
    }

    func testExpiredFramesAndSync() async {
        let d = FakeDaemon(machine: "mbp")
        let n = RecordingNotifier()
        let c = ApproveCenter(local: client(d), notifier: n)
        c.handle(JoinRequestFrame(request: "old", machine: "mba", host: "h", confirm: "1", expiresAt: Date().addingTimeInterval(-1)))
        XCTAssertTrue(c.open.isEmpty)
        d.pending = [request]
        await c.sync()
        XCTAssertEqual(c.open.map(\.request), ["r-1"])
        d.pending = []
        await c.sync()
        XCTAssertTrue(c.open.isEmpty)
        XCTAssertEqual(n.withdrawn, ["r-1"])
    }
}

// MARK: MachinesModel

final class MachinesModelTests: XCTestCase {
    func testUpdateOnlyForANewerRelease() {
        var s = snapshot()
        let v = s.info!.version
        for (latest, want) in [(nil, nil), (v, nil), ("0.0.1", nil), ("99.0.0", "99.0.0")] as [(String?, String?)] {
            s.latest = latest
            XCTAssertEqual(MachinesModel(s, config: MachinesConfig(), now: now).update, want, "\(latest ?? "nil")")
        }
    }

    func testStaleCopyShowsLink() {
        var s = snapshot()
        s.path = "~/.local/bin/oversire"
        s.onPath = false
        XCTAssertNil(MachinesModel(s, config: MachinesConfig(), now: now).staleNote)
        s.staleCopy = "/usr/local/bin/oversire"
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertEqual(m.staleCopy, "/usr/local/bin/oversire")
        XCTAssertEqual(m.staleNote, "/usr/local/bin/oversire is an old copy. Link it to ~/.local/bin/oversire. This can ask for your password.")
    }

    private func snapshot() -> MachinesSnapshot {
        var s = MachinesSnapshot()
        s.installed = true
        s.info = info("mbp", "100.97.81.23", roles: ["serve", "runner"])
        s.group = group([member("mbp", "100.97.81.23", roles: ["serve", "runner"]), member("mba", "100.71.4.12", seen: 20),
                         member("devbox", "100.88.20.3", roles: ["serve", "runner"], seen: 7300)])
        s.health = ["mba": .live, "devbox": .failed("no answer")]
        func session(_ id: String, _ st: DaemonSession.State) -> DaemonSession {
            DaemonSession(id: id, machine: "mbp", runtime: "orca", harness: "claude", cwd: "/", state: st, stateSince: now, updatedAt: now, sources: [])
        }
        s.sessions["mbp"] = [session("1", .working), session("2", .waiting), session("3", .working), session("4", .done)]
        s.hooks = [HarnessHooks(name: "claude", hooks: .installed), HarnessHooks(name: "codex", hooks: .untrusted),
                   HarnessHooks(name: "opencode", hooks: .missing)]
        return s
    }

    func testArborStateOfThisMacAndALinkedMachine() {
        var s = snapshot()
        var info = s.info!
        info.arbor = ArborInfo(state: .running, version: "0.3.0", loopback: "http://127.0.0.1:7691", tailnet: "http://mbp.tail1234.ts.net:7691")
        s.info = info
        s.arbor["mba"] = ArborInfo(state: .old, version: "0.2.1")
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertEqual(m.machines[0].arbor?.state, .running)
        XCTAssertEqual(m.machines[1].arbor?.state, .old)
        XCTAssertNil(m.machines[2].arbor)
        XCTAssertTrue(m.machines[0].label.contains(", Arbor running"))
        XCTAssertTrue(m.machines[1].label.contains(", Arbor old"))
        XCTAssertFalse(m.machines[2].label.contains("Arbor"))
    }

    func testRowsFromTheGroupAndHealth() {
        let m = MachinesModel(snapshot(), config: MachinesConfig(), now: now)
        XCTAssertEqual(m.state, .group)
        XCTAssertEqual(m.title, "My machines · 3")
        XCTAssertEqual(m.machines.map(\.name), ["mbp", "mba", "devbox"])
        let mbp = m.machines[0], mba = m.machines[1], devbox = m.machines[2]
        XCTAssertTrue(mbp.isThis && mbp.home && mbp.runner && mbp.online)
        XCTAssertEqual(mbp.host, "100.97.81.23")
        XCTAssertEqual(mbp.sessionsText, "3 sessions · 1 waiting")
        XCTAssertTrue(mba.online)
        XCTAssertEqual(mba.sessionsText, "No sessions")
        XCTAssertFalse(devbox.online)
        XCTAssertEqual(devbox.status, "Offline · 2 h ago")
        XCTAssertTrue(m.found.isEmpty)
    }

    func testLimitedCountsAsActive() {
        var s = snapshot()
        let limited = DaemonSession(id: "5", machine: "mbp", runtime: "orca", harness: "claude", cwd: "/", state: .limited,
                                    stateSince: now, updatedAt: now, sources: [],
                                    limit: .init(provider: "zai-coding-plan", resetsAt: now.addingTimeInterval(600), resume: .planned,
                                                 resumeAt: now.addingTimeInterval(660), inRow: 0, cap: 3))
        s.sessions["mbp"] = (s.sessions["mbp"] ?? []) + [limited]
        let mbp = MachinesModel(s, config: MachinesConfig(), now: now).machines[0]
        XCTAssertEqual(mbp.sessions, 4)
        XCTAssertEqual(mbp.limited, 1)
        XCTAssertEqual(mbp.sessionsText, "4 sessions · 1 waiting · 1 limited")
    }

    func testRuntimeRows() {
        var s = snapshot()
        s.runtimes["mbp"] = [
            DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: true, version: "1.4.2", stream: RuntimeStream(state: .textOnly, reason: "no pairing")),
            DaemonRuntime(id: "oversire", name: "OverSire", installed: true, reachable: true, stream: RuntimeStream(state: .live)),
            DaemonRuntime(id: "x", name: "X", installed: true, reachable: true),
        ]
        s.runtimes["devbox"] = [DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: false, error: "Orca is not running."),
                                DaemonRuntime(id: "y", name: "Y", installed: false, reachable: false)]
        s.runtimes["mba"] = [DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: true, stream: RuntimeStream(state: .pairing))]
        let rows = MachinesModel(s, config: MachinesConfig(), now: now).runtimes
        XCTAssertEqual(rows.map(\.key), ["mbp/orca", "mbp/oversire", "mbp/x", "mba/orca", "devbox/orca", "devbox/y"], "in the order of the machines")
        XCTAssertEqual(rows.map(\.state), [.textOnly, .live, .running, .connecting, .down, .missing])
        XCTAssertEqual(rows.map(\.canRetry), [true, false, false, false, true, false])
        XCTAssertEqual(rows[0].title, "Orca on mbp")
        XCTAssertEqual(rows[0].detail, "Orca 1.4.2 · no pairing")
        XCTAssertEqual(rows[4].detail, "Orca is not running.")
        XCTAssertEqual(rows[5].note, "The daemon found no Y on devbox.")
        XCTAssertEqual(rows.map(\.canPair), [false, false, false, false, false, false])
    }

    func testRuntimePairRows() {
        var s = snapshot()
        s.runtimes["mbp"] = [
            DaemonRuntime(id: "a", name: "A", installed: true, reachable: true, stream: RuntimeStream(state: .textOnly, reason: "Pair A.", pairable: true)),
            DaemonRuntime(id: "b", name: "B", installed: true, reachable: true,
                          stream: RuntimeStream(state: .textOnly, reason: "Pairing failed: no answer", pairable: true, paired: true)),
            DaemonRuntime(id: "c", name: "C", installed: true, reachable: true, stream: RuntimeStream(state: .live, pairable: true, paired: true)),
        ]
        let rows = MachinesModel(s, config: MachinesConfig(), now: now).runtimes
        XCTAssertEqual(rows.map(\.canPair), [true, true, false])
        XCTAssertEqual(rows.map(\.canRetry), [false, true, false], "no pairing: Retry does not help")
        XCTAssertEqual(rows.map(\.canUnpair), [false, false, true])
    }


    // MARK: Verify card (OVERSIRE-706)

    private func vload(_ m: String, _ slots: Int, _ running: Int, _ queued: Int = 0, take: Bool = true) -> VerifyLoad {
        VerifyLoad(machine: m, slots: slots, running: running, queued: queued, takeRemote: take)
    }

    /// mbp (this Mac) has 3 slots with 1 busy. mba has 4 slots with 0 busy. devbox is offline and gave no answer.
    private func verifySnapshot(order: [String]? = ["mba", "mbp", "devbox"], place: VerifyPlace = .heavy) -> MachinesSnapshot {
        var s = snapshot()
        s.verify = ["mbp": VerifyMachineSettings(slots: 3, takeRemote: true), "mba": VerifyMachineSettings(slots: 4, takeRemote: true)]
        s.loads = ["mbp": vload("mbp", 3, 1), "mba": vload("mba", 4, 0)]
        s.placement = order.map { VerifyPlacement(order: $0, place: place) }
        return s
    }

    private func verify(_ s: MachinesSnapshot) -> MachinesModel.VerifySection {
        MachinesModel(s, config: MachinesConfig(), now: now).verify!
    }

    func testHookProblemRows() {
        let dead = MachinesModel.hook(HarnessHooks(name: "claude", hooks: .outdated, problem: .exeMissing, exe: "/tmp/x/oversire"))
        XCTAssertEqual(dead.status, "Binary missing")
        XCTAssertEqual(dead.note, "The hooks call /tmp/x/oversire, which is missing. The Verify gate does not run. Install again.")
        XCTAssertEqual(dead.action, .install)
        let stale = MachinesModel.hook(HarnessHooks(name: "codex", hooks: .installed, problem: .stale))
        XCTAssertEqual(stale.status, "No hook calls")
        XCTAssertEqual(stale.note, "No hook call for 15 min while Codex sessions ran. The Verify gate does not run.")
        XCTAssertEqual(stale.action, .remove)
        XCTAssertEqual(MachinesModel.hook(HarnessHooks(name: "codex", hooks: .installed, problem: "later-value")).status, "Installed")
        var s = snapshot()
        s.hooks = [HarnessHooks(name: "claude", hooks: .outdated, problem: .exeMissing, exe: "/tmp/x/oversire"),
                   HarnessHooks(name: "codex", hooks: .installed, problem: .stale)]
        XCTAssertEqual(MachinesModel(s, config: MachinesConfig(), now: now).missingHooks, ["claude"])
    }

    func testHookNotesNamePluginFiles() {
        let opencode = MachinesModel.hook(HarnessHooks(name: "opencode", hooks: .installed))
        XCTAssertEqual(opencode.title, "OpenCode")
        XCTAssertEqual(opencode.note, "~/.config/opencode/plugins/oversire-hook.js")
        let omp = MachinesModel.hook(HarnessHooks(name: "omp", hooks: .installed))
        XCTAssertEqual(omp.title, "omp")
        XCTAssertEqual(omp.note, "~/.omp/agent/extensions/oversire-hook.ts")
    }

    func testRemovedHookRow() {
        let h = HarnessHooks(name: "omp", hooks: .missing, problem: .removed)
        let row = MachinesModel.hook(h)
        XCTAssertEqual(row.note, "You removed these hooks. OverSire does not add them again.")
        XCTAssertEqual(row.action, .install)
        var s = snapshot()
        s.hooks = [h, HarnessHooks(name: "opencode", hooks: .missing)]
        XCTAssertEqual(MachinesModel(s, config: MachinesConfig(), now: now).missingHooks, ["opencode"])
    }

    func testVerifyCardWarnsWhenHooksAreNotLive() {
        var s = verifySnapshot()
        XCTAssertEqual(verify(s).hookWarnings, [], "no hook state")
        s.harnesses = ["mbp": [HarnessHooks(name: "claude", hooks: .installed), HarnessHooks(name: "codex", hooks: .missing)],
                       "mba": [HarnessHooks(name: "claude", hooks: .installed)]]
        XCTAssertEqual(verify(s).hookWarnings, [], "hooks with no problem")
        s.harnesses = ["mba": [HarnessHooks(name: "claude", hooks: .outdated, problem: .exeMissing, exe: "/tmp/x/oversire")],
                       "mbp": [HarnessHooks(name: "codex", hooks: .installed, problem: .stale), HarnessHooks(name: "claude", hooks: .outdated)],
                       "devbox": [HarnessHooks(name: "claude", hooks: .installed, problem: .stale)]]
        XCTAssertEqual(verify(s).hookWarnings, [
            .init(machine: "mba", harness: "claude",
                  text: "mba: the Claude Code hooks call a missing binary. The Verify gate does not run. Run oversire hooks install on mba."),
            .init(machine: "mbp", harness: "codex",
                  text: "mbp: no Codex hook call for 15 min while sessions ran. The Verify gate does not run. Run oversire hooks status on mbp."),
            .init(machine: "mbp", harness: "claude", text: "mbp: the Claude Code hooks are old. Run oversire hooks install on mbp."),
        ], "in row order; devbox is offline")
    }

    func testVerifyRowsFollowTheOrder() {
        let v = verify(verifySnapshot(order: ["mba", "mbp"]))
        XCTAssertEqual(v.rows.map(\.machine), ["mba", "mbp", "devbox"])
        XCTAssertEqual(v.rows.map(\.rank), [1, 2, 3])
        XCTAssertEqual(v.rows.map(\.isThis), [false, true, false])
        XCTAssertEqual(v.rows.map(\.canMoveUp), [false, true, true])
        XCTAssertEqual(v.rows.map(\.canMoveDown), [true, true, false])
        XCTAssertEqual(v.rows[1].slots, 3)
        XCTAssertEqual(v.rows[1].takeRemote, true)
    }

    func testNoVerifyRowForAnOldDaemon() {
        var s = verifySnapshot()
        s.verify = ["mbp": VerifyMachineSettings(slots: 2, takeRemote: true)]
        s.loads = [:]
        let v = verify(s)
        XCTAssertEqual(v.rows.map(\.slots), [nil, 2, nil], "mba and devbox gave no answer")
        XCTAssertEqual(v.rows[0].loadText, "Update oversire to see this.")
        s.verify = [:]
        XCTAssertNil(MachinesModel(s, config: MachinesConfig(), now: now).verify, "no machine answered")
    }

    func testNextRunSkipsAFullMachine() {
        var s = verifySnapshot(order: ["mba", "mbp"])
        s.loads["mba"] = vload("mba", 4, 3, 1)
        let v = verify(s)
        XCTAssertEqual(v.next, "mbp")
        XCTAssertEqual(v.skipped, [.init(machine: "mba", why: .full)])
        XCTAssertFalse(v.allFull)
        XCTAssertEqual(v.rows.map(\.next), [false, true, false])
        XCTAssertEqual(v.nextText, "Next run from mbp (this Mac): mbp (this Mac)")
        XCTAssertEqual(v.detail, "Skipped: mba is full. 2 of 3 slots free.")
    }

    func testNextRunSkipsOfflineAndTakesNoRuns() {
        var s = verifySnapshot(order: ["devbox", "mba", "mbp"])
        s.verify["mba"] = VerifyMachineSettings(slots: 4, takeRemote: false)
        s.loads["mba"] = vload("mba", 4, 0, take: false)
        let v = verify(s)
        XCTAssertEqual(v.skipped, [.init(machine: "devbox", why: .offline), .init(machine: "mba", why: .takesNoRuns)])
        XCTAssertEqual(v.next, "mbp")
        XCTAssertEqual(v.nextText, "Next run from mbp (this Mac): mbp (this Mac)")
    }

    func testNextRunNamesAnotherMachine() {
        let v = verify(verifySnapshot(order: ["mba", "mbp"]))
        XCTAssertEqual(v.nextText, "Next run from mbp (this Mac): mba")
        XCTAssertEqual(v.detail, "4 of 4 slots free.")
    }

    func testAllFullIsAmberAndWaitsHere() {
        var s = verifySnapshot(order: ["mba", "mbp"])
        s.loads = ["mba": vload("mba", 4, 4), "mbp": vload("mbp", 3, 2, 1)]
        let v = verify(s)
        XCTAssertTrue(v.allFull)
        XCTAssertNil(v.next)
        XCTAssertEqual(v.nextText, "All machines are full. The run waits on mbp.")
        XCTAssertEqual(v.rows.map(\.next), [false, false, false])
    }

    func testNoRunsKeepsRunsHere() {
        let v = verify(verifySnapshot(place: .none))
        XCTAssertNil(v.next)
        XCTAssertFalse(v.allFull)
        XCTAssertEqual(v.nextText, "Each run stays on mbp (this Mac).")
    }

    /// A client Mac has no daemon (OVERSIRE-707). The card shows, and the Run sessions on machine asks.
    func testVerifyCardOnAClientMac() {
        var s = MachinesSnapshot()
        s.group = group([member("mbp", "100.97.81.23", roles: ["serve", "runner"]), member("mini", "100.96.49.23", seen: 20)])
        s.health = ["mbp": .live, "mini": .live]
        s.verify = ["mbp": VerifyMachineSettings(slots: 3, takeRemote: true), "mini": VerifyMachineSettings(slots: 4, takeRemote: true)]
        s.loads = ["mbp": vload("mbp", 3, 1), "mini": vload("mini", 4, 4)]
        s.placement = VerifyPlacement(order: ["mini", "mbp"], place: .all)
        let v = MachinesModel(s, config: MachinesConfig(sessions: "mbp"), now: now).verify
        XCTAssertEqual(v?.asker, "mbp")
        XCTAssertEqual(v?.askerIsThis, false)
        XCTAssertEqual(v?.rows.map(\.machine), ["mini", "mbp"])
        XCTAssertEqual(v?.rows.map(\.isThis), [false, false])
        XCTAssertEqual(v?.next, "mbp", "mini is full; mbp takes its own run")
        XCTAssertEqual(v?.nextText, "Next run from mbp: mbp")
        XCTAssertEqual(v?.editable, true)
        let home = MachinesModel(s, config: MachinesConfig(), now: now).verify
        XCTAssertEqual(home?.asker, "mbp", "no Run sessions on machine: home asks")
    }

    func testEmptyOrderPutsThisMacLast() {
        var s = verifySnapshot(order: [])
        s.loads["devbox"] = vload("devbox", 8, 0)
        let v = verify(s)
        XCTAssertEqual(v.rows.map(\.machine), ["devbox", "mba", "mbp"], "by free slots, then this Mac")
        XCTAssertEqual(v.rows.last?.isThis, true)
        XCTAssertEqual(verify(verifySnapshot(order: ["mbp"])).rows.map(\.machine), ["mbp", "mba", "devbox"], "the listed first")
    }

    func testOrderDropsUnknownAndDuplicateNames() {
        let m = MachinesModel(snapshot(), config: MachinesConfig(), now: now).machines
        XCTAssertEqual(MachinesModel.verifyOrder(order: ["mini", "mba", "mba"], machines: m, loads: [:], this: "mbp"), ["mba", "devbox", "mbp"])
    }

    func testLoadText() {
        typealias R = MachinesModel.VerifySection.Row
        XCTAssertEqual(R.loadText(online: true, slots: 4, busy: 2, free: 2, known: true), "2 of 4 busy · 2 free")
        XCTAssertEqual(R.loadText(online: true, slots: 2, busy: 2, free: 0, known: true), "Full")
        XCTAssertEqual(R.loadText(online: false, slots: 2, busy: 0, free: 2, known: false), "Offline · skipped")
        var s = verifySnapshot(order: ["mba", "mbp"])
        s.verify["mbp"] = VerifyMachineSettings(slots: 2, takeRemote: true)
        s.loads["mbp"] = vload("mbp", 2, 1, 1)
        let rows = verify(s).rows
        XCTAssertEqual(rows.map(\.loadText), ["0 of 4 busy · 4 free", "Full", "Offline · skipped"])
        XCTAssertEqual([rows[1].busy, rows[1].free], [2, 0], "busy counts the queue, up to the slots")
    }

    func testLockNoteNamesTheHome() {
        var s = verifySnapshot()
        XCTAssertTrue(verify(s).editable)
        s.placement = nil
        var v = verify(s)
        XCTAssertFalse(v.editable)
        XCTAssertEqual(v.lockNote, "Update oversire on mbp to set the order.")
        s.group = group([member("mbp", "100.97.81.23"), member("mba", "100.71.4.12", seen: 20)], home: "mba")
        s.health["mba"] = .failed("no answer")
        v = verify(s)
        XCTAssertEqual(v.lockNote, "mba is offline. Change the order when it is back.")
    }

    func testSessionsMachine() {
        var cfg = MachinesConfig()
        var m = MachinesModel(snapshot(), config: cfg, now: now)
        XCTAssertEqual(m.machines.map(\.runsSessions), [true, false, false], "default: this Mac")
        XCTAssertEqual(m.sessionChoices, ["mbp", "mba", "devbox"])
        XCTAssertEqual(m.sessionsMachine, "mbp")

        // The app on mba: this Mac comes first.
        var s = snapshot()
        s.info = info("mba", "100.71.4.12")
        m = MachinesModel(s, config: cfg, now: now)
        XCTAssertEqual(m.sessionChoices, ["mba", "mbp", "devbox"])
        XCTAssertEqual(m.sessionsMachine, "mba")

        cfg.sessions = "devbox"
        m = MachinesModel(s, config: cfg, now: now)
        XCTAssertEqual(m.machines.map(\.runsSessions), [false, false, true])
        XCTAssertEqual(m.sessionsMachine, "devbox")
    }

    func testOfflineMembersAndMuted() {
        var s = snapshot()
        s.health = [:]
        let m = MachinesModel(s, config: MachinesConfig(muted: ["devbox"]), now: now)
        XCTAssertTrue(m.machines[1].online, "seen 20 s ago")
        XCTAssertFalse(m.machines[2].online)
        XCTAssertTrue(m.machines[2].muted)
        XCTAssertEqual(MachinesModel.offline(nil, now: now), "Offline")
        XCTAssertEqual(MachinesModel.offline(now.addingTimeInterval(-300), now: now), "Offline · 5 min ago")
        XCTAssertEqual(MachinesModel.offline(now.addingTimeInterval(-86400 * 3), now: now), "Offline · 3 d ago")
    }

    func testSoloStateListsFoundPeers() {
        var s = snapshot()
        s.group = group([member("mbp", "100.97.81.23")])
        s.peers = [info("mbp"), info("mba", "100.71.4.12"), info("devbox", "100.88.20.3")]
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertEqual(m.state, .solo)
        XCTAssertEqual(m.title, "My machines · this Mac only")
        XCTAssertEqual(m.found.map(\.name), ["mba", "devbox"])
        XCTAssertEqual(m.found.first?.detail, "100.71.4.12:7690 · oversire 0.4.0")
    }

    func testNoDaemonAndHooks() {
        let empty = MachinesModel(MachinesSnapshot(), config: MachinesConfig(), now: now)
        XCTAssertEqual(empty.state, .noDaemon)
        XCTAssertTrue(empty.hooks.isEmpty)

        let m = MachinesModel(snapshot(), config: MachinesConfig(), now: now)
        XCTAssertEqual(m.hooks.map(\.title), ["Claude Code", "Codex", "OpenCode"])
        XCTAssertEqual(m.hooks.map(\.status), ["Installed", "Needs approval in Codex", "Not installed"])
        XCTAssertEqual(m.hooks.map(\.action), [.remove, .remove, .install])
        XCTAssertEqual(m.missingHooks, ["opencode"])
    }

    func testVersionMismatchAndBehind() {
        var s = snapshot()
        s.group = group([member("mbp", "100.97.81.23", version: "0.3.0"), member("mba", "100.71.4.12", version: "0.3.2"),
                         member("devbox", "100.88.20.3", version: nil)])
        var m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertEqual(m.machines.map(\.version), ["0.4.0", "0.3.2", nil], "this Mac: the version of its daemon")
        XCTAssertEqual(m.machines.map(\.behind), [false, true, true], "a member without a version runs a CLI before 0.2.2")
        XCTAssertEqual(m.machines[2].hostText, "100.88.20.3 · oversire before 0.2.2")
        XCTAssertEqual(m.mismatch, "Your machines run different oversire versions: mbp 0.4.0, mba 0.3.2, devbox before 0.2.2. "
                       + "Update the older ones, so that all machines speak the same API.")

        s.group = group([member("mbp", "100.97.81.23", version: "0.4.0"), member("mba", "100.71.4.12", version: "0.4.0")])
        m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertNil(m.mismatch)
        XCTAssertEqual(m.machines.map(\.behind), [false, false])

        s.latest = "0.5.0"
        m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertNil(m.mismatch, "one version, but a newer release")
        XCTAssertEqual(m.machines.map(\.behind), [true, true])
    }

    func testUpdateNote() {
        var s = snapshot()
        let home = "The home checks GitHub each 30 min."
        XCTAssertEqual(MachinesModel(s, config: MachinesConfig(), now: now).updateNote(now: now), home + " No check yet.")
        s.info?.update = DaemonUpdate(checkedAt: now.addingTimeInterval(-600), latest: "0.4.0")
        XCTAssertEqual(MachinesModel(s, config: MachinesConfig(), now: now).updateNote(now: now), home + " Last check 10 min ago: latest 0.4.0.")
        s.info?.update = DaemonUpdate(checkedAt: now.addingTimeInterval(-7200), latest: "0.4.1", error: "update: no write access to /usr/local/bin")
        XCTAssertEqual(MachinesModel(s, config: MachinesConfig(), now: now).updateNote(now: now),
                       "The last update failed 2 h ago: update: no write access to /usr/local/bin")
    }

    private let noWrite = "update: no write access to /usr/local/bin"

    func testRowShowsARemoteUpdateFailure() {
        var s = snapshot()
        s.updates["mba"] = DaemonUpdate(checkedAt: now, latest: "0.4.1", error: noWrite)
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertTrue(m.machines[1].behind)
        XCTAssertEqual(m.machines[1].updateError, noWrite)
        XCTAssertEqual(m.machines[1].fix, .retry)
        XCTAssertEqual(m.machines[1].fixTitle, "Try again")
        XCTAssertNil(m.machines[0].updateError)
        XCTAssertNil(m.machines[2].updateError)
        XCTAssertEqual(m.updateProblem?.title, "oversire cannot update on mba")
        XCTAssertEqual(m.updateProblem?.body, "mba: \(noWrite)")
        XCTAssertFalse(m.machines[1].canUpdate, "Update all skips a machine that the banner fixes")
    }

    func testThisMacMoveFix() {
        var s = snapshot()
        s.info?.update = DaemonUpdate(checkedAt: now.addingTimeInterval(-7200), latest: "0.4.1", error: noWrite, fix: .move)
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertFalse(m.machines[0].behind)
        XCTAssertEqual(m.machines[0].fix, .move)
        XCTAssertEqual(m.machines[0].fixTitle, "Move to ~/.local/bin")
        XCTAssertEqual(m.updateNote(now: now), "The last update failed 2 h ago: \(noWrite). Move the install to ~/.local/bin to fix it.")
        XCTAssertEqual(m.updateProblem?.body, "mbp: \(noWrite)", "this Mac has a button, so the banner adds no hint")
    }

    func testRemoteMoveFixIsElsewhere() {
        var s = snapshot()
        s.updates["mba"] = DaemonUpdate(checkedAt: now, latest: "0.4.1", error: noWrite, fix: .move)
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertEqual(m.machines[1].fix, .elsewhere)
        XCTAssertNil(m.machines[1].fixTitle)
        XCTAssertEqual(m.updateProblem?.body, "mba: \(noWrite)\nOpen OverSire on mba to fix it.")
    }

    func testUpdateProblemBanner() {
        var s = snapshot()
        XCTAssertNil(MachinesModel(s, config: MachinesConfig(), now: now).updateProblem)
        s.updates["mba"] = DaemonUpdate(checkedAt: now, latest: "0.4.1", error: noWrite)
        s.updates["devbox"] = DaemonUpdate(checkedAt: now, latest: "0.4.1", error: "update: offline")
        let p = MachinesModel(s, config: MachinesConfig(), now: now).updateProblem
        XCTAssertEqual(p?.title, "oversire cannot update on 2 machines")
        XCTAssertEqual(p?.body.split(separator: "\n").map(String.init), ["mba: \(noWrite)", "devbox: update: offline"])
    }

    func testNoFailureWhenUpToDate() {
        var s = snapshot()
        s.info?.update = DaemonUpdate(checkedAt: now, latest: "0.4.0", error: "update: offline")
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertNil(m.machines[0].updateError)
        XCTAssertNil(m.machines[0].fix)
        XCTAssertNil(m.updateProblem)
    }

    func testUpdateNoteOfAMember() {
        var s = snapshot()
        s.info = info("mba")
        XCTAssertEqual(MachinesModel(s, config: MachinesConfig(), now: now).updateNote(now: now),
                       "The daemon checks GitHub each 6 hours, and updates when the home mbp runs a newer version. No check yet.")
    }

    func testAutomationsRow() {
        var s = snapshot()
        let lease = Lease(name: "automations", holder: "app-mbp", holderName: "mbp", epoch: 2, until: now)
        func row(_ r: AutomationRole?) -> MachinesModel.Automations? {
            s.automations = r
            return MachinesModel(s, config: MachinesConfig(), now: now).automations
        }
        XCTAssertNil(row(nil), "no owner: no row")
        let owner = row(.owner(lease))
        XCTAssertEqual(owner?.state, .here)
        XCTAssertEqual(owner?.status, "Run on this Mac")
        XCTAssertNil(owner?.action)
        XCTAssertEqual(row(.solo)?.status, "Run on this Mac")
        XCTAssertNil(row(.solo)?.action)

        // The app on the home runs the automations. This Mac shows the results.
        let away = row(.away(home: "mbp", holder: "mbp"))
        XCTAssertEqual(away?.state, .away(home: "mbp", holder: "mbp"))
        XCTAssertEqual(away?.status, "Run on mbp, the home")
        XCTAssertEqual(away?.detail, MachinesModel.Automations.note)
        XCTAssertNil(away?.action, "the only action is Retry")
        // The app on the home is closed: the automations pause.
        let closed = row(.away(home: "mbp", holder: nil))
        XCTAssertEqual(closed?.state, .away(home: "mbp", holder: nil))
        XCTAssertEqual(closed?.status, "Paused · OverSire is closed on mbp")
        XCTAssertEqual(closed?.detail, "Open OverSire on mbp. To move the automations, make another Mac the home.")
        XCTAssertNil(closed?.action)
        XCTAssertEqual(row(.away(home: "", holder: nil))?.status, "Paused · OverSire is closed on mbp", "before the first read: the home of the group")

        let paused = row(.paused(""))
        XCTAssertEqual(paused?.state, .paused(home: "mbp"), "before the first read: the home of the group")
        XCTAssertEqual(paused?.status, "Paused · home offline")
        XCTAssertEqual(paused?.action, "Retry")
        XCTAssertEqual(paused?.detail, "Paused, so that two Macs do not do the same work. They start again when mbp, the home, is online.")

        s.group = group([member("mbp", "100.97.81.23")])
        XCTAssertNil(row(.solo), "one member: no row")

        // mba has no daemon: its app joins the group of mbp as a device.
        s.info = nil
        s.group?.devices = [GroupDevice(deviceId: "A1", name: "OverSire on mbp", kind: .app, machine: "mbp", issuedBy: "mbp", issuedAt: now),
                            GroupDevice(deviceId: "A2", name: "OverSire on mba", kind: .app, machine: "mba", issuedBy: "mbp", issuedAt: now)]
        XCTAssertEqual(row(.away(home: "mbp", holder: "mbp"))?.status, "Run on mbp, the home",
                       "two apps on one member: the row shows")
    }

    // OVERSIRE-1024: a WORKER names the recovery command when the home is offline for 15 min or more.
    func testPausedRowNamesTheRecoverCommand() {
        var s = snapshot()
        s.automations = .paused("mbp")
        s.health = [:]
        // This Mac is mba, a WORKER. mbp, the home, was last seen 20 min ago.
        s.info = info("mba", "100.71.4.12")
        s.group?.members = [member("mbp", "100.97.81.23", seen: 1200), member("mba", "100.71.4.12", seen: 0)]
        let paused = "Paused, so that two Macs do not do the same work. They start again when mbp, the home, is online."
        let row = MachinesModel(s, config: MachinesConfig(), now: now).automations
        let since = RunsFormat.clock(now.addingTimeInterval(-1200), now: now)
        XCTAssertEqual(row?.state, .paused(home: "mbp"))
        XCTAssertEqual(row?.detail, paused + "\nmbp has been offline since \(since). If it is lost, run `oversire group recover-home --from mbp` on this Mac.")
        XCTAssertEqual(row?.action, "Retry", "the line has no button")

        // The home was seen 2 min ago: no line.
        s.group?.members = [member("mbp", "100.97.81.23", seen: 120), member("mba", "100.71.4.12", seen: 0)]
        let soon = MachinesModel(s, config: MachinesConfig(), now: now).automations
        XCTAssertEqual(soon?.detail, paused)
        XCTAssertNil(soon?.recover)

        // A CLIENT (a Mac with an app and no daemon) does not show the line.
        s.info = nil
        s.group?.members = [member("mbp", "100.97.81.23", seen: 1200)]
        s.group?.devices = [GroupDevice(deviceId: "A1", name: "OverSire on mbp", kind: .app, machine: "mbp", issuedBy: "mbp", issuedAt: now),
                            GroupDevice(deviceId: "A2", name: "OverSire on mba", kind: .app, machine: "mba", issuedBy: "mbp", issuedAt: now)]
        let client = MachinesModel(s, config: MachinesConfig(), now: now).automations
        XCTAssertEqual(client?.state, .paused(home: "mbp"))
        XCTAssertEqual(client?.detail, paused)
        XCTAssertNil(client?.recover)

        // The scene `machines-auto-paused` is a WORKER of a home that is offline for 2 h.
        let scene = MachinesModel(MachinesSnapshot.sample("machines-auto-paused", now: now), config: MachinesConfig(), now: now).automations
        XCTAssertTrue(scene?.detail.contains("run `oversire group recover-home --from devbox` on this Mac.") == true, scene?.detail ?? "")
    }

    // OVERSIRE-524
    private func modeModel(_ s: MachinesSnapshot, mode: AppMode = .full, reader: Bool = true) -> MachinesModel.Mode {
        MachinesModel(s, config: MachinesConfig(), now: now, mode: mode, keptAccounts: 3, clientReader: reader).mode
    }

    private func readySnapshot() -> MachinesSnapshot {
        var s = snapshot()
        s.features["mbp"] = [DaemonInfo.mirror, DaemonInfo.memberCalls]
        s.info = info("mba")
        return s
    }

    func testModeDisabledWithoutGroup() {
        let solo = MachinesSnapshot()
        let k = modeModel(solo)
        XCTAssertFalse(k.enabled)
        XCTAssertEqual(k.reason, "Join a group to use client mode.")
        XCTAssertEqual(k.note, "Join a group to use client mode.")
    }

    // OVERSIRE-1023: the home Mac cannot be a client. Only its app asks for the lease.
    func testModeOffOnTheHome() {
        let home = modeModel(snapshot())
        XCTAssertFalse(home.enabled)
        XCTAssertEqual(home.reason, "This Mac is the home. The home runs in Full mode.")
        XCTAssertEqual(home.note, "This Mac is the home. The home runs in Full mode.")
        XCTAssertTrue(MachinesModel(snapshot(), config: MachinesConfig(), now: now).here)
        // A worker of the home can be a client.
        XCTAssertTrue(modeModel(readySnapshot()).enabled)
        XCTAssertFalse(MachinesModel(readySnapshot(), config: MachinesConfig(), now: now).here)
    }

    func testModeDisabledWhenHomeLacksMirror() {
        var s = readySnapshot()
        s.automations = .away(home: "mbp", holder: "mbp")
        s.features["mbp"] = [DaemonInfo.memberCalls]
        let old = modeModel(s)
        XCTAssertFalse(old.enabled)
        XCTAssertEqual(old.reason, "Update oversire on mbp to use client mode.")

        s.features["mbp"] = [DaemonInfo.mirror, DaemonInfo.memberCalls]
        XCTAssertFalse(modeModel(s, reader: false).enabled, "this build has no reader yet")
        XCTAssertEqual(modeModel(s, reader: false).reason, "Update oversire on this Mac to use client mode.")
        let ready = modeModel(s)
        XCTAssertTrue(ready.enabled)
        XCTAssertNil(ready.reason)
        XCTAssertEqual(ready.note, MachinesModel.Mode.fullNote)
        XCTAssertEqual(ready.confirmTitle(to: .client), "Use this Mac as a client of mbp?")
        XCTAssertEqual(ready.confirmButton(to: .client), "Use as client")
        XCTAssertFalse(ready.confirmInfo(to: .client).contains("runs the automations now"))

        s.group?.members.removeAll { $0.machine == "mbp" }
        s.group?.home = "mbp"
        s.features["mbp"] = nil
        XCTAssertFalse(modeModel(s).enabled, "home with no features is offline")
    }

    func testClientCanAlwaysGoBackToFull() {
        let k = modeModel(MachinesSnapshot(), mode: .client, reader: false)
        XCTAssertTrue(k.enabled)
        XCTAssertNil(k.reason)
        XCTAssertEqual(k.mode, .client)
        XCTAssertEqual(k.accountsNote, "3 accounts and their tokens stay in the Keychain. Client mode does not use them.")
        XCTAssertEqual(k.confirmTitle(to: .full), "Use this Mac in Full mode?")
    }

    // OVERSIRE-1023: a Mac that can be a client names the holder of the lease, or tells that the app on the home is closed.
    func testConfirmNamesTheLeaseHolder() {
        var s = readySnapshot()
        let start = "OverSire restarts. This Mac stops polling and shows the data of mbp. Your accounts and tokens on this Mac stay, "
            + "but OverSire does not use them. Clicks run on mbp."
        s.automations = .away(home: "mbp", holder: "mbp")
        XCTAssertEqual(modeModel(s).confirmInfo(to: .client), start + " The automations run on mbp, the home.")
        s.automations = .away(home: "mbp", holder: nil)
        XCTAssertEqual(modeModel(s).confirmInfo(to: .client), start + " OverSire is closed on mbp. A client shows new data when it is open there.")
    }

    func testAutomationsOnClientHasNoButton() {
        var s = snapshot()
        s.automations = .away(home: "mbp", holder: "mbp")
        var a = MachinesModel(s, config: MachinesConfig(), now: now, mode: .client).automations
        XCTAssertEqual(a?.state, .away(home: "mbp", holder: "mbp"))
        XCTAssertEqual(a?.status, "Run on mbp, the home")
        XCTAssertNil(a?.action)
        s.automations = .away(home: "mbp", holder: nil)
        a = MachinesModel(s, config: MachinesConfig(), now: now, mode: .client).automations
        XCTAssertEqual(a?.status, "Paused · OverSire is closed on mbp")
        XCTAssertNil(a?.action)
    }

    func testModeIsFoundInTheSearch() {
        for q in ["mode", "client", "mirror"] {
            let hit = SettingsIndex.search(q).first
            XCTAssertEqual(hit?.anchor, .mode, q)
            XCTAssertEqual(hit?.anchor.page, .machines, q)
        }
    }

    func testAutomationsIsFoundInTheSearch() {
        XCTAssertEqual(SettingsIndex.search("automations").first?.anchor, .machines)
    }

    func testAnAppOnlyMacNamesTheMachineOfItsSessions() {
        let m = MachinesModel(MachinesSnapshot.sample("machines-app-only", now: now), config: MachinesConfig(sessions: "mbp"), now: now)
        XCTAssertEqual(m.state, .noDaemon)
        XCTAssertEqual(m.setupTitle, "No daemon on this Mac. Sessions run on mbp.")
        let none = MachinesModel(MachinesSnapshot(), config: MachinesConfig(), now: now)
        XCTAssertEqual(none.setupTitle, "Run the OverSire daemon on this Mac")
    }

    func testSampleScenesBuildTheirState() {
        let states = ["machines-empty", "machines-found", "machines-group"].map {
            MachinesModel(MachinesSnapshot.sample($0, now: now), config: MachinesConfig(), now: now).state
        }
        XCTAssertEqual(states, [.noDaemon, .solo, .group])
    }

    func testVerifyScenesBuildTheirState() throws {
        let some = try XCTUnwrap(MachinesModel(MachinesSnapshot.sample("machines-verify", now: now), config: MachinesConfig(), now: now).verify)
        XCTAssertEqual(some.rows.map(\.machine), ["mini", "mbp", "mba", "devbox"])
        XCTAssertEqual(some.next, "mbp")
        XCTAssertEqual(some.skipped, [.init(machine: "mini", why: .full)])
        let full = try XCTUnwrap(MachinesModel(MachinesSnapshot.sample("machines-verify-full", now: now), config: MachinesConfig(), now: now).verify)
        XCTAssertTrue(full.allFull)
        XCTAssertEqual(some.hookWarnings, [])
        let hooks = try XCTUnwrap(MachinesModel(MachinesSnapshot.sample("machines-verify-hooks", now: now), config: MachinesConfig(), now: now).verify)
        XCTAssertEqual(hooks.hookWarnings.map(\.machine), ["mini", "mba"])
    }

    // OVERSIRE-530
    func testClientChipFromReaders() {
        var s = snapshot()
        s.readers = [MirrorPeer(machine: "mba", name: "OverSire on mba", head: 4, seenAt: now.addingTimeInterval(-300)),
                     MirrorPeer(machine: "devbox", name: "OverSire on devbox", head: 4, seenAt: now.addingTimeInterval(-601))]
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertEqual(m.machines.map(\.client), [false, true, false], "a reader seen in the last 10 min is a client")
        XCTAssertEqual(MachinesModel(snapshot(), config: MachinesConfig(), now: now).machines.map(\.client), [false, false, false])
    }

    func testModeStaysOnWhenOffline() {
        var s = MachinesSnapshot.sample("machines-client-offline", now: now)
        s.automations = .away(home: "mbp", holder: "mbp")
        let link = ClientLink.homeOffline(home: "mbp", since: now.addingTimeInterval(-720), data: Date(timeIntervalSince1970: 1_000_000))
        let k = MachinesModel(s, config: MachinesConfig(), now: now, mode: .client, link: link, counts: (2140, 38)).mode
        XCTAssertTrue(k.enabled, "a client can always go back to Full")
        XCTAssertNil(k.reason)
        XCTAssertEqual(k.dataTone.word, "Offline · 12 min ago")
        XCTAssertTrue(k.dataNote.hasSuffix("2,140 items · 38 repos"), k.dataNote)
        let closed = MachinesModel(s, config: MachinesConfig(), now: now, mode: .client, link: .appClosed(home: "mbp", data: nil)).mode
        XCTAssertEqual(closed.dataTone.word, "App closed")
        let none = MachinesModel(s, config: MachinesConfig(), now: now, mode: .client, link: .noSource(home: "mbp")).mode
        XCTAssertEqual(none.dataTone.word, "No source")
        let moving = MachinesModel(s, config: MachinesConfig(), now: now, mode: .client, link: .moving(to: "box")).mode
        XCTAssertEqual(moving.dataTone.word, "Moving")
        XCTAssertEqual(moving.dataTitle, "Data from box")
        XCTAssertEqual(moving.dataNote, "Home moved to box. Reading the data from box…")
    }

    // OVERSIRE-936
    private func device(_ id: String, _ name: String, _ kind: DeviceKind, _ m: MachineName, paired: TimeInterval = 86400 * 3,
                        seen: TimeInterval?) -> GroupDevice {
        GroupDevice(deviceId: id, name: name, kind: kind, machine: m, issuedBy: "mbp", issuedAt: now.addingTimeInterval(-paired),
                    lastSeen: seen.map { now.addingTimeInterval(-$0) })
    }

    private func withDevices() -> MachinesSnapshot {
        var s = snapshot()
        s.group?.devices = [device("d-mbp", "mbp", .daemon, "mbp", seen: 0), device("d-cli", "oversire CLI on mba", .cli, "mba", seen: 20),
                            device("d-app", "OverSire on mba", .app, "mba", seen: 180), device("d-new", "oversire CLI on mbp", .cli, "mbp", seen: nil),
                            device("d-watch", "watch", "watch", "mba", seen: nil)]
        return s
    }

    func testPairedDevicesListAppAndCLIDevices() {
        let m = MachinesModel(withDevices(), config: MachinesConfig(), now: now)
        XCTAssertEqual(m.devices.map(\.id), ["d-app", "d-cli", "d-watch", "d-new"], "no daemons; by machine, then name")
        XCTAssertEqual(m.devices.map(\.kind), [.app, .cli, "watch", .cli])
        XCTAssertEqual(m.devices.map(\.isThisMac), [false, false, false, true])
        XCTAssertTrue(MachinesModel(snapshot(), config: MachinesConfig(), now: now).devices.isEmpty)
    }

    func testPairedDeviceTexts() throws {
        let m = MachinesModel(withDevices(), config: MachinesConfig(), now: now)
        let cli = try XCTUnwrap(m.devices.first { $0.id == "d-cli" })
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        let paired = "Paired \(f.string(from: now.addingTimeInterval(-86400 * 3)))"
        XCTAssertEqual(cli.pairedText, paired)
        XCTAssertEqual(cli.seenText, "Last seen 20 s ago")
        XCTAssertEqual(cli.kindText, "CLI")
        XCTAssertEqual(cli.symbol, "terminal")
        XCTAssertEqual(cli.detail, "mba · \(paired) · Last seen 20 s ago")
        XCTAssertEqual(cli.label, "oversire CLI on mba, CLI, on mba, \(paired), Last seen 20 s ago")
        XCTAssertEqual(cli.confirmTitle, "Revoke oversire CLI on mba?")
        XCTAssertEqual(cli.confirmInfo, "oversire CLI on mba on mba loses access to the daemons of the group. Its next call fails. To use it again, pair it again.")
        let app = try XCTUnwrap(m.devices.first { $0.id == "d-app" })
        XCTAssertEqual(app.seenText, "Last seen 3 min ago")
        XCTAssertEqual(app.kindText, "App")
        XCTAssertNotEqual(app.symbol, cli.symbol, "the glyph tells the kind")
        let new = try XCTUnwrap(m.devices.first { $0.id == "d-new" })
        XCTAssertEqual(new.seenText, "Never seen")
        XCTAssertTrue(new.detail.hasPrefix("mbp (this Mac) · "), new.detail)
        let old = MachinesModel.Device(device("d-old", "old", .cli, "mba", paired: 86400 * 400, seen: nil), thisMac: "mbp", now: now)
        XCTAssertTrue(old.pairedText.contains(","), old.pairedText)
    }

    func testRevokeIsOffWithoutALocalDaemon() {
        XCTAssertNil(MachinesModel(withDevices(), config: MachinesConfig(), now: now).revokeTip)
        var s = withDevices()
        s.info = nil
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertEqual(m.devices.count, 4)
        XCTAssertEqual(m.revokeTip, "Revoke it on mbp.")
    }

    // OVERSIRE-1023: the role of each machine. HOME, WORKER for another member, CLIENT for a machine with no member.
    func testWorkerAndClientChips() {
        var s = snapshot()
        XCTAssertEqual(MachinesModel(s, config: MachinesConfig(), now: now).machines.map(\.worker), [false, true, true], "mbp is HOME, mba and devbox are WORKER")
        s.group?.members = [member("mbp", "100.97.81.23", roles: ["serve", "runner"]), member("mini", "100.64.9.7", roles: ["serve", "runner"])]
        s.group?.devices = [device("d-mbp", "mbp", .daemon, "mbp", seen: 0),
                            device("d-mba-app", "OverSire on mba", .app, "mba", seen: 180),
                            device("d-mba-cli", "oversire CLI on mba", .cli, "mba", seen: 20),
                            device("d-watch", "watch", "watch", "mba", seen: nil),
                            device("d-mini-cli", "oversire CLI on mini", .cli, "mini", seen: 20)]
        let m = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertEqual(m.machines.map(\.name), ["mbp", "mini"])
        XCTAssertEqual(m.machines.map(\.home), [true, false])
        XCTAssertEqual(m.machines.map(\.worker), [false, true], "mini is WORKER, also when it runs orders")
        XCTAssertTrue(m.here, "the app is on the home Mac")
        XCTAssertEqual(m.devices.map(\.id), ["d-mba-app", "d-mba-cli", "d-watch", "d-mini-cli"])
        XCTAssertEqual(m.devices.map(\.client), [true, true, true, false], "a machine with no member is a CLIENT. A machine with a member is never a CLIENT")
        XCTAssertTrue(m.devices[0].label.hasSuffix(", client"), m.devices[0].label)
        XCTAssertFalse(m.devices[3].label.hasSuffix(", client"), m.devices[3].label)

        // The app on mba is away from the home. A member with devices is not a CLIENT.
        s.info = info("mba", "100.71.4.12")
        s.group?.members = [member("mbp", "100.97.81.23"), member("mba", "100.71.4.12")]
        s.group?.devices = [device("d-mbp-cli", "oversire CLI on mbp", .cli, "mbp", seen: 20), device("d-mba-cli", "oversire CLI on mba", .cli, "mba", seen: 20)]
        let worker = MachinesModel(s, config: MachinesConfig(), now: now)
        XCTAssertFalse(worker.here)
        XCTAssertEqual(worker.machines.map(\.worker), [false, true], "this Mac shows its WORKER role")
        XCTAssertEqual(worker.devices.map(\.client), [false, false])
    }

    // Only the app on the home Mac makes another machine the home. The confirm names the machine and the command.
    func testMakeHomeConfirm() {
        let t = MachinesModel.homeConfirm("mini")
        XCTAssertEqual(t.title, "Make mini the home?")
        XCTAssertEqual(t.info, "The store and the automations move to mini. The command is `oversire group home mini`.")
    }

    // The scenes of `--uishots` that show the Automations row build it.
    func testAutomationsScenes() {
        func row(_ scene: String) -> MachinesModel.Automations? {
            MachinesModel(MachinesSnapshot.sample(scene, now: now), config: MachinesConfig(), now: now).automations
        }
        XCTAssertEqual(row("machines-auto-owner")?.status, "Run on this Mac")
        XCTAssertEqual(row("machines-auto-other")?.status, "Run on mbp, the home")
        XCTAssertEqual(row("machines-auto-home-closed")?.status, "Paused · OverSire is closed on mbp")
        XCTAssertEqual(row("machines-auto-client-none")?.status, "Paused · OverSire is closed on mbp")
        XCTAssertEqual(row("machines-auto-paused")?.status, "Paused · home offline")
        for scene in ["machines-auto-owner", "machines-auto-other", "machines-auto-home-closed", "machines-auto-paused", "machines-auto-client",
                      "machines-auto-client-none", "machines-mode-full", "machines-mode-confirm", "machines-mode-client", "machines-client-offline"] {
            XCTAssertNotNil(row(scene), scene)
            XCTAssertTrue(MachinesSnapshot.scenes.contains(scene), scene)
        }
        // A worker of the home shows the app on mbp as the holder. This Mac shows its WORKER role.
        let worker = MachinesModel(MachinesSnapshot.sample("machines-auto-other", now: now), config: MachinesConfig(), now: now)
        XCTAssertFalse(worker.here)
        XCTAssertEqual(worker.machines.map(\.worker), [false, true, true])
    }

    func testApproveSheetNamesTheCLI() {
        func frame(_ kind: DeviceKind) -> JoinRequestFrame {
            JoinRequestFrame(request: "r-1", machine: "mba", host: "100.71.4.12", kind: kind, confirm: "4821", expiresAt: now)
        }
        let cli = MachineSheets.approveTexts(frame(.cli))
        XCTAssertEqual(cli.note, "Approve only if mba shows the same code. mba can then run oversire commands on this Mac, also app commands and vendor CLIs.")
        XCTAssertEqual(cli.from, "from 100.71.4.12 · the oversire CLI on mba")
        XCTAssertEqual(MachineSheets.approveTexts(frame(.app)).from, "from 100.71.4.12 · the app on mba")
        XCTAssertTrue(MachineSheets.approveTexts(frame(.daemon)).note.hasSuffix("and send work orders."))
    }

    func testRevokeCallsTheDeleteRoute() async throws {
        var g = group([member("mbp", "100.97.81.23")])
        g.devices = [device("d-cli", "oversire CLI on mba", .cli, "mba", seen: 20)]
        let local = FakeDaemon(machine: "mbp", group: g)
        let c = MachinesController()
        c.frozen = true
        c.changed = {}
        c.local = client(local)
        var s = withDevices()
        s.group = g
        c.use(s)
        let d = try XCTUnwrap(c.model.devices.first)
        await c.revoke(d)
        XCTAssertTrue(local.calls.contains("DELETE /v1/group/devices/d-cli"), "\(local.calls)")
        XCTAssertNil(c.notice)
        await c.revoke(d)
        XCTAssertNotNil(c.notice, "a second revoke finds no device")
    }

    // OVERSIRE-1024: a `group.home_recovered` row shows its banner one time.
    func testRecoveryBanner() {
        let c = MachinesController()
        c.frozen = true
        c.changed = {}
        func event(_ id: String, kind: Event.Kind = .groupHomeRecovered, seconds: Int = 11040) -> Event {
            Event(seq: 1, seenAt: now, draft: EventDraft(id: id, at: now, kind: kind, actorType: .human, actor: "flarco@gmail.com", via: "cli",
                                                         summary: "mini is the home; mbp was offline for 3 h 4 min",
                                                         payload: ["from": .string("mbp"), "to": .string("mini"), "silentSeconds": .int(seconds),
                                                                   "forced": .bool(false), "records": .int(0)]))
        }
        XCTAssertNil(c.recovery)
        let e = event("group:g-1:recovered:1")
        c.received(e)
        XCTAssertEqual(c.recovery?.id, e.id)
        XCTAssertEqual(c.recovery?.text, "mini is the home now. mbp was offline for 3 h 4 min.")

        // The same row after a dismiss shows no banner again.
        c.dismissRecovery()
        c.received(e)
        XCTAssertNil(c.recovery)

        // Another kind of row does nothing. Another recovery shows its text.
        c.received(event("group:g-1:home:1", kind: .groupHomeChanged))
        XCTAssertNil(c.recovery)
        c.received(event("group:g-1:recovered:2", seconds: 300))
        XCTAssertEqual(c.recovery?.text, "mini is the home now. mbp was offline for 5 min.")
        c.dismissRecovery()
        XCTAssertNil(c.recovery)
        XCTAssertEqual(MachinesController.offlineFor(-5), "0 s")
        XCTAssertEqual(MachinesController.offlineFor(45), "45 s")
        XCTAssertEqual(MachinesController.offlineFor(3600), "1 h 0 min")
    }
}

// MARK: Update

@MainActor
final class MachineUpdateTests: XCTestCase {
    private let noWrite = "update: no write access to /usr/local/bin"

    private func controller(_ remote: FakeDaemon?) -> MachinesController {
        let c = MachinesController()
        c.frozen = true
        c.restartWait = 0
        c.changed = {}
        var s = MachinesSnapshot()
        s.info = info("mba")
        c.use(s)
        c.daemon = { name in remote.map { DaemonClient(base: URL(string: "http://\(name):7690")!, token: "t", http: $0) } }
        return c
    }

    private func settle(_ c: MachinesController) async {
        _ = await Wait.until(timeout: .seconds(1)) { c.updating.isEmpty }
    }

    func testHintAfterAppUpdate() async {
        let local = FakeDaemon(machine: "mba")
        let c = controller(nil)
        c.local = client(local)
        c.hintLocalUpdate()
        _ = await Wait.until(timeout: .seconds(1)) { !local.requests.isEmpty }
        let r = local.requests.filter { $0.url?.path == "/v1/update" }
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r.first?.httpMethod, "POST")
        XCTAssertEqual(r.first?.url?.query, "hint=1")
        XCTAssertNil(c.notice)
    }

    func testFixUpdateRetriesARemote() async {
        let mbp = FakeDaemon(machine: "mbp")
        mbp.update = DaemonUpdate(checkedAt: now, latest: "0.4.1")
        let c = controller(mbp)
        var s = c.snapshot
        s.group = group([member("mba", "100.71.4.12", version: "0.4.0"), member("mbp", "100.97.81.23", version: "0.3.0")])
        s.health = ["mbp": .live]
        s.updates["mbp"] = DaemonUpdate(checkedAt: now, latest: "0.4.1", error: "update: offline")
        c.use(s)
        XCTAssertEqual(c.model.machines.last?.fix, .retry)
        c.fixUpdate("mbp")
        XCTAssertTrue(c.updating.contains("mbp"))
        await settle(c)
        XCTAssertEqual(mbp.calls, ["POST /v1/update"])

        s.updates["mbp"] = DaemonUpdate(checkedAt: now, latest: "0.4.1", error: noWrite, fix: .move)
        c.use(s)
        c.fixUpdate("mbp")
        c.fixUpdate("nobody")
        XCTAssertTrue(c.updating.isEmpty, "elsewhere: no call")
        XCTAssertEqual(mbp.calls.count, 1)
    }

    // OVERSIRE-1023: Make home shows the text of a daemon that refuses the move.
    func testMakeHomeShowsTheErrorOfTheDaemon() async {
        struct Refusing: HTTPTransport {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                (Data(#"{"error":"mini does not answer. The home does not change."}"#.utf8),
                 HTTPURLResponse(url: request.url!, statusCode: 502, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        }
        let c = controller(nil)
        c.local = DaemonClient(base: DaemonClient.loopback, token: nil, http: Refusing())
        c.setHome("mini")
        _ = await Wait.until(timeout: .seconds(1)) { c.notice != nil }
        XCTAssertEqual(c.notice, "Make home: Mini does not answer. The home does not change.")
    }

    // OVERSIRE-1023: the only call of the Automations row is Retry. An app away from the home reads the holder.
    func testRetryReadsTheHolder() async {
        let home = FakeDaemon(machine: "mbp", group: group([member("mbp", "100.97.81.23"), member("mba", "100.71.4.12")]))
        let me = AutomationOwner(home: { _ in .member("mbp", client(home), here: false) }, device: "app-mba", name: { "mba" })
        let c = controller(nil)
        var s = c.snapshot
        s.group = home.group
        c.use(s)
        c.owner = { me }
        c.retryAutomations()
        XCTAssertEqual(c.automationCall, "Retry")
        _ = await Wait.until(timeout: .seconds(1)) { c.automationCall == nil }
        XCTAssertEqual(c.model.automations?.state, .away(home: "mbp", holder: nil))
        XCTAssertEqual(home.calls, ["GET /v1/leases/\(AutomationOwner.leaseName)"], "no POST: only the app on the home asks")
    }

    func testRuntimeRetry() async {
        let mba = FakeDaemon(machine: "mba")
        mba.runtime.runtimes = [DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: true, stream: RuntimeStream(state: .live))]
        let c = controller(mba)
        var s = c.snapshot
        s.runtimes["mba"] = [DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: false, error: "Orca is not running.")]
        c.use(s)
        c.retry("mba", runtime: "orca")
        XCTAssertEqual(c.runtimeCalls["mba/orca"], "Retry")
        _ = await Wait.until(timeout: .seconds(1)) { c.runtimeCalls.isEmpty }
        XCTAssertEqual(mba.calls, ["POST /v1/runtimes/orca/retry"])
        XCTAssertEqual(c.model.runtimes.first?.state, .live)
        XCTAssertNil(c.notice)

        c.retry("mba", runtime: "nope")
        _ = await Wait.until(timeout: .seconds(1)) { c.runtimeCalls.isEmpty }
        XCTAssertEqual(c.notice?.hasPrefix("Retry nope on mba:"), true)

        let none = controller(nil)
        none.retry("mbp", runtime: "orca")
        XCTAssertEqual(none.notice, "Retry orca on mbp: OverSire has no link to mbp. Check that it is online.")
    }

    func testRuntimePair() async {
        let mba = FakeDaemon(machine: "mba")
        mba.runtime.runtimes = [DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: true,
                                              stream: RuntimeStream(state: .textOnly, reason: "Pair Orca.", pairable: true))]
        let c = controller(mba)
        var s = c.snapshot
        s.runtimes["mba"] = mba.runtime.runtimes
        c.use(s)
        c.pair("mba", runtime: "orca", link: "bad")
        XCTAssertEqual(c.runtimeCalls["mba/orca"], "Pair")
        _ = await Wait.until(timeout: .seconds(1)) { c.runtimeCalls.isEmpty }
        XCTAssertEqual(c.notice, "Pair orca on mba: Orca refused the device token.")
        XCTAssertEqual(c.model.runtimes.first?.state, .textOnly)

        c.notice = nil
        c.pair("mba", runtime: "orca", link: "orca://pair?code=x")
        _ = await Wait.until(timeout: .seconds(1)) { c.runtimeCalls.isEmpty }
        XCTAssertNil(c.notice)
        XCTAssertEqual(c.model.runtimes.first?.state, .live)
        XCTAssertEqual(c.model.runtimes.first?.canUnpair, true)

        c.unpair("mba", runtime: "orca")
        _ = await Wait.until(timeout: .seconds(1)) { c.runtimeCalls.isEmpty }
        XCTAssertEqual(c.model.runtimes.first?.canPair, true)
        XCTAssertEqual(mba.calls, ["POST /v1/runtimes/orca/pair", "POST /v1/runtimes/orca/pair", "DELETE /v1/runtimes/orca/pair"])
    }

    func testRemoteUpdate() async {
        let mbp = FakeDaemon(machine: "mbp")
        mbp.update = DaemonUpdate(checkedAt: now, latest: "0.2.2", installed: "0.2.2")
        let c = controller(mbp)
        c.update("mbp")
        XCTAssertTrue(c.updating.contains("mbp"))
        await settle(c)
        XCTAssertEqual(mbp.calls, ["POST /v1/update"])
        XCTAssertNil(c.notice)
    }

    func testRemoteUpdateErrors() async {
        let mbp = FakeDaemon(machine: "mbp")
        mbp.update = DaemonUpdate(checkedAt: now, latest: "0.2.2", error: "update: no write access to /usr/local/bin")
        var c = controller(mbp)
        c.update("mbp")
        await settle(c)
        XCTAssertEqual(c.notice, "Update mbp: update: no write access to /usr/local/bin")

        mbp.update = nil
        c = controller(mbp)
        c.update("mbp")
        await settle(c)
        XCTAssertEqual(c.notice, "Update mbp: it runs a CLI before 0.2.2, which cannot update from here. "
                       + "Open OverSire on mbp and use Update in Settings › Machines.")

        c = controller(nil)
        c.update("mbp")
        XCTAssertEqual(c.notice, "Update mbp: OverSire has no link to mbp. Check that it is online.")
    }
}

// MARK: Keyboard

@MainActor
final class MachineSheetKeyboardTests: XCTestCase {
    override func tearDown() {
        MachineSheets.open?.dismiss()
        super.tearDown()
    }

    private func key(_ code: UInt16, _ chars: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    /// The views that Tab visits from the first key view.
    private func loop(_ w: NSWindow) -> [NSView] {
        var out: [NSView] = []
        var v = w.contentView?.nextValidKeyView ?? w.contentView?.nextKeyView
        while let x = v, !out.contains(x), out.count < 50 { out.append(x); v = x.nextKeyView }
        return out
    }

    func testApproveDialogReturnApprovesEscapeDenies() {
        let r = JoinRequestFrame(request: "r-1", machine: "mba", host: "100.71.4.12", confirm: "4821", expiresAt: Date().addingTimeInterval(300))
        var answers: [Bool] = []
        var s = MachineSheets.approve(r, group: "My machines", over: nil) { answers.append($0) }
        XCTAssertTrue(s.performKeyEquivalent(with: key(36, "\r")))
        s = MachineSheets.approve(r, group: "My machines", over: nil) { answers.append($0) }
        s.cancelOperation(nil)
        XCTAssertEqual(answers, [true, false])
        XCTAssertNil(MachineSheets.open)
    }

    func testJoinCodeTabReachesEachControl() {
        let d = FakeDaemon(machine: "mba")
        d.online = false
        let flow = JoinFlow(local: client(d), machines: nil, http: d)
        let s = MachineSheets.joinCode(over: nil, flow: flow)
        s.recalculateKeyViewLoop()
        let views = loop(s)
        let fields = views.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        XCTAssertEqual(fields.map { $0.accessibilityLabel() }, ["Machine", "Code"])
        XCTAssertNotNil(views.first { $0 === s.cancelButton })
        XCTAssertNotNil(views.first { $0 === s.primaryButton })
        XCTAssertEqual(s.cancelButton?.keyEquivalent, "\u{1b}")
        XCTAssertEqual(s.primaryButton?.keyEquivalent, "\r")
        s.cancelOperation(nil)
        XCTAssertNil(MachineSheets.open)
        XCTAssertEqual(flow.phase, .idle)
    }

    func testOneButtonSheetsCloseOnReturnAndEscape() {
        var s = MachineSheets.add(over: nil, invite: GroupInvite(code: "K7Q2-M9XD", via: "mbp", expiresAt: Date().addingTimeInterval(600)))
        XCTAssertTrue(s.performKeyEquivalent(with: key(36, "\r")))
        XCTAssertNil(MachineSheets.open)
        s = MachineSheets.waiting(over: nil, phase: .waiting(confirm: "4821", host: "mbp"), expires: Date().addingTimeInterval(60)) {}
        s.cancelOperation(nil)
        XCTAssertNil(MachineSheets.open)
        var answer: Bool?
        s = MachineSheets.consent(over: nil) { answer = $0 }
        s.cancelOperation(nil)
        XCTAssertEqual(answer, false)
    }

    func testClockText() {
        XCTAssertEqual(DialogSheet.clock(581), "9:41")
        XCTAssertEqual(DialogSheet.clock(-3), "0:00")
    }
}

// MARK: Loading

@MainActor
final class MachinesLoadingTests: XCTestCase {
    private func controller(_ d: FakeDaemon) -> MachinesController {
        let c = MachinesController()
        c.local = client(d)
        c.installed = { true }
        c.path = { "~/.local/bin/oversire" }
        c.latest = { nil }
        c.onPath = { true }
        c.changed = {}
        return c
    }

    private func loadingPosts(_ c: MachinesController, _ f: () async -> Void) async -> [Bool] {
        var seen: [Bool] = []
        let o = NotificationCenter.default.addObserver(forName: MachinesController.loadingChanged, object: c, queue: nil) { _ in
            MainActor.assumeIsolated { seen.append(c.loading) }
        }
        await f()
        NotificationCenter.default.removeObserver(o)
        return seen
    }

    func testReadingUntilTheFirstReadEnds() async {
        let c = controller(FakeDaemon(machine: "mba"))
        XCTAssertTrue(c.reading, "no \"no daemon\" before the first read")
        let posts = await loadingPosts(c) { await c.load() }
        XCTAssertEqual(posts, [true, false])
        XCTAssertFalse(c.reading)
        XCTAssertEqual(c.model.state, .solo)
        XCTAssertEqual(c.model.machines.map(\.name), ["mba"])
    }

    func testEmptyOnlyAfterTheFirstRead() async {
        let d = FakeDaemon(machine: "mba")
        d.online = false
        let c = controller(d)
        XCTAssertTrue(c.reading)
        await c.load()
        XCTAssertFalse(c.reading)
        XCTAssertEqual(c.model.state, .noDaemon)
    }

    func testALaterReadKeepsTheList() async {
        let d = FakeDaemon(machine: "mba")
        let c = controller(d)
        await c.load()
        var during: [String] = []
        let o = NotificationCenter.default.addObserver(forName: MachinesController.loadingChanged, object: c, queue: nil) { _ in
            MainActor.assumeIsolated { if c.loading { during = c.model.machines.map(\.name) + (c.reading ? ["reading"] : []) } }
        }
        await c.load()
        NotificationCenter.default.removeObserver(o)
        XCTAssertEqual(during, ["mba"])
    }
}

// OVERSIRE-412 and OVERSIRE-1101: Work › Queues tells why autopilot does not run on this Mac.
final class AutopilotNoteTests: XCTestCase {
    func testNote() {
        let held = QueueIndexPage.autopilotNote(.away(home: "mbp", holder: "mbp"), device: "app-mba")
        XCTAssertEqual(held?.title, "Autopilot runs on mbp, the home.")
        XCTAssertNil(held?.action)
        XCTAssertEqual(held?.body, "The app on the home runs the automations. This Mac shows the results.")
        let closed = QueueIndexPage.autopilotNote(.away(home: "mbp", holder: nil), device: "app-mba")
        XCTAssertEqual(closed?.title, "Autopilot waits for OverSire on mbp.")
        XCTAssertNil(closed?.action)
        XCTAssertEqual(QueueIndexPage.autopilotNote(.away(home: "", holder: nil), device: "app-mba")?.title, "Autopilot waits for OverSire on the home Mac.",
                       "before the first read of the holder")
        let paused = QueueIndexPage.autopilotNote(.paused("devbox"), device: "app-mbp")
        XCTAssertEqual(paused?.title, "Autopilot waits for devbox.")
        XCTAssertEqual(paused?.action, "Retry")
        XCTAssertEqual(QueueIndexPage.autopilotNote(.paused(""), device: "app-mbp")?.title, "Autopilot waits for the home Mac.")
        let lease = Lease(name: AutomationOwner.leaseName, holder: "app-mba", holderName: "mba", epoch: 3, until: Date())
        XCTAssertNil(QueueIndexPage.autopilotNote(.owner(lease), device: "app-mba"))
        XCTAssertNil(QueueIndexPage.autopilotNote(.solo, device: "app-mba"))
        XCTAssertNil(QueueIndexPage.autopilotNote(nil, device: "app-mba"))
    }
}

// MARK: CI redirect switch (OVERSIRE-555)

@MainActor
final class CIRedirectSwitchTests: XCTestCase {
    private actor Rows: EventOutlet {
        var rows: [EventDraft] = []
        func append(_ drafts: [EventDraft]) { rows += drafts }
        func link(_ links: [ItemLink]) {}
    }

    private func switches(_ v: NSView) -> [NSSwitch] {
        ((v as? NSSwitch).map { [$0] } ?? []) + v.subviews.flatMap(switches)
    }

    private func texts(_ v: NSView) -> [String] {
        ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts)
    }

    private func page(_ c: MachinesController, settings: HookSettings?) -> SettingsPage {
        var s = MachinesSnapshot()
        s.installed = true
        s.info = info("mbp")
        s.hooks = [HarnessHooks(name: "claude", hooks: .installed), HarnessHooks(name: "codex", hooks: .untrusted)]
        s.hookSettings = settings
        c.use(s)
        let p = SettingsPage(.settings(.machines), data: TestAppData(), router: Router())
        _ = p.view
        return p
    }

    func testCIRedirectSwitch() async throws {
        let d = FakeDaemon(machine: "mbp")
        let outlet = Rows()
        let desk = EventDesk(outlet: outlet)
        desk.machine = { "mbp" }
        let c = MachinesController.shared
        let saved = (c.local, c.desk, c.frozen, c.changed, c.config, c.owner)
        defer { (c.local, c.desk, c.frozen, c.changed, c.config, c.owner) = saved }
        c.local = client(d)
        c.desk = { desk }
        c.frozen = true
        c.changed = {}
        c.config = { MachinesConfig(hooksConsent: true) }
        c.owner = { nil }

        let p = page(c, settings: HookSettings(ciRedirect: true))
        let sw = try XCTUnwrap(switches(p.view).first { $0.accessibilityLabel() == "Send CI polls to OverSire" })
        XCTAssertEqual(sw.state, .on)
        XCTAssertTrue(sw.isEnabled)
        sw.performClick(nil)
        _ = await Wait.until(timeout: .seconds(2)) { d.body(of: "PUT /v1/hooks/settings") != nil }
        XCTAssertEqual(d.body(of: "PUT /v1/hooks/settings")?["ciRedirect"] as? Bool, false)
        for _ in 0..<200 where await outlet.rows.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        let rows = await outlet.rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .settingsChanged)
        XCTAssertEqual(rows.first?.payload, ["section": .string("hooks"), "keys": .array([.string("ciRedirect")]), "from": .string("mbp")])
        XCTAssertEqual(c.model.ciRedirect, false)
    }

    func testOldDaemonShowsTheSwitchOff() throws {
        let c = MachinesController.shared
        let saved = (c.frozen, c.config, c.owner)
        defer { (c.frozen, c.config, c.owner) = saved }
        c.frozen = true
        c.config = { MachinesConfig(hooksConsent: true) }
        c.owner = { nil }
        let p = page(c, settings: nil)
        let sw = try XCTUnwrap(switches(p.view).first { $0.accessibilityLabel() == "Send CI polls to OverSire" })
        XCTAssertEqual(sw.state, .off)
        XCTAssertFalse(sw.isEnabled)
        XCTAssertTrue(texts(p.view).contains("Update oversire to use this."))
    }

    func testSwitchIsFoundInTheSearch() {
        let hits = SettingsIndex.entries.filter { $0.title == "Send CI polls to OverSire" }
        XCTAssertEqual(hits.map(\.anchor), [.hooks])
    }

    private func slotsRows(_ v: NSView, _ title: String) -> [NSPopUpButton] {
        ((v as? NSPopUpButton).flatMap { $0.accessibilityLabel() == title ? [$0] : nil } ?? []) + v.subviews.flatMap { slotsRows($0, title) }
    }

    func testSetTestSlotsCallsTheMachineAndWritesTheRow() async throws {
        let d = FakeDaemon(machine: "mbp")
        d.verifySettings = VerifyMachineSettings(slots: 2, takeRemote: true)
        let outlet = Rows()
        let desk = EventDesk(outlet: outlet)
        desk.machine = { "mbp" }
        let c = MachinesController.shared
        let saved = (c.local, c.desk, c.frozen, c.changed, c.config, c.owner, c.daemon)
        defer { (c.local, c.desk, c.frozen, c.changed, c.config, c.owner, c.daemon) = saved }
        c.local = client(d)
        c.desk = { desk }
        c.frozen = true
        c.changed = {}
        c.config = { MachinesConfig(hooksConsent: true) }
        c.owner = { nil }
        c.daemon = { _ in client(d) }

        var s = MachinesSnapshot()
        s.installed = true
        s.info = info("mbp")
        s.group = group([member("mbp", "100.97.81.23")])
        s.verify = ["mbp": VerifyMachineSettings(slots: 2, takeRemote: true)]
        c.use(s)
        let p = SettingsPage(.settings(.machines), data: TestAppData(), router: Router())
        _ = p.view
        let pop = try XCTUnwrap(slotsRows(p.view, "Test slots on mbp").first)
        XCTAssertEqual(pop.titleOfSelectedItem, "2")
        pop.selectItem(withTitle: "4")
        _ = pop.target?.perform(pop.action, with: pop)
        _ = await Wait.until(timeout: .seconds(2)) { d.body(of: "PUT /v1/verify/machine") != nil }
        let body = d.body(of: "PUT /v1/verify/machine")
        XCTAssertEqual(body?["slots"] as? Int, 4)
        XCTAssertEqual(body?["takeRemote"] as? Bool, true)
        for _ in 0..<200 where await outlet.rows.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        let rows = await outlet.rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .settingsChanged)
        XCTAssertEqual(rows.first?.payload, ["section": .string("verify"), "keys": .array([.string("slots")]), "from": .string("mbp")])
        XCTAssertEqual(c.snapshot.verify["mbp"]?.slots, 4)
    }

    func testVerifyRedirectSwitch() async throws {
        let d = FakeDaemon(machine: "mbp")
        let outlet = Rows()
        let desk = EventDesk(outlet: outlet)
        desk.machine = { "mbp" }
        let c = MachinesController.shared
        let saved = (c.local, c.desk, c.frozen, c.changed, c.config, c.owner)
        defer { (c.local, c.desk, c.frozen, c.changed, c.config, c.owner) = saved }
        c.local = client(d)
        c.desk = { desk }
        c.frozen = true
        c.changed = {}
        c.config = { MachinesConfig(hooksConsent: true) }
        c.owner = { nil }

        let p = page(c, settings: HookSettings(ciRedirect: true, verifyRedirect: true))
        let sw = try XCTUnwrap(switches(p.view).first { $0.accessibilityLabel() == "Send tests to Verify" })
        XCTAssertEqual(sw.state, .on)
        XCTAssertTrue(sw.isEnabled)
        sw.performClick(nil)
        _ = await Wait.until(timeout: .seconds(2)) { d.body(of: "PUT /v1/hooks/settings") != nil }
        let body = d.body(of: "PUT /v1/hooks/settings")
        XCTAssertEqual(body?["verifyRedirect"] as? Bool, false)
        XCTAssertEqual(body?["ciRedirect"] as? Bool, true, "the other switch keeps its value")
        for _ in 0..<200 where await outlet.rows.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        let rows = await outlet.rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.payload, ["section": .string("hooks"), "keys": .array([.string("verifyRedirect")]), "from": .string("mbp")])
        XCTAssertEqual(c.model.verifyRedirect, false)
    }

    func testOldDaemonShowsTheVerifySwitchOff() throws {
        let c = MachinesController.shared
        let saved = (c.frozen, c.config, c.owner)
        defer { (c.frozen, c.config, c.owner) = saved }
        c.frozen = true
        c.config = { MachinesConfig(hooksConsent: true) }
        c.owner = { nil }
        let p = page(c, settings: nil)
        let sw = try XCTUnwrap(switches(p.view).first { $0.accessibilityLabel() == "Send tests to Verify" })
        XCTAssertEqual(sw.state, .off)
        XCTAssertFalse(sw.isEnabled)
    }

    func testVerifySwitchsAreFoundInTheSearch() {
        XCTAssertEqual(SettingsIndex.entries.filter { $0.title == "Send tests to Verify" }.map(\.anchor), [.hooks])
        XCTAssertEqual(SettingsIndex.entries.filter { $0.title == "Test slots" }.map(\.anchor), [.verify])
        XCTAssertEqual(SettingsIndex.entries.filter { $0.title == "Send runs to other machines" }.map(\.anchor), [.verify])
        XCTAssertEqual(SettingsIndex.search("send runs to other").first?.anchor, .verify)
    }

    // MARK: Verify card (OVERSIRE-706)

    private func buttons(_ v: NSView, _ label: String) -> [NSButton] {
        ((v as? NSButton).flatMap { $0.accessibilityLabel() == label ? [$0] : nil } ?? []) + v.subviews.flatMap { buttons($0, label) }
    }

    /// A page for mbp (this Mac, home) with mba and devbox. The order is mba, mbp, devbox. `placement` nil: an old home.
    private func verifyPage(_ d: FakeDaemon, placement: VerifyPlacement? = VerifyPlacement(order: ["mba", "mbp", "devbox"], place: .heavy),
                            at t: Date = Date(timeIntervalSince1970: 3_000_000)) -> (MachinesController, SettingsPage) {
        let c = MachinesController.shared
        c.local = client(d)
        c.daemon = { _ in client(d) }
        c.frozen = true
        c.changed = {}
        c.config = { MachinesConfig(hooksConsent: true) }
        c.owner = { nil }
        var s = MachinesSnapshot()
        s.installed = true
        s.info = info("mbp")
        s.group = group([member("mbp", "100.97.81.23"), member("mba", "100.71.4.12", seen: 20), member("devbox", "100.88.20.3", seen: 7300)])
        s.health = ["mba": .live, "devbox": .failed("no answer")]
        s.verify = ["mbp": VerifyMachineSettings(slots: 3, takeRemote: true), "mba": VerifyMachineSettings(slots: 4, takeRemote: false)]
        s.loads = ["mbp": VerifyLoad(machine: "mbp", slots: 3, running: 1, queued: 0, takeRemote: true),
                   "mba": VerifyLoad(machine: "mba", slots: 4, running: 0, queued: 0, takeRemote: false)]
        s.placement = placement
        c.use(s)
        let p = SettingsPage(.settings(.machines), data: TestAppData(), router: Router())
        _ = p.view
        return (c, p)
    }

    private func saveController() -> () -> Void {
        let c = MachinesController.shared
        let saved = (c.local, c.desk, c.frozen, c.changed, c.config, c.owner, c.daemon, c.pageOpen, c.now, c.after)
        return { (c.local, c.desk, c.frozen, c.changed, c.config, c.owner, c.daemon, c.pageOpen, c.now, c.after) = saved }
    }

    func testMoveUpPutsTheOrder() async throws {
        let restore = saveController()
        defer { restore() }
        let d = FakeDaemon(machine: "mbp")
        d.verifyPlacement = VerifyPlacement(order: ["mba", "mbp", "devbox"], place: .all)
        let (c, p) = verifyPage(d, placement: d.verifyPlacement)
        let up = try XCTUnwrap(buttons(p.view, "Move mbp up").first)
        XCTAssertTrue(up.isEnabled)
        XCTAssertFalse(try XCTUnwrap(buttons(p.view, "Move mba up").first).isEnabled, "the first row cannot move up")
        XCTAssertFalse(try XCTUnwrap(buttons(p.view, "Move devbox down").first).isEnabled, "the last row cannot move down")
        up.performClick(nil)
        _ = await Wait.until(timeout: .seconds(2)) { c.snapshot.placement?.order == ["mbp", "mba", "devbox"] }
        let body = d.body(of: "PUT /v1/verify/placement")
        XCTAssertEqual(body?["order"] as? [String], ["mbp", "mba", "devbox"])
        XCTAssertEqual(body?["place"] as? String, "all", "the place stays")
        XCTAssertEqual(c.model.verify?.rows.map(\.machine), ["mbp", "mba", "devbox"])
    }

    func testPlacePopUpPutsThePlace() async throws {
        let restore = saveController()
        defer { restore() }
        let outlet = Rows()
        let desk = EventDesk(outlet: outlet)
        desk.machine = { "mbp" }
        let d = FakeDaemon(machine: "mbp")
        d.verifyPlacement = VerifyPlacement(order: ["mba", "mbp", "devbox"], place: .heavy)
        let (c, p) = verifyPage(d, placement: d.verifyPlacement)
        c.desk = { desk }
        let pop = try XCTUnwrap(slotsRows(p.view, "Send runs to other machines").first)
        XCTAssertEqual(pop.titleOfSelectedItem, "Heavy runs")
        XCTAssertEqual(pop.itemTitles, ["Heavy runs", "All runs", "No runs"])
        pop.selectItem(withTitle: "All runs")
        _ = pop.target?.perform(pop.action, with: pop)
        _ = await Wait.until(timeout: .seconds(2)) { c.snapshot.placement?.place == .all }
        let body = d.body(of: "PUT /v1/verify/placement")
        XCTAssertEqual(body?["place"] as? String, "all")
        XCTAssertEqual(body?["order"] as? [String], ["mba", "mbp", "devbox"])
        let rows = await outlet.rows
        XCTAssertTrue(rows.isEmpty, "the home daemon writes the row")
    }

    func testOldHomeLocksTheOrder() throws {
        let restore = saveController()
        defer { restore() }
        let (c, p) = verifyPage(FakeDaemon(machine: "mbp"), placement: nil)
        XCTAssertEqual(c.model.verify?.lockNote, "Update oversire on mbp to set the order.")
        XCTAssertFalse(try XCTUnwrap(slotsRows(p.view, "Send runs to other machines").first).isEnabled)
        for n in ["Move mba down", "Move mbp up", "Move mbp down"] { XCTAssertFalse(try XCTUnwrap(buttons(p.view, n).first).isEnabled, n) }
        XCTAssertTrue(texts(p.view).contains("Update oversire on mbp to set the order."))
        XCTAssertTrue(try XCTUnwrap(slotsRows(p.view, "Test slots on mbp").first).isEnabled, "the slots stay")
    }

    func testPlacementFrameUpdatesThePage() {
        let restore = saveController()
        defer { restore() }
        let (c, _) = verifyPage(FakeDaemon(machine: "mbp"))
        XCTAssertEqual(c.model.verify?.rows.map(\.machine), ["mba", "mbp", "devbox"])
        c.placementChanged(VerifyPlacement(order: ["devbox", "mbp"], place: .none, updatedBy: "mba"))
        XCTAssertEqual(c.model.verify?.rows.map(\.machine), ["devbox", "mbp", "mba"])
        XCTAssertEqual(c.model.verify?.place, VerifyPlace.none)
    }

    func testVerifyCardShowsTheRows() throws {
        let restore = saveController()
        defer { restore() }
        let (_, p) = verifyPage(FakeDaemon(machine: "mbp"))
        let t = texts(p.view)
        XCTAssertTrue(t.contains("Gets the next run"))
        XCTAssertTrue(t.contains("0 of 4 busy · 4 free"))
        XCTAssertTrue(t.contains("Offline · skipped"))
        let squares = try XCTUnwrap(p.view.descendant { ($0 as? SlotSquares)?.total == 3 } as? SlotSquares)
        XCTAssertEqual(squares.accessibilityLabel(), "1 of 3 busy")
        XCTAssertEqual(switches(p.view).filter { ($0.accessibilityLabel() ?? "").hasPrefix("Take runs from other machines on") }.count, 3)
    }

    func testLoadsRefreshAtMostEveryTwoSeconds() async throws {
        let restore = saveController()
        defer { restore() }
        let d = FakeDaemon(machine: "mbp")
        d.verifyLoad = VerifyLoad(machine: "mbp", slots: 3, running: 2, queued: 0, takeRemote: true)
        let (c, _) = verifyPage(d)
        var t = Date(timeIntervalSince1970: 3_000_000)
        var later: [() -> Void] = []
        c.now = { t }
        c.after = { _, work in later.append(work) }
        c.pageOpen = { true }
        c.frozen = false
        // mbp and mba answer, so one round is two reads.
        let reads = { d.calls.filter { $0 == "GET /v1/verify/load" }.count / 2 }
        c.loadsChanged()
        _ = await Wait.until(timeout: .seconds(2)) { reads() == 1 }
        XCTAssertEqual(c.snapshot.loads["mbp"]?.running, 2)
        t += 1
        c.loadsChanged()
        c.loadsChanged()
        XCTAssertEqual(later.count, 1, "one read waits for the end of the 2 s")
        XCTAssertEqual(reads(), 1)
        t += 1.5
        later.removeFirst()()
        _ = await Wait.until(timeout: .seconds(2)) { reads() == 2 }
        c.pageOpen = { false }
        t += 5
        c.loadsChanged()
        XCTAssertEqual(reads(), 2, "no read while the page is closed")
    }
}

// MARK: Arbor in Settings › Machines (OVERSIRE-1063)

@MainActor
final class MachinesArborTests: XCTestCase {
    private func texts(_ v: NSView) -> [String] {
        ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts)
    }

    private func buttons(_ v: NSView) -> [NSButton] {
        ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons)
    }

    func testTheDaemonSectionShowsArborAndOpen() throws {
        let c = MachinesController.shared
        let saved = (c.frozen, c.config, c.owner)
        defer { (c.frozen, c.config, c.owner) = saved }
        c.frozen = true
        c.config = { MachinesConfig(hooksConsent: true) }
        c.owner = { nil }
        var s = MachinesSnapshot()
        s.installed = true
        var i = info("mbp")
        i.arbor = ArborInfo(state: .running, version: "0.3.0", loopback: "http://127.0.0.1:7691", tailnet: "http://mbp.tail1234.ts.net:7691")
        s.info = i
        c.use(s)
        let p = SettingsPage(.settings(.machines), data: TestAppData(), router: Router())
        _ = p.view
        let all = texts(p.view)
        XCTAssertTrue(all.contains("Arbor 0.3.0"), "\(all.filter { $0.contains("Arbor") })")
        let open = try XCTUnwrap(buttons(p.view).first { $0.title == "Open" && $0.accessibilityLabel() == "Open Arbor on mbp" })
        XCTAssertTrue(open.isEnabled)
        XCTAssertEqual(open.toolTip, "http://127.0.0.1:7691/")
    }

    func testNoArborRowOnAnOldDaemon() {
        let c = MachinesController.shared
        let saved = (c.frozen, c.config, c.owner)
        defer { (c.frozen, c.config, c.owner) = saved }
        c.frozen = true
        c.config = { MachinesConfig(hooksConsent: true) }
        c.owner = { nil }
        var s = MachinesSnapshot()
        s.installed = true
        s.info = info("mbp")
        c.use(s)
        let p = SettingsPage(.settings(.machines), data: TestAppData(), router: Router())
        _ = p.view
        XCTAssertFalse(texts(p.view).contains { $0.hasPrefix("Arbor ") })
    }
}
