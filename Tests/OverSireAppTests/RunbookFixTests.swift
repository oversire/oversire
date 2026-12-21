import OverSireCore
import XCTest
@testable import OverSireApp

/// The check of a runbook with its fixes, and the agents that Orca lists (OVERSIRE-1080).
final class RunbookFixTests: XCTestCase {
    private var saved = ProjectsConfig()

    override func setUp() {
        saved = PROJECTS_CFG
        var cfg = ProjectsConfig()
        cfg.runtime.add("claude-sonnet", cli: "claude")
        PROJECTS_CFG = cfg
    }

    override func tearDown() { PROJECTS_CFG = saved }

    private var check: RunbookCheck { RunbookCheck(runtime: PROJECTS_CFG.runtime) }

    private func book(_ agent: String) -> Runbook {
        Runbook(id: "ship", name: "Ship", steps: [RunbookStep(id: "implement", name: "Implement", agent: agent, prompt: "Work on {key}. Then run {done}.")])
    }

    /// The warning about the agent of the one step of the book.
    private func problem(_ agent: String) -> RunbookProblem {
        let p = check.problems(book(agent))
        XCTAssertEqual(p.count, 1, p.map(\.text).joined(separator: " | "))
        return p[0]
    }

    func testATypoGetsTheNearAgent() {
        let p = problem("clause-sonnet")
        XCTAssertEqual(p.level, .warning)
        XCTAssertEqual(p.step, "implement")
        XCTAssertEqual(check.fixes(p), [.useAgent(step: "implement", agent: "claude-sonnet")])
        XCTAssertEqual(RunbookFix.useAgent(step: "implement", agent: "claude-sonnet").label, "Use claude-sonnet")
        XCTAssertEqual(RunbookCheck.near("Claude-Sonnett", in: ["claude", "claude-sonnet"]), "claude-sonnet", "the case does not count")
    }

    func testClaudeMaxGetsMakeAgentThenTheDefault() {
        XCTAssertEqual(check.fixes(problem("claude-max")),
                       [.makeAgent(name: "claude-max", cli: "claude", model: "opus", effort: "max"), .useAgent(step: "implement", agent: "claude")])
        XCTAssertEqual(RunbookFix.strong.label, "Make claude-max (opus · max)")
        XCTAssertEqual(check.fixes(problem("gpt-5-coder")), [.useAgent(step: "implement", agent: "claude")], "another unknown agent gets the default")
    }

    func testATieHasNoNearAgent() {
        for a in ["claude-sonne", "claude-sonnz"] { PROJECTS_CFG.runtime.add(a, cli: "claude") }
        XCTAssertNil(RunbookCheck.near("claude-sonn", in: ["claude-sonne", "claude-sonnz"]), "both are one edit away")
        XCTAssertEqual(RunbookCheck.near("claude-sonn", in: ["claude-sonnet", "claude-sonne"]), "claude-sonne", "two edits against one")
        XCTAssertEqual(check.fixes(problem("claude-sonn")), [.useAgent(step: "implement", agent: "claude")], "a tie gets the default agent")
        XCTAssertNil(RunbookCheck.near("gpt", in: ["claude", "codex"]), "too far")
        XCTAssertEqual(RunbookCheck.near("clause-sonnet", in: ["claude", "claude-sonnet", "claude-sonne"]), "claude-sonnet")
    }

    func testAnErrorHasNoFix() {
        let b = Runbook(id: "x", name: "X", steps: [RunbookStep(id: "a", name: "A", agent: "claude", prompt: "x")])
        let p = check.problems(b) + check.problems(Runbook(id: "y", name: " ", steps: []))
        XCTAssertEqual(p.map(\.text), ["A: the prompt has no {done}.", "The runbook has no name.", "The runbook has no steps."])
        XCTAssertEqual(p.map(\.level), [.error, .error, .error])
        XCTAssertTrue(p.allSatisfy { check.fixes($0).isEmpty })
    }

    func testOrcaUnlistedIsAWarningWithNoFix() {
        var listed = check
        listed.orcaAgents = ["claude", "opencode", "omp"]
        listed.machine = "mbp"
        let b = Runbook(id: "ship", name: "Ship", steps: [
            RunbookStep(id: "implement", name: "Implement", agent: "claude", prompt: "{done}"),
            RunbookStep(id: "tests", name: "Write Tests", agent: "codex", prompt: "{done}"),
        ])
        let p = listed.problems(b)
        XCTAssertEqual(p.map(\.text), ["Write Tests: Orca on mbp does not list codex (orca agent installed)."])
        XCTAssertEqual(p.first?.level, .warning)
        XCTAssertEqual(p.first?.step, "tests")
        XCTAssertEqual(p.first?.agent, "codex")
        XCTAssertTrue(listed.fixes(p[0]).isEmpty, "a note for the user, no button")
        XCTAssertEqual(p.errors, [])
    }

    func testNoOrcaListGivesNoOrcaWarning() {
        let b = Runbook(id: "ship", name: "Ship", steps: [
            RunbookStep(id: "implement", name: "Implement", agent: "clause-sonnet", prompt: "{done}"),
            RunbookStep(id: "tests", name: "Write Tests", agent: "codex", prompt: "{done}"),
        ])
        XCTAssertEqual(check.problems(b).count, 1, "no list: only the warning about the agent name")
        // With a list, Orca must list the CLI of the agent that runs: the fallback of an unknown name.
        var listed = check
        listed.orcaAgents = ["codex"]
        XCTAssertEqual(listed.problems(b).map(\.text), [
            "Implement: there is no agent clause-sonnet. The step runs claude, the default.",
            "Implement: Orca does not list claude (orca agent installed).",
        ])
    }

    func testARunbookAgentRunsItselfOrTheDefault() {
        let rt = PROJECTS_CFG.runtime
        XCTAssertEqual(rt.runbookAgent("claude-sonnet").name, "claude-sonnet")
        XCTAssertFalse(rt.runbookAgent("claude-sonnet").fallback)
        XCTAssertEqual(rt.runbookAgent("clause-sonnet").name, "claude")
        XCTAssertTrue(rt.runbookAgent("clause-sonnet").fallback)
    }
}
