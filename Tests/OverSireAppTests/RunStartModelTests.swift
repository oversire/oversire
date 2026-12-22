import OverSireCore
import XCTest
@testable import OverSireApp

/// The model of the start dialog (OVERSIRE-1160): the counts of the scope, the text of its rows, and the body of the start.
/// The epic "Critical path" has 7 members with 5, 5, 5, 5, 5, 4 and 4 children: 33 leaves. OVERSIRE-1097 is a parent with 6 children.
/// The model has no AppKit, so the tests run with no view and no main actor.
final class RunStartModelTests: XCTestCase {
    private static let ref = ProjectRef(workspace: "w", id: "p")
    private static let epicID: EpicID = "4a44bd3c-1e9f-4c2a-9a7e-0b5c1d2e3f40"
    private static let epic = Epic(id: epicID, title: "Critical path, agent tabs and autopilot", state: .active, url: "", project: ref)
    private static let epicScope = RunStartModel.Scope.epic(project: "OVERSIRE", id: epicID, short: "4a44bd", title: epic.title)
    private static let parentScope = RunStartModel.Scope.parent(key: "OVERSIRE-1097", title: "Autopilot contract and events")

    private static func item(_ n: Int, _ state: String = "todo", parent: Int? = nil, epic: EpicID? = epicID) -> Item {
        Item(id: "i\(n)", key: "OVERSIRE-\(n)", title: "Item \(n)", url: "", statusOptionId: state, fields: [:], assignees: [], labels: [], author: nil,
             updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false, parentId: parent.map { "i\($0)" }, epicId: epic)
    }

