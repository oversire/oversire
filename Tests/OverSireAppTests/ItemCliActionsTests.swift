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

    func item(_ rig: EpicRig, _ n: Int = 0) async -> Item? {
        await MainActor.run { rig.d.projectStore.item(key: rig.items[n].key)?.item }
    }

    func assertNotAllowed(_ r: ActionResult, _ tail: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .notAllowed(let m) = r else { return XCTFail("not a refusal: \(r)", file: file, line: line) }
        XCTAssertTrue(m.hasSuffix(tail) || m.contains(tail), m, file: file, line: line)
    }

    // MARK: Links and attachments

    // MARK: Options

    func testOptionsCallsDoneWithoutProject() async throws {
        let rig = try await EpicRig()
        let options: ItemOptions = await withCheckedContinuation { c in
            DispatchQueue.main.async { rig.d.projectStore.options(projectKey: "nope") { c.resume(returning: $0) } }
        }
        XCTAssertTrue(options.labels.isEmpty)
        XCTAssertTrue(options.members.isEmpty)
    }

    // MARK: Writes

    func testCreateWithLabelsAndParent() async throws {
        let rig = try await EpicRig()
        rig.fake.freezeList()
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("Child"), "labels": .array([.string("BUG")]),
                                               "parent": .string(rig.items[0].key)])
        guard case .ok(let summary, let data) = r, let key = data?["key"]?.string else { return XCTFail("\(r)") }
        XCTAssertEqual(summary, "\(key) is made under \(rig.items[0].key).")
        let stub = await MainActor.run { rig.d.projectStore.item(key: key)?.item }
        XCTAssertEqual(stub?.pending, true)
        XCTAssertEqual(stub?.labels, ["bug"], "the stub has the label names")
        rig.fake.thawList()
        await rig.reload()
        await until("a read holds the item") { await rig.d.projectStore.item(key: key)?.item.pending == nil }
        let made = await MainActor.run { rig.d.projectStore.item(key: key)?.item }
        XCTAssertEqual(made?.labels, ["l-bug"])
        XCTAssertEqual(made?.parentId, rig.items[0].id)
    }

    /// A refresh that misses the new item must not fail the call (OVERSIRE-540).
    func testCreateAnswersWhenTheRefreshMissesTheItem() async throws {
        let rig = try await EpicRig()
        rig.fake.freezeList()
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("Late")])
        guard case .ok(_, let data) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data?["key"]?.string, "FAKE-4")
        XCTAssertEqual(data?["id"]?.string, "i4")
        XCTAssertEqual(data?["url"]?.string, "https://tracker.fake/FAKE-4")
    }

    func testCreateWithEpicSetsTheEpicBeforeTheAnswer() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("In epic"), "epic": .string("Review desk")])
        guard case .ok(let summary, let data) = r, let id = data?["id"]?.string else { return XCTFail("\(r)") }
        XCTAssertEqual(summary, "FAKE-4 is made in Review desk.")
        let epics = try await rig.fake.items(rig.fake.project, since: nil, limit: 50)
        XCTAssertEqual(epics.first { $0.id == id }?.epicId, rig.epic.id)
    }

    func testCreateEpicFailureStillMakesTheItem() async throws {
        let rig = try await EpicRig()
        rig.fake.failWrites(to: "i4")
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("Not in epic"), "epic": .string("Review desk")])
        guard case .ok(let summary, let data) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data?["key"]?.string, "FAKE-4")
        XCTAssertTrue(summary.hasPrefix("FAKE-4 is made. It is not in Review desk:"), summary)
    }

    func testCreateBadLabel() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("Child"), "labels": .array([.string("nope")])])
        assertNotAllowed(r, "No label nope. Use: bug.")
        let all = await MainActor.run { rig.d.projectStore.snapshot("FAKE")?.items.count }
        XCTAssertEqual(all, 3)
    }

    func testCreateUnknownParentMakesNothing() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("Child"), "parent": .string("FAKE-99")])
        assertNotAllowed(r, "OverSire has no loaded item FAKE-99.")
        let count = try await rig.fake.items(rig.fake.project, since: nil, limit: 50).count
        XCTAssertEqual(count, 3)
    }

    func testCreateParentUnsupported() async throws {
        let rig = try await EpicRig(capabilities: [.epics])
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("Child"), "parent": .string(rig.items[0].key)])
        assertNotAllowed(r, "has no sub-items.")
        let count = try await rig.fake.items(rig.fake.project, since: nil, limit: 50).count
        XCTAssertEqual(count, 3)
    }

    // MARK: Dates

    func testCreateBadDate() async throws {
        let rig = try await EpicRig()
        for bad in ["tomorrow", "2026-02-30", "26-1-1"] {
            let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("T"), "dueDate": .string(bad)])
            assertNotAllowed(r, "dueDate must be a date as YYYY-MM-DD.")
        }
        let count = try await rig.fake.items(rig.fake.project, since: nil, limit: 50).count
        XCTAssertEqual(count, 3)
    }

    func testCreateWithDates() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("T"), "startDate": .string("2026-12-01"), "estimate": .string("L")])
        guard case .ok = r else { return XCTFail("\(r)") }
        let all = try await rig.fake.items(rig.fake.project, since: nil, limit: 50)
        let made = all.first { $0.title == "T" }
        XCTAssertEqual(made?.startDate, "2026-12-01")
        XCTAssertEqual(made?.estimate, "L")
    }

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

    func testCreateRowNamesAgent() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("Made by an agent")])
        guard case .ok(_, let data) = r, let key = data?["key"]?.string else { return XCTFail("\(r)") }
        let made = await MainActor.run { rig.d.projectStore.item(key: key)?.item.id }
        let mark = await rig.mark(try XCTUnwrap(made))
        XCTAssertEqual(mark?.actorType, .agent)
        XCTAssertEqual(mark?.actor, "codex s1")
    }

    // MARK: Labels, areas, sub-items

    func labelNames(_ rig: EpicRig) async -> [String] {
        await MainActor.run { rig.d.projectStore.item(key: rig.items[0].key)?.item.labels ?? [] }
    }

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
