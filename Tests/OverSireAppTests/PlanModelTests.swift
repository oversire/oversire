import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class PlanModelTests: XCTestCase {
    private let today = Date(timeIntervalSince1970: 1_800_000_000)
    private let ref = ProjectRef(workspace: "w", id: "p")
    private let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")
    private let done = StatusOption(id: "done", name: "Done", color: "", group: "completed")

    /// ENG-1 is a parent in the epic. ENG-2 is its sub-item with no epic. ENG-3 and ENG-4 have no epic.
    private func snap() -> ProjectSnapshot {
        let epic = Epic(id: EpicID(rawValue: "e1"), title: "Epic", state: .active, url: "u", project: ref)
        func item(_ n: Int, _ epic: String?, parent: Int? = nil) -> Item {
            Item(id: "i\(n)", key: "ENG-\(n)", title: "Item \(n)", url: "", statusOptionId: todo.id, fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: today, activityAt: today, commentCount: 0, lastComment: nil, mentionsMe: false,
                 parentId: parent.map { "i\($0)" }, epicId: epic.map(EpicID.init(rawValue:)))
        }
        return ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "ENG", title: "Board", url: "", closed: false),
                               statusOptions: [todo, done], items: [item(1, "e1"), item(2, nil, parent: 1), item(3, nil), item(4, nil)],
                               fetchedAt: today, epics: [epic])
    }

    private func run(_ n: Int, _ book: String, _ state: RunbookRun.State) -> RunbookRun {
        let item = ItemRef(project: ref, id: "i\(n)", key: "ENG-\(n)", url: URL(string: "https://plane/ENG-\(n)")!)
        return RunbookRun(id: RunbookRunID(rawValue: "rb_\(n)"), item: item, machine: "mbp", runtime: "oversire", repo: "/src",
                          runbook: Runbook(id: book, name: book, steps: []), agents: [:], state: state, steps: [], started: today, updated: today)
    }

    func testSignalsReachSubItemsAndNoEpicItems() {
        let d = TestAppData()
        let snap = snap()
        d.projectStore.seed(snap)
        for n in [2, 3] { d.agentIndex.seed("ENG-\(n)", AgentSession(phase: .working, since: today, card: "c", paneKey: "p")) }
        let model = PlanModel.build(data: d, snap: snap, controls: PlanControls(), today: today)
        XCTAssertEqual(model.signals.working.keys.sorted(), ["ENG-2", "ENG-3"])
        XCTAssertEqual(model.signals.working["ENG-2"], AgentName.claude.rawValue)
        XCTAssertEqual(model.graph.nodes["ENG-2"]?.state, .working, "a working sub-item with no epic runs")
        XCTAssertEqual(model.graph.nodes["ENG-3"]?.state, .working, "a working item with no epic runs")
        XCTAssertEqual(model.graph.nodes["ENG-2"]?.epic, "e1", "the sub-item takes the epic of its parent")
        XCTAssertEqual(model.graph.nodes["ENG-2"]?.parent, "ENG-1")
        XCTAssertNil(model.graph.nodes["ENG-1"], "the parent with an open sub-item is not a node")
        XCTAssertEqual(model.graph.loose, ["ENG-3", "ENG-4"])
        XCTAssertEqual(model.keys, ["ENG-1", "ENG-2", "ENG-3", "ENG-4"],
                       "the plan loads the relations of the parent, the leaves and the items with no epic")
    }

    func testPlanningSignalComesFromTheOpenPlanRuns() {
        let d = TestAppData()
        let snap = snap()
        d.projectStore.seed(snap)
        defer { RUNBOOKS.set([]) }
        RUNBOOKS.set([run(2, Runbook.planID, .gate), run(3, Runbook.planID, .done), run(4, Runbook.shipID, .running)])
        let model = PlanModel.build(data: d, snap: snap, controls: PlanControls(), today: today)
        XCTAssertEqual(model.signals.planning, ["ENG-2"], "an open run of Plan, also on a sub-item with no epic")
        XCTAssertEqual(model.graph.nodes["ENG-2"]?.state, .ready, "the planning signal changes no state of this ticket")
        let before = model.fingerprint
        RUNBOOKS.set([run(3, Runbook.planID, .running)])
        XCTAssertNotEqual(PlanModel.build(data: d, snap: snap, controls: PlanControls(), today: today).fingerprint, before, "a new planning run builds the plan again")
    }
}
