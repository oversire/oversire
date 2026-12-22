import OverSireAssistant
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The conduct.* actions on a scope in memory, with two fake daemons: home (mini) keeps the runs, and mbp runs the
/// conductor. The epic "Run scope" has the leaves 1 (its spec names cli and oversire) and 3 under the parent 2 (its
/// spec names cloud; it waits on 7 under the parent 5, outside the epic). The root holds the git repos cli, cloud and oversire.
@MainActor
final class ConductActionsTests: XCTestCase {
    private let home = FakeDaemon(machine: "mini")
    private let conductor = FakeDaemon(machine: "mbp")
    private lazy var book = ConductBook(home: { [unowned self] in Self.client(self.home, "mini") }, bus: ChangeBus(schedule: { _, f in f() }))
    private lazy var data = TestAppData()
    private lazy var actions = ConductActions(link: ActionLink(data), book: { [unowned self] in self.book },
                                              home: { [unowned self] in Self.client(self.home, "mini") },
                                              machine: { [unowned self] _ in Self.client(self.conductor, "mbp") })

    private static let ref = ProjectRef(workspace: "w", id: "oversire")
    private static let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")
    private static let epic = Epic(id: EpicID(rawValue: "e1"), title: "Run scope", state: .active, url: "", project: ref)
    private static let held = ConductRunID(rawValue: "r-4a44bd")

    private static func client(_ daemon: FakeDaemon, _ machine: String) -> DaemonClient {
        DaemonClient(base: URL(string: "http://\(machine):7690")!, token: nil, http: daemon)
    }

    private static func key(_ n: Int) -> String { "OVERSIRE-\(n)" }

    private static func s(_ text: String) -> JSONValue { .string(text) }

