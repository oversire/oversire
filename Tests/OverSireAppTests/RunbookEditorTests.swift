import OverSireCore
import XCTest
@testable import OverSireApp

final class RunbookEditorTests: XCTestCase {
    private var saved = ProjectsConfig()
    private var e: RunbookEditor!

    override func setUp() {
        saved = PROJECTS_CFG
        var cfg = ProjectsConfig()
        cfg.runtime.add("claude-max", cli: "claude")
        cfg.runtime.runbooks = cfg.runtime.oldRunbooks
        PROJECTS_CFG = cfg
        e = RunbookEditor(undo: RunbookUndo(bus: ChangeBus()))
        e.follow()
    }

    override func tearDown() { PROJECTS_CFG = saved }

    private var ids: [String] { e.runbook?.steps.map(\.id) ?? [] }

    func testOpensOnFullWithAValidCheckLine() {
        XCTAssertEqual(e.runbook?.id, "full")
        XCTAssertEqual(e.problems, [])
        XCTAssertEqual(e.valid, "✓ Valid: 6 steps, all agents exist, each prompt has {done}, each review has a fix step after it.")
        XCTAssertEqual(e.reviewText(e.runbook!.steps[1]), "↻ fix 3 · 1 round")
        XCTAssertNil(e.undoLabel)
    }

    func testEditsSaveAtOnce() {
        e.set("plan") { $0.name = "Plan" }
        e.set("implement") { $0.agent = "codex" }
        e.setPause("implement", false)
        e.rename("Full and tests")
        let b = PROJECTS_CFG.runtime.runbook("full")!
        XCTAssertEqual(b.name, "Full and tests")
        XCTAssertEqual(b.steps[0].name, "Plan")
        XCTAssertEqual(b.step("implement")?.agent, "codex")
        XCTAssertNil(b.step("implement")?.pauseBefore)
        XCTAssertEqual(e.undoLabel, "Change Full")
    }

    func testMoveAddAndRemove() {
        XCTAssertFalse(e.move("plan", by: -1), "the first step cannot go up")
        XCTAssertTrue(e.move("implement", by: -1))
        XCTAssertEqual(ids, ["plan", "review-plan", "implement", "plan-fixes", "review", "fixes"])
        XCTAssertTrue(e.move("implement", to: 5))
        XCTAssertEqual(ids.last, "implement")
        e.open = "plan"
        XCTAssertEqual(e.addStep(), "step")
        XCTAssertEqual(ids[1], "step", "a new step goes after the open step")
        XCTAssertEqual(e.open, "step")
        XCTAssertEqual(e.addStep(), "step-2")
        e.removeStep("step-2")
        XCTAssertFalse(ids.contains("step-2"))
        XCTAssertNil(e.open)
    }

