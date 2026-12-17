import OverSireAssistant
import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The project.artifacts and project.setArtifacts actions (OVERSIRE-700).
@MainActor
final class ProjectArtifactsActionTests: XCTestCase {
    private var saved: ProjectsConfig!

    override func setUp() async throws { saved = PROJECTS_CFG }
    override func tearDown() async throws { PROJECTS_CFG = saved }

    private func call(_ rig: EpicRig, _ id: String, _ args: [String: JSONValue], caller: ActionCaller = .user) async -> ActionResult {
        let spec = ProjectActions(link: ActionLink(rig.d)).specs.first { $0.id == id }!
        return await spec.perform(ActionArgs(.object(args), caller: caller))
    }

    private let btd = AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)

    func testSetArtifactsRefusesABadTarget() async throws {
        let rig = try await EpicRig()
        for bad in ["claude", "claude:", "claude:BTD", "cloud", "", "login"] {
            let r = await call(rig, "project.setArtifacts", ["project": .string("FAKE"), "to": .string(bad)])
            XCTAssertEqual(r, .failed("to is mac, claude:<name>, trebi or none."), bad)
        }
        XCTAssertNil(PROJECTS_CFG.local("FAKE").artifacts)
        let none = await call(rig, "project.setArtifacts", ["project": .string("FAKE"), "to": .string("none")])
        guard case .ok = none else { return XCTFail("\(none)") }
        let missing = await call(rig, "project.setArtifacts", ["project": .string("NOPE"), "to": .string("mac")])
        guard case .notAllowed = missing else { return XCTFail("\(missing)") }
    }

    func testSetArtifactsSavesLabelsAndWritesTheRow() async throws {
        let rig = try await EpicRig()
        let r = await call(rig, "project.setArtifacts", ["project": .string("FAKE"), "to": .string("claude:btd")], caller: .cli(agent: "codex s1"))
        guard case .ok(let summary, let data, _) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").artifacts, "claude:btd")
        XCTAssertEqual(PROJECTS_CFG.claudeAccount(of: "FAKE-12"), "btd")
        XCTAssertEqual(data?["target"], .string("claude:btd"))
        XCTAssertEqual(data?["label"], .string("Claude · Btd (no account)"), "home has no account of that id")
        XCTAssertEqual(summary, "New artifacts of FAKE go to Claude · Btd (no account). Run oversire artifact move --project FAKE --to claude:btd to move the old ones.")
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row?.project, "fake")
        XCTAssertEqual(row?.payload?["project"], .string("FAKE"))
        XCTAssertEqual(row?.payload?["fields"], .array([.string("artifacts")]))
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])

        // With the defined account of home, the label is the label of the account.
        rig.d.agentCatalog.accounts.set([btd])
        let claude = await call(rig, "project.setArtifacts", ["project": .string("FAKE"), "to": .string("claude:btd")])
        XCTAssertEqual(claude, .ok(summary: "New artifacts of FAKE go to Claude · BTD. Run oversire artifact move --project FAKE --to claude:btd to move the old ones.",
                                   data: .object(["project": .string("FAKE"), "target": .string("claude:btd"), "label": .string("Claude · BTD")])))
        let again = await call(rig, "project.setArtifacts", ["project": .string("FAKE"), "to": .string("trebi")])
        guard case .ok(_, let data2, _) = again else { return XCTFail("\(again)") }
        XCTAssertEqual(data2?["label"], .string("Trebi"))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").artifacts, "trebi")

        let read = await call(rig, "project.artifacts", ["project": .string("FAKE")])
        XCTAssertEqual(read, .ok(summary: "New artifacts of FAKE go to Trebi.",
                                 data: .object(["project": .string("FAKE"), "target": .string("trebi"), "label": .string("Trebi")])))
    }

    func testNoneClearsTheTarget() async throws {
        var cfg = ProjectsConfig()
        cfg.setLocal("FAKE", { var l = cfg.local("FAKE"); l.artifacts = "claude:btd"; return l }())
        PROJECTS_CFG = cfg
        let rig = try await EpicRig()
        let r = await call(rig, "project.setArtifacts", ["project": .string("FAKE"), "to": .string("none")])
        XCTAssertEqual(r, .ok(summary: "New artifacts of FAKE go to This Mac.",
                              data: .object(["project": .string("FAKE"), "target": .null, "label": .string("This Mac")])))
        XCTAssertNil(PROJECTS_CFG.local("FAKE").artifacts)
        let read = await call(rig, "project.artifacts", ["project": .string("FAKE")])
        XCTAssertEqual(read, .ok(summary: "New artifacts of FAKE go to This Mac.",
                                 data: .object(["project": .string("FAKE"), "target": .null, "label": .string("This Mac")])))
        let miss = await call(rig, "project.artifacts", ["project": .string("NOPE")])
        guard case .notAllowed = miss else { return XCTFail("\(miss)") }
    }
}
