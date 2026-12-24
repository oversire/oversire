import XCTest
import OverSireCore
import OverSireSync
import OverSireAI
import OverSireTestKit
@testable import OverSireApp

/// The machine and finding actions.
final class PeopleActionsTests: XCTestCase {
    // MARK: Machines

    func testOutwardMachineToolsAsk() {
        let a = TestAppData().actions
        XCTAssertEqual(a.spec("session.ask")?.kind, .outward)
        XCTAssertEqual(a.spec("order.start")?.kind, .outward)
        XCTAssertEqual(a.spec("session.read")?.kind, .read)
        XCTAssertEqual(a.spec("people.list")?.kind, .read)
    }

    // MARK: Findings

    func testFindingActionsKinds() async throws {
        let rig = try await EpicRig(items: 0, epics: [], tracking: false)
        let specs = Dictionary(uniqueKeysWithValues: FindingActions(link: ActionLink(rig.d), client: { nil }).specs.map { ($0.id, $0) })
        XCTAssertEqual(specs.keys.sorted(), FindingActions.ids.sorted())
        XCTAssertEqual(specs["finding.list"]?.kind, .read)
        XCTAssertEqual(specs["finding.get"]?.kind, .read)
        XCTAssertEqual(specs["finding.fix"]?.kind, .outward)
        XCTAssertEqual(specs["finding.ignore"]?.kind, .change)
    }

    func testFindingIgnoreNeedsReason() async throws {
        let rig = try await EpicRig(items: 0, epics: [], tracking: false)
        let spec = FindingActions(link: ActionLink(rig.d), client: { nil }).specs.first { $0.id == "finding.ignore" }!
        let r = await spec.perform!(ActionArgs(.object(["id": .string("f1"), "reason": .string("  ")]), caller: .cli(agent: "claude s1")))
        XCTAssertEqual(r, .notAllowed("Give the reason."))
        let days = await spec.perform!(ActionArgs(.object(["id": .string("f1"), "reason": .string("Known."), "days": .int(7)])))
        XCTAssertEqual(days, .notAllowed("`days` must be 30, or none for always."))
    }
}
