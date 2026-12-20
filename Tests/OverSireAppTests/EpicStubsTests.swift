import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

@MainActor
final class EpicStubsTests: XCTestCase {
    private let clock = ManualSchedule()
    private let url = URL(string: "https://tracker.fake/FAKE")!

    private func stubs() -> EpicStubs {
        EpicStubs(bus: ChangeBus(schedule: clock.schedule), now: { Date(timeIntervalSince1970: 1_793_000_000) }, schedule: clock.schedule)
    }

    private func reader(_ fake: FakeTracker) -> EpicStubs.Read {
        let url = url
        return { key in
            guard let item = try? await fake.items(fake.project, since: nil, limit: 100).first(where: { $0.key == key }) else { return .failure(.notFound) }
            return await Result(awaiting: { try await ProjectStore.item(fake, ItemRef(project: fake.project, id: item.id, key: key, url: url)) })
        }
    }

    private func make(_ fake: FakeTracker, _ title: String) async throws -> EpicStubs.Stub {
        let r = try await fake.create(ItemDraft(title: title, status: "s-done"), in: fake.project)
        return EpicStubs.Stub(id: r.id, key: r.key, stateId: "s-done")
    }

    func testLoadReadsEachStubWithTheEpic() async throws {
        let fake = FakeTracker()
        let a = try await make(fake, "First"), b = try await make(fake, "Second")
        let s = stubs()
        s.load("EPIC-A", epic: "e1", project: "fake/p1", stubs: [a, b], read: reader(fake))
        await s.settled("EPIC-A")
        XCTAssertEqual(s.item("EPIC-A", a)?.title, "First")
        XCTAssertEqual(s.item("EPIC-A", b)?.epicId, "e1")
        XCTAssertNotNil(s.part("EPIC-A"))
    }

    func testAStateChangeHidesTheItemAndReadsItAgain() async throws {
        let fake = FakeTracker()
        let a = try await make(fake, "First")
        let s = stubs()
        s.load("EPIC-A", epic: "e1", project: "fake/p1", stubs: [a], read: reader(fake))
        await s.settled("EPIC-A")
        let moved = EpicStubs.Stub(id: a.id, key: a.key, stateId: "s-todo")
        XCTAssertNil(s.item("EPIC-A", moved), "the index state wins over an old read")
        try await fake.update(ItemRef(project: fake.project, id: a.id, key: a.key, url: url), ItemPatch(status: "s-todo"))
        s.load("EPIC-A", epic: "e1", project: "fake/p1", stubs: [moved], read: reader(fake))
        await s.settled("EPIC-A")
        XCTAssertEqual(s.item("EPIC-A", moved)?.statusOptionId, "s-todo")
    }

    func testAFailedStubIsNotAskedAgainWithoutForce() async throws {
        let fake = FakeTracker()
        let gone = EpicStubs.Stub(id: "nope", key: "FAKE-99", stateId: "s-done")
        let s = stubs()
        s.load("EPIC-A", epic: "e1", project: "fake/p1", stubs: [gone], read: reader(fake))
        await s.settled("EPIC-A")
        XCTAssertTrue(s.part("EPIC-A")?.state.didFail ?? false)
        let a = try await make(fake, "Late")
        s.load("EPIC-A", epic: "e1", project: "fake/p1", stubs: [gone, a], read: reader(fake))
        await s.settled("EPIC-A")
        XCTAssertEqual(s.item("EPIC-A", a)?.title, "Late", "only the new stub is read, so the read does not fail")
        XCTAssertFalse(s.part("EPIC-A")?.state.didFail ?? true)
    }

    /// An epic member past the item limit has only an index stub. The read uses the stub id.
    func testReadItemUsesTheIndexForAnItemPastTheLimit() async throws {
        let rig = try await EpicRig(items: 2, epics: [], tracking: false)
        let fake = rig.fake, past = rig.items[1]
        let summary = try await fake.projects()[0]
        let loaded = try await fake.items(fake.project, since: nil, limit: 10).filter { $0.id != past.id }
        let stub = ItemStub(id: past.id, parentId: nil, stateId: nil, activityAt: nil, key: past.key)
        rig.d.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: try await fake.statuses(fake.project), items: loaded,
                                                fetchedAt: Date(), index: [stub]))
        XCTAssertNil(rig.d.projectStore.item(key: past.key))
        let r = await withCheckedContinuation { c in rig.d.projectStore.readItem(key: past.key) { c.resume(returning: $0) } }
        XCTAssertEqual(try r.get().title, "Item 2")
    }

    func testDisabledReadsNothing() async throws {
        let fake = FakeTracker()
        let a = try await make(fake, "First")
        let s = stubs()
        s.enabled = false
        s.load("EPIC-A", epic: "e1", project: "fake/p1", stubs: [a], read: reader(fake))
        XCTAssertNil(s.part("EPIC-A"))
    }
}
