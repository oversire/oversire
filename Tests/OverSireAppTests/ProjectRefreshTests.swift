import XCTest
import OverSireCore
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

private final class NoTrackers: TrackerDirectory {
    var trackerIds: [String] { [] }
    func tracker(_ id: String) -> (any Tracker)? { nil }
}

/// The reads that a page asks for, and the store of a client.
final class ProjectRefreshTests: XCTestCase {
    private let ref = ProjectRef(account: AccountID(provider: "slow", id: "ws"), id: "p1", key: "SLOW")

    // MARK: Reads

    @MainActor
    func testViewAsksTheDaemonForAStaleProjectOnly() async throws {
        let store = try store()
        var asked: [[ProjectRef]] = []
        store.daemonRead = { r in
            await MainActor.run { asked.append(r.projects ?? []) }
            return VendorRefreshAnswer(done: true)
        }
        let p = ProjectSummary(ref: ref, identifier: "SLOW", title: "Slow", url: "https://x/SLOW", closed: false)
        store.track([p], live: [])
        XCTAssertEqual(store.key(identifier: "slow"), ref.storeKey)
        XCTAssertNil(store.key(identifier: "other"))
        store.seed(ProjectSnapshot(summary: p, statusOptions: [], items: [], fetchedAt: Date()))
        store.viewed(ref.storeKey)
        store.viewed("nope")
        await flush()
        XCTAssertTrue(asked.isEmpty, "a fresh snapshot and an untracked key ask for nothing")
        store.now = { Date() + 120 }
        store.viewed(ref.storeKey)
        await until("the view asks") { !asked.isEmpty }
        XCTAssertEqual(asked.map { $0.map(\.storeKey) }, [[ref.storeKey]])
    }

    // MARK: Client mode (OVERSIRE-527)

    private actor DraftCount: EventOutlet {
        var drafts = 0
        func append(_ d: [EventDraft]) { drafts += d.count }
    }

    private let mirrorRef = ProjectRef(account: AccountID(provider: "plane", id: "ws"), id: "p1", key: "ONE")

    private func mirrorItem(_ n: Int) -> Item {
        let at = Date()
        return Item(id: "i\(n)", key: "ONE-\(n)", title: "T\(n)", url: "u", statusOptionId: "t", fields: [:], assignees: [], labels: [],
                    author: nil, updatedBy: nil, updatedAt: at, activityAt: at, commentCount: 0, lastComment: nil, mentionsMe: false, parentId: nil)
    }

    private func mirrorSnap(_ items: [Item] = []) -> ProjectSnapshot {
        ProjectSnapshot(summary: ProjectSummary(ref: mirrorRef, identifier: "ONE", title: "One", url: "", closed: false),
                        statusOptions: [StatusOption(id: "t", name: "Todo", color: "", group: "unstarted")], items: items, fetchedAt: Date())
    }

