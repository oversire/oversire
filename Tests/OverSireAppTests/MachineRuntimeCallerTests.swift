import OverSireCore
import OverSireSync
import OverSireTestKit
import RuntimeDaemon
import XCTest
@testable import OverSireApp

private final class Keys: CredentialKeeping, @unchecked Sendable {
    func get(_ key: String) -> String? { "t" }
    func set(_ key: String, _ value: String) {}
}

/// The app callers of the daemon runtimes: MachineHub, AgentIndex, AgentTerminal, QuestionHub and RefreshPlan.
final class MachineRuntimeCallerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let repo = "/Users/ada/Projects/towertail"
    private let mba = MachineLink(machine: "mba", base: DaemonClient.loopback, token: nil, local: true)
    private let mbp = MachineLink(machine: "mbp", base: URL(string: "http://mbp:7690")!, token: "t", local: false)

    private func hub(_ d: FakeDaemon, sessions: String? = nil) -> MachineHub {
        let h = MachineHub(local: DaemonClient(base: DaemonClient.loopback, token: nil, http: d), keychain: Keys(), http: d, cache: nil)
        h.config = { MachinesConfig(sessions: sessions) }
        h.pause = { _ in await Task.yield() }
        return h
    }

    // MARK: GroupSync

    /// An apply before the first load of the group must not make this app the solo owner (OVERSIRE-329: mba summarized at launch).
    @MainActor
    func testTheLeaseWaitsForTheFirstLoadOfTheGroup() async throws {
        let g = Group(id: "g", name: "My machines", home: "mbp", version: 1,
                      members: [GroupMember(machine: "mbp", host: "mbp", addrs: [], port: 7690, roles: ["serve"], joinedAt: t0)], devices: [])
        let d = FakeDaemon(machine: "mbp", group: g)
        let h = hub(d)
        h.read = true
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("group-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalStore(dir: dir)
        let desk = RunnerDesk(store: store, hub: CloudAnswers(), http: d)
        let sync = GroupSync(hub: h, writes: StoreWrites(store: store), desk: desk, http: d)
        sync.apply()
        await sync.owner.refresh()
        XCTAssertFalse(sync.owner.mayAct, "the group is not loaded yet")
        XCTAssertNotEqual(sync.owner.role, AutomationRole.solo)

        sync.reread()
        _ = await Wait.until(timeout: .seconds(1)) { sync.places(sessions: nil).home == "mbp" }
        await sync.owner.refresh()
        XCTAssertFalse(sync.owner.leads, "the daemon holds the lease, and the app never takes it")
    }

    func testALoadBeforeTheDaemonsAnswerIsNotSolo() async throws {
        let g = Group(id: "g", name: "My machines", home: "mbp", version: 1,
                      members: [GroupMember(machine: "mbp", host: "mbp", addrs: [], port: 7690, roles: ["serve"], joinedAt: t0)], devices: [])
        let d = FakeDaemon(machine: "mbp", group: g)
        let h = hub(d)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("group-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalStore(dir: dir)
        let desk = RunnerDesk(store: store, hub: CloudAnswers(), http: d)
        let sync = GroupSync(hub: h, writes: StoreWrites(store: store), desk: desk, http: d)
        sync.refresh()
        try await Task.sleep(nanoseconds: 200_000_000)
        h.read = true
        sync.apply()
        await sync.owner.refresh()
        XCTAssertNotEqual(sync.owner.role, AutomationRole.solo, "the load came before the first read of the daemons")
        XCTAssertFalse(sync.owner.mayAct)
    }

    @MainActor
    func testTheWebBaseComesFromADaemonWithTheFeatureLinks() async throws {
        for (features, want) in [(["links"], "http://mba.t.ts.net:7690"), ([], nil)] as [([String], String?)] {
            let d = FakeDaemon(machine: "mba")
            d.info.features = features
            d.info.listen = .init(loopback: "127.0.0.1:7690", web: "http://mba.t.ts.net:7690")
            let h = hub(d)
            h.use([mba])
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("group-sync-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = LocalStore(dir: dir)
            let desk = RunnerDesk(store: store, hub: CloudAnswers(), http: d)
            let sync = GroupSync(hub: h, writes: StoreWrites(store: store), desk: desk, http: d)
            h.setHealth("mba", .live)
            sync.apply()
            _ = await Wait.until(timeout: .seconds(1)) { sync.runtimes["mba"] != nil }
            XCTAssertEqual(sync.webBase?.absoluteString, want, "features \(features)")
        }
    }

    /// The daemon on this Mac gets the records of the app, then its sign-in to the cloud, then the mark of the hand-over
    /// (OVERSIRE-1256, OVERSIRE-1279).
    @MainActor
    func testTheHandOverComesAfterTheRecords() async throws {
        let before = RELAY
        defer { RELAY = before }
        // A sign-out on the home turns the live updates off here. An error of the sign-in does not stop the mark.
        for (answer, on) in [(CloudHandoverAnswer(taken: false, signedOut: true), false), (nil, true)] {
            RELAY = RelayConfig(enabled: true, workerURL: "https://cloud.test", deviceID: "d1", hookRoute: "r1")
            try await handOver(answer)
            XCTAssertEqual(RELAY.enabled, on)
            XCTAssertEqual(RELAY.deviceID, "d1", "the sync folder has this name")
        }
    }

    @MainActor
    private func handOver(_ answer: CloudHandoverAnswer?) async throws {
        let g = Group(id: "g", name: "My machines", home: "mba", version: 1,
                      members: [GroupMember(machine: "mba", host: "mba", addrs: [], port: 7690, roles: ["serve"], joinedAt: t0)], devices: [])
        let d = FakeDaemon(machine: "mba", group: g)
        d.info.features = [DaemonInfo.actions]
        d.storeDown = true
        d.cloudHandover = answer
        let h = hub(d)
        h.read = true
        h.use([mba])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("group-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let writes = StoreWrites(store: LocalStore(dir: dir), http: d)
        writes.open(mode: .full, relay: RelayConfig())
        // A write at the start, with no home.
        writes.put(Note(id: "n1", subject: .item(ItemRef(project: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p", key: "OVERSIRE"),
                                                         id: "i1", key: "OVERSIRE-1", url: URL(string: "https://app.plane.so/")!)),
                        text: "at start", at: t0))
        let desk = RunnerDesk(store: LocalStore(dir: dir), hub: CloudAnswers(), http: d)
        let sync = GroupSync(hub: h, writes: writes, desk: desk, http: d)
        sync.cloudToken = { "tok" }
        sync.stateLimit = .zero
        let waits = expectation(description: "one try, then a wait")
        sync.statePause = {
            waits.fulfill()
            try? await Task.sleep(for: .seconds(600))   // The end of the link cancels it.
        }
        h.setHealth("mba", .live)
        sync.reread()
        await fulfillment(of: [waits], timeout: 1)
        XCTAssertFalse(d.calls.contains("POST /v1/state-owner"), "the home did not take the record")

        d.storeDown = false
        sync.stateLimit = .seconds(1)
        h.setHealth("mba", .failed("down"))
        sync.apply()
        h.setHealth("mba", .live)
        sync.apply()
        _ = await Wait.until(timeout: .seconds(1)) { d.calls.contains("POST /v1/state-owner") }
        let calls = d.calls
        let records = try XCTUnwrap(calls.lastIndex(of: "POST /v1/store/ops"))
        let signIn = try XCTUnwrap(calls.firstIndex(of: "PUT /v1/cloud/account"))
        XCTAssertLessThan(records, signIn)
        XCTAssertLessThan(signIn, try XCTUnwrap(calls.firstIndex(of: "POST /v1/state-owner"), "one more try at the next link"))
        XCTAssertEqual(d.body(of: "PUT /v1/cloud/account")?["token"] as? String, "tok")
        XCTAssertEqual((d.body(of: "POST /v1/store/ops")?["ops"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["n1"])
    }

    @MainActor
    func testAMacThatIsNotTheHomeHandsNothingOver() async throws {
        let g = Group(id: "g", name: "My machines", home: "mbp", version: 1,
                      members: [GroupMember(machine: "mbp", host: "mbp", addrs: [], port: 7690, roles: ["serve"], joinedAt: t0)], devices: [])
        let d = FakeDaemon(machine: "mbp", group: g)
        d.info.features = [DaemonInfo.actions]
        let h = hub(d)
        h.read = true
        h.use([mbp])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("group-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let writes = StoreWrites(store: LocalStore(dir: dir), http: d)
        writes.open(mode: .client, relay: RelayConfig())
        let desk = RunnerDesk(store: LocalStore(dir: dir), hub: CloudAnswers(), http: d)
        let sync = GroupSync(hub: h, writes: writes, desk: desk, http: d)
        let before = RELAY
        defer { RELAY = before }
        RELAY = RelayConfig(enabled: true, workerURL: "https://cloud.test", deviceID: "d1", hookRoute: "r1")
        sync.cloudToken = { "tok" }
        h.setHealth("mbp", .live)
        sync.reread()
        _ = await Wait.until(timeout: .seconds(1)) { d.calls.contains("GET /v1/store/ops") }
        let settled = await writes.settled(within: .seconds(1))
        XCTAssertTrue(settled, "the store syncs with the remote home")
        XCTAssertFalse(d.calls.contains("POST /v1/state-owner"))
        XCTAssertFalse(d.calls.contains("PUT /v1/cloud/account"))
    }

    // MARK: MachineHub

    @MainActor
    func testMachineHubRefreshesWhenARemoteLinkGoesOffline() {
        let h = hub(FakeDaemon(machine: "mba"))
        var refreshes = 0
        h.onRefresh = { refreshes += 1 }
        h.use([mba, mbp])
        h.setHealth("mbp", .live)
        XCTAssertEqual(refreshes, 0, "not live to live: no refresh")
        h.setHealth("mbp", .failed("down"))
        XCTAssertEqual(refreshes, 1, "live to not live: one refresh")
        h.setHealth("mbp", .failed("still down"))
        XCTAssertEqual(refreshes, 1, "a second report: no more refresh")
        h.setHealth("mba", .live)
        h.setHealth("mba", .failed("down"))
        XCTAssertEqual(refreshes, 1, "the local link needs no refresh")
    }

    func testOneRuntimeForEachMachine() {
        let h = hub(FakeDaemon())
        h.use([mba, mbp])
        XCTAssertTrue(h.runtime("mba") is LocalMachineRuntime, "only this Mac reveals")
        XCTAssertFalse(h.runtime("mbp") is any Revealing)
        XCTAssertEqual(h.runtime("mbp")?.account, AccountID(provider: .daemon, id: "mbp"))
        XCTAssertNil(h.runtime("mini"))
        let kept = h.runtime("mbp")
        h.use([mba, mbp, MachineLink(machine: "mini", base: URL(string: "http://mini:7690")!, token: "t", local: false)])
        XCTAssertTrue(h.runtime("mbp") === kept, "a link that did not change keeps its runtime")
        h.use([mba])
        XCTAssertNil(h.runtime("mbp"))
    }

    func testTheSessionsMachine() {
        var h = hub(FakeDaemon())
        h.use([mba, mbp])
        XCTAssertEqual(h.sessions?.account.id, "mba", "default: this Mac")
        h = hub(FakeDaemon(), sessions: "mbp")
        h.use([mba, mbp])
        XCTAssertEqual(h.sessions?.account.id, "mbp")
        h.use([mba])
        XCTAssertNil(h.sessions, "the machine has no link")
    }

    func testNoLocalDaemonOnlyAfterTheFirstRead() async {
        let d = FakeDaemon()
        d.online = false
        let h = hub(d)
        XCTAssertFalse(h.noLocalDaemon, "the app does not know yet")
        h.use([mbp])
        XCTAssertFalse(h.noLocalDaemon)
        h.refresh()
        _ = await Wait.until(timeout: .seconds(1)) { await h.machines.refreshed }
        h.use([mbp])
        _ = await Wait.until(timeout: .seconds(1)) { h.noLocalDaemon }
        XCTAssertTrue(h.noLocalDaemon)
        h.use([mba, mbp])
        XCTAssertFalse(h.noLocalDaemon)
    }

    func testAViewerMacNeedsNoDaemon() async {
        let d = FakeDaemon()
        d.online = false
        let h = hub(d)
        h.refresh()
        _ = await Wait.until(timeout: .seconds(1)) { await h.machines.refreshed }
        h.use([mbp])
        _ = await Wait.until(timeout: .seconds(1)) { h.noLocalDaemon }
        XCTAssertTrue(h.needsDaemon, "this Mac runs the sessions")
        h.config = { MachinesConfig(sessions: "mbp") }
        XCTAssertFalse(h.needsDaemon, "the sessions run on mbp")
    }

    // MARK: AgentTerminal and AgentIndex

    func testOpenTerminalStartsInPlaceAndOnlyThisMacShows() async throws {
        let d = FakeDaemon()
        let h = hub(d)
        h.use([mba, mbp])
        let local = try XCTUnwrap(h.runtime("mba"))
        try await local.refresh()
        let s = try await local.openTerminal(path: repo, title: "OVERSIRE-9", launch: AgentLaunch(profile: "claude", cli: "claude", command: "claude"), prompt: "Go")
        XCTAssertEqual(s.workspace.account, AccountID(provider: .daemon, id: "mba"))
        guard case .start(let r)? = d.runtime.orders.last?.order else { return XCTFail("no start order") }
        XCTAssertEqual(r.inPlace, true)
        XCTAssertEqual(r.repo, repo)
        try await local.show(s)
        XCTAssertEqual(d.runtime.reveals.count, 1)

        let remote = try XCTUnwrap(h.runtime("mbp"))
        try await remote.show(s)
        XCTAssertEqual(d.runtime.reveals.count, 1, "a remote machine does not reveal")
    }

    @MainActor
    func testAgentIndexReadsTheWorkspacesOfTheMachine() async throws {
        let d = FakeDaemon()
        let h = hub(d)
        h.use([mba, mbp])
        let local = try XCTUnwrap(h.runtime("mba"))
        try await local.refresh()
        _ = try await local.openTerminal(path: repo, title: "OVERSIRE-9", launch: AgentLaunch(profile: "claude", cli: "claude", command: "claude"), prompt: "Go")

        let index = AgentIndex(writes: nil)
        index.runtime = { local }
        XCTAssertTrue(index.canReveal)
        XCTAssertEqual(index.place, "this Mac")
        XCTAssertFalse(index.remote)
        let done = expectation(description: "poll")
        index.poll { done.fulfill() }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertNil(index.lastError)
        XCTAssertEqual(index.cards.map(\.path), [repo])

        index.runtime = { h.runtime("mbp") }
        XCTAssertFalse(index.canReveal)
        XCTAssertEqual(index.place, "mbp")
        XCTAssertTrue(index.remote)
    }

    // MARK: QuestionHub

    func testQuestionPlaceNamesTheMachine() {
        let h = hub(FakeDaemon())
        h.use([mba, mbp])
        let old = ENV.machines
        ENV.machines = h
        defer { ENV.machines = old }
        let questions = QuestionHub(agents: AgentIndex(writes: nil),
                                    writes: StoreWrites(store: LocalStore(dir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))))
        func question(_ machine: String) -> SessionQuestion {
            let s = SessionRef(workspace: WorkspaceRef(account: AccountID(provider: .daemon, id: machine), id: "w1"), id: "term_1")
            return SessionQuestion(id: QuestionID(rawValue: "\(machine):q1"), session: s, origin: .session,
                                   items: [QuestionItem(id: "q1", text: "Go?", kind: .single, options: [.init(label: "Yes")])], via: .form, askedAt: t0)
        }
        XCTAssertEqual(questions.place(question("mba")), QuestionPlace(runtime: "OverSire daemon", host: "this Mac", app: "Orca"))
        XCTAssertEqual(questions.place(question("mbp")), QuestionPlace(runtime: "OverSire daemon", host: "remote: mbp", local: false))
    }

    // MARK: RefreshPlan

    private func event(_ machine: String, _ action: String) -> ProviderEvent {
        let account = AccountID(provider: .daemon, id: machine)
        let ref = SessionRef(workspace: WorkspaceRef(account: account, id: "w1"), id: "term_a")
        return ProviderEvent(id: "\(machine)-\(action)", provider: .daemon, account: account, kind: .session, action: action,
                             subject: .session(ref), at: t0)
    }

    func testASessionEventNamesItsMachine() {
        let plan = RefreshPlan([event("mbp", "working"), event("mbp", "waiting"), event("mba", "done"), event("mini", "question")],
                               knownRepos: [], machines: ["mbp", "mba"])
        XCTAssertEqual(plan.sessionMachines, ["mbp", "mba"], "once each; an unknown machine gives nothing")
        XCTAssertEqual(plan.questionMachines, ["mbp"])
        XCTAssertTrue(RefreshPlan([event("mbp", "question")], knownRepos: []).sessionMachines.isEmpty, "no machines: no route")
    }
}