    /// The project. The first `merged` leaves of the epic are Done. OVERSIRE-1097 and its children are not in the epic.
    private static func snap(merged: Int = 0) -> ProjectSnapshot {
        var items = [item(1097, epic: nil)] + (1...6).map { item(1097 + $0, parent: 1097, epic: nil) }
        var leaf = 0
        for p in 0..<7 {
            items.append(item(500 + p))
            for i in 0..<(p < 5 ? 5 : 4) {
                leaf += 1
                items.append(item(5000 + p * 100 + i, leaf <= merged ? "done" : "todo", parent: 500 + p, epic: nil))
            }
        }
        return ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                               statusOptions: [StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted"),
                                               StatusOption(id: "done", name: "Done", color: "", group: "completed")],
                               items: items, fetchedAt: Date(), epics: [epic])
    }

    private static var cfg: ProjectsConfig {
        var c = ProjectsConfig()
        var l = ProjectLocalSettings()
        l.github = ["oversire/oversire", "oversire/cli", "oversire/cloud"]
        c.setLocal("OVERSIRE", l)
        return c
    }

    private func model(_ scope: RunStartModel.Scope = RunStartModelTests.epicScope, merged: Int = 0, open: ConductRun? = nil) -> RunStartModel {
        RunStartModel(scope: scope, snap: Self.snap(merged: merged), cfg: Self.cfg, open: open)
    }

    private func preview(_ name: String = "with-forecast") throws -> ConductPreview { try verifyFixture(ConductPreview.self, "conduct-preview", name) }

    func testEpicHeadlineAndBranch() {
        let m = model()
        XCTAssertEqual(m.leaves, 33)
        XCTAssertEqual(m.parents, 7)
        XCTAssertEqual(m.headline, "33 leaf tickets in 7 parents · repos oversire, cli, cloud · 0 merged")
        XCTAssertEqual(m.branchLine, "Branch epic-4a44bd from main. Each worker branch from epic-4a44bd.")
        XCTAssertEqual(m.item, Self.epic.eventKey, "the item of the event rows of the epic")
        XCTAssertEqual(model(merged: 13).headline, "33 leaf tickets in 7 parents · repos oversire, cli, cloud · 13 merged")
    }

    func testParentScopeCountsChildren() {
        let m = model(Self.parentScope)
        XCTAssertEqual(m.leaves, 6)
        XCTAssertEqual(m.parents, 0, "the parent itself is no parent of the run")
        XCTAssertEqual(m.headline, "6 leaf tickets · repos oversire, cli, cloud · 0 merged")
        XCTAssertEqual(m.branchLine, "Branch oversire-1097 from main. Each worker branch from oversire-1097.")
        XCTAssertEqual(m.item, "OVERSIRE-1097")
        XCTAssertEqual(m.start.scope.kind, ConductScopeKind.parent)
        XCTAssertEqual(m.start.scope.key, "OVERSIRE-1097")
    }

    func testSlotsNoteFromPreview() throws {
        var m = model()
        XCTAssertNil(m.slotsNote, "before the dry run")
        var p = try preview()
        p.allowed = 2
        m.preview = p
        XCTAssertEqual(m.slotsNote, "pace allows 2 now")
        m.preview = try preview("problems")
        XCTAssertEqual(m.slotsNote, "pace holds the new starts", "a hold of the pace allows no start")
    }

    func testAgentChoices() throws {
        var m = model()
        XCTAssertEqual(m.agentChoices, ["general-purpose"], "Claude spawns general-purpose subagents")
        var p = try preview()
        p.agents = ["codex-general", "general-purpose", "claude-sonnet"]
        m.preview = p
        XCTAssertEqual(m.agentChoices, ["general-purpose", "codex-general", "claude-sonnet"], "the default, then the agents of the dry run, each once")
        m.agent = "opencode"
        XCTAssertEqual(m.agentChoices.first, "general", "the default subagent follows the harness of the conductor")
    }

    func testForecastLine() throws {
        var m = model()
        XCTAssertNil(m.forecastLine, "before the dry run")
        var p = try preview()
        p.run.forecast = nil
        m.preview = p
        XCTAssertEqual(m.forecastLine, "No forecast until 3 tickets are merged.")
        m.preview = try preview()
        XCTAssertEqual(m.forecastLine, "About 45 m: 2 tickets left, 1 h 30 m each, 4 slots.")
        m.preview?.run.repos = ["oversire"]
        XCTAssertEqual(m.headline, "33 leaf tickets in 7 parents · repos oversire · 0 merged", "after the dry run, the repos are those of the plan")
    }

    func testRefusals() throws {
        let open = try verifyFixture(ConductRun.self, "conduct-run", "held")
        XCTAssertEqual(model(open: open).refusal, "Epic 4a44bd has an open run.")
        XCTAssertEqual(model(Self.parentScope, open: open).refusal, "OVERSIRE-1097 has an open run.")
        XCTAssertEqual(model(merged: 33).refusal, "The scope has no leaf ticket.")
        var m = model()
        XCTAssertNil(m.refusal, "no run, open leaves and no dry run: the start can go")
        m.preview = try preview()
        XCTAssertNil(m.refusal, "a clean dry run starts")
        m.preview = try preview("problems")
        XCTAssertEqual(m.refusal, "The run r-4a44bd is open for this scope.")
        XCTAssertEqual(m.problems.count, 2)
    }

    func testStartCarriesTheChoices() {
        var m = model()
        m.kind = .session
        m.workerAgent = "codex-general"
        m.slots = 2
        m.gates = ConductGates(merge: .each, finish: .stop)
        let s = m.start
        XCTAssertEqual(s.workers, .session)
        XCTAssertEqual(s.agent, "codex-general")
        XCTAssertEqual(s.slots, 2)
        XCTAssertEqual(s.gates.merge, .each)
        XCTAssertEqual(s.gates.finish, .stop)
        XCTAssertEqual(s.conductor.harness, "claude")
        XCTAssertNil(s.conductor.model, "the default agent has the model of its CLI")
        XCTAssertEqual(s.scope.epic, Self.epicID.rawValue)
        XCTAssertEqual(m.args, ["project": .string("OVERSIRE"), "epic": .string(Self.epicID.rawValue), "slots": .int(2), "workers": .string("session"),
                                "agent": .string("codex-general"), "gateMerge": .string("each"), "finish": .string("stop"), "conductor": .string("claude")])
        m.workerAgent = nil
        XCTAssertEqual(m.start.agent, "general-purpose", "with no pick, the default subagent of the harness")
        m.machine = "mini"
        XCTAssertEqual(m.args["machine"], .string("mini"))
    }

    func testPacingLine() {
        var m = model()
        XCTAssertEqual(m.pacingLine, "? Not read")
        m.pace = PacePage(settings: .defaults, accounts: [], at: Date())
        XCTAssertEqual(m.pacingLine, "● On · keep 20% of 5 h for you")
        m.pace?.settings.on = false
        XCTAssertEqual(m.pacingLine, "○ Off")
    }
}