    /// The JSON of a value of a body, with sorted keys.
    private static func json(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Seeds the project and makes the root. Gives the path of the root.
    private func rig() throws -> String {
        let d = data
        d.caps = [.epics]
        func item(_ n: Int, _ body: String? = nil, parent: String? = nil, epic: String? = "e1") -> Item {
            Item(id: Self.key(n), key: Self.key(n), title: "Item \(Self.key(n))", url: "", statusOptionId: Self.todo.id, fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false, body: body,
                 parentId: parent, epicId: epic.map(EpicID.init(rawValue:)))
        }
        let items = [
            item(1, "## Technical plan\n### Changes\n##### cli/cmd/x.go\n#### oversire/Sources/A.swift\n"),
            item(2),
            item(3, "### Changes\n#### cloud/src/index.ts\n", parent: Self.key(2)),
            item(5, epic: nil), item(7, parent: Self.key(5), epic: nil),
        ]
        d.projectStore.seed(ProjectSnapshot(summary: ProjectSummary(ref: Self.ref, identifier: "OVERSIRE", title: "OVERSIRE", url: "", closed: false),
                                            statusOptions: [Self.todo], items: items, fetchedAt: Date(), epics: [Self.epic]))
        for (k, by) in [Self.key(1): [], Self.key(2): [], Self.key(3): [Self.key(7)], Self.key(5): [], Self.key(7): []] {
            d.projectStore.relations.seed(k, by.map { ItemRelation(kind: .blockedBy, item: ItemRef(project: Self.ref, id: $0, key: $0, url: URL(string: "https://plane/\($0)")!)) })
        }
        let root = d.tmp + "/ws"
        for r in ["cli", "cloud", "oversire", "docs"] {
            try FileManager.default.createDirectory(atPath: "\(root)/\(r)\(r == "docs" ? "" : "/.git")", withIntermediateDirectories: true)
        }
        return root
    }

    private func run(_ id: String, _ args: [String: JSONValue] = [:]) async -> ActionResult {
        await actions.specs.first { $0.id == id }!.perform(ActionArgs(.object(args)))
    }

    private func heldRun() throws -> ConductRun { try verifyFixture(ConductRun.self, "conduct-run", "held") }

    private func plan() throws -> ConductPreview { try verifyFixture(ConductPreview.self, "conduct-preview", "with-forecast") }

    func testPreviewBuildsTheStartFromTheScope() async throws {
        let root = try rig()
        home.conductPreview = try plan()
        let r = await run("conduct.preview", ["epic": Self.s("Run scope"), "root": Self.s(root)])
        guard case .ok(let summary, let data?, _) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data.object?["allowed"]?.int, 4)
        XCTAssertEqual(summary.split(separator: "\n").first, "Run r-4a44bd · epic 4a44bd \"Critical path, agent tabs and autopilot\"")
        let b = try XCTUnwrap(home.body(of: "POST /v1/runs"))
        XCTAssertEqual(b["dryRun"] as? Bool, true)
        XCTAssertNil(b["launch"])
        XCTAssertEqual((b["scope"] as? [String: Any])?["epic"] as? String, "e1")
        XCTAssertEqual(b["repos"] as? [String], ["cli", "cloud", "oversire"], "the union of the repos of the specs, in the order of the root")
        XCTAssertEqual(b["machine"] as? String, "mbp", "the sessions machine")
        XCTAssertEqual(b["slots"] as? Int, 4)
        let tickets = try XCTUnwrap(b["tickets"] as? [[String: Any]])
        XCTAssertEqual(tickets.map { $0["key"] as? String }, ["OVERSIRE-1", "OVERSIRE-3"])
        XCTAssertEqual(tickets.map { $0["repos"] as? [String] }, [["cli", "oversire"], ["cloud"]])
        XCTAssertEqual(tickets.map { $0["external"] as? [String] }, [[], ["OVERSIRE-7"]])
        XCTAssertEqual(tickets.map { $0["blockers"] as? [String] }, [[], []])
        XCTAssertEqual(tickets[1]["parent"] as? String, "OVERSIRE-2")

        let parent = await run("conduct.preview", ["key": Self.s("oversire-2"), "root": Self.s(root), "repos": .array([Self.s("cli")]), "slots": .int(2),
                                                   "workers": Self.s("session"), "agent": Self.s("codex-general"), "gateMerge": Self.s("off"), "finish": Self.s("stop"),
                                                   "finishCheck": .array([Self.s("cli:go test")])])
        guard case .ok = parent else { return XCTFail("\(parent)") }
        let p = try XCTUnwrap(home.body(of: "POST /v1/runs"))
        XCTAssertEqual((p["scope"] as? [String: Any])?["kind"] as? String, "parent")
        XCTAssertEqual(p["repos"] as? [String], ["cli"])
        XCTAssertEqual(p["slots"] as? Int, 2)
        XCTAssertEqual(p["workers"] as? String, "session")
        XCTAssertEqual(p["agent"] as? String, "codex-general")
        XCTAssertEqual(p["gates"].map(Self.json), #"{"extra":["cli:go test"],"finish":"stop","merge":"off"}"#)
    }

    func testStartRefusesAnOpenScope() async throws {
        let root = try rig()
        book.apply(ConductRun(id: "r-e1", scope: ConductScope(kind: .epic, project: "OVERSIRE", item: Self.epic.eventKey, title: "Run scope", epic: "e1", shortID: "e1"),
                              machine: "mbp", root: "/w", branch: "epic-e1", worktree: "/w/.wt/epic-e1", files: "/f", slots: 4, workers: .subagent,
                              gates: ConductGates(merge: .touched, finish: .merge), conductor: ConductConductor(), state: .running, started: Date(), updated: Date()))
        home.conductPreview = try plan()
        let r = await run("conduct.start", ["epic": Self.s("Run scope"), "root": Self.s(root)])
        XCTAssertEqual(r, .notAllowed("Epic e1 has an open run r-e1."))
        XCTAssertTrue(home.requests.isEmpty, "nothing is posted")
        XCTAssertTrue(conductor.requests.isEmpty)
    }

    func testStartLaunchesOnTheConductorMachine() async throws {
        let root = try rig()
        home.conductPreview = try plan()
        let r = await run("conduct.start", ["epic": Self.s("Run scope"), "root": Self.s(root), "conductor": Self.s("opencode:glm-5.4")])
        XCTAssertEqual(r, .ok(summary: "The conductor starts on mbp as conduct:r-e1.", data: .object([
            "scope": .object(["kind": .string("epic"), "project": .string("OVERSIRE"), "epic": .string("e1"), "shortId": .string("e1"),
                              "item": .string(Self.epic.eventKey), "title": .string("Run scope")]),
            "machine": .string("mbp"), "key": .string("conduct:r-e1"),
        ])))
        let homePlan = try XCTUnwrap(home.body(of: "POST /v1/runs"))
        XCTAssertEqual(homePlan["dryRun"] as? Bool, true, "the plan comes from home")
        let b = try XCTUnwrap(conductor.body(of: "POST /v1/runs"))
        XCTAssertEqual(b["launch"] as? Bool, true)
        XCTAssertNil(b["dryRun"])
        XCTAssertEqual(b["conductor"].map(Self.json), #"{"harness":"opencode","model":"glm-5.4"}"#)

        var refused = try plan()
        refused.problems = ["The run r-e1 is open for this scope."]
        home.conductPreview = refused
        let stopped = await run("conduct.start", ["epic": Self.s("Run scope"), "root": Self.s(root)])
        XCTAssertEqual(stopped, .notAllowed("The run r-e1 is open for this scope."))
        XCTAssertEqual(conductor.calls.filter { $0 == "POST /v1/runs" }.count, 1, "a problem stops the launch")
    }

    func testPauseAppliesTheRun() async throws {
        home.conductRuns = [try heldRun()]
        book.apply(try heldRun())
        let r = await run("conduct.pause", ["run": Self.s(Self.held.rawValue)])
        XCTAssertEqual(r.summary, "r-4a44bd · epic 4a44bd · 1 of 7 merged · 3 working · paused · Paused by you.")
        guard case .ok(_, let data?, _) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data.object?["state"]?.string, "paused")
        XCTAssertEqual(home.calls.last, "POST /v1/runs/\(Self.held.rawValue)/pause")
        XCTAssertEqual(book.run(Self.held)?.state, .paused)
        let again = await run("conduct.pause", ["run": Self.s(Self.held.rawValue)])
        XCTAssertEqual(again, .notAllowed("Only a running run can pause. The run is paused."))
        home.conductRuns = []
        let gone = await run("conduct.stop", ["run": Self.s(Self.held.rawValue)])
        XCTAssertEqual(gone, .notAllowed("The home daemon has no run \(Self.held.rawValue)."))
    }

    func testListAndStatusNameTheRuns() async throws {
        let none = await run("conduct.status", [:])
        XCTAssertEqual(none, .notAllowed(ConductActions.noRun))
        home.conductRuns = [try heldRun()]
        let list = await run("conduct.list")
        guard case .ok(let text, let data?, _) = list else { return XCTFail("\(list)") }
        XCTAssertEqual(text, "1 open run.\nr-4a44bd · epic 4a44bd · 1 of 7 merged · 3 working")
        XCTAssertEqual(data.array?.count, 1)
        let byScope = await run("conduct.status", ["scope": Self.s("4a44bd")])
        XCTAssertEqual(byScope.summary, "r-4a44bd · epic 4a44bd · 1 of 7 merged · 3 working")
        let only = await run("conduct.status", [:])
        XCTAssertEqual(only.summary, byScope.summary, "with no arg: the only open run")
        let missing = await run("conduct.status", ["run": Self.s("r-none")])
        XCTAssertEqual(missing, .notAllowed("The home daemon has no run r-none."))
    }

    func testOpenConductorShowsTheSession() async throws {
        book.apply(try heldRun())
        let missing = await run("conduct.openConductor", ["run": Self.s(Self.held.rawValue)])
        XCTAssertEqual(missing, .notAllowed("The daemon of mbp has no session ses_d69f83e8."))
        conductor.sessions = [DaemonSession(id: "ses_d69f83e8", machine: "mbp", runtime: "orca", harness: "opencode", workspace: "/ws", terminal: "term-1",
                                            cwd: "/", state: .working, stateSince: Date(), updatedAt: Date(), sources: [])]
        let shown = await run("conduct.openConductor", ["run": Self.s(Self.held.rawValue)])
        XCTAssertEqual(shown, .ok(summary: "mbp shows the conductor of \(Self.held.rawValue)."))
        XCTAssertEqual(conductor.runtime.reveals, [SessionRef(workspace: WorkspaceRef(account: AccountID(provider: ProviderID(rawValue: "orca"), id: "local"), id: "/ws"), id: "term-1")])
    }
}
