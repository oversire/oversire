import XCTest
import OverSireCore
@testable import OverSireApp

/// The rows and the editor line of Settings › Agents › Agents (OVERSIRE-888).
final class AgentsTableTests: XCTestCase {
    private let me = AgentAccountDef(id: "claude:personal", harness: "claude", provider: .anthropic, login: .subscription)

    private func shared(_ d: AgentDef) -> CatalogAgent { CatalogAgent(scope: .shared, def: d) }

    private func input(_ agents: [AgentDef], plan: [ImportScript] = [], filter: AgentsTableModel.Filter = .all,
                       keys: [AgentSecretKey]? = nil, accounts: [AgentAccountDef]? = nil) -> AgentsTableModel.Input {
        AgentsTableModel.Input(agents: agents.map(shared), accounts: accounts ?? [me], defaultAgent: "claude", intakeAgent: "intake", machine: "mbp",
                               modelNames: ["opus": "Opus 5.5"], plan: plan, keys: keys, filter: filter)
    }

    func testAllRowsWithoutEdit() {
        let rows = AgentsTableModel(input([
            AgentDef(name: "claude", cli: "claude", account: "claude:personal", mode: .skip),
            AgentDef(name: "claude-max", cli: "claude", account: "claude:personal", model: "opus", effort: "max", mode: .skip),
            AgentDef(name: "intake", cli: "claude", account: "claude:personal", mode: .plan),
        ])).rows
        let byName = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0) })
        XCTAssertEqual(rows.first?.name, "claude", "the default agent is first")
        XCTAssertEqual(byName["claude"]?.account, "Claude · Personal")
        XCTAssertEqual(byName["claude"]?.accountNote, "login on this Mac")
        XCTAssertEqual(byName["claude"]?.usedBy, "▶ · queue")
        XCTAssertEqual(byName["claude-max"]?.model, "Opus 5.5")
        XCTAssertEqual(byName["claude-max"]?.effort, "max")
        XCTAssertEqual(byName["claude-max"]?.mode, "Skip permissions")
        XCTAssertEqual(byName["claude-max"]?.usedBy, "—")
        XCTAssertEqual(byName["intake"]?.mode, "Plan")
        XCTAssertEqual(byName["intake"]?.usedBy, "Intake")
        XCTAssertEqual(byName["claude"]?.runsOn, "Any Mac")
    }

    func testRowLabels() {
        let rows = AgentsTableModel(input([AgentDef(name: "clause-sonnet", cli: "claude", account: "claude:personal", model: "opus", mode: .skip)])).rows
        let row = try! XCTUnwrap(rows.first { $0.name == "clause-sonnet" })
        XCTAssertEqual(row.label, "clause-sonnet, account Claude · Personal, model Opus 5.5, effort Auto, mode Skip permissions, runs on Any Mac, spelling? claude-sonnet")
        let flat = rows.first { $0.name == "claude" }
        XCTAssertEqual(flat?.label.contains("default agent"), true)
    }

    func testEditorPreviewCommand() {
        let d = AgentDef(name: "claude-max", cli: "claude", account: "claude:personal", model: "opus", effort: "max", mode: .skip)
        XCTAssertEqual(AgentText.startLine(d), "claude -n {name} --model opus --effort max --dangerously-skip-permissions")
        var flags = d
        flags.flags = ["--add-dir", "~/notes"]
        XCTAssertTrue(AgentText.startLine(flags).hasSuffix("--dangerously-skip-permissions --add-dir ~/notes"))
        XCTAssertEqual(AgentText.startLine(AgentDef(name: "codex", cli: "codex")), "codex")
    }

    func testSpellingMark() {
        XCTAssertEqual(AgentText.spelling("clause-sonnet"), "claude-sonnet")
        XCTAssertEqual(AgentText.spelling("claud"), "claude")
        XCTAssertNil(AgentText.spelling("claude-sonnet"))
        XCTAssertNil(AgentText.spelling("codex-fast"))
        XCTAssertNil(AgentText.spelling("glm"), "a short word gets no mark")
        XCTAssertNil(AgentText.spelling("planner"))
    }

    func testImportPlanAddsAfterImportRowsAndWarnings() {
        let btd = ImportScript(script: "claude-btd", path: "~/bin/claude-btd", account: "claude:btd", provider: .anthropic, login: .oauth,
                               secretKey: "CLAUDE_CODE_OAUTH_TOKEN", agent: "claude-btd", usedBy: ["claude-btd"])
        let zai = ImportScript(script: "claudez", path: "~/bin/claudez", account: "claude:zai", provider: .zai, login: .apiKey,
                               secretKey: "ANTHROPIC_AUTH_TOKEN", models: ["opus": "GLM-5.3"], agent: "glm")
        let rows = AgentsTableModel(input([AgentDef(name: "claude-btd", cli: "claude")], plan: [btd, zai])).rows
        let existing = try! XCTUnwrap(rows.first { $0.name == "claude-btd" })
        XCTAssertEqual(existing.account, "Claude · Btd")
        XCTAssertEqual(existing.accountNote, "⚠ token in claude-btd script")
        XCTAssertTrue(existing.warn)
        let glm = try! XCTUnwrap(rows.first { $0.name == "glm" })
        XCTAssertTrue(glm.afterImport)
        XCTAssertEqual(glm.account, "Z.ai")
        XCTAssertEqual(glm.accountNote, "API key on home")
        XCTAssertEqual(rows.last?.name, "glm", "after import rows come last")
    }

    func testFilterThisMacKeepsLocalAndMbpRows() {
        var onMini = AgentDef(name: "claude-mini", cli: "claude")
        onMini.runsOn = ["mini"]
        var onMe = AgentDef(name: "claude-mbp", cli: "claude")
        onMe.runsOn = ["mbp"]
        let rows = AgentsTableModel(input([onMini, onMe], filter: .thisMac)).rows
        XCTAssertEqual(rows.map(\.name), ["claude-mbp"])
    }

    func testMissingSecretOnHomeWarns() {
        let zai = AgentAccountDef(id: "claude:zai", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN")
        let agent = AgentDef(name: "glm", cli: "claude", account: "claude:zai")
        let none = AgentsTableModel(input([agent], keys: [], accounts: [zai])).rows.first { $0.name == "glm" }
        XCTAssertEqual(none?.accountNote, "▲ no secret value on home")
        XCTAssertEqual(none?.warn, true)
        let key = AgentSecretKey(scope: AgentSecrets.accountScope, agent: "claude:zai", key: "ANTHROPIC_AUTH_TOKEN", setAt: Date())
        let some = AgentsTableModel(input([agent], keys: [key], accounts: [zai])).rows.first { $0.name == "glm" }
        XCTAssertEqual(some?.accountNote, "API key on home")
    }

    // OVERSIRE-1077: Orca lists the base CLIs that it knows. codex is not in the list of the recorded Orca.
    @MainActor
    func testOrcaMissingWarnsForCodex() throws {
        let kinds = [RuntimeAgent(id: "claude", name: "Claude Code"), RuntimeAgent(id: "opencode", name: "OpenCode"), RuntimeAgent(id: "omp", name: "Oh My Pi", isDefault: true)]
        func input(_ agents: [AgentDef], orca: [RuntimeAgent]?) -> AgentsTableModel.Input {
            var i = self.input(agents)
            i.orcaAgents = orca
            i.orcaMachine = "mbp"
            return i
        }
        let agents = [AgentDef(name: "codex", cli: "codex"), AgentDef(name: "claude", cli: "claude", account: "claude:personal"), AgentDef(name: "term", cli: nil)]
        // No list (Orca is off): no warning.
        let none = AgentsTableModel(input(agents, orca: nil)).rows
        XCTAssertTrue(none.allSatisfy { !$0.orcaMissing && $0.orcaLine.isEmpty })
        let rows = AgentsTableModel(input(agents, orca: kinds)).rows
        let codex = try XCTUnwrap(rows.first { $0.name == "codex" })
        XCTAssertTrue(codex.orcaMissing)
        XCTAssertEqual(codex.orcaLine, "Orca on mbp does not list codex.")
        XCTAssertTrue(codex.label.hasSuffix(", Orca on mbp does not list codex."), codex.label)
        XCTAssertFalse(try XCTUnwrap(rows.first { $0.name == "claude" }).orcaMissing)
        XCTAssertFalse(try XCTUnwrap(rows.first { $0.name == "term" }).orcaMissing, "a terminal-only agent has no base CLI")
        // An empty list tells nothing.
        XCTAssertTrue(AgentsTableModel(input(agents, orca: [])).rows.allSatisfy { !$0.orcaMissing })

        // The row shows the mark and the text, and "Show in Orca" opens Orca on this Mac.
        let catalog = AgentCatalog(home: { .failure(.noHome) }, cache: nil)
        AgentDraft.current = nil
        var opened = 0
        let env = AgentsEnv(catalog: catalog, secrets: AgentSecrets(device: "mbp") { .failure(.noHome) }, places: AgentPlaces(this: "mbp"),
                            window: { nil }, orca: { opened += 1 })
        let section = AgentsSection(env: env, input: input(agents, orca: kinds))
        func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
        func buttons(_ v: NSView) -> [ActionButton] { ((v as? ActionButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
        let t = texts(section)
        XCTAssertTrue(t.contains("⚠ Orca on mbp does not list codex."), "\(t)")
        XCTAssertEqual(t.filter { $0.contains("does not list") }.count, 1, "one warning, for codex")
        let show = try XCTUnwrap(buttons(section).first { $0.title == "Show in Orca" })
        XCTAssertEqual(show.accessibilityLabel(), "Show in Orca: Orca on mbp does not list codex.")
        XCTAssertTrue(show.isEnabled, "the link takes the keyboard")
        show.onClick?()
        XCTAssertEqual(opened, 1)
        // Orca on another machine: the text shows, the link does not.
        let remote = AgentsSection(env: AgentsEnv(catalog: catalog, secrets: AgentSecrets(device: "mbp") { .failure(.noHome) }, places: AgentPlaces(this: "mbp"), window: { nil }),
                                   input: input(agents, orca: kinds))
        XCTAssertTrue(texts(remote).contains("⚠ Orca on mbp does not list codex."))
        XCTAssertFalse(buttons(remote).contains { $0.title == "Show in Orca" })
    }

    func testTestLine() {
        let ok = AgentTestResult(agent: "glm", machine: "mbp", ok: true, model: "GLM-5.3", ms: 840)
        XCTAssertEqual(AgentText.testLine(ok).text, "glm answered on mbp in 840 ms with GLM-5.3.")
        let bad = AgentTestResult(agent: "glm", machine: "mbp", ok: false, ms: 10, error: "401")
        XCTAssertEqual(AgentText.testLine(bad).text, "glm failed on mbp: 401.")
        XCTAssertFalse(AgentText.testLine(bad).ok)
    }
}
