import OverSireCore
import OverSireTestKit
import RuntimeDaemon
import XCTest
@testable import OverSireApp

/// A Work start in a tab (OVERSIRE-1073): the request names the tab, the group folder, the branch and the pane title.
final class SessionTabStartTests: XCTestCase {
    private let root = "/Users/ada/Projects/carromator"
    private let ref = ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "CAR")
    private let epic = Epic(id: "e1", key: "DIS", title: "Discovery v0", state: .active, url: "",
                            project: ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1"))
    private var saved: ProjectsConfig!

    override func setUp() async throws {
        saved = PROJECTS_CFG
        PROJECTS_CFG = ProjectsConfig()
    }

    override func tearDown() async throws { PROJECTS_CFG = saved }

    /// The notes of an old daemon, by machine.
    private final class Notes: @unchecked Sendable { var machines: [String] = [] }

    private func item(_ n: Int, epic: EpicID? = nil, parent: String? = nil) -> Item {
        Item(id: "i\(n)", key: "CAR-\(n)", title: "Add the adapter", url: "https://plane/CAR-\(n)", statusOptionId: nil, fields: [:], assignees: [], labels: [],
             author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false, parentId: parent, epicId: epic)
    }

    private func snapshot(_ items: [Item], epics: [Epic]? = nil) -> ProjectSnapshot {
        ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "CAR", title: "Carromator", url: "", closed: false), statusOptions: [], items: items,
                        fetchedAt: Date(), epics: epics)
    }

    /// A daemon of this Mac. `tabs` false: an old daemon with no feature launch-tabs.
    private func host(_ d: FakeDaemon, tabs: Bool = true) async throws -> LocalMachineRuntime {
        if tabs {
            var info = d.info
            info.features = [DaemonInfo.launchTabs]
            d.info = info
        }
        let h = LocalMachineRuntime(machine: "mba", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: d), pause: { _ in })
        _ = try await h.refresh()
        return h
    }

    @MainActor
    private func index(_ host: LocalMachineRuntime, snap: ProjectSnapshot?, binding: WorktreeBinding?) -> (AgentIndex, Notes) {
        let notes = Notes()
        let a = AgentIndex()
        a.runtime = { host }
        a.hold = true
        a.snapOf = { _ in snap }
        a.bindingOf = { _ in binding }
        a.noteNoTabs = { notes.machines.append($0) }
        return (a, notes)
    }

    private func start(_ a: AgentIndex, _ item: Item, place: SessionPlace? = nil) async throws -> Launch {
        try await withCheckedContinuation { (c: CheckedContinuation<Result<Launch, ProviderError>, Never>) in
            DispatchQueue.main.async { a.start(item, root: self.root, place: place) { c.resume(returning: $0) } }
        }.get()
    }

    /// The start request of the order `n`, else nil with a failure.
    private func request(_ d: FakeDaemon, _ n: Int = 0) -> LaunchRequest? {
        let orders = d.runtime.orders
        guard orders.indices.contains(n), case .start(let r) = orders[n].order else {
            XCTFail("the daemon got \(orders.count) orders; start order \(n) is missing")
            return nil
        }
        return r
    }

    @MainActor
    func testTabStartSendsTabAndWorkDir() async throws {
        let d = FakeDaemon()
        let snap = snapshot([item(146, epic: epic.id)], epics: [epic])
        let binding = WorktreeBinding(key: "CAR-146", machine: "mba", root: root, group: ".wt/car-146", branch: "car-146/add-the-adapter", source: .session)
        let (a, notes) = index(try await host(d), snap: snap, binding: binding)
        let launch = try await start(a, snap.items[0])
        let r = try XCTUnwrap(request(d))
        XCTAssertEqual(r.tab, LaunchTab(key: "epic:e1", title: "DIS · Discovery v0"))
        XCTAssertEqual(r.workDir, root + "/.wt/car-146")
        XCTAssertEqual(r.branch, "car-146/add-the-adapter")
        XCTAssertEqual(r.title, "CAR-146 · claude")
        XCTAssertEqual(r.key, "work:CAR-146")
        XCTAssertEqual(r.name, "CAR-146", "the command keeps the item key as its name")
        XCTAssertEqual(d.sessions.first?.cwd, r.workDir, "the agent starts in the group")
        XCTAssertEqual(launch.card, "r-1::" + root, "the pane is in the main workspace")
        XCTAssertEqual(d.runtime.workspaces.first?.kind, .main)
        XCTAssertEqual(launch.paneKey, "tab-1:leaf-1")
        XCTAssertTrue(notes.machines.isEmpty)
    }

    @MainActor
    func testOwnWorkspaceKeepsTheOldRequest() async throws {
        var own = ProjectLocalSettings()
        own.sessionsIn = .workspace
        PROJECTS_CFG.setLocal("CAR", own)
        let d = FakeDaemon()
        let snap = snapshot([item(146, epic: epic.id)], epics: [epic])
        let binding = WorktreeBinding(key: "CAR-146", machine: "mba", root: root, group: ".wt/car-146", branch: "car-146/add-the-adapter", source: .session)
        let (a, _) = index(try await host(d), snap: snap, binding: binding)
        _ = try await start(a, snap.items[0])
        let r = try XCTUnwrap(request(d))
        XCTAssertNil(r.tab)
        XCTAssertNil(r.workDir)
        XCTAssertNil(r.branch)
        XCTAssertNil(r.title)
        XCTAssertEqual(d.sessions.first?.cwd, root + "-wt/CAR-146")
        XCTAssertEqual(d.runtime.workspaces.first?.kind, .worktree)

        // The `in` arg wins over the setting, each way.
        _ = try await start(a, snap.items[0], place: .tab)
        XCTAssertEqual(try XCTUnwrap(request(d, 1)).tab?.key, "epic:e1")
        PROJECTS_CFG.setLocal("CAR", ProjectLocalSettings())
        _ = try await start(a, snap.items[0], place: .workspace)
        XCTAssertNil(try XCTUnwrap(request(d, 2)).tab)
    }

    @MainActor
    func testOldDaemonFallsBackToOwnWorkspace() async throws {
        let d = FakeDaemon()
        let snap = snapshot([item(146, epic: epic.id)], epics: [epic])
        let binding = WorktreeBinding(key: "CAR-146", machine: "mba", root: root, group: ".wt/car-146", branch: "car-146/add-the-adapter", source: .session)
        let (a, notes) = index(try await host(d, tabs: false), snap: snap, binding: binding)
        let launch = try await start(a, snap.items[0])
        XCTAssertEqual(d.runtime.orders.count, 1, "the daemon refuses the tab before it gets an order")
        let r = try XCTUnwrap(request(d))
        XCTAssertNil(r.tab, "the second start has no tab fields")
        XCTAssertNil(r.workDir)
        XCTAssertNil(r.branch)
        XCTAssertEqual(d.sessions.first?.cwd, root + "-wt/CAR-146")
        XCTAssertEqual(launch.card, "r-1::" + root + "-wt/CAR-146")
        XCTAssertEqual(notes.machines, ["mba"], "the user gets a note")
    }

    @MainActor
    func testParentModeUsesTheParentGroup() async throws {
        let d = FakeDaemon()
        let parent = item(140)
        let child = item(146, parent: parent.id)
        let snap = snapshot([parent, child])
        // A sub-item that shares the group of its parent (mode parent) has the group and no branch of its own.
        let binding = WorktreeBinding(key: "CAR-146", machine: "mba", root: root, group: ".wt/car-140", branch: "", parent: "CAR-140", mode: .parent, source: .session)
        let (a, _) = index(try await host(d), snap: snap, binding: binding)
        _ = try await start(a, child)
        let r = try XCTUnwrap(request(d))
        XCTAssertEqual(r.tab, LaunchTab(key: "item:CAR-140", title: "CAR-140 · Add the adapter"), "the pane is in the tab of the parent item")
        XCTAssertEqual(r.workDir, root + "/.wt/car-140")
        XCTAssertNil(r.branch, "an empty branch goes to the daemon as none")
        XCTAssertEqual(r.title, "CAR-146 · claude")
    }

    /// An agent kind of Orca (OVERSIRE-1077) sends no command: the daemon builds it. When Orca opens the agent in its own tab, the note of the
    /// launch goes to the toast.
    @MainActor
    func testLaunchNoteShowsInTheToast() async throws {
        let d = FakeDaemon()
        let snap = snapshot([item(146, epic: epic.id)], epics: [epic])
        let (a, _) = index(try await host(d), snap: snap, binding: nil)
        let notes = Notes()
        a.noteLaunch = { notes.machines.append($0) }
        d.runtime.startNote = "opencode opens in its own tab: OverSire cannot give it the effort high."
        let launch = try await withCheckedContinuation { (c: CheckedContinuation<Result<Launch, ProviderError>, Never>) in
            DispatchQueue.main.async { a.start(snap.items[0], root: self.root, agent: "orca:opencode", model: "opencode-go/deepseek-v4.1-flash") { c.resume(returning: $0) } }
        }.get()
        let r = try XCTUnwrap(request(d))
        XCTAssertEqual(r.runtimeAgent, "opencode")
        XCTAssertEqual(r.agent.rawValue, "opencode")
        XCTAssertEqual(r.profile, "orca:opencode")
        XCTAssertNil(r.command, "the kind starts itself")
        XCTAssertEqual(r.model, "opencode-go/deepseek-v4.1-flash")
        XCTAssertEqual(r.title, "CAR-146 · opencode")
        XCTAssertEqual(launch.note, "opencode opens in its own tab: OverSire cannot give it the effort high.")
        XCTAssertEqual(notes.machines, ["opencode opens in its own tab: OverSire cannot give it the effort high."], "the toast says why")

        // A start with no note shows no toast. The `model` arg of session.start goes into the request.
        d.runtime.startNote = nil
        _ = try await withCheckedContinuation { (c: CheckedContinuation<Result<Launch, ProviderError>, Never>) in
            DispatchQueue.main.async { a.start(snap.items[0], root: self.root, agent: "orca:omp", model: "omp-go/x") { c.resume(returning: $0) } }
        }.get()
        XCTAssertEqual(notes.machines.count, 1)
        let second = try XCTUnwrap(request(d, 1))
        XCTAssertEqual([second.runtimeAgent, second.model, second.title], ["omp", "omp-go/x", "CAR-146 · omp"])
    }
}
