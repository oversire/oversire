import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

extension FakeTracker: MemberListing {
    public func memberNames() async -> [String: String] { ["me": "Me Fake", "bob": "Bob Stone"] }
}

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

    // MARK: Search

    func testSearchAllProject() async throws {
        let rig = try await EpicRig()
        let all = await run(rig, "search.all", ["query": .string("Item"), "project": .string("FAKE")])
        guard case .ok(_, let data) = all else { return XCTFail("\(all)") }
        let keys = data?["items"]?.array?.compactMap { $0["key"]?.string } ?? []
        XCTAssertEqual(keys.count, 3)
        XCTAssertTrue(keys.allSatisfy { $0.hasPrefix("FAKE-") })
        assertNotAllowed(await run(rig, "search.all", ["query": .string("Item"), "project": .string("NOPE")]), "OverSire has no loaded project NOPE.")
    }

    // MARK: Agent actor in the marks of the poll rows

    /// The comment read picks only my items, and it matches the display name of the token owner.
    private func mine(_ rig: EpicRig, _ i: ItemRef) async throws {
        let me = await rig.snapshot()?.me ?? ""
        try await rig.fake.update(i, ItemPatch(assignees: [me]))
        await rig.reload()
    }

    // MARK: Labels

    func testAddLabelWritesAgentRow() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "project.addLabel", ["project": .string("FAKE"), "name": .string("ui"), "color": .string("#00FF00")])
        guard case .ok(_, let data) = r else { return XCTFail("\(r)") }
        XCTAssertNotNil(data?["id"]?.string)
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row?.payload?["label"], .string("ui"))
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])
        let labels = try await rig.fake.labels(rig.fake.project)
        XCTAssertEqual(labels.map(\.name), ["bug", "ui"])
    }

    func testIntakeCreateMarksTheAgent() async throws {
        let rig = try await EpicRig()
        await MainActor.run { rig.d.projectStore.daemonRead = nil }
        let r = await run(rig, "intake.create", ["project": .string("FAKE"), "title": .string("From an agent")])
        guard case .ok(_, let data) = r, let id = data?["id"]?.string else { return XCTFail("\(r)") }
        let marks = await MainActor.run { rig.d.projectStore.writeActors }
        XCTAssertEqual(marks[id], agent)
    }

    func testUIWriteKeepsHuman() async throws {
        let rig = try await EpicRig()
        try await mine(rig, rig.items[0])
        let ok: Bool = await withCheckedContinuation { c in
            DispatchQueue.main.async {
                rig.d.projectStore.comment(itemId: rig.items[0].id, body: "From the UI.") { c.resume(returning: $0) }
                XCTAssertEqual(rig.d.projectStore.writeActors, [:])
            }
        }
        XCTAssertTrue(ok)
        let marks = await MainActor.run { rig.marks }
        XCTAssertEqual(marks, [], "the daemon gives no agent actor")
    }
}
