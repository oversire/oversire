import OverSireCore
import XCTest
@testable import OverSireApp

final class RunbookEditorTests: XCTestCase {
    private var saved = ProjectsConfig()
    private var e: RunbookEditor!
    /// The actions that the editor sent.
    private var sent: [String] = []

    override func setUp() {
        saved = PROJECTS_CFG
        var cfg = ProjectsConfig()
        cfg.runtime.add("claude-max", cli: "claude")
        cfg.runtime.runbooks = cfg.runtime.oldRunbooks
        PROJECTS_CFG = cfg
        e = RunbookEditor()
        e.run = { [unowned self] id, args in daemon(id, args) }
        e.follow()
    }

    /// The daemon keeps what the editor sends, and the app takes the settings.
    private func daemon(_ id: String, _ args: [String: JSONValue]) {
        sent.append(id)
        guard let v = args["runbook"], let b = try? JSONDecoder().decode(Runbook.self, from: Data(v.text.utf8)) else { return }
        switch id {
        case "runbook.update": PROJECTS_CFG.runtime.runbooks = PROJECTS_CFG.runtime.runbooks.map { $0.id == args["id"]?.string ? b : $0 }
        case "runbook.create": PROJECTS_CFG.runtime.runbooks.append(b)
        default: break
        }
    }

    override func tearDown() { PROJECTS_CFG = saved }

    private var ids: [String] { e.runbook?.steps.map(\.id) ?? [] }

    func testOpensOnFullWithAValidCheckLine() {
        XCTAssertEqual(e.runbook?.id, "full")
        XCTAssertEqual(e.problems, [])
        XCTAssertEqual(e.valid, "✓ Valid: 6 steps, all agents exist, each prompt has {done}, each review has a fix step after it.")
        XCTAssertEqual(e.reviewText(e.runbook!.steps[1]), "↻ fix 3 · 1 round")
    }

    func testEachEditSendsTheRunbook() {
        e.set("plan") { $0.name = "Plan" }
        e.set("implement") { $0.agent = "codex" }
        e.setPause("implement", false)
        e.rename("Full and tests")
        let b = PROJECTS_CFG.runtime.runbook("full")!
        XCTAssertEqual(b.name, "Full and tests")
        XCTAssertEqual(b.steps[0].name, "Plan")
        XCTAssertEqual(b.step("implement")?.agent, "codex")
        XCTAssertNil(b.step("implement")?.pauseBefore)
        XCTAssertEqual(Set(sent), ["runbook.update"])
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
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("full")?.step("review")?.review?.fix, "plan-fixes")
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
        PROJECTS_CFG = c   // as a command does it
        e.follow()
        XCTAssertEqual(e.added, ["tests"])
        e.follow()
        XCTAssertEqual(e.added, ["tests"], "a build with no change keeps the mark")
        e.setPause("tests", true)
        e.follow()
        XCTAssertEqual(e.added, [])
    }

    func testARunbookFromACommandShowsAtOnce() {
        PROJECTS_CFG.runtime.runbooks.append(Runbook(id: "docs", name: "Docs", steps: []))
        e.follow()
        XCTAssertEqual(e.runbook?.id, "docs")
    }

    func testRunbookActions() {
        e.duplicate()
        e.follow()
        XCTAssertEqual(e.runbook?.name, "Full copy")
        XCTAssertEqual(e.runbook?.id, "full-copy", "a new runbook shows at once")
        e.addRunbook()
        e.follow()
        XCTAssertEqual(e.runbook?.steps.map(\.id), ["implement"])
        e.delete("runbook")
        e.undoLast()
        PROJECTS_CFG.runtime.runbooks = []
        e.follow()
        XCTAssertNil(e.runbook)
        XCTAssertNil(e.addStep())
        e.restoreDefaults()
        XCTAssertEqual(sent, ["runbook.create", "runbook.create", "runbook.delete", "runbook.undo", "runbook.restore"])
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

    func testEditorViewBuildsWithDefaultsAndWithNoRunbooks() {
        let v = RunbookEditorView(editor: e, projects: [], refusal: { _ in nil })
        XCTAssertEqual(v.identifier, SettingsAnchor.runbooks.id)
        PROJECTS_CFG.runtime.runbooks = []
        _ = RunbookEditorView(editor: e, projects: [], refusal: { _ in nil })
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
        let v = RunbookEditorView(editor: e, projects: [], refusal: { _ in nil }, fix: { p, i in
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
        let v = RunbookEditorView(editor: e, projects: [], refusal: { _ in nil })
        func line(_ level: String) -> Row? { v.descendant { ($0.accessibilityLabel() ?? "").hasPrefix(level) } as? Row }
        let warning = try XCTUnwrap(line("Warning:"), "a warning starts with Warning:")
        let problem = try XCTUnwrap(line("Problem:"), "an error starts with Problem:")
        XCTAssertTrue(warning.accessibilityLabel()?.contains("there is no agent claude-max. The step runs claude, the default.") ?? false)
        XCTAssertEqual(problem.accessibilityLabel(), "Problem: Review Plan: the prompt has no {done}.")
        XCTAssertNotNil(v.descendant { $0.identifier?.rawValue == "rb-fix-plan-0" }, "the warning has its fixes")
        XCTAssertNil(v.descendant { $0.identifier?.rawValue == "rb-fix-review-plan-0" }, "an error has no fix")
    }
}
