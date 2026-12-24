import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The item actions that the `oversire` CLI runs through app calls.
final class ItemCliActionsTests: XCTestCase {
    let agent = EventActor(type: .agent, name: "codex s1")

    func run(_ rig: EpicRig, _ id: String, _ args: [String: JSONValue], agent: String? = "codex s1") async -> ActionResult {
        await rig.d.actions.run(id, ActionArgs(.object(args), caller: .cli(agent: agent)))
    }

    func assertNotAllowed(_ r: ActionResult, _ tail: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .notAllowed(let m) = r else { return XCTFail("not a refusal: \(r)", file: file, line: line) }
        XCTAssertTrue(m.hasSuffix(tail) || m.contains(tail), m, file: file, line: line)
    }

    // MARK: Options

    func testOptionsCallsDoneWithoutProject() async throws {
        let rig = try await EpicRig()
        let options: ItemOptions = await withCheckedContinuation { c in
            DispatchQueue.main.async { rig.d.projectStore.options(projectKey: "nope") { c.resume(returning: $0) } }
        }
        XCTAssertTrue(options.labels.isEmpty)
        XCTAssertTrue(options.members.isEmpty)
    }
}
