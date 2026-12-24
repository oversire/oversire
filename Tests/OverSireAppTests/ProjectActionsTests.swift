import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class ProjectActionsTests: XCTestCase {
    private func call(_ rig: EpicRig, _ id: String, _ args: [String: JSONValue]) async -> ActionResult {
        let spec = ProjectActions(link: ActionLink(rig.d)).specs.first { $0.id == id }!
        return await spec.perform!(ActionArgs(.object(args)))
    }

    func testSetNorthStarSavesAndRecords() async throws {
        let rig = try await EpicRig()
        let text = "One quiet place that shows where all my work stands."
        let r = await call(rig, "project.setNorthStar", ["project": .string("FAKE"), "text": .string(text)])
        guard case .ok = r else { return XCTFail("\(r)") }
        let ref = try await rig.summary.ref
        let saved = await MainActor.run { rig.d.memory.vision(of: ref)?.text }
        XCTAssertEqual(saved, text)
        let rows = await rig.rows(count: 1).filter { $0.kind == .projectNorthStarSet }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.actorType, .human)
        XCTAssertEqual(rows.first?.payload?["length"], .int(text.count))
        XCTAssertEqual(rows.first?.project, "fake")

        let read = await call(rig, "project.northStar", ["project": .string("FAKE")])
        XCTAssertEqual(read, .ok(summary: text, data: .object(["text": .string(text)])))
    }

    func testSetNorthStarTooLong() async throws {
        let rig = try await EpicRig()
        let r = await call(rig, "project.setNorthStar", ["project": .string("FAKE"), "text": .string(String(repeating: "a", count: 501))])
        guard case .failed = r else { return XCTFail("\(r)") }
        let empty = await call(rig, "project.setNorthStar", ["project": .string("FAKE"), "text": .string("  ")])
        guard case .notAllowed = empty else { return XCTFail("\(empty)") }
        let unknown = await call(rig, "project.setNorthStar", ["project": .string("NOPE"), "text": .string("x")])
        guard case .notAllowed = unknown else { return XCTFail("\(unknown)") }
    }

    // OVERSIRE-535
    private func update(_ rig: EpicRig, _ patch: ProjectSettingsPatch) async throws -> ActionResult {
        let spec = ProjectActions(link: ActionLink(rig.d)).specs.first { $0.id == "project.updateSettings" }!
        let args: [String: JSONValue] = ["project": .string("FAKE"), "patch": try MirrorCodec.body(patch)]
        return await spec.perform!(ActionArgs(.object(args), caller: .member(machine: "mba", name: "Fritz")))
    }

    func testUpdateSettingsWritesTheEvent() async throws {
        let rig = try await EpicRig()
        let r = try await update(rig, ProjectSettingsPatch(features: [.intake: false]))
        guard case .ok = r else { return XCTFail("\(r)") }
        XCTAssertEqual(rig.fake.patches.count, 1)
        XCTAssertEqual(rig.fake.patches.first?.features, [.intake: false])
        let rows = await rig.rows(count: 1).filter { $0.kind == .projectSettingsChanged }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.via, "app@mba")
        XCTAssertEqual(rows.first?.payload?["fields"], .array([.string("features")]))
        XCTAssertEqual(rows.first?.project, "fake")
    }

    func testUpdateSettingsRefusesAFieldThatIsNotEditable() async throws {
        let rig = try await EpicRig()
        rig.fake.editableSettings = [.name]
        let r = try await update(rig, ProjectSettingsPatch(visibility: .public))
        guard case .notAllowed = r else { return XCTFail("\(r)") }
        let empty = try await update(rig, ProjectSettingsPatch())
        XCTAssertEqual(empty, .notAllowed("Give a change."))
        XCTAssertEqual(rig.fake.patches.count, 0, "no tracker call")
        let rows = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }
        XCTAssertTrue(rows.isEmpty)
    }

    // OVERSIRE-1079
    private func runbooks(_ rig: EpicRig, _ id: String, _ args: [String: JSONValue]) async -> ActionResult {
        let spec = ProjectActions(link: ActionLink(rig.d), undo: RunbookUndo(bus: rig.d.bus)).specs.first { $0.id == id }!
        return await spec.perform!(ActionArgs(.object(args), caller: .cli(agent: "codex s1")))
    }

    func testProjectRunbooksReadAndSet() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        PROJECTS_CFG.runtime.runbooks.append(Runbook(id: "mine", name: "Mine", steps: []))
        let rig = try await EpicRig()
        let defaults = JSONValue.object(["project": .string("FAKE"), "plan": .string("plan"), "ship": .string("ship"), "noSpec": .string("plan")])
        let line = "FAKE plans with Plan and ships with Ship. An item with no spec: plan it first."
        let before = await runbooks(rig, "project.runbooks", ["project": .string("FAKE")])
        XCTAssertEqual(before, .ok(summary: line, data: defaults))

        let set = await runbooks(rig, "project.setRunbooks", ["project": .string("fake"), "plan": .string("mine"), "noSpec": .string("hold")])
        guard case .ok(let summary, let data) = set else { return XCTFail("\(set)") }
        XCTAssertEqual(summary, "FAKE plans with Mine and ships with Ship. An item with no spec: hold it.")
        XCTAssertEqual(data, .object(["project": .string("FAKE"), "plan": .string("mine"), "ship": .string("ship"), "noSpec": .string("hold")]))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").planRunbook, "mine", "only the given values change")
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").noSpec, .hold)
        XCTAssertNil(PROJECTS_CFG.local("FAKE").runbook)
        XCTAssertNil(PROJECTS_CFG.local("FAKE").agent)
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.payload?["fields"], .array([.string("planRunbook"), .string("noSpec")]))
        XCTAssertEqual(row?.payload?["project"], .string("FAKE"))
        XCTAssertEqual(row?.project, "fake")
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])

        // The read gives the same values back. With dirs, the folder of the caller picks the project.
        let read = await runbooks(rig, "project.runbooks", ["project": .string("FAKE")])
        XCTAssertEqual(read, .ok(summary: summary, data: data))
        let folder = await runbooks(rig, "project.runbooks", ["dirs": .array([.string("/nowhere")])])
        XCTAssertEqual(folder, .failed("No project matches /nowhere. Pass --project."))

        // "" is the default: a value that is the default already makes no field. The agent makes one.
        let cleared = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "ship": .string(""), "agent": .string("codex")])
        guard case .ok(_, let data2) = cleared else { return XCTFail("\(cleared)") }
        XCTAssertEqual(data2, .object(["project": .string("FAKE"), "plan": .string("mine"), "ship": .string("ship"), "noSpec": .string("hold"), "agent": .string("codex")]))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").agent, "codex")
        let same = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "agent": .string("codex"), "ship": .string("")])
        XCTAssertEqual(same, .ok(summary: "FAKE plans with Mine and ships with Ship. An item with no spec: hold it.", data: data2))
        await rig.d.projectStore.events.settled()
        let rows = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }
        XCTAssertEqual(rows.count, 2, "no change, no row")
        XCTAssertEqual(rows.last?.payload?["fields"], .array([.string("agent")]))

        // A removed custom Plan runbook falls back to Plan. With Plan gone too, the line and the data say that there is none.
        PROJECTS_CFG.runtime.runbooks.removeAll { $0.id == "mine" }
        let fallback = await runbooks(rig, "project.runbooks", ["project": .string("FAKE")])
        XCTAssertEqual(fallback, .ok(summary: "FAKE plans with Plan and ships with Ship. An item with no spec: hold it.",
                                     data: .object(["project": .string("FAKE"), "plan": .string("plan"), "ship": .string("ship"), "noSpec": .string("hold"), "agent": .string("codex")])))
        PROJECTS_CFG.runtime.runbooks.removeAll { $0.id == "plan" }
        let gone = await runbooks(rig, "project.runbooks", ["project": .string("FAKE")])
        XCTAssertEqual(gone, .ok(summary: "FAKE plans with no runbook and ships with Ship. An item with no spec: hold it.",
                                 data: .object(["project": .string("FAKE"), "ship": .string("ship"), "noSpec": .string("hold"), "agent": .string("codex")])))
    }

    func testSetRunbooksRefusesAnUnknownRunbookAndAgent() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let before = PROJECTS_CFG.local("FAKE")
        let plan = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "plan": .string("nope"), "ship": .string("ship")])
        XCTAssertEqual(plan, RunbookActions.unknown("nope"))
        let ship = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "ship": .string("NOPE")])
        guard case .notAllowed(let m) = ship, m.hasPrefix("There is no runbook NOPE. The runbooks: plan, ship, fix.") else { return XCTFail("\(ship)") }
        let agent = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "agent": .string("clause"), "noSpec": .string("hold")])
        XCTAssertEqual(agent, .notAllowed("There is no agent clause. The agents: \(PROJECTS_CFG.runtime.startAgents.joined(separator: ", "))."))
        let rule = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "noSpec": .string("later")])
        XCTAssertEqual(rule, .failed("noSpec is plan or hold."))
        let none = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE")])
        XCTAssertEqual(none, .notAllowed("Give a change."))
        let miss = await runbooks(rig, "project.setRunbooks", ["project": .string("NOPE"), "plan": .string("plan")])
        XCTAssertEqual(miss, .notAllowed("OverSire has no loaded project NOPE."))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE"), before, "nothing changes")
        await rig.d.projectStore.events.settled()
        let rows = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }
        XCTAssertTrue(rows.isEmpty)
    }
}
