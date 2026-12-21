import OverSireAI
import OverSireAssistant
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

private extension ActionResult {
    var data: JSONValue? { if case .ok(_, let d, _) = self { return d }; return nil }
}

final class RunbookActionsTests: XCTestCase {
    private let summary = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "SLING"),
                                         identifier: "SLING", title: "Sling", url: "", closed: false)
    private var saved = ProjectsConfig()
    private var d: TestAppData!
    private var rt: FakeRuntime!
    private var book: RunbookBook!
    private var actions: RunbookActions!

    override func setUp() {
        saved = PROJECTS_CFG
        var cfg = ProjectsConfig()
        cfg.runtime.add("claude-max", cli: "claude")
        cfg.runtime.runbooks = cfg.runtime.oldRunbooks
        cfg.setOrcaRoot(summary, "/src/sling")
        PROJECTS_CFG = cfg
        d = TestAppData()
        let items = (1...2).map { n in
            Item(id: "i\(n)", key: "SLING-\(n)", title: "Item \(n)", url: "https://app.plane.so/ocral/browse/SLING-\(n)/", statusOptionId: "s1", fields: [:],
                 assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        d.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: [StatusOption(id: "s1", name: "Todo", color: "#000", group: "unstarted")],
                                            items: items, fetchedAt: Date()))
        let rt = FakeRuntime()
        self.rt = rt
        book = RunbookBook(runtime: { rt }, bus: d.bus)
        var a = RunbookActions(link: ActionLink(d))
        a.runtime = { rt }
        a.undo = RunbookUndo(bus: d.bus)
        a.book = book
        actions = a
    }

    override func tearDown() { PROJECTS_CFG = saved }

    private func call(_ id: String, _ args: [String: JSONValue] = [:], as caller: ActionCaller = .user) async -> ActionResult {
        guard let s = actions.specs.first(where: { $0.id == id }) else { XCTFail("no action \(id)"); return .failed("") }
        return await s.perform(ActionArgs(.object(args), caller: caller))
    }

    private func refused(_ r: ActionResult) -> String? { if case .notAllowed(let m) = r { return m }; return nil }

    private func expectRefused(_ id: String, _ args: [String: JSONValue], _ text: String, line: UInt = #line) async {
        let r = await call(id, args)
        XCTAssertEqual(refused(r), text, line: line)
    }

    private func expectSummary(_ id: String, _ text: String, line: UInt = #line) async { await expectSummary(id, [:], text, line: line) }
    private func expectRefused(_ id: String, _ text: String, line: UInt = #line) async { await expectRefused(id, [:], text, line: line) }

    private func expectSummary(_ id: String, _ args: [String: JSONValue], _ text: String, line: UInt = #line) async {
        let r = await call(id, args)
        XCTAssertEqual(r.summary, text, line: line)
    }
    private var ids: [String] { PROJECTS_CFG.runtime.runbooks.map(\.id) }
    private func steps(_ id: String) -> [String] { PROJECTS_CFG.runtime.runbook(id)?.steps.map(\.id) ?? [] }

    private let quick: JSONValue = .object(["name": .string("Quick fix"), "steps": .array([
        .object(["name": .string("Fix it"), "agent": .string("claude"), "prompt": .string("Fix {url}. End with {done}.")]),
    ])])

    // MARK: Runbooks

    func testListGetAndValidate() async throws {
        let list = await call("runbook.list")
        let full = try XCTUnwrap(list.data?.array?.first { $0["id"]?.string == "full" })
        XCTAssertEqual(full["defaultOf"], .array([.string("SLING")]), "Full is the default with no project setting")
        let get = await call("runbook.get", ["id": .string("small")])
        XCTAssertTrue(get.data?["agents"]?.array?.contains(.string("claude-max")) ?? false)
        XCTAssertNotNil(get.data?["steps"])
        await expectRefused("runbook.get", ["id": .string("gone")], "There is no runbook gone. The runbooks: full, small, plan-only.")

        let bad: JSONValue = .object(["name": .string("Bad"), "steps": .array([.object(["name": .string("Do"), "agent": .string("gone"), "prompt": .string("Hi {who}")])])])
        let v = await call("runbook.validate", ["runbook": bad])
        XCTAssertEqual(v.data?["valid"], .bool(false))
        XCTAssertEqual(v.data?["problems"]?.array?.compactMap { $0["text"]?.string },
                       ["Do: there is no agent gone. The step runs claude, the default.", "Do: the prompt has no {done}.", "Do: {who} is not a placeholder."])
        XCTAssertEqual(v.data?["problems"]?.array?.map { $0["level"]?.string }, ["warning", "error", "error"], "an unknown agent is a warning, the others are errors")
        let gone = v.data?["problems"]?.array?.first
        XCTAssertEqual([gone?["agent"]?.string, gone?["fallback"]?.string, gone?["step"]?.string], ["gone", "claude", "do"])
        XCTAssertEqual(gone?["fixes"]?.array?.compactMap(\.string), ["Use claude"], "a name far from each agent gets the default")
        XCTAssertEqual(v.summary, "▲ Do: there is no agent gone. The step runs claude, the default.\n! Do: the prompt has no {done}.\n! Do: {who} is not a placeholder.")
        await expectSummary("runbook.validate", ["id": .string("full")], "✓ Valid: Plan & Refine → Review Plan → Implement Plan Fixes → Implement → Review Implementation → Implement Fixes.")
    }

    func testCreateRefusesProblemsAndTakesIdsFromNames() async throws {
        let ok = await call("runbook.create", ["runbook": quick])
        XCTAssertEqual(ok.summary, "Quick fix is saved (id quick-fix).")
        XCTAssertEqual(steps("quick-fix"), ["fix-it"])
        await expectRefused("runbook.create", ["runbook": quick], "There is a runbook with the id quick-fix already. Use runbook.update.")

        let text = JSONValue.string(#"{"name":"No done","steps":[{"name":"A","agent":"claude","prompt":"x"}]}"#)
        let made = await call("runbook.create", ["runbook": text])
        let m = try XCTUnwrap(refused(made), "a runbook as JSON text decodes too")
        XCTAssertEqual(m, "No done has problems. Nothing is saved.\n! A: the prompt has no {done}.")
        XCTAssertNil(PROJECTS_CFG.runtime.runbook("no-done"))
    }

    func testUpdateWithAPatch() async throws {
        let add: JSONValue = .object(["op": .string("add"), "after": .string("implement"),
                                      "step": .object(["name": .string("Docs"), "agent": .string("claude"), "prompt": .string("Docs of {key}. {done}")])])
        var r = await call("runbook.update", ["id": .string("full"), "patch": .array([add])])
        XCTAssertNil(refused(r), r.summary)
        XCTAssertEqual(steps("full"), ["plan", "review-plan", "plan-fixes", "implement", "docs", "review", "fixes"])

        r = await call("runbook.update", ["id": .string("full"), "patch": .array([
            .object(["op": .string("move"), "step": .string("docs"), "after": .string("fixes")]),
            .object(["op": .string("set"), "step": .string("implement"), "pauseBefore": .bool(false), "agent": .string("claude-max")]),
            .string(#"{"op":"rename","name":"Full and docs"}"#),
        ])])
        XCTAssertEqual(r.summary, "Full and docs is saved: Plan & Refine → Review Plan → Implement Plan Fixes → Implement → Review Implementation → Implement Fixes → Docs.")
        let implement = try XCTUnwrap(PROJECTS_CFG.runtime.runbook("full")?.step("implement"))
        XCTAssertEqual(implement.agent, "claude-max")
        XCTAssertFalse(implement.pauses)

        r = await call("runbook.update", ["id": .string("full"), "patch": .array([.object(["op": .string("remove"), "step": .string("docs")])])])
        XCTAssertEqual(steps("full"), ["plan", "review-plan", "plan-fixes", "implement", "review", "fixes"])

        let removed = await call("runbook.update", ["id": .string("full"), "patch": .array([.object(["op": .string("remove"), "step": .string("fixes")])])])
        XCTAssertEqual(refused(removed), "Full and docs has problems. Nothing is saved.\n! Review Implementation: the fix step must be a step after the review.")
        XCTAssertEqual(steps("full").last, "fixes")
        await expectRefused("runbook.update", ["id": .string("full"), "patch": .array([.object(["op": .string("remove"), "step": .string("x")])])],
                       "Full and docs has no step x.")
    }

    func testUpdateWithTheFullRunbookKeepsTheId() async {
        let r = await call("runbook.update", ["id": .string("small"), "runbook": quick])
        XCTAssertNil(refused(r), r.summary)
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("small")?.name, "Quick fix")
        XCTAssertNil(PROJECTS_CFG.runtime.runbook("quick-fix"))
    }

    func testDeleteRefusesTheLastAndAnOpenRunAndClearsTheDefault() async throws {
        _ = await call("runbook.setDefault", ["project": .string("SLING"), "id": .string("small")])
        XCTAssertEqual(PROJECTS_CFG.runbook(for: "SLING")?.id, "small")
        _ = await call("runbook.start", ["key": .string("SLING-1")])
        await expectRefused("runbook.delete", ["id": .string("small")], "SLING-1 has an open run of Small. Stop the run first.")
        _ = await call("runbook.stop", ["key": .string("SLING-1")])
        let deleted = await call("runbook.delete", ["id": .string("small")])
        XCTAssertNil(refused(deleted))
        XCTAssertNil(PROJECTS_CFG.local("SLING").runbook)
        XCTAssertEqual(PROJECTS_CFG.runbook(for: "SLING")?.id, "full")
        _ = await call("runbook.delete", ["id": .string("plan-only")])
        await expectRefused("runbook.delete", ["id": .string("full")], "Full is the last runbook.")
    }

    func testUndoRevertsEachChange() async {
        let start = PROJECTS_CFG.runtime.runbooks
        _ = await call("runbook.create", ["runbook": quick])
        _ = await call("runbook.update", ["id": .string("full"), "patch": .array([.object(["op": .string("remove"), "step": .string("plan-fixes")]),
                                                                                  .object(["op": .string("set"), "step": .string("review-plan"), "review": .null])])])
        _ = await call("runbook.setDefault", ["project": .string("SLING"), "id": .string("small")])
        _ = await call("runbook.delete", ["id": .string("small")])
        XCTAssertEqual(ids, ["full", "plan-only", "quick-fix"])
        await expectSummary("runbook.undo", "Undid: Delete Small.")
        XCTAssertEqual(PROJECTS_CFG.local("SLING").runbook, "small", "the undo of a delete brings the default back")
        await expectSummary("runbook.undo", "Undid: Default of SLING.")
        XCTAssertNil(PROJECTS_CFG.local("SLING").runbook)
        await expectSummary("runbook.undo", "Undid: Change Full.")
        await expectSummary("runbook.undo", "Undid: New Quick fix.")
        XCTAssertEqual(PROJECTS_CFG.runtime.runbooks, start)
        await expectRefused("runbook.undo", "There is no runbook change to undo.")
    }

    func testUndoKeepsTwentyChanges() {
        let undo = RunbookUndo(bus: d.bus)
        for n in 0..<25 { undo.change("Change \(n)") { $0.runtime.runbooks[0].name = "Full \(n)" } }
        var count = 0
        while undo.undo() != nil { count += 1 }
        XCTAssertEqual(count, RunbookUndo.limit)
        XCTAssertEqual(PROJECTS_CFG.runtime.runbooks[0].name, "Full 4")
    }

    // MARK: Fix and events (OVERSIRE-1080)

    /// Sets the agent of a step of a saved runbook, as a typo of the user does.
    private func setAgent(_ runbook: String, _ step: String, _ agent: String) {
        var c = PROJECTS_CFG
        guard let i = c.runtime.runbooks.firstIndex(where: { $0.id == runbook }), let j = c.runtime.runbooks[i].index(of: step) else { return XCTFail("no step \(step)") }
        c.runtime.runbooks[i].steps[j].agent = agent
        PROJECTS_CFG = c
    }

    private let useSonnet: JSONValue = .object([
        "step": .string("implement"), "text": .string("Implement: there is no agent clause-sonnet. The step runs claude, the default."),
        "level": .string("warning"), "agent": .string("clause-sonnet"), "fallback": .string("claude"), "fixes": .array([.string("Use claude-sonnet")]),
    ])

    func testFixUsesTheNearAgentAndUndoRevertsIt() async throws {
        PROJECTS_CFG.runtime.add("claude-sonnet", cli: "claude")
        setAgent("small", "implement", "clause-sonnet")
        let v = await call("runbook.validate", ["id": .string("small")])
        XCTAssertEqual(v.data?["valid"], .bool(true), "the warning does not refuse the start")
        XCTAssertEqual(v.data?["problems"]?.array, [useSonnet])
        XCTAssertEqual(v.summary, "▲ Implement: there is no agent clause-sonnet. The step runs claude, the default.")

        let fixed = await call("runbook.fix", ["id": .string("small"), "step": .string("implement")])
        XCTAssertEqual(fixed.summary, "Small fixed: Use claude-sonnet.")
        XCTAssertEqual(fixed.data, .object(["fixed": .array([.string("Use claude-sonnet")]), "problems": .array([])]))
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("small")?.step("implement")?.agent, "claude-sonnet")
        XCTAssertEqual(actions.undo.last, "Fix Small")
        await expectSummary("runbook.undo", "Undid: Fix Small.")
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("small")?.step("implement")?.agent, "clause-sonnet")

        await expectRefused("runbook.fix", ["id": .string("small")], "Give a step or all.")
        await expectRefused("runbook.fix", ["id": .string("small"), "step": .string("implement"), "all": .bool(true)], "Give a step or all.")
        await expectRefused("runbook.fix", ["id": .string("small"), "step": .string("review")], "review has no problem with a fix.")
        await expectRefused("runbook.fix", ["id": .string("small"), "step": .string("nope")], "Small has no step nope.")
        await expectRefused("runbook.fix", ["id": .string("small"), "step": .string("implement"), "pick": .int(1)],
                            "implement has no fix 1. The fixes: Use claude-sonnet.")
        await expectRefused("runbook.fix", ["id": .string("gone"), "all": .bool(true)], "There is no runbook gone. The runbooks: full, small, plan-only.")
        await expectRefused("runbook.fix", ["id": .string("full"), "all": .bool(true)], "Full has no problem with a fix.")
    }

    func testFixAllMakesClaudeMax() async throws {
        PROJECTS_CFG.runtime.remove("claude-max")
        let planOnly = try XCTUnwrap(PROJECTS_CFG.runtime.runbook("plan-only"))
        let strong: [JSONValue] = [.string("Make claude-max (opus · max)"), .string("Use claude")]
        let before = await call("runbook.validate", ["id": .string("plan-only")])
        XCTAssertEqual(before.data?["valid"], .bool(true), "the strong agent that does not exist is a warning")
        let fixes: [[JSONValue]] = (before.data?["problems"]?.array ?? []).map { $0["fixes"]?.array ?? [] }
        XCTAssertEqual(fixes, [strong, strong])
        let seen = Seen()
        await MainActor.run { d.agentCatalog.record = { k, _, _, _ in seen.kinds.append(k) } }

        let fixed = await call("runbook.fix", ["id": .string("plan-only"), "all": .bool(true)])
        XCTAssertEqual(fixed.summary, "Plan only fixed: Make claude-max (opus · max).")
        XCTAssertEqual(fixed.data?["fixed"]?.array?.compactMap(\.string), ["Make claude-max (opus · max)"], "one strong agent for the two problems")
        XCTAssertEqual(fixed.data?["problems"], .array([]))
        XCTAssertEqual(PROJECTS_CFG.runtime.profile("claude-max"), AgentProfile(cli: "claude", model: "opus", effort: "max"), "the agent exists on this Mac now")
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("plan-only")?.steps.map(\.agent), planOnly.steps.map(\.agent), "the steps keep claude-max")
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("plan-only")?.validate(agents: PROJECTS_CFG.runtime.runbookAgents), [], "no problem is left")
        XCTAssertEqual(seen.kinds, [.agentChanged], "the agent.changed row comes from the catalog, as for agent.save")
        XCTAssertNil(actions.undo.last, "no step changed: there is nothing to undo")

        // The second fix of a problem of the strong agent is the default agent.
        PROJECTS_CFG.runtime.remove("claude-max")
        let useDefault = await call("runbook.fix", ["id": .string("plan-only"), "step": .string("plan"), "pick": .int(1)])
        XCTAssertEqual(useDefault.summary, "Plan only fixed: Use claude.\n▲ Implement Plan Fixes: there is no agent claude-max. The step runs claude, the default.")
        XCTAssertEqual(useDefault.data?["problems"]?.array?.compactMap { $0["step"]?.string }, ["plan-fixes"], "the other step keeps its warning")
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("plan-only")?.step("plan")?.agent, "claude")
    }

    func testCreateSavesARunbookWithOnlyWarnings() async throws {
        let typo: JSONValue = .object(["name": .string("Typo"), "steps": .array([
            .object(["name": .string("Do"), "agent": .string("clause"), "prompt": .string("Do {url}. End with {done}.")]),
        ])])
        let made = await call("runbook.create", ["runbook": typo])
        XCTAssertEqual(made.summary, "Typo is saved (id typo).\n▲ Do: there is no agent clause. The step runs claude, the default.")
        XCTAssertEqual(steps("typo"), ["do"])
        let changed = await call("runbook.update", ["id": .string("typo"), "patch": .array([.object(["op": .string("set"), "step": .string("do"), "agent": .string("nobody")])])])
        XCTAssertEqual(changed.summary, "Typo is saved: Do.\n▲ Do: there is no agent nobody. The step runs claude, the default.")
        let bad = await call("runbook.update", ["id": .string("typo"), "patch": .array([.object(["op": .string("set"), "step": .string("do"), "prompt": .string("No marker.")])])])
        XCTAssertEqual(refused(bad), "Typo has problems. Nothing is saved.\n! Do: the prompt has no {done}.", "an error still refuses the save")
        let fixed = await call("runbook.fix", ["id": .string("typo"), "step": .string("do")])
        XCTAssertEqual(fixed.summary, "Typo fixed: Use claude.")
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("typo")?.step("do")?.agent, "claude")
    }

    private final class Seen { var kinds: [Event.Kind] = [] }

    /// The fake desk of EventDeskTests.desk(_:clock:): the rows go to the outlet, not to a daemon.
    private func fakeDesk() async -> (EventDesk, EventDeskTests.Outlet) {
        await MainActor.run {
            let outlet = EventDeskTests.Outlet()
            let desk = EventDesk(outlet: outlet)
            desk.machine = { "mba" }
            desk.email = { "fritz@example.com" }
            desk.now = Date.init
            actions.undo = RunbookUndo(bus: d.bus, events: { desk })
            return (desk, outlet)
        }
    }

    func testEachRunbookChangeWritesAnEvent() async throws {
        PROJECTS_CFG.runtime.add("claude-sonnet", cli: "claude")
        let (desk, outlet) = await fakeDesk()
        _ = await call("runbook.create", ["runbook": quick])
        _ = await call("runbook.update", ["id": .string("quick-fix"), "patch": .array([.object(["op": .string("set"), "step": .string("fix-it"), "agent": .string("claude-sonet")])])])
        let fixed = await call("runbook.fix", ["id": .string("quick-fix"), "step": .string("fix-it")], as: .cli(agent: "claude s1"))
        XCTAssertEqual(fixed.summary, "Quick fix fixed: Use claude-sonnet.")
        await expectSummary("runbook.undo", "Undid: Fix Quick fix.")
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.map(\.kind), [.runbookChanged, .runbookChanged, .runbookChanged, .runbookChanged])
        XCTAssertEqual(rows.map { $0.payload?["action"]?.string }, ["created", "saved", "fixed", "undone"])
        XCTAssertEqual(rows.map { $0.payload?["runbook"]?.string }, ["quick-fix", "quick-fix", "quick-fix", "quick-fix"])
        XCTAssertEqual(rows.map { $0.payload?["fields"]?.array?.compactMap(\.string) }, [nil, ["steps"], ["steps"], ["steps"]])
        XCTAssertEqual(rows.map(\.summary), ["Runbook quick-fix created", "Runbook quick-fix saved: steps",
                                             "Runbook quick-fix fixed: Use claude-sonnet (steps)", "Runbook quick-fix undone: steps"])
        XCTAssertEqual(rows.map(\.actorType), [.human, .human, .agent, .human], "an agent that runs the command is the actor")
        XCTAssertEqual(rows[2].actor, "claude s1")
        XCTAssertEqual(rows[2].payload?["fix"]?.string, "Use claude-sonnet")
        XCTAssertEqual(rows.map { $0.payload?.keys.sorted() },
                       [["action", "runbook"], ["action", "fields", "runbook"], ["action", "fields", "fix", "runbook"], ["action", "fields", "runbook"]])
        XCTAssertEqual(Set(rows.map(\.id)).count, 4, "each row has its own id")
    }

    func testADefaultChangeWritesNoRunbookRow() async throws {
        let (desk, outlet) = await fakeDesk()
        _ = await call("runbook.setDefault", ["project": .string("SLING"), "id": .string("small")])
        await expectSummary("runbook.undo", "Undid: Default of SLING.")
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertTrue(rows.isEmpty, "the project defaults write project.settings_changed (OVERSIRE-1079), not runbook.changed")
    }

    // OVERSIRE-1079
    private func projectActions() -> ProjectActions { ProjectActions(link: ActionLink(d), undo: actions.undo) }

    func testUndoRestoresTheFourValues() async {
        let p = projectActions()
        let set = { (args: [String: JSONValue]) async -> ActionResult in
            var a = args
            a["project"] = .string("SLING")
            return await p.specs.first { $0.id == "project.setRunbooks" }!.perform(ActionArgs(.object(a)))
        }
        let none = ProjectRunbookDefaults()
        XCTAssertEqual(ProjectRunbookDefaults(PROJECTS_CFG.local("SLING")), none)
        _ = await call("runbook.setDefault", ["project": .string("SLING"), "id": .string("small")])
        _ = await set(["ship": .string("full"), "noSpec": .string("hold")])
        XCTAssertEqual(PROJECTS_CFG.runbook(for: "SLING")?.id, "full")
        XCTAssertEqual(PROJECTS_CFG.local("SLING").noSpec, .hold)
        _ = await set(["plan": .string("plan-only"), "agent": .string("codex")])
        XCTAssertEqual(PROJECTS_CFG.local("SLING").planRunbook, "plan-only")
        XCTAssertEqual(PROJECTS_CFG.local("SLING").agent, "codex")
        await expectSummary("runbook.undo", "Undid: Runbooks of SLING.")
        XCTAssertEqual(ProjectRunbookDefaults(PROJECTS_CFG.local("SLING")), ProjectRunbookDefaults(ship: "full", noSpec: .hold))
        await expectSummary("runbook.undo", "Undid: Runbooks of SLING.")
        XCTAssertEqual(ProjectRunbookDefaults(PROJECTS_CFG.local("SLING")), ProjectRunbookDefaults(ship: "small"), "the default of setDefault is back")
        await expectSummary("runbook.undo", "Undid: Default of SLING.")
        XCTAssertEqual(ProjectRunbookDefaults(PROJECTS_CFG.local("SLING")), none, "each of the four values is back to the default")
    }

    func testSetDefaultWritesASettingsEvent() async {
        let outlet = EpicRig.Outlet()
        let desk = EventDesk(outlet: outlet)
        d.projectStore.events = desk
        _ = await call("runbook.setDefault", ["project": .string("SLING"), "id": .string("small")])
        _ = await call("runbook.setDefault", ["project": .string("SLING"), "id": .string("small")])
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.map(\.kind), [.projectSettingsChanged], "a second call with the same runbook changes nothing")
        XCTAssertEqual(rows.first?.payload?["fields"], .array([.string("shipRunbook")]))
        XCTAssertEqual(rows.first?.payload?["project"], .string("SLING"))
        XCTAssertEqual(rows.first?.project, "sling")
        XCTAssertEqual(rows.first?.summary, "Settings of SLING changed: shipRunbook")
        XCTAssertEqual(rows.first?.actorType, .human)
    }

    func testDeleteClearsPlanAndShip() async {
        PROJECTS_CFG.runtime.runbooks = PROJECTS_CFG.runtime.defaultRunbooks
        let p = projectActions()
        let set = await p.specs.first { $0.id == "project.setRunbooks" }!.perform(ActionArgs(.object([
            "project": .string("SLING"), "plan": .string("fix"), "ship": .string("fix"),
        ])))
        guard case .ok = set else { return XCTFail("\(set)") }
        XCTAssertEqual(PROJECTS_CFG.runbook(for: "SLING", use: .plan)?.id, "fix")
        XCTAssertEqual(PROJECTS_CFG.runbook(for: "SLING")?.id, "fix")
        var other = ProjectLocalSettings()
        other.planRunbook = "plan"
        other.runbook = "fix"
        PROJECTS_CFG.settings["OTHER"] = other
        let deleted = await call("runbook.delete", ["id": .string("fix")])
        XCTAssertNil(refused(deleted), deleted.summary)
        XCTAssertNil(PROJECTS_CFG.local("SLING").planRunbook)
        XCTAssertNil(PROJECTS_CFG.local("SLING").runbook)
        XCTAssertEqual(PROJECTS_CFG.runbook(for: "SLING", use: .plan)?.id, "plan", "Plan with goes back to the default")
        XCTAssertEqual(PROJECTS_CFG.runbook(for: "SLING")?.id, "ship", "Ship with goes back to the default")
        XCTAssertEqual(PROJECTS_CFG.local("OTHER").planRunbook, "plan", "a project that uses the runbook for Ship only keeps its Plan runbook")
        XCTAssertNil(PROJECTS_CFG.local("OTHER").runbook)
    }

    // MARK: Runs

    func testStartAndDriveARun() async throws {
        let started = await call("runbook.start", ["key": .string("SLING-1"), "id": .string("small")])
        XCTAssertEqual(started.data?["state"], .string("running"), started.summary)
        XCTAssertEqual(started.data?["runbook"], .string("Small"))
        await expectRefused("runbook.start", ["key": .string("SLING-1")], "SLING-1 has an open run of Small. Stop it first.")
        await expectRefused("runbook.start", ["key": .string("SLING-2"), "at": .string("nope")], "Full has no step nope.")
        await expectRefused("runbook.start", ["key": .string("SLING-9")], "OverSire has no loaded item SLING-9.")

        let paused = await call("runbook.pause", ["key": .string("SLING-1")])
        XCTAssertEqual(paused.data?["state"], .string("paused"))
        XCTAssertEqual(book.run(for: "SLING-1")?.state, .paused, "the reply goes into the book")
        let resumed = await call("runbook.resume", ["key": .string("SLING-1")])
        XCTAssertEqual(resumed.data?["state"], .string("running"))

        let first = try XCTUnwrap(PROJECTS_CFG.runtime.runbook("small")?.steps.first)
        await expectRefused("runbook.markDone", ["key": .string("SLING-1"), "verdict": .string("pass")], "Only a review ends with pass or gaps.")
        let done = await call("runbook.markDone", ["key": .string("SLING-1"), "note": .string("In.")])
        let step = try XCTUnwrap(done.data?["steps"]?.array?.first { $0["id"]?.string == first.id })
        XCTAssertEqual(step["state"], .string("done"))
        XCTAssertEqual(step["note"], .string("In."))
        XCTAssertNil(step["prompt"], "the status has no prompts")

        let status = await call("runbook.status", ["key": .string("SLING-1")])
        XCTAssertEqual(status.data?["current"], done.data?["current"])
        let stopped = await call("runbook.stop", ["key": .string("SLING-1")])
        XCTAssertEqual(stopped.data?["state"], .string("stopped"))
        await expectRefused("runbook.pause", ["key": .string("SLING-1")], "SLING-1 has no open runbook run.")
    }

    func testTheRunActionsNeedRunbooks() {
        let run = Set(["runbook.start", "runbook.status", "runbook.approve", "runbook.pause", "runbook.resume", "runbook.stop",
                       "runbook.retry", "runbook.skip", "runbook.markDone"])
        for s in actions.specs { XCTAssertEqual(s.capability, run.contains(s.id) ? .runbooks : nil, s.id) }
        let kinds = Dictionary(uniqueKeysWithValues: actions.specs.map { ($0.id, $0.kind) })
        XCTAssertEqual(kinds.filter { $0.value == .outward }.keys.sorted(), ["runbook.delete", "runbook.start", "runbook.stop"])
        XCTAssertFalse(kinds.values.contains(.settings), "the assistant does not see settings actions")
    }

    func testTheItemPaletteHasTheRunActions() {
        d.caps = [.runbooks]
        let ids = d.actions.palette(.item("SLING-1", .runbook), data: d).map(\.0.id)
        XCTAssertTrue(ids.contains("runbook.start"))
        XCTAssertTrue(ids.contains("runbook.approve"))
        XCTAssertFalse(ids.contains("runbook.status"), "a read is not a palette entry")
    }

    // MARK: Assistant

    func testTheAssistantChangesARunbook() async throws {
        let e = FakeChatEngine()
        e.reply(.toolCall(ToolCall(id: "c1", tool: "runbook_update", args: .object([
            "id": .string("full"), "patch": .array([.object(["op": .string("set"), "step": .string("implement"), "pauseBefore": .bool(false)])]),
        ]))))
        e.reply(.textDelta("Implement does not pause now."))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("runbook-assistant-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let loop = AssistantLoop(router: ChatRouter(engines: [e]), catalog: ActionList(actions.specs), policy: RuleConfirmPolicy { AssistantPermissions() },
                                 store: ThreadStore(store: MemoryStore(), blobDir: dir), system: { _, _ in "system" },
                                 redactor: { Redactor(secrets: []) }, log: { _ in }, turnLog: { _ in })
        var seen: [DataChange] = []
        let watch = d.bus.observe { seen.append($0) }
        let t = AssistantThread(id: "t-1", title: ThreadStore.newTitle, createdAt: Date(timeIntervalSince1970: 0), engine: "fake-chat")
        var events: [ChatEvent] = []
        for await ev in await loop.send([.text("Do not pause before Implement in Full.")], in: t) {
            events.append(ev)
            if case .approvalNeeded(let c, _) = ev { await loop.answer(c.id, .approve) }
        }
        XCTAssertEqual(events.last, .end(.done))
        XCTAssertEqual(PROJECTS_CFG.runtime.runbook("full")?.step("implement")?.pauses, false)
        await MainActor.run { d.clock.advance(1) }
        XCTAssertTrue(seen.contains { $0.domains.contains(.config) }, "the pages get the config change")
        watch.cancel()
    }
}
