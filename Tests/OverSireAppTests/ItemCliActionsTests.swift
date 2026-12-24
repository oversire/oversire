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

    func testLinkAddsAndWritesAgentRow() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "item.link", ["key": .string(rig.items[0].key), "url": .string("https://example.com/spec"), "title": .string("Spec")])
        XCTAssertEqual(r.summary, "Link added to \(rig.items[0].key).")
        XCTAssertEqual(rig.fake.addedLinks.count, 1)
        XCTAssertEqual(rig.fake.addedLinks.first?.title, "Spec")
        let row = await rig.row(.itemLinkAdded)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row?.payload, ["url": .string("https://example.com/spec"), "title": .string("Spec")])
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])
    }

    func testLinkRefusesBadURL() async throws {
        let rig = try await EpicRig()
        for url in ["ftp://x", "example.com", ""] {
            let r = await run(rig, "item.link", ["key": .string(rig.items[0].key), "url": .string(url)])
            assertNotAllowed(r, "Give an http or https URL.")
        }
        XCTAssertTrue(rig.fake.addedLinks.isEmpty)
    }

    func testLinkUnsupported() async throws {
        let rig = try await EpicRig(capabilities: [.epics])
        let r = await run(rig, "item.link", ["key": .string(rig.items[0].key), "url": .string("https://example.com")])
        assertNotAllowed(r, "has no links.")
        XCTAssertTrue(rig.fake.addedLinks.isEmpty)
    }

    func testAttachUploads() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "item.attach", ["key": .string(rig.items[0].key), "name": .string("note.txt"), "data": .string("aGVsbG8="),
                                               "mimeType": .string("text/plain")])
        guard case .ok(_, let data) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data?["id"]?.string, "a1")
        XCTAssertEqual(rig.fake.uploads.count, 1)
        XCTAssertEqual(rig.fake.uploads[0].file.data, Data("hello".utf8))
        XCTAssertEqual(rig.fake.uploads[0].file.mimeType, "text/plain")
        let row = await rig.row(.itemAttachmentAdded)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.payload?["size"], .int(5))
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])
    }

    func testAttachRefusesBadBase64AndTooLarge() async throws {
        let rig = try await EpicRig()
        let bad = await run(rig, "item.attach", ["key": .string(rig.items[0].key), "name": .string("a.bin"), "data": .string("not base64!")])
        assertNotAllowed(bad, "The data is not base64.")
        let big = Data(count: ItemActions.maxAttachBytes + 1).base64EncodedString()
        let large = await run(rig, "item.attach", ["key": .string(rig.items[0].key), "name": .string("a.bin"), "data": .string(big)])
        assertNotAllowed(large, "The file has 11 MB. The limit is 10 MB.")
        XCTAssertTrue(rig.fake.uploads.isEmpty)
    }

    func testAttachUnsupported() async throws {
        let rig = try await EpicRig(capabilities: [.epics])
        let r = await run(rig, "item.attach", ["key": .string(rig.items[0].key), "name": .string("a.txt"), "data": .string("aGVsbG8=")])
        assertNotAllowed(r, "has no attachments.")
    }

    // MARK: Project reads

    func testProjectStatuses() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "project.statuses", ["project": .string("FAKE")])
        guard case .ok(_, let data) = r, let rows = data?.array else { return XCTFail("\(r)") }
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows[0]["id"]?.string, "s-todo")
        XCTAssertEqual(rows[0]["group"]?.string, "unstarted")
        XCTAssertEqual(rows[0]["category"]?.string, "todo")
        XCTAssertEqual(rows[3]["category"]?.string, "done")
        assertNotAllowed(await run(rig, "project.statuses", ["project": .string("NOPE")]), "OverSire has no loaded project NOPE.")
    }

    func testProjectLabels() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "project.labels", ["project": .string("FAKE")])
        guard case .ok(_, let data) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data?.array?.first?["name"]?.string, "bug")
        XCTAssertEqual(data?.array?.first?["id"]?.string, "l-bug")
        let none = try await EpicRig(capabilities: [.epics])
        assertNotAllowed(await run(none, "project.labels", ["project": .string("FAKE")]), "has no labels.")
    }

    func testProjectPeople() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "project.people", ["project": .string("FAKE")])
        guard case .ok(_, let data) = r, let rows = data?.array else { return XCTFail("\(r)") }
        XCTAssertEqual(rows.compactMap { $0["id"]?.string }, ["bob", "me"])
        XCTAssertEqual(rows.first { $0["id"]?.string == "me" }?["me"]?.bool, true)
        XCTAssertEqual(rows.first { $0["id"]?.string == "bob" }?["me"]?.bool, false)
    }

    func testOptionsCallsDoneWithoutProject() async throws {
        let rig = try await EpicRig()
        let options: ItemOptions = await withCheckedContinuation { c in
            DispatchQueue.main.async { rig.d.projectStore.options(projectKey: "nope") { c.resume(returning: $0) } }
        }
        XCTAssertTrue(options.labels.isEmpty)
        XCTAssertTrue(options.members.isEmpty)
    }

    // MARK: Writes

    func testAssignByNameAndMe() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        _ = await run(rig, "item.assign", ["key": .string(key), "people": .array([.string("me")])])
        await until("me is assigned") { await self.item(rig)?.assignees == ["me"] }
        _ = await run(rig, "item.assign", ["key": .string(key), "people": .array([.string("bob stone"), .string("me")])])
        await until("bob and me are assigned") { await self.item(rig)?.assignees == ["bob", "me"] }
        let r = await run(rig, "item.assign", ["key": .string(key), "people": .array([.string("zed")])])
        assertNotAllowed(r, "No person zed in FAKE. Use: Bob Stone, Me Fake.")
        _ = await run(rig, "item.assign", ["key": .string(key), "people": .array([])])
        await until("nobody is assigned") { await self.item(rig)?.assignees == [] }
    }

    /// The writes answer when the tracker answers. The view shows them while the refresh hangs (OVERSIRE-565).
    func testWritesAnswerWhileTheRefreshHangs() async throws {
        let rig = try await EpicRig()
        await MainActor.run { rig.d.projectStore.daemonRead = nil }
        let k0 = rig.items[0].key, k1 = rig.items[1].key, k2 = rig.items[2].key
        let steps: [(String, [String: JSONValue])] = [
            ("item.setStatus", ["key": .string(k0), "status": .string("done")]),
            ("item.start", ["key": .string(k1)]),
            ("item.comment", ["key": .string(k1), "body": .string("Hello")]),
            ("item.edit", ["key": .string(k0), "title": .string("Renamed"), "body": .string("New body")]),
            ("item.setPriority", ["key": .string(k1), "priority": .string("high")]),
            ("item.update", ["key": .string(k2), "parent": .string(k0)]),
            ("item.relate", ["key": .string(k1), "kind": .string("relatesTo"), "other": .string(k2)]),
            ("item.link", ["key": .string(k1), "url": .string("https://example.com/a")]),
        ]
        for (id, args) in steps {
            let r = await run(rig, id, args)
            guard case .ok = r else { return XCTFail("\(id): \(r)") }
        }
        let a = await run(rig, "item.get", ["key": .string(k0)])
        guard case .ok(_, let first?) = a else { return XCTFail("\(a)") }
        XCTAssertEqual(first["title"]?.string, "Renamed")
        XCTAssertEqual(first["status"]?.string, "Done")
        XCTAssertEqual(first["body"]?.string, "New body")
        let b = await run(rig, "item.get", ["key": .string(k1)])
        guard case .ok(_, let second?) = b else { return XCTFail("\(b)") }
        XCTAssertEqual(second["status"]?.string, "In Progress")
        XCTAssertEqual(second["priority"]?.string, "High")
        let c = await item(rig, 2)
        XCTAssertEqual(c?.parentId, rig.items[0].id)
    }

    func testSetStatusByCategoryWord() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        for (word, id) in [("done", "s-done"), ("todo", "s-todo"), ("progress", "s-doing")] {
            let r = await run(rig, "item.setStatus", ["key": .string(key), "status": .string(word)])
            XCTAssertEqual(r.summary.hasSuffix("."), true, r.summary)
            let i = await item(rig)
            XCTAssertEqual(i?.statusOptionId, id, word)
        }
        let r = await run(rig, "item.setStatus", ["key": .string(key), "status": .string("blocked")])
        assertNotAllowed(r, "has no status blocked.")
    }

    func testSetStatusRowNamesAgent() async throws {
        let rig = try await EpicRig()
        _ = await run(rig, "item.setStatus", ["key": .string(rig.items[0].key), "status": .string("done")])
        let row = await rig.row(.itemStateChanged)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])
    }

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

    func testNewItemIsFoundBeforeTheRefresh() async throws {
        let rig = try await EpicRig()
        rig.fake.freezeList()
        let r = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("Fresh")])
        guard case .ok(_, let data) = r, let key = data?["key"]?.string else { return XCTFail("\(r)") }
        let c = await run(rig, "item.comment", ["key": .string(key), "body": .string("Hello")])
        guard case .ok = c else { return XCTFail("\(c)") }
        rig.fake.thawList()
        await rig.reload()
        let inSnapshot = await rig.snapshot()?.items.contains { $0.key == key }
        XCTAssertEqual(inSnapshot, true)
        let stubs = await MainActor.run { rig.d.projectStore.item(key: key)?.item.commentCount }
        XCTAssertEqual(stubs, 1, "the snapshot item replaces the stub")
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

    func testUpdateParentNone() async throws {
        let rig = try await EpicRig()
        let child = rig.items[1].key
        _ = await run(rig, "item.update", ["key": .string(child), "parent": .string(rig.items[0].key)])
        var i = await item(rig, 1)
        XCTAssertEqual(i?.parentId, rig.items[0].id)
        let r = await run(rig, "item.update", ["key": .string(child), "parent": .string("none")])
        XCTAssertEqual(r.summary, "\(child) is updated.")
        i = await item(rig, 1)
        XCTAssertNil(i?.parentId)
    }

    func testUpdateParentUnsupported() async throws {
        let rig = try await EpicRig(capabilities: [.epics])
        let r = await run(rig, "item.update", ["key": .string(rig.items[1].key), "parent": .string("none")])
        assertNotAllowed(r, "has no sub-items.")
    }

    func testRelateDuplicateAndBadKind() async throws {
        let rig = try await EpicRig()
        let ok = await run(rig, "item.relate", ["key": .string(rig.items[0].key), "kind": .string("duplicate"), "other": .string(rig.items[1].key)])
        XCTAssertEqual(ok.summary, "\(rig.items[0].key) duplicate \(rig.items[1].key).")
        let rels = try await rig.fake.relations(of: rig.items[0])
        XCTAssertEqual(rels.map(\.kind), [.duplicate])
        let bad = await run(rig, "item.relate", ["key": .string(rig.items[0].key), "kind": .string("foo"), "other": .string(rig.items[1].key)])
        assertNotAllowed(bad, "No relation kind foo.")
    }

    func testRelateUnsupported() async throws {
        let rig = try await EpicRig(capabilities: [.epics])
        let r = await run(rig, "item.relate", ["key": .string(rig.items[0].key), "kind": .string("blocks"), "other": .string(rig.items[1].key)])
        assertNotAllowed(r, "has no relations.")
    }

    func testRelateRefusesAnotherAccount() async throws {
        let rig = try await EpicRig()
        let btRef = ProjectRef(account: AccountID(provider: "bigtimer", id: "w2"), id: "pbt", key: "BT")
        let btItem = Item(id: "i-bt", key: "BT-1", title: "Big item", url: "https://bt/BT-1", statusOptionId: "s-todo", fields: [:],
                          assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(),
                          commentCount: 0, lastComment: nil, mentionsMe: false)
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: btRef, identifier: "BT", title: "BT", url: "", closed: false),
                                   statusOptions: [StatusOption(id: "s-todo", name: "Todo", color: "", group: "unstarted")],
                                   items: [btItem], fetchedAt: Date())
        await MainActor.run { rig.d.projectStore.seed(snap) }
        let r = await run(rig, "item.relate", ["key": .string(rig.items[0].key), "kind": .string("blockedBy"), "other": .string("BT-1")])
        assertNotAllowed(r, "Relations work only inside one tracker workspace.")
        let rels = try await rig.fake.relations(of: rig.items[0])
        XCTAssertTrue(rels.isEmpty, "the tracker gets no call")
    }

    func testRelateAcrossProjectsOfOneAccount() async throws {
        let rig = try await EpicRig()
        let p2 = rig.fake.addProject(identifier: "FAKE2", title: "Second")
        let other = try await rig.fake.create(ItemDraft(title: "Other"), in: p2)
        let items = try await rig.fake.items(p2, since: nil, limit: 50)
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: p2, identifier: "FAKE2", title: "Second", url: "", closed: false),
                                   statusOptions: try await rig.fake.statuses(p2), items: items, fetchedAt: Date())
        await MainActor.run { rig.d.projectStore.seed(snap) }
        let r = await run(rig, "item.relate", ["key": .string(rig.items[0].key), "kind": .string("blockedBy"), "other": .string(other.key)])
        XCTAssertEqual(r.summary, "\(rig.items[0].key) blockedBy \(other.key).")
        let rels = try await rig.fake.relations(of: rig.items[0])
        XCTAssertTrue(rels.contains { $0.kind == .blockedBy && $0.item.key == other.key })
    }

    func testRelateToItemOfUnwatchedProject() async throws {
        let rig = try await EpicRig()
        let lib = rig.fake.addProject(identifier: "LIB", title: "Library")
        let other = try await rig.fake.create(ItemDraft(title: "Lib item"), in: lib)
        let r = await run(rig, "item.relate", ["key": .string(rig.items[0].key), "kind": .string("blockedBy"), "other": .string(other.key)])
        XCTAssertEqual(r.summary, "\(rig.items[0].key) blockedBy \(other.key).")
        let rels = try await rig.fake.relations(of: rig.items[0])
        XCTAssertTrue(rels.contains { $0.kind == .blockedBy && $0.item.project.id == lib.id })
    }

    func testRelateToUnknownKeyRefuses() async throws {
        let rig = try await EpicRig()
        _ = rig.fake.addProject(identifier: "LIB", title: "Library")
        let r = await run(rig, "item.relate", ["key": .string(rig.items[0].key), "kind": .string("blockedBy"), "other": .string("LIB-99")])
        assertNotAllowed(r, "has no item LIB-99.")
    }

    func testRelateWithoutKeyLookupKeepsOldText() async throws {
        let rig = try await EpicRig(epics: [], capabilities: [.relations])
        _ = rig.fake.addProject(identifier: "LIB", title: "Library")
        let r = await run(rig, "item.relate", ["key": .string(rig.items[0].key), "kind": .string("blockedBy"), "other": .string("LIB-1")])
        assertNotAllowed(r, "OverSire has no loaded item LIB-1.")
    }

    // MARK: Reads

    func testItemListGroupListAndCliLimit() async throws {
        let rig = try await EpicRig(items: 1, tracking: false)
        for n in 0..<99 { _ = try await rig.fake.create(ItemDraft(title: String(repeating: "Long title \(n) ", count: 6)), in: rig.fake.project) }
        try await rig.track()
        let key = rig.items[0].key
        let set = await run(rig, "item.setStatus", ["key": .string(key), "status": .string("In Review")])
        XCTAssertEqual(set.summary, "\(key) is In Review.")
        let two = await run(rig, "item.list", ["project": .string("FAKE"), "group": .string("progress,review"), "limit": .int(200)])
        guard case .ok(_, let d1) = two else { return XCTFail("\(two)") }
        XCTAssertEqual(d1?["total"]?.int, 1)
        let todo = await run(rig, "item.list", ["project": .string("FAKE"), "group": .string("todo,review"), "limit": .int(200)])
        guard case .ok(_, let d2) = todo else { return XCTFail("\(todo)") }
        XCTAssertEqual(d2?["total"]?.int, 100)
        XCTAssertNil(d2?["cut"], "a CLI caller gets the larger limit")
        XCTAssertGreaterThan(d2?.text.utf8.count ?? 0, JSONValue.readLimit)
        let ui = await rig.d.actions.run("item.list", ActionArgs(.object(["project": .string("FAKE"), "limit": .int(200)])))
        guard case .ok(_, let d3) = ui else { return XCTFail("\(ui)") }
        XCTAssertNotNil(d3?["cut"], "another caller gets the 24,000 bytes limit")
    }

    // MARK: History, dates and created-since

    func testHistoryReturnsRows() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        _ = await run(rig, "item.update", ["key": .string(key), "title": .string("Renamed")])
        let r = await run(rig, "item.history", ["key": .string(key)])
        guard case .ok(_, let data) = r else { return XCTFail("\(r)") }
        let rows = data?["entries"]?.array ?? []
        XCTAssertFalse(rows.isEmpty)
        XCTAssertEqual(rows.last?["kind"]?.string, "field")
        XCTAssertTrue(rows.last?["text"]?.string?.contains("Renamed") ?? false)
        XCTAssertEqual(rows.last?["itemKey"]?.string, key)
        XCTAssertNotNil(rows.last?["at"]?.string)
    }

    func testHistoryUnsupported() async throws {
        let rig = try await EpicRig(capabilities: [.epics])
        let r = await run(rig, "item.history", ["key": .string(rig.items[0].key)])
        assertNotAllowed(r, "has no timeline.")
    }

    func testHistoryItemNotLoaded() async throws {
        let rig = try await EpicRig()
        let r = await run(rig, "item.history", ["key": .string("FAKE-99")])
        assertNotAllowed(r, "OverSire has no loaded item FAKE-99.")
    }

    func testUpdateDueDateLocalChange() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        let r = await run(rig, "item.update", ["key": .string(key), "dueDate": .string("2026-12-15"), "estimate": .string("M")])
        XCTAssertEqual(r.summary, "\(key) is updated.")
        var i = await item(rig, 0)
        XCTAssertEqual(i?.dueDate, "2026-12-15")
        XCTAssertEqual(i?.estimate, "M")
        _ = await run(rig, "item.update", ["key": .string(key), "dueDate": .string("none")])
        i = await item(rig, 0)
        XCTAssertNil(i?.dueDate)
        XCTAssertEqual(i?.estimate, "M")
    }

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

    func testListCreatedSince() async throws {
        let rig = try await EpicRig()
        let old = await run(rig, "item.list", ["project": .string("FAKE"), "createdSince": .string("2000-01-01")])
        guard case .ok(_, let d1) = old else { return XCTFail("\(old)") }
        XCTAssertEqual(d1?["total"]?.int, 3)
        let future = await run(rig, "item.list", ["project": .string("FAKE"), "createdSince": .string("2999-01-01")])
        guard case .ok(_, let d2) = future else { return XCTFail("\(future)") }
        XCTAssertEqual(d2?["total"]?.int, 0)
        let bad = await run(rig, "item.list", ["project": .string("FAKE"), "createdSince": .string("soon")])
        assertNotAllowed(bad, "createdSince must be a date as YYYY-MM-DD.")
    }

    func testEditBodyAndDueOneCall() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        let r = await run(rig, "item.edit", ["key": .string(key), "body": .string("New body"), "dueDate": .string("2026-12-15")])
        XCTAssertEqual(r.summary, "\(key) is edited.")
        let i = await item(rig, 0)
        XCTAssertEqual(i?.body, "New body")
        XCTAssertEqual(i?.dueDate, "2026-12-15")
        let dueOnly = await run(rig, "item.edit", ["key": .string(key), "dueDate": .string("none")])
        XCTAssertEqual(dueOnly.summary, "\(key) is edited.")
        let empty = await run(rig, "item.edit", ["key": .string(key)])
        assertNotAllowed(empty, "Give a title, a body, a start, a due day or an estimate.")
    }

    // OVERSIRE-612
    func testEditWritesItemUpdatedRow() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        _ = await run(rig, "item.edit", ["key": .string(key), "body": .string("A short body")])
        let body = await rig.row(.itemUpdated)
        XCTAssertEqual(body?.item, key)
        XCTAssertEqual(body?.actorType, .agent)
        XCTAssertEqual(body?.actor, "codex s1")
        XCTAssertEqual(body?.payload?["fields"]?.array?.compactMap(\.string), ["body"])
        XCTAssertEqual(body?.summary, "Description (+12 characters)")
        XCTAssertFalse(body?.summary.contains("short body") ?? true)
        if let body { XCTAssertEqual(EventCatalog.repo.problems(body), []) }
        _ = await run(rig, "item.edit", ["key": .string(key), "title": .string("Renamed")])
        let all = await rig.rows(count: 2)
        let titles = all.filter { $0.kind == .itemUpdated && $0.payload?["fields"]?.array?.compactMap(\.string) == ["title"] }
        XCTAssertEqual(titles.count, 1)
        XCTAssertEqual(titles.first?.summary, "Title")
    }

    func testEditOfDatesOnlyWritesNoEditRow() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        _ = await run(rig, "item.edit", ["key": .string(key), "dueDate": .string("2026-12-15")])
        try await Task.sleep(nanoseconds: 100_000_000)
        let rows = await rig.outlet.rows.filter { $0.kind == .itemUpdated && ($0.summary.hasPrefix("Title") || $0.summary.hasPrefix("Description")) }
        XCTAssertEqual(rows.count, 0)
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

    func testMarkdownHasLinks() async throws {
        let rig = try await EpicRig()
        _ = await run(rig, "item.link", ["key": .string(rig.items[0].key), "url": .string("https://example.com/spec")])
        let r = await run(rig, "item.markdown", ["key": .string(rig.items[0].key)])
        guard case .ok(_, let data) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(data?["markdown"]?.string?.hasSuffix("\n## Links\n- https://example.com/spec\n") == true, data?["markdown"]?.string ?? "")
    }

    // MARK: Agent actor in the marks of the poll rows

    /// The comment read picks only my items, and it matches the display name of the token owner.
    private func mine(_ rig: EpicRig, _ i: ItemRef) async throws {
        let me = await rig.snapshot()?.me ?? ""
        try await rig.fake.update(i, ItemPatch(assignees: [me]))
        await rig.reload()
    }

    func testCommentRowNamesAgent() async throws {
        let rig = try await EpicRig()
        try await mine(rig, rig.items[0])
        _ = await run(rig, "item.comment", ["key": .string(rig.items[0].key), "body": .string("Checked.")])
        let mark = await rig.mark(rig.items[0].id)
        XCTAssertEqual(mark?.actorType, .agent)
        XCTAssertEqual(mark?.actor, "codex s1")
        let ended = await Wait.until { await MainActor.run { rig.d.projectStore.writeActors.isEmpty } }
        XCTAssertTrue(ended, "the write mark ends after the refresh")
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

    func testStartRowNamesAgent() async throws {
        let rig = try await EpicRig()
        _ = await run(rig, "item.start", ["key": .string(rig.items[0].key)])
        let row = await rig.row(.itemStateChanged)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row?.payload?["to"], .string("In Progress"))
        let again = await run(rig, "item.reopen", ["key": .string(rig.items[0].key)])
        XCTAssertEqual(again.summary, "\(rig.items[0].key) is open again.")
    }

    func testUpdateRowNamesAgent() async throws {
        let rig = try await EpicRig()
        _ = await run(rig, "item.assignMe", ["key": .string(rig.items[0].key)])
        let mark = await rig.mark(rig.items[0].id)
        XCTAssertEqual(mark?.actorType, .agent)
        XCTAssertEqual(mark?.actor, "codex s1")
    }

    // MARK: Labels, areas, sub-items

    func labelNames(_ rig: EpicRig) async -> [String] {
        await MainActor.run { rig.d.projectStore.item(key: rig.items[0].key)?.item.labels ?? [] }
    }

    func testSetLabelsByNameSetAddRemove() async throws {
        let rig = try await EpicRig()
        _ = try await rig.fake.createLabel("ui", color: "#00FF00", in: rig.fake.project)
        await MainActor.run { rig.d.projectStore.daemonRead = nil }
        let key = rig.items[0].key
        let set = await run(rig, "item.setLabels", ["key": .string(key), "labels": .array([.string("BUG")])])
        XCTAssertEqual(set.summary, "\(key) labels: bug.")
        guard case .ok(_, let data) = set else { return XCTFail("\(set)") }
        XCTAssertEqual(data?["labels"]?.array?.compactMap(\.string), ["bug"])
        let add = await run(rig, "item.setLabels", ["key": .string(key), "add": .array([.string("ui"), .string("bug")])])
        XCTAssertEqual(add.summary, "\(key) labels: bug, ui.")
        let remove = await run(rig, "item.setLabels", ["key": .string(key), "remove": .array([.string("bug")])])
        XCTAssertEqual(remove.summary, "\(key) labels: ui.")
        let labels = await labelNames(rig)
        XCTAssertEqual(labels, ["ui"])
        let none = await run(rig, "item.setLabels", ["key": .string(key), "labels": .array([])])
        XCTAssertEqual(none.summary, "\(key) has no labels.")
        assertNotAllowed(await run(rig, "item.setLabels", ["key": .string(key)]), "Give labels, or add and remove.")
    }

    func testSetLabelsUnknownName() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        assertNotAllowed(await run(rig, "item.setLabels", ["key": .string(key), "labels": .array([.string("nope")])]), "No label nope. Use: bug.")
        assertNotAllowed(await run(rig, "item.setLabels", ["key": .string(key), "add": .array([.string("nope")])]), "No label nope. Use: bug.")
        let labels = await labelNames(rig)
        XCTAssertEqual(labels, [])
    }

    func testSetLabelsUnsupported() async throws {
        let rig = try await EpicRig(capabilities: [.epics])
        let r = await run(rig, "item.setLabels", ["key": .string(rig.items[0].key), "labels": .array([.string("bug")])])
        assertNotAllowed(r, "has no labels.")
    }

    func testSetLabelsByIdStillWorks() async throws {
        let rig = try await EpicRig()
        await MainActor.run { rig.d.projectStore.daemonRead = nil }
        let r = await run(rig, "item.setLabels", ["key": .string(rig.items[0].key), "labels": .array([.string("l-bug")])])
        XCTAssertEqual(r.summary, "\(rig.items[0].key) labels: bug.")
        let labels = await labelNames(rig)
        XCTAssertEqual(labels, ["bug"])
    }

    /// The tracker activity row of the change takes its actor from this mark.
    func testSetLabelsRowNamesAgent() async throws {
        let rig = try await EpicRig()
        await MainActor.run { rig.d.projectStore.daemonRead = nil }
        _ = await run(rig, "item.setLabels", ["key": .string(rig.items[0].key), "add": .array([.string("bug")])])
        let marks = await MainActor.run { rig.d.projectStore.writeActors }
        XCTAssertEqual(marks[rig.items[0].id], agent)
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

    func testSetStatusSubItemsNeedsNoForce() async throws {
        let rig = try await EpicRig()
        let parent = rig.items[0].key
        let made = await run(rig, "item.create", ["project": .string("FAKE"), "title": .string("Child"), "parent": .string(parent)])
        guard case .ok(_, let data) = made, let child = data?["key"]?.string else { return XCTFail("\(made)") }
        await until("the child is loaded") { await rig.snapshot()?.items.contains { $0.key == child } == true }
        let refused = await run(rig, "item.setStatus", ["key": .string(parent), "status": .string("done")])
        assertNotAllowed(refused, "Set subItems to true (CLI: --sub-items), or set force to true.")
        let ok = await run(rig, "item.setStatus", ["key": .string(parent), "status": .string("done"), "subItems": .bool(true)])
        XCTAssertEqual(ok.summary, "\(parent) is Done.")
        await until("the child is done") { await MainActor.run { rig.d.projectStore.item(key: child)?.item.statusOptionId } == "s-done" }
    }

    func testSetAreasWritesAgentRow() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        let r = await run(rig, "item.setAreas", ["key": .string(key), "areas": .array([.string("api"), .string("ui")])])
        XCTAssertEqual(r.summary, "\(key) areas: api, ui.")
        let row = await rig.row(.itemAreasSet)
        XCTAssertEqual(row?.item, key)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row?.payload, ["areas": .array([.string("api"), .string("ui")])])
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])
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
