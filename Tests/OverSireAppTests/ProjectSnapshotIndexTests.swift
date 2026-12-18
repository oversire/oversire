import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

/// A FakeTracker with an index that can fail.
private final class IndexedFake: Tracker, ItemIndexing, @unchecked Sendable {
    let fake = FakeTracker(capabilities: [])
    var fails = false
    var id: ProviderID { fake.id }
    var account: AccountID { fake.account }
    var capabilities: Set<Capability> { fake.capabilities }
    var pollPolicy: PollPolicy { fake.pollPolicy }
    var keyFormat: KeyFormat { fake.keyFormat }
    func probe() async throws -> Identity { try await fake.probe() }
    func poll(since: Cursor?) async throws -> EventPage { try await fake.poll(since: since) }
    func projects() async throws -> [ProjectSummary] { try await fake.projects() }
    func statuses(_ p: ProjectRef) async throws -> [StatusOption] { try await fake.statuses(p) }
    func items(_ p: ProjectRef, since: Date?, limit: Int) async throws -> [Item] { try await fake.items(p, since: since, limit: limit) }
    func detail(_ i: ItemRef) async throws -> ItemDetail { try await fake.detail(i) }
    func comments(_ i: ItemRef) async throws -> [Comment] { try await fake.comments(i) }
    func create(_ d: ItemDraft, in p: ProjectRef) async throws -> ItemRef { try await fake.create(d, in: p) }
    func update(_ i: ItemRef, _ patch: ItemPatch) async throws { try await fake.update(i, patch) }
    func comment(_ i: ItemRef, markdown: String) async throws { try await fake.comment(i, markdown: markdown) }
    func index(_ p: ProjectRef) async throws -> [ItemStub] {
        if fails { throw ProviderError.transport("The request timed out.") }
        return try await fake.items(p, since: nil, limit: 1000).map { ItemStub(id: $0.id, parentId: nil, stateId: nil, activityAt: nil) }
    }
}

final class ProjectSnapshotIndexTests: XCTestCase {
    func testSnapshotWithNoIndexKeepsTheOldSnapshot() async throws {
        let t = IndexedFake()
        _ = try await t.create(ItemDraft(title: "One"), in: t.fake.project)
        let summary = try await t.projects()[0]
        let full = try await ProjectStore.snapshot(t, summary, limit: 50, previous: nil)
        XCTAssertNotNil(full.index)

        t.fails = true
        do {
            _ = try await ProjectStore.snapshot(t, summary, limit: 50, previous: full)
            XCTFail("a snapshot with no index replaced a snapshot with an index")
        } catch {}
        let first = try await ProjectStore.snapshot(t, summary, limit: 50, previous: nil)
        XCTAssertNil(first.index, "the first read keeps the fallback list")
        XCTAssertEqual(first.items.count, 1)
    }
}