    func testCheckLineFollowsTheEdits() {
        e.set("implement") { $0.prompt = "Implement {key}." }
        e.setReview("review", fix: "plan-fixes")
        XCTAssertEqual(e.problems.map(\.text), [
            "Implement: the prompt has no {done}.",
            "Review Implementation: the fix step must be a step after the review.",
        ])
        XCTAssertEqual(e.problems.map(\.step), ["implement", "review"])
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("full")?.step("review")?.review?.fix, "plan-fixes", "an invalid edit saves too")
        e.setReview("review", fix: nil)
        XCTAssertNil(PROJECTS_CFG.runtime.runbook("full")?.step("review")?.review)
    }

    func testANewIDChangesTheReviewThatFixesWithIt() {
        e.open = "fixes"
        e.setID("fixes", "final-fixes")
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("full")?.step("review")?.review?.fix, "final-fixes")
        XCTAssertEqual(e.open, "final-fixes")
        e.follow()
        XCTAssertEqual(e.added, [], "a new id is not a new step")
    }

    func testAddedStepsHaveAMarkUntilTheNextChange() {
        var c = PROJECTS_CFG
        c.runtime.runbooks[0].steps.insert(RunbookStep(id: "tests", name: "Write Tests", agent: "codex", prompt: "{done}"), at: 4)
        PROJECTS_CFG = c   // as the assistant does it
        e.follow()
        XCTAssertEqual(e.added, ["tests"])
        e.follow()
        XCTAssertEqual(e.added, ["tests"], "a build with no change keeps the mark")
        e.setPause("tests", true)
        e.follow()
        XCTAssertEqual(e.added, [])
    }

    func testARunbookOfTheAssistantShowsAtOnce() {
        PROJECTS_CFG.runtime.runbooks.append(Runbook(id: "docs", name: "Docs", steps: []))
        e.follow()
        XCTAssertEqual(e.runbook?.id, "docs")
    }

    func testRunbooksAndUndo() {
        XCTAssertEqual(e.duplicate(), "full-copy")
        XCTAssertEqual(e.runbook?.name, "Full copy")
        XCTAssertEqual(e.addRunbook(), "runbook")
        XCTAssertEqual(e.runbook?.steps.map(\.id), ["implement"])
        e.delete("runbook")
        XCTAssertEqual(PROJECTS_CFG.runtime.runbooks.map(\.id), ["full", "small", "plan-only", "full-copy"])
        XCTAssertEqual(e.undoLast(), "Delete New runbook")
        XCTAssertEqual(e.undoLast(), "New New runbook")
        XCTAssertEqual(e.undoLast(), "New Full copy")
        XCTAssertEqual(PROJECTS_CFG.runtime.runbooks.map(\.id), ["full", "small", "plan-only"])
        XCTAssertNil(e.undoLast())
    }

    func testDeleteClearsTheProjectDefault() {
        PROJECTS_CFG.setRunbook("small", for: "SLING")
        XCTAssertEqual(e.uses(PROJECTS_CFG.runtime.runbook("small")!, of: ["SLING"]), [RunbookUse(project: "SLING", role: .ship)])
        e.delete("small")
        XCTAssertNil(PROJECTS_CFG.local("SLING").runbook)
        XCTAssertEqual(PROJECTS_CFG.runbook(for: "SLING")?.id, "full")
    }

    func testAnEmptyListCanGetTheDefaultsBack() {
        PROJECTS_CFG.runtime.runbooks = []
        e.follow()
        XCTAssertNil(e.runbook)
        XCTAssertNil(e.addStep())
        e.restoreDefaults()
        e.follow()
        XCTAssertEqual(e.runbooks.map(\.id), ["plan", "ship", "fix"])
    }

    // OVERSIRE-1080: each edit of the editor writes one runbook.changed row for the user.

    func testEachEditWritesAnEvent() async {
        let outlet = EventDeskTests.Outlet()
        let desk = EventDesk(outlet: outlet)   // as EventDeskTests.desk(_:clock:)
        desk.now = Date.init
        e = RunbookEditor(undo: RunbookUndo(bus: ChangeBus(), events: { desk }))
        e.follow()
        e.rename("Full and tests")
        e.set("plan") { $0.agent = "codex" }
        XCTAssertEqual(e.addRunbook(), "runbook")
        e.delete("runbook")
        for _ in 0..<4 { XCTAssertNotNil(e.undoLast()) }
        PROJECTS_CFG.runtime.runbooks = []
        e.restoreDefaults()
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.map { $0.payload?["action"]?.string }, ["saved", "saved", "created", "deleted", "undone", "undone", "undone", "undone", "restored"])
        XCTAssertEqual(rows.map { $0.payload?["fields"]?.array?.compactMap(\.string) },
                       [["name"], ["steps"], nil, nil, nil, nil, ["steps"], ["name"], nil], "an undone row keeps the fields of its change")
        XCTAssertEqual(rows.map { $0.payload?["runbook"]?.string }, ["full", "full", "runbook", "runbook", "runbook", "runbook", "full", "full", "plan, ship, fix"])
        XCTAssertEqual(rows.first?.summary, "Runbook full saved: name")
        XCTAssertEqual(rows.last?.summary, "Runbook plan, ship, fix restored")
        XCTAssertTrue(rows.allSatisfy { $0.kind == .runbookChanged && $0.actorType == .human && $0.payload?["fix"] == nil })
    }

    func testTheEditorTakesTheOrcaList() {
        PROJECTS_CFG.runtime.runbooks = PROJECTS_CFG.runtime.defaultRunbooks
        e.follow()
        XCTAssertEqual(e.runbook?.id, "plan")
        XCTAssertEqual(e.problems, [], "no list: no Orca warning")
        e.orcaAgents = { ["codex"] }
        XCTAssertEqual(e.problems.map(\.step), ["plan", "review-plan", "plan-fixes"], "each step of Plan runs the claude CLI, which Orca does not list")
        XCTAssertEqual(e.problems.first?.text, "Plan: Orca does not list claude (orca agent installed).")
        e.orcaAgents = { ["claude"] }
        XCTAssertEqual(e.problems, [])
    }

    func testTheAssistantSeesTheRunbook() {
        e.open = "implement"
        let c = e.context(route: .settings(.runbooks), projects: ["SLING"])
        XCTAssertEqual(c.route, "settings/runbooks")
        XCTAssertEqual(c.title, "Settings › Runbooks")
        XCTAssertEqual(c.selection, ["runbook:full", "step:implement"])
        XCTAssertEqual(c.rows.first?.text, "Full · 6 steps · used by SLING (to ship)")
        XCTAssertEqual(c.rows.first { $0.id == "step:implement" }?.text, "4. Implement · agent claude · model default · pause before")
        XCTAssertEqual(c.rows.last?.id, "check")
    }

    func testEditorViewBuildsWithDefaultsAndWithNoRunbooks() {
        let v = RunbookEditorView(editor: e, projects: [], refusal: { _ in nil }, ask: {})
        XCTAssertEqual(v.identifier, SettingsAnchor.runbooks.id)
        PROJECTS_CFG.runtime.runbooks = []
        _ = RunbookEditorView(editor: e, projects: [], refusal: { _ in nil }, ask: {})
    }

    // OVERSIRE-1081: the Runbooks page shows who uses a runbook, the model of each step, and a Fix button for each fix.

    func testUsedByListsPlanAndShipProjects() {
        PROJECTS_CFG.setRunbook("plan-only", for: "CAR", use: .plan)
        PROJECTS_CFG.setRunbook("small", for: "CAR")
        let plan = PROJECTS_CFG.runtime.runbook("plan-only")!, ship = PROJECTS_CFG.runtime.runbook("small")!, full = PROJECTS_CFG.runtime.runbook("full")!
        XCTAssertEqual(e.uses(plan, of: ["car", "SLING"]), [RunbookUse(project: "CAR", role: .plan)], "SLING has no Plan with, so it does not use Plan only")
        XCTAssertEqual(e.usedBy(plan, of: ["CAR"]), "CAR (to plan)")
        XCTAssertEqual(e.usedBy(ship, of: ["car", "SLING"]), "CAR (to ship)", "SLING has no Ship with, so it ships with Full")
        XCTAssertEqual(e.usedBy(full, of: ["trebi", "SLING", "sling"]), "SLING (to ship) · TREBI (to ship)")
        XCTAssertEqual(e.usedBy(full, of: ["CAR"]), "No project yet", "CAR names Small to ship")
    }

    func testUsedByOfFixIsFindings() {
        let fix = PROJECTS_CFG.runtime.defaultRunbooks.first { $0.id == Runbook.fixID }!
        XCTAssertEqual(e.usedBy(fix, of: ["CAR"]), "Insights › Findings")
        PROJECTS_CFG.setRunbook(fix.id, for: "CAR")
        PROJECTS_CFG.runtime.runbooks.append(fix)
        XCTAssertEqual(e.usedBy(fix, of: ["CAR"]), "Insights › Findings · CAR (to ship)")
    }

    func testModelTextShowsModelEffortAndTheFallback() {
        PROJECTS_CFG.runtime.profiles["claude-max"] = AgentProfile(cli: "claude", model: "sonnet", effort: "medium")
        func step(_ agent: String) -> RunbookStep { RunbookStep(id: "s", name: "S", agent: agent, prompt: "{done}") }
        XCTAssertEqual(e.modelText(step("claude-max")), "sonnet · medium")
        XCTAssertEqual(e.modelText(step("claude")), "default", "no model: the default of the CLI")
        XCTAssertEqual(e.modelText(step("clause-sonnet")), "→ claude · default", "an unknown agent runs the default agent")
    }

    func testEditorViewShowsAFixButtonForEachFix() throws {
        PROJECTS_CFG.runtime.runbooks = PROJECTS_CFG.runtime.defaultRunbooks
        PROJECTS_CFG.runtime.remove("claude-max")
        e.select("plan")
        XCTAssertEqual(e.problems.map(\.step), ["plan", "plan-fixes"])
        var picks: [Int] = []
        let v = RunbookEditorView(editor: e, projects: [], refusal: { _ in nil }, ask: {}, fix: { p, i in
            picks.append(i)
            XCTAssertEqual(p.step, "plan")
        })
        let make = try XCTUnwrap(v.descendant { $0.identifier?.rawValue == "rb-fix-plan-0" } as? ActionButton)
        XCTAssertEqual(make.title, "Make claude-max (opus · max)")
        XCTAssertEqual((v.descendant { $0.identifier?.rawValue == "rb-fix-plan-1" } as? ActionButton)?.title, "Use claude")
        XCTAssertNil(v.descendant { $0.identifier?.rawValue == "rb-fix-plan-2" })
        make.onClick?()
        XCTAssertEqual(picks, [0])
        XCTAssertEqual(e.modelText(PROJECTS_CFG.runtime.runbook("plan")!.steps[0]), "→ claude · default")
    }

    func testTheCheckLineTellsWarningFromError() throws {
        PROJECTS_CFG.runtime.runbooks = PROJECTS_CFG.runtime.defaultRunbooks
        PROJECTS_CFG.runtime.remove("claude-max")
        PROJECTS_CFG.runtime.runbooks[0].steps[1].prompt = "Review the plan of {key}."
        e.select("plan")
        XCTAssertEqual(e.problems.map(\.level), [.warning, .error, .warning])
        let v = RunbookEditorView(editor: e, projects: [], refusal: { _ in nil }, ask: {})
        func line(_ level: String) -> Row? { v.descendant { ($0.accessibilityLabel() ?? "").hasPrefix(level) } as? Row }
        let warning = try XCTUnwrap(line("Warning:"), "a warning starts with Warning:")
        let problem = try XCTUnwrap(line("Problem:"), "an error starts with Problem:")
        XCTAssertTrue(warning.accessibilityLabel()?.contains("there is no agent claude-max. The step runs claude, the default.") ?? false)
        XCTAssertEqual(problem.accessibilityLabel(), "Problem: Review Plan: the prompt has no {done}.")
        XCTAssertNotNil(v.descendant { $0.identifier?.rawValue == "rb-fix-plan-0" }, "the warning has its fixes")
        XCTAssertNil(v.descendant { $0.identifier?.rawValue == "rb-fix-review-plan-0" }, "an error has no fix")
        let check = e.context(route: .settings(.runbooks), projects: []).rows.last?.text
        XCTAssertEqual(check, "▲ Plan: there is no agent claude-max. The step runs claude, the default. Fix: Make claude-max (opus · max), Use claude"
            + " ! Review Plan: the prompt has no {done}."
            + " ▲ Implement Plan Fixes: there is no agent claude-max. The step runs claude, the default. Fix: Make claude-max (opus · max), Use claude")
    }
}