    private func store(notify: @escaping (String) -> Void = { _ in }) throws -> ProjectStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("client-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ProjectStore(trackers: NoTrackers(), notifier: ProjectNotifier(post: { notify($0.id) }),
                            statePath: dir.path + "/state.json", activityPath: dir.path + "/activity.jsonl")
    }

    private func clientStore(notify: @escaping (String) -> Void = { _ in }) throws -> ProjectStore {
        let store = try store(notify: notify)
        store.client = true
        return store
    }

    @MainActor
    func testMirroredWritesNoEvents() async throws {
        let store = try clientStore()
        let outlet = DraftCount()
        store.events = EventDesk(outlet: outlet)
        var d = MirrorDelta()
        d.projects[mirrorRef.storeKey] = mirrorSnap()
        d.items[mirrorRef.storeKey] = [mirrorItem(1), mirrorItem(2)]
        d.activity = [ActivityEntry(id: "a1", projectKey: mirrorRef.storeKey, itemId: "i1", change: .added, actor: nil, text: "New", url: "", at: Date(), unread: true)]
        d.reset = true
        store.mirrored(d)
        await flush()
        let drafts = await outlet.drafts
        XCTAssertEqual(drafts, 0)
        XCTAssertEqual(store.snapshots[mirrorRef.storeKey]?.items.count, 2)
        XCTAssertEqual(store.activityEntries.map(\.id), ["a1"])
    }

    @MainActor
    func testMirroredRunsNotifier() throws {
        var posted: [String] = []
        let store = try clientStore { posted.append($0) }
        var first = MirrorDelta()
        first.projects[mirrorRef.storeKey] = mirrorSnap()
        first.items[mirrorRef.storeKey] = [mirrorItem(1)]
        first.reset = true
        store.mirrored(first)
        XCTAssertTrue(posted.isEmpty, "the first read is quiet")

        var next = MirrorDelta()
        next.projects[mirrorRef.storeKey] = mirrorSnap()
        next.items[mirrorRef.storeKey] = [mirrorItem(2)]
        store.mirrored(next)
        XCTAssertEqual(posted, ["project:i2"])

        // An item that was in the index only is not new.
        var indexed = mirrorSnap()
        indexed.index = ["i1", "i2", "i3"].map { ItemStub(id: $0, parentId: nil, stateId: "t", activityAt: nil) }
        var joined = mirrorStep([mirrorItem(3), mirrorItem(4)])
        var before = MirrorDelta()
        before.projects[mirrorRef.storeKey] = indexed
        store.mirrored(before)
        joined.projects[mirrorRef.storeKey] = indexed
        store.mirrored(joined)
        XCTAssertEqual(posted, ["project:i2", "project:i4"])

        // An item that left and comes back is not new.
        store.mirrored(mirrorStep(removed: ["i2"]))
        store.mirrored(mirrorStep([mirrorItem(2)]))
        XCTAssertEqual(posted, ["project:i2", "project:i4"])
    }

    private func pendingItem(_ n: Int) -> Item {
        var i = mirrorItem(n)
        i.pending = true
        return i
    }

    private func mirrorStep(_ items: [Item] = [], removed: [String] = []) -> MirrorDelta {
        var d = MirrorDelta()
        d.projects[mirrorRef.storeKey] = mirrorSnap()
        d.items[mirrorRef.storeKey] = items
        if !removed.isEmpty { d.removedItems[mirrorRef.storeKey] = removed }
        return d
    }

    @MainActor
    func testMirroredStubIsQuietAndTheRealItemNotifiesOnce() throws {
        var posted: [String] = []
        let store = try clientStore { posted.append($0) }
        var first = mirrorStep([mirrorItem(1)])
        first.reset = true
        store.mirrored(first)
        store.mirrored(mirrorStep([pendingItem(2)]))
        XCTAssertTrue(posted.isEmpty, "a stub is quiet")
        XCTAssertEqual(store.snapshots[mirrorRef.storeKey]?.items.map(\.id), ["i1", "i2"])
        store.mirrored(mirrorStep([mirrorItem(2)]))
        XCTAssertEqual(posted, ["project:i2"])
        XCTAssertNil(store.snapshots[mirrorRef.storeKey]?.items.last?.pending)
    }

    @MainActor
    func testMirroredStubTombstoneIsQuiet() throws {
        var posted: [String] = []
        let store = try clientStore { posted.append($0) }
        var first = mirrorStep([mirrorItem(1)])
        first.reset = true
        store.mirrored(first)
        store.mirrored(mirrorStep([pendingItem(2)]))
        store.mirrored(mirrorStep(removed: ["i2"]))
        XCTAssertTrue(posted.isEmpty)
        XCTAssertEqual(store.snapshots[mirrorRef.storeKey]?.items.map(\.id), ["i1"])
        store.mirrored(mirrorStep([mirrorItem(2)]))
        XCTAssertEqual(posted, ["project:i2"])
    }

    @MainActor
    func testClientHasReadsTheCatalog() throws {
        let store = try clientStore()
        let snap = mirrorSnap()
        XCTAssertFalse(store.has(.links, in: snap))
        store.catalog = ClientCatalog(projects: [CatalogProject(summary: snap.summary, capabilities: [.links])], capabilities: [:], trackers: ["ws"])
        XCTAssertTrue(store.has(.links, in: snap))
        XCTAssertFalse(store.has(.relations, in: snap))
    }
}
