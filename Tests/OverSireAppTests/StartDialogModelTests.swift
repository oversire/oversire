import OverSireCore
import XCTest
@testable import OverSireApp

/// The model of the Start dialog (OVERSIRE-1083): the run, the steps with the agent that runs, and the preview of the first call.
final class StartDialogModelTests: XCTestCase {
    private let car = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "CAR"),
                                     identifier: "CAR", title: "Carromator", url: "", closed: false)
    private let epic = Epic(id: "e1", key: "DIS", title: "Discovery v0", state: .active, url: "",
                            project: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1"))
    private let root = "/Users/fritz/Projects/carromator"

    private var item: Item {
        Item(id: "i165", key: "CAR-165", title: "Add a Start dialog", url: "https://app.plane.so/ocral/browse/CAR-165/", statusOptionId: nil,
             fields: [:], assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(),
             commentCount: 0, lastComment: nil, mentionsMe: false, epicId: epic.id)
    }

    private var snap: ProjectSnapshot { ProjectSnapshot(summary: car, statusOptions: [], items: [item], fetchedAt: Date(), epics: [epic]) }

    /// The default runbooks. `strong`: an agent claude-max exists (opus · max). `planStep`: the agent of Plan step 1.
    private func config(strong: Bool = false, planStep: String? = nil) -> ProjectsConfig {
        var cfg = ProjectsConfig()
        if strong {
            cfg.runtime.add("claude-max", cli: "claude")
            cfg.runtime.profiles["claude-max"]?.model = "opus"
            cfg.runtime.profiles["claude-max"]?.effort = "max"
        }
        cfg.runtime.runbooks = cfg.runtime.defaultRunbooks
        if let planStep, let i = cfg.runtime.runbooks.firstIndex(where: { $0.id == Runbook.planID }) { cfg.runtime.runbooks[i].steps[0].agent = planStep }
        return cfg
    }

    /// The model of the item. `root` nil: the project has a folder; "": it has none.
    private func model(_ cfg: ProjectsConfig, unplanned: Bool = false, run: StartDialogModel.Run? = nil, root: String? = nil) -> StartDialogModel {
        StartDialogModel(item: item, project: car, cfg: cfg, unplanned: unplanned, run: run, root: root ?? self.root, snap: snap)
    }

    func testRunIsPlanForAnItemWithNoSpec() {
        let m = model(config(), unplanned: true)
        XCTAssertEqual(m.run, .plan)
        XCTAssertEqual(m.defaultLine, "Project default: Plan, then Ship")
        XCTAssertEqual(m.runbook?.id, "plan")
        XCTAssertEqual(m.startLabel, "Run Plan")
        XCTAssertEqual(m.hint, "Writes the spec and the sub-items. It ends at Work › Review › Plans.")
        XCTAssertEqual(m.paneTitle, "Plan · CAR-165")
        XCTAssertEqual(m.tabName, "DIS · Discovery v0", "a start in a tab is a pane of the tab of the epic (OVERSIRE-1073)")
        XCTAssertEqual(m.folder, root, "Plan reads the repo in place")
        XCTAssertEqual(m.agent, "claude", "the default agent of the app")
        XCTAssertNil(m.model)
        XCTAssertEqual(m.place, .tab, "tab is the default of a project")
        XCTAssertEqual(StartDialogModel.Run.allCases.map(\.title), ["Plan", "Ship", "One session"])
    }

    func testRunIsShipForAPlannedItem() {
        let m = model(config())
        XCTAssertEqual(m.run, .ship)
        XCTAssertEqual(m.defaultLine, "Project default: Ship")
        XCTAssertEqual(m.runbook?.id, "ship")
        XCTAssertEqual(m.startLabel, "Run Ship")
        XCTAssertEqual(m.hint, "Builds and tests in .wt/car-165. It ends at Work › Review › Code.")
        XCTAssertEqual(m.paneTitle, "Ship · CAR-165")
        XCTAssertEqual(m.steps.map(\.name), ["Implement", "Review Implementation", "Implement Fixes"])
        XCTAssertEqual(m.folder, root + "/.wt/car-165", "Ship works in the group of the item")
        XCTAssertNil(m.refusal)
    }

    func testStepsShowTheFallbackOfAnUnknownAgent() {
        let m = model(config(planStep: "claude-max"), unplanned: true)
        XCTAssertEqual(m.steps.map(\.agent), ["claude-max", "claude", "claude"])
        let first = m.steps[0]
        XCTAssertEqual(first.index, 1)
        XCTAssertEqual(first.name, "Plan")
        XCTAssertEqual(first.runs, "claude", "an agent that does not exist runs the default agent (OVERSIRE-1080)")
        XCTAssertTrue(first.fallback)
        XCTAssertEqual(first.line, "claude-max ▲ → claude")
        XCTAssertEqual(m.steps[1].line, "claude", "a step with an agent that exists shows the agent")
        XCTAssertEqual(m.errors, [])
        XCTAssertNil(m.refusal, "the warning does not block the start")
    }

    func testThePlanRunbookIsTheProjectPlanRunbook() {
        var cfg = config(strong: true)
        cfg.runtime.runbooks.append(Runbook(id: "plan-lite", name: "Plan Lite", steps: [
            RunbookStep(id: "spec", name: "Write Spec", agent: "claude-max", prompt: "Write the spec of {key}. {done}"),
            RunbookStep(id: "check", name: "Check Spec", agent: "codex", prompt: "Check the spec of {key}. {done}"),
        ]))
        cfg.setRunbook("plan-lite", for: "CAR", use: .plan)
        let m = model(cfg, unplanned: true)
        XCTAssertEqual(m.runbook?.id, "plan-lite", "Plan with of the project")
        XCTAssertEqual(m.steps.map(\.name), ["Write Spec", "Check Spec"])
        XCTAssertEqual(m.steps.map(\.runs), ["claude-max", "codex"])
        XCTAssertTrue(m.steps.allSatisfy { !$0.fallback })
        XCTAssertEqual(m.paneTitle, "Plan Lite · CAR-165")
        var ship = m
        ship.run = .ship
        XCTAssertEqual(ship.runbook?.id, "ship", "Plan with does not change Ship")
    }

    func testOneSessionTitleAndLabel() {
        var cfg = config(strong: true)
        cfg.runtime.add("claude-sonnet", cli: "claude")
        var l = cfg.local("CAR")
        l.agent = "claude-sonnet"
        cfg.setLocal("CAR", l)
        var m = model(cfg, unplanned: true, run: .one)
        XCTAssertEqual(m.agent, "claude-sonnet", "the One session agent of the project")
        XCTAssertEqual(m.paneTitle, "CAR-165 · claude-sonnet")
        XCTAssertEqual(m.startLabel, "Start")
        XCTAssertEqual(m.hint, "One agent session with your prompt. No steps.")
        XCTAssertNil(m.runbook)
        XCTAssertEqual(m.steps, [])
        XCTAssertNil(m.refusal)
        m.agent = "claude-max"
        XCTAssertEqual(m.paneTitle, "CAR-165 · claude-max")
    }

    func testFirstCallNamesTheAgentModelAndTitle() {
        var m = model(config(strong: true, planStep: "claude-max"), unplanned: true)
        let lines = m.firstCall.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 4, m.firstCall)
        XCTAssertEqual(lines[0], "claude -n CAR-165 --model opus --effort max", "the command of the agent with the flags that the daemon adds")
        XCTAssertEqual(lines[1], "in \(root)")
        XCTAssertTrue(lines[2].hasPrefix("Plan CAR-165 (https://app.plane.so/ocral/browse/CAR-165/). Do not write code."), lines[2])
        XCTAssertEqual(lines[3], "# pane title: Plan · CAR-165 in tab: DIS · Discovery v0")

        // One session with another model for this start.
        m.run = .one
        m.model = "sonnet"
        XCTAssertTrue(m.firstCall.hasPrefix("claude -n CAR-165 --model sonnet\n"), m.firstCall)
        XCTAssertTrue(m.firstCall.contains("\nwork on https://app.plane.so/ocral/browse/CAR-165/ in worktree group .wt/car-165\n"), m.firstCall)
        XCTAssertTrue(m.firstCall.hasSuffix("# pane title: CAR-165 · claude in tab: DIS · Discovery v0"), m.firstCall)
        XCTAssertEqual(m.folder, root + "/.wt/car-165")

        // An own workspace has no tab, and the agent starts in the repo.
        m.place = .workspace
        XCTAssertNil(m.tabName)
        XCTAssertEqual(m.folder, root)
        XCTAssertTrue(m.firstCall.hasSuffix("# pane title: CAR-165 · claude in an own workspace"), m.firstCall)
    }

    func testARunbookWithAnErrorCannotStart() {
        var cfg = config(planStep: "claude-max")
        let plan = cfg.runtime.runbooks.firstIndex { $0.id == "plan" }!
        cfg.runtime.runbooks[plan].steps[1].prompt = "Review the plan of {key}."
        let m = model(cfg, unplanned: true)
        XCTAssertEqual(m.refusal, "Plan has problems.")
        XCTAssertEqual(m.errors.map(\.text), ["Review Plan: the prompt has no {done}."], "the warning about claude-max is not an error")

        XCTAssertEqual(model(config(planStep: "claude-max"), unplanned: true).refusal, nil, "a warning does not block the start")
        XCTAssertEqual(model(config(), root: "").refusal, "Choose an Orca workspace folder for CAR first.")
        XCTAssertEqual(model(config(), run: .one, root: "").refusal, "Choose an Orca workspace folder for CAR first.", "one session needs the folder too")
        var gone = config()
        gone.runtime.runbooks.removeAll { $0.id == Runbook.planID }
        XCTAssertEqual(model(gone, unplanned: true).refusal, "There is no Plan runbook.")
        var ship = model(gone)
        XCTAssertEqual(ship.refusal, nil, "Ship is still there")
        ship.run = .plan
        XCTAssertEqual(ship.refusal, "There is no Plan runbook.")
    }
}
