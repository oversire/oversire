import XCTest
import OverSireCore
import OverSireSync
import OverSireTestKit
import RuntimeDaemon
@testable import OverSireApp

/// Queue and item starts send work:<KEY>. Two apps that start one item get one session (OVERSIRE-326).
final class StartKeyTests: XCTestCase {
    private let ref = ProjectRef(workspace: "ocral", id: "p1")
    private var dir: URL!
    private var savedRoot: String?

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("start-key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let item = Item(id: "2", key: "OVERSIRE-2", title: "Two", url: "https://plane.example/OVERSIRE-2", statusOptionId: "t", fields: [:], assignees: [],
                        labels: [], author: "ada", updatedBy: "ada", updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                                   statusOptions: [], items: [item], fetchedAt: Date(), me: "ada")
        let disk: [String: Any] = ["snapshots": [ref.storeKey: try JSONSerialization.jsonObject(with: JSONEncoder().encode(snap))],
                                   "readActivity": [], "readItems": []]
        try JSONSerialization.data(withJSONObject: disk).write(to: dir.appendingPathComponent("state.json"))
        savedRoot = PROJECTS_CFG.orca.roots[ref.storeKey]
        PROJECTS_CFG.orca.roots[ref.storeKey] = "/Users/ada/Projects/oversire"
    }

    override func tearDown() async throws {
        PROJECTS_CFG.orca.roots[ref.storeKey] = savedRoot
        try? FileManager.default.removeItem(at: dir)
    }

    /// One app: its own store and agent index on the shared daemon.
    @MainActor
    private func app(_ host: LocalMachineRuntime, _ n: Int) -> (WorkQueue, AgentIndex) {
        let sub = dir.appendingPathComponent("app-\(n)")
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: dir.appendingPathComponent("state.json"), to: sub.appendingPathComponent("state.json"))
        let writes = StoreWrites(store: LocalStore(dir: sub))
        let projects = ProjectStore(trackers: ENV, notifier: ProjectNotifier(),
                                    statePath: sub.path + "/state.json", activityPath: sub.path + "/activity.jsonl")
        let agents = AgentIndex(writes: writes)
        agents.runtime = { host }
        agents.hold = true
        return (WorkQueue(writes: writes, store: projects, agents: agents), agents)
    }

    private func host(_ d: FakeDaemon) async throws -> LocalMachineRuntime {
        let h = LocalMachineRuntime(machine: "mba", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: d), pause: { _ in })
        _ = try await h.refresh()
        return h
    }

    private func start(_ agents: AgentIndex) async -> Result<Launch, ProviderError> {
        await withCheckedContinuation { c in
            DispatchQueue.main.async {
                let it = Item(id: "2", key: "OVERSIRE-2", title: "Two", url: "", statusOptionId: "t", fields: [:], assignees: [], labels: [],
                              author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
                agents.start(it, root: "/Users/ada/Projects/oversire") { c.resume(returning: $0) }
            }
        }
    }

    func testTwoQueuesStartOneSession() async throws {
        let daemon = FakeDaemon()
        let h = try await host(daemon)
        let (a, b) = await MainActor.run { (app(h, 1), app(h, 2)) }
        await MainActor.run {
            for (q, _) in [a, b] {
                XCTAssertTrue(q.add(key: "OVERSIRE-2"))
                XCTAssertNil(q.start("OVERSIRE-2", project: ref.storeKey))
                XCTAssertFalse(q.contains("OVERSIRE-2"), "the entry is started")
                XCTAssertEqual(q.state(ref.storeKey)?.lastStarted, "OVERSIRE-2")
                XCTAssertNil(q.state(ref.storeKey)?.error)
            }
        }
        _ = await Wait.until(timeout: .seconds(2)) { daemon.runtime.orders.count >= 2 }
        let keys = daemon.runtime.orders.compactMap { o -> String? in if case .start(let r) = o.order { return r.key } else { return nil } }
        XCTAssertEqual(keys, ["work:OVERSIRE-2", "work:OVERSIRE-2"])
        XCTAssertEqual(daemon.sessions.count, 1, "the second start gets the live session")
    }

    func testManualStartOpensTheLiveKeyedSession() async throws {
        let daemon = FakeDaemon()
        let h = try await host(daemon)
        let (_, first) = await MainActor.run { app(h, 1) }
        let (_, other) = await MainActor.run { app(h, 2) }
        let one = try await start(first).get()
        let two = try await start(other).get()
        XCTAssertEqual(two.paneKey, one.paneKey)
        XCTAssertEqual(daemon.sessions.count, 1)
        let last = await MainActor.run { other.lastStarted }
        XCTAssertEqual(last, "OVERSIRE-2", "the item links to the live session, with no error")
    }

    func testAWorkKeyNamesTheItem() {
        let g = AgentSession(phase: .working, since: Date(), card: "c1", paneKey: "tab-1:leaf-1", key: StartKey.work("oversire-2"))
        let c = Workspace(id: "c1", repo: "oversire", path: "/Users/ada/Projects/oversire", name: "oversire", comment: nil, liveTerminals: 1,
                          lastActivity: Date(), agents: [g], kind: .folder)
        XCTAssertEqual(AgentIndex.index([c], launches: [:], now: Date()).keys.sorted(), ["OVERSIRE-2"])
        XCTAssertEqual(StartKey.workItem("enhance:OVERSIRE-2"), nil)
    }

    // OVERSIRE-335: after Refine accepts the intake item, its session is not the agent of the work item.
    func testARefineKeyNamesTheIntakeItemOnly() {
        let g = AgentSession(phase: .working, since: Date(), card: "root", paneKey: "tab-1:leaf-1", key: StartKey.refine("oversire-317"))
        let c = Workspace(id: "root", repo: "oversire-workspace", path: "/Users/ada/Projects/oversire-workspace", name: "oversire-workspace", comment: nil,
                          liveTerminals: 1, lastActivity: Date(), agents: [g], kind: .folder)
        let link = AgentLink(key: "OVERSIRE-317", workspace: WorkspaceRef(account: AccountID(provider: .daemon, id: "mbp"), id: "root"), pane: "tab-1:leaf-1", at: Date())
        XCTAssertEqual(StartKey.refine("oversire-317"), "refine:OVERSIRE-317")
        XCTAssertEqual(AgentIndex.index([c], launches: [:], links: ["OVERSIRE-317": link], now: Date()).keys.sorted(), ["OVERSIRE-317"])
        let accepted = AgentIndex.index([c], launches: [:], links: ["OVERSIRE-317": link], tracked: { $0 == "OVERSIRE-317" }, now: Date())
        XCTAssertNil(accepted["OVERSIRE-317"])
        XCTAssertNil(StartKey.refineItem("work:OVERSIRE-317"))
    }

    // OVERSIRE-336: one Groom session for each project. It is not the work agent of an item.
    func testAGroomKeyNamesTheProject() {
        XCTAssertEqual(StartKey.groom("oversire"), "groom:OVERSIRE")
        let g = AgentSession(phase: .working, since: Date(), card: "root", paneKey: "tab-1:leaf-1",
                             prompt: "https://app.plane.so/ocral/browse/OVERSIRE-12/", key: StartKey.groom("OVERSIRE"))
        let c = Workspace(id: "root", repo: "oversire", path: "/Users/ada/Projects/oversire", name: "OVERSIRE-12", comment: nil,
                          liveTerminals: 1, lastActivity: Date(), agents: [g], kind: .folder)
        XCTAssertTrue(AgentIndex.index([c], launches: [:], now: Date()).isEmpty)
    }

    // OVERSIRE-1087: one Plan session owns the plan reviews of many items.
    func testPlanOfManyKeysJoinsInOrder() {
        XCTAssertEqual(StartKey.manySeparator, "+")
        XCTAssertEqual(StartKey.plan(["car-165", "CAR-166", "car-167"]), "plan:CAR-165+CAR-166+CAR-167")
        XCTAssertEqual(StartKey.plan(["car-166", "car-165"]), "plan:CAR-166+CAR-165", "the given order stays")
    }

    func testPlanOfOneKeyIsTheOldKey() {
        XCTAssertEqual(StartKey.plan(["car-165"]), StartKey.plan("car-165"))
        XCTAssertEqual(StartKey.plan(["car-165"]), "plan:CAR-165")
    }

    func testPlanItemsSplitsAndDropsEmptyParts() {
        XCTAssertEqual(StartKey.planItems("plan:CAR-165+CAR-166"), ["CAR-165", "CAR-166"])
        XCTAssertEqual(StartKey.planItems("plan:A-1++A-2"), ["A-1", "A-2"])
        XCTAssertEqual(StartKey.planItems("plan:CAR-165"), ["CAR-165"])
        XCTAssertEqual(StartKey.planItems("plan:"), [])
        XCTAssertEqual(StartKey.planItems("refine:CAR-165+CAR-166"), [], "only a plan key has many items")
        XCTAssertEqual(StartKey.planItems(""), [])
        XCTAssertEqual(StartKey.planItems(nil), [])
    }

    func testPlanItemOfManyGivesTheFirst() {
        XCTAssertEqual(StartKey.planItem("plan:CAR-165+CAR-166"), "CAR-165")
        XCTAssertEqual(StartKey.planItem("plan:CAR-165"), "CAR-165")
        XCTAssertNil(StartKey.planItem("plan:"))
        XCTAssertNil(StartKey.planItem("work:CAR-165+CAR-166"))
    }
}
