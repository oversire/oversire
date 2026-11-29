import AppKit
import OverSireAssistant
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class EpicShortIDActionTests: XCTestCase {
    private func args(_ o: [String: JSONValue]) -> ActionArgs { ActionArgs(.object(o)) }

    /// A snapshot in memory with the given epics (id, title). The project store holds it with no tracker.
    private func seed(_ d: TestAppData, _ identifier: String, _ epics: [(String, String)]) {
        let ref = ProjectRef(workspace: "w", id: identifier.lowercased())
        let list = epics.map { Epic(id: EpicID(rawValue: $0.0), title: $0.1, state: .active, url: "https://t/\($0.0)", project: ref) }
        d.projectStore.seed(ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: identifier, title: identifier, url: "", closed: false),
                                            statusOptions: [], items: [], fetchedAt: Date(), epics: list))
    }

    private let desk = "4dc93800-c1e5-4c38-9cb2-49b367bec97f"
    private let docs = "7a1f0c52-3d84-4e0b-9a67-5e2d1a212937"

    func testEpicShowByShortIDWithoutProject() async throws {
        let d = TestAppData()
        d.caps = [.epics]
        seed(d, "ENG", [(desk, "Review desk"), (docs, "Vendor CLIs")])
        let r = await d.actions.run("epic.show", args(["epic": .string("bec97f")]))
        guard case .ok(_, let data?, _) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data["shortId"], .string("bec97f"))
        XCTAssertEqual(data["id"], .string(desk))
    }

    func testEpicLookupRefusesAmbiguousAcrossProjects() async throws {
        let d = TestAppData()
        d.caps = [.epics]
        seed(d, "ENG", [(desk, "Review desk")])
        seed(d, "OPS", [(docs, "Review desk")])
        let r = await d.actions.run("epic.show", args(["epic": .string("review desk")]))
        guard case .notAllowed(let why) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(why.contains("matches 2 epics"), why)
        XCTAssertTrue(why.contains("ENG bec97f Review desk") && why.contains("OPS 212937 Review desk"), why)
        let scoped = await d.actions.run("epic.show", args(["project": .string("OPS"), "epic": .string("review desk")]))
        guard case .ok(_, let data?, _) = scoped else { return XCTFail("\(scoped)") }
        XCTAssertEqual(data["project"], .string("OPS"))
    }

    func testEpicLookupMessages() async throws {
        let d = TestAppData()
        d.caps = [.epics]
        seed(d, "ENG", [(desk, "Review desk"), (docs, "Vendor CLIs")])
        let one = await d.actions.run("epic.show", args(["project": .string("ENG"), "epic": .string("Nope")]))
        XCTAssertEqual(one, .notAllowed("ENG has no epic Nope. It has: bec97f Review desk, 212937 Vendor CLIs."))
        let all = await d.actions.run("epic.show", args(["epic": .string("Nope")]))
        XCTAssertEqual(all, .notAllowed("No loaded project has an epic Nope."))
        let project = await d.actions.run("epic.show", args(["project": .string("XYZ"), "epic": .string("Nope")]))
        XCTAssertEqual(project, .notAllowed("OverSire has no loaded project XYZ."))
    }

    func testEpicListHasShortId() async throws {
        let rig = try await EpicRig()
        let r = await rig.d.actions.run("epic.list", args([:]))
        guard case .ok(_, let data?, _) = r, let rows = data.array else { return XCTFail("\(r)") }
        XCTAssertFalse(rows.isEmpty)
        for row in rows { XCTAssertNotNil(row["shortId"]?.string) }
    }

    func testEpicPlanNeedsProjectOrEpic() async throws {
        let rig = try await EpicRig()
        let r = await rig.d.actions.run("epic.plan", args([:]))
        XCTAssertEqual(r, .notAllowed("Give the project or an epic."))
        let byEpic = await rig.d.actions.run("epic.plan", args(["epic": .string(rig.epic.id.rawValue)]))
        guard case .ok(_, let data?, _) = byEpic else { return XCTFail("\(byEpic)") }
        XCTAssertNotNil(data["epics"]?.array?.first?["shortId"]?.string)
    }

    func testEpicCreateGivesShortId() async throws {
        let rig = try await EpicRig()
        let r = await rig.d.actions.run("epic.create", args(["project": .string("FAKE"), "title": .string("New epic")]))
        guard case .ok(_, let data?, _) = r else { return XCTFail("\(r)") }
        XCTAssertNotNil(data["id"]?.string)
        XCTAssertNotNil(data["shortId"]?.string)
    }

    func testEpicCloseWithoutProject() async throws {
        let rig = try await EpicRig()
        let r = await rig.d.actions.run("epic.close", args(["epic": .string("review desk")]))
        XCTAssertEqual(r, .ok(summary: "Epic Review desk is done."))
    }
}
