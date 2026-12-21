import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

/// The plan relations load when the project snapshot arrives after the visit (OVERSIRE-1066).
@MainActor
final class PlanRelationLoadTests: XCTestCase {
    private final class Trackers: TrackerDirectory {
        let fake: FakeTracker
        init(_ fake: FakeTracker) { self.fake = fake }
        var trackerIds: [String] { [fake.account.id] }
        func tracker(_ id: String) -> (any Tracker)? { id == fake.account.id ? fake : nil }
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let todo = StatusOption(id: "s-todo", name: "Todo", color: "", group: "unstarted")

    /// Open items with no epic: each one is a plan key.
    private func snapshot(_ fake: FakeTracker, keys: [String]) -> ProjectSnapshot {
        let ref = fake.project
        let items = keys.enumerated().map { i, key in
            Item(id: "i\(i)", key: key, title: "Item \(i)", url: "https://tracker.fake/\(key)", statusOptionId: todo.id,
                 fields: [:], assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: t0, activityAt: t0,
                 commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        let summary = ProjectSummary(ref: ref, identifier: "FAKE", title: "Fake project", url: "", closed: false)
        return ProjectSnapshot(summary: summary, statusOptions: [todo], items: items, fetchedAt: t0)
    }

    func testEnsurePlanLoadsWhenTheSnapshotArrivesLater() async throws {
        let fake = FakeTracker()
        let d = TestAppData(trackers: Trackers(fake))
        let store = d.projectStore
        let key = fake.project.storeKey
        store.ensurePlan(key)
        XCTAssertEqual(fake.relationReads, 0, "no snapshot, no read")

        store.seed(snapshot(fake, keys: ["FAKE-1", "FAKE-2", "FAKE-3"]))
        store.ensurePlan(key)
        await until("one read for each plan key") { fake.relationReads == 3 && store.relations.loading.isEmpty }
        XCTAssertEqual(store.relations.progress(store.planKeys(key)).loaded, 3)

        store.ensurePlan(key)
        XCTAssertEqual(fake.relationReads, 3, "a second call starts no read")
        store.relations.flush()
    }

    func testLoadPlanWorksForAnUntrackedSnapshot() async throws {
        let fake = FakeTracker()
        let d = TestAppData(trackers: Trackers(fake))
        let store = d.projectStore
        store.seed(snapshot(fake, keys: ["FAKE-1", "FAKE-2"]))
        XCTAssertTrue(store.tracked.isEmpty)
        XCTAssertNil(store.key(identifier: "FAKE"), "an untracked project has no store key from its identifier")

        store.loadPlan("FAKE")
        await until("the reads start for the identifier") { fake.relationReads == 2 && store.relations.loading.isEmpty }
        XCTAssertEqual(store.relations.progress(store.planKeys(fake.project.storeKey)).loaded, 2)
        store.relations.flush()
    }
}
