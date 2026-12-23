import XCTest
import OverSireCore
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

/// The tracker reads of a client go through the home (OVERSIRE-535).
@MainActor
final class ProjectStoreRemoteTests: XCTestCase {
    private final class Seen: @unchecked Sendable { var calls: [(what: String, args: JSONValue)] = [] }

    private final class NoTrackers: TrackerDirectory {
        var trackerIds: [String] { [] }
        func tracker(_ id: String) -> (any Tracker)? { nil }
    }

    private let ref = ProjectRef(account: AccountID(provider: "plane", id: "ws"), id: "p1", key: "ONE")
    private let at = Date(timeIntervalSince1970: 1_700_000_000)

    private func clientStore() throws -> ProjectStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = ProjectStore(trackers: NoTrackers(), notifier: ProjectNotifier(),
                             statePath: dir.path + "/state.json", activityPath: dir.path + "/activity.jsonl")
        s.client = true
        return s
    }

    private func answer<T: Codable & Sendable>(_ rows: T, _ seen: Seen) throws -> ((String, JSONValue) async throws -> JSONValue) {
        let body = try MirrorCodec.body(MirrorRows(rows: rows))
        return { what, args in seen.calls.append((what, args)); return body }
    }

    private func read<T>(_ call: (@escaping (T) -> Void) -> Void) async -> T {
        await withCheckedContinuation { c in call { c.resume(returning: $0) } }
    }

    func testRemoteProjectSettingsOnClient() async throws {
        let seen = Seen()
        let s = try clientStore()
        let value = ProjectSettingsRead(settings: ProjectSettings(name: "From mbp", features: [.intake: true]), editable: [.name, .features])
        s.remote = try answer(value, seen)
        let r: Result<ProjectSettingsRead, ProviderError> = await read { s.projectSettings(projectKey: "ONE", done: $0) }
        let got = try r.get()
        XCTAssertEqual(got.settings.name, "From mbp")
        XCTAssertEqual(got.settings.features, [.intake: true])
        XCTAssertEqual(got.editable, [.name, .features])
        XCTAssertEqual(seen.calls.map(\.what), ["projectSettings"])
        XCTAssertEqual(seen.calls.first?.args["project"], .string("ONE"))
    }

    func testRemoteAttachmentsOnClient() async throws {
        let seen = Seen()
        let s = try clientStore()
        let item = ItemRef(project: ref, id: "i1", key: "ONE-1", url: URL(string: "https://t.example/ONE-1")!)
        let file = ItemAttachment(id: "a1", name: "shot.png", size: 3, mimeType: "image/png", createdAt: at)
        s.remote = try answer([file], seen)
        let list: Result<[ItemAttachment], ProviderError> = await read { s.attachments(of: item, done: $0) }
        XCTAssertEqual(try list.get(), [file])
        XCTAssertEqual(seen.calls.first?.what, "attachments")
        XCTAssertEqual(seen.calls.first?.args["ref"]?["id"], .string("i1"))

        s.remote = try answer("https://files.example/a1?sig=1", seen)
        let link: Result<URL, ProviderError> = await read { s.attachmentLink(file, of: item, done: $0) }
        XCTAssertEqual(try link.get(), URL(string: "https://files.example/a1?sig=1"))
        XCTAssertEqual(seen.calls.last?.what, "attachmentLink")
        XCTAssertEqual(seen.calls.last?.args["attachment"]?["id"], .string("a1"))
    }

    func testRemoteIntakeKeysOnClient() async throws {
        let seen = Seen()
        let s = try clientStore()
        let summary = ProjectSummary(ref: ref, identifier: "ONE", title: "One", url: "", closed: false)
        let pending = IntakeItem(id: "n1", workItemId: "wi-1", name: "Idea", priority: nil, createdAt: at, author: nil, source: nil)
        var delta = MirrorDelta()
        delta.projects[ref.storeKey] = ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date(), intake: [pending])
        s.mirrored(delta)
        s.remote = try answer(["wi-1": 12], seen)
        await read { (done: @escaping (()) -> Void) in s.loadIntakeKeys(projectKey: ref.storeKey) { done(()) } }
        XCTAssertEqual(s.intakeKeys, ["wi-1": 12])
        XCTAssertEqual(seen.calls.map(\.what), ["intakeKeys"])
        XCTAssertEqual(seen.calls.first?.args["project"], .string(ref.storeKey))
    }

    func testIntakeURLOnClientComesFromTheCatalog() throws {
        let s = try clientStore()
        let summary = ProjectSummary(ref: ref, identifier: "ONE", title: "One", url: "https://plane.example/one", closed: false)
        let snap = ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date())
        s.catalog = ClientCatalog(projects: [CatalogProject(summary: summary, capabilities: [.intake])], capabilities: [:], trackers: [])
        XCTAssertEqual(s.intakeURL(of: snap), "https://plane.example/one", "an old home gives the page of the project")
        s.catalog = ClientCatalog(projects: [CatalogProject(summary: summary, capabilities: [.intake], intakeURL: "https://plane.example/one/intake")],
                                  capabilities: [:], trackers: [])
        XCTAssertEqual(s.intakeURL(of: snap), "https://plane.example/one/intake")
    }

    func testRemoteImagesOnClient() async throws {
        let seen = Seen()
        let s = try clientStore()
        s.remote = try answer("![a](https://files.example/asset-1?sig=1)", seen)
        let out: String = await read { s.resolveImages("![a](asset-1)", projectKey: "ONE", done: $0) }
        XCTAssertEqual(out, "![a](https://files.example/asset-1?sig=1)")
        XCTAssertEqual(seen.calls.first?.what, "images")
        XCTAssertEqual(seen.calls.first?.args["markdown"], .string("![a](asset-1)"))

        s.remote = { _, _ in throw ProviderError.transport("offline") }
        let kept: String = await read { s.resolveImages("![a](asset-1)", projectKey: "ONE", done: $0) }
        XCTAssertEqual(kept, "![a](asset-1)", "a failed read keeps the text")
    }

    // MARK: A home whose daemon reads (OVERSIRE-1246)

    /// A store that gets its data from deltas. The fake tracker takes the writes.
    private final class Home {
        final class Trackers: TrackerDirectory {
            let fake: FakeTracker
            init(_ fake: FakeTracker) { self.fake = fake }
            var trackerIds: [String] { [fake.account.id] }
            func tracker(_ id: String) -> (any Tracker)? { fake }
        }

        let fake = FakeTracker()
        let outlet = EpicRig.Outlet()
        let timers = ManualTimers()
        var posted: [String] = []
        var asked: [VendorRefresh] = []
        var answer = VendorRefreshAnswer(done: true)
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        private(set) var store: ProjectStore!
        private(set) var summary: ProjectSummary!
        private(set) var states: [StatusOption] = []
        private(set) var ids: [String] = []

        @MainActor init() async throws {
            summary = ProjectSummary(ref: fake.project, identifier: "FAKE", title: "Fake", url: "https://x/FAKE", closed: false)
            states = try await fake.statuses(fake.project)
            for n in 1...3 { ids.append(try await fake.create(ItemDraft(title: "Item \(n)"), in: fake.project).id) }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            store = ProjectStore(trackers: Trackers(fake), notifier: ProjectNotifier(post: { self.posted.append($0.id) }),
                                 statePath: dir.path + "/state.json", activityPath: dir.path + "/activity.jsonl")
            store.events = EventDesk(outlet: outlet)
            store.after = timers.after
            store.now = { self.clock }
            store.daemonRead = { r in
                await MainActor.run { self.asked.append(r); return self.answer }
            }
            store.track([summary], live: [])
        }

        var key: String { summary.ref.storeKey }
        var todo: String { states[0].id }
        var done: String { states.first { $0.category == .done }!.id }

        func item(_ n: Int, status: String? = nil, author: String = "ann") -> Item {
            let id = n <= ids.count ? ids[n - 1] : "i\(n)"
            return Item(id: id, key: "FAKE-\(n)", title: "Item \(n)", url: "https://x/FAKE-\(n)", statusOptionId: status ?? todo, fields: [:],
                        assignees: [], labels: [], author: author, updatedBy: nil, updatedAt: Date(timeIntervalSince1970: 1_799_000_000),
                        activityAt: Date(timeIntervalSince1970: 1_799_000_000), commentCount: 0, lastComment: nil, mentionsMe: false, parentId: nil)
        }

        /// A delta with the project doc, read `after` seconds from the clock.
        func copy(_ items: [Item] = [], after: TimeInterval = 0, reset: Bool = false) -> MirrorDelta {
            var d = MirrorDelta()
            d.reset = reset
            d.projects[key] = ProjectSnapshot(summary: summary, statusOptions: states, items: [], fetchedAt: clock.addingTimeInterval(after), me: "me")
            if !items.isEmpty { d.items[key] = items }
            return d
        }

        @MainActor func status(_ n: Int = 1) -> String? { store.snapshots[key]?.items.first { $0.id == item(n).id }?.statusOptionId }

        /// The first read of items 1 and 2.
        @MainActor func seed() { store.received(copy([item(1), item(2)], after: -60, reset: true)) }

        @MainActor func click(_ n: Int = 1, by actor: EventActor = .user) async {
            let id = item(n).id
            _ = await withCheckedContinuation { c in store.setStatus(itemId: id, optionId: done, by: actor) { c.resume(returning: $0) } }
        }
    }

    func testReceived() async throws {
        typealias Case = (name: String, run: @MainActor (Home) async throws -> Void)
        let cases: [Case] = [
            ("an older copy keeps the click", { h in
                await h.click()
                h.store.received(h.copy(after: -30))
                XCTAssertEqual(h.status(), h.done)
            }),
            ("a newer copy shows the value of the service", { h in
                await h.click()
                let other = h.states[1].id
                h.store.received(h.copy([h.item(1, status: other)], after: 1))
                XCTAssertEqual(h.status(), other)
            }),
            ("a newer copy with no item change ends the write", { h in
                await h.click()
                h.store.received(h.copy(after: -30))
                h.store.received(h.copy(after: -20))
                h.store.received(h.copy(after: 1))
                XCTAssertEqual(h.status(), h.todo, "the base never had the click in it")
                XCTAssertTrue(h.store.writeMarks(h.key).isEmpty)
            }),
            ("items with no project doc wait for it", { h in
                var early = MirrorDelta()
                early.items[h.key] = [h.item(3)]
                early.removedItems[h.key] = [h.item(2).id]
                h.store.received(early)
                XCTAssertEqual(h.store.snapshots[h.key]?.items.map(\.id), [h.item(1).id, h.item(2).id])
                h.store.received(h.copy())
                XCTAssertEqual(h.store.snapshots[h.key]?.items.map(\.id), [h.item(1).id, h.item(3).id])
            }),
            ("a click does not end by time", { h in
                await h.click()
                h.clock += 3600
                h.store.poll()
                XCTAssertEqual(h.status(), h.done)
            }),
            ("a reset with no doc for a project keeps its snapshot", { h in
                var d = MirrorDelta()
                d.reset = true
                h.store.received(d)
                XCTAssertEqual(h.store.snapshots[h.key]?.items.count, 2)
            }),
            ("the first reset marks old activity as read", { h in
                var d = h.copy(reset: true)
                d.activity = [ActivityEntry.make(projectKey: h.key, itemId: h.item(1).id, change: .added, actor: "ann", url: "", at: Date())]
                h.store.received(d)
                XCTAssertEqual(h.store.activityEntries.count, 1)
                XCTAssertEqual(h.store.unreadCount(), 0)
            }),
            ("a change of another person tells, an own one does not", { h in
                await h.click()
                let d = h.copy([h.item(1, status: h.done), h.item(3)], after: 1)
                var withFeed = d
                let at = try XCTUnwrap(d.projects[h.key]?.fetchedAt)
                withFeed.activity = [ActivityEntry.make(projectKey: h.key, itemId: h.item(1).id,
                                                        change: .status(from: h.states[0].name, to: try XCTUnwrap(h.states.first { $0.id == h.done }).name),
                                                        actor: nil, url: h.item(1).url, at: at, itemKey: "FAKE-1", title: "Item 1")]
                h.posted = []
                h.store.received(withFeed)
                XCTAssertEqual(h.posted, ["project:\(h.item(3).id)"])
                XCTAssertEqual(h.store.activityEntries.count, 1, "only the entry of the daemon")
                XCTAssertEqual(h.store.unreadCount(), 0, "the own change is read")
                await h.store.events.settled()
                let rows = await h.outlet.rows
                XCTAssertEqual(rows.map(\.kind), [.itemStateChanged], "the row of the click only")
            }),
        ]
        for c in cases {
            let home = try await Home()
            await home.seed()
            try await c.run(home)
            XCTAssertNil(home.store.errors[home.key], c.name)
        }
    }

    func testTheStubOfANewItemGoesWithItsItemOrWithTime() async throws {
        for comes in [true, false] {
            let h = try await Home()
            h.seed()
            let new = NewItem(projectKey: h.key, title: "New", body: "", fieldOptions: [:])
            let made = try await withCheckedThrowingContinuation { c in h.store.create(new) { c.resume(with: $0) } }
            let count = { h.store.snapshots[h.key]?.items.filter { $0.id == made.ref.id }.map { $0.pending ?? false } }
            XCTAssertEqual(count(), [true])
            if comes {
                var item = h.item(9)
                item = Item(id: made.ref.id, key: made.ref.key, title: "New", url: item.url, statusOptionId: h.todo, fields: [:], assignees: [],
                            labels: [], author: "me", updatedBy: nil, updatedAt: item.updatedAt, activityAt: item.activityAt, commentCount: 0,
                            lastComment: nil, mentionsMe: false, parentId: nil)
                h.posted = []
                h.store.received(h.copy([item], after: 1))
                XCTAssertEqual(count(), [false])
                XCTAssertEqual(h.posted, [])
            } else {
                h.clock += h.store.madeKeep
                h.store.poll()
                XCTAssertEqual(count(), [])
            }
        }
    }

    func testWriteMarks() async throws {
        let agent = EventActor(type: .agent, name: "codex", via: "cli@mba")
        typealias Case = (name: String, run: @MainActor (Home) async throws -> [VendorMark])
        func ok(_ call: (@escaping (Bool) -> Void) -> Void) async {
            _ = await withCheckedContinuation { c in call { c.resume(returning: $0) } }
        }
        let cases: [Case] = [
            ("no open write", { _ in [] }),
            ("a status of a person", { h in
                await h.click()
                return [VendorMark(kind: .item, id: h.item(1).id, status: h.done, actor: .user)]
            }),
            ("a status of an agent", { h in
                await h.click(by: agent)
                return [VendorMark(kind: .item, id: h.item(1).id, status: h.done, actor: agent)]
            }),
            ("a title of an agent", { h in
                await ok { h.store.edit(itemId: h.item(1).id, ItemPatch(title: "T"), by: agent, done: $0) }
                return [VendorMark(kind: .item, id: h.item(1).id, actor: agent)]
            }),
            ("closed sub-items", { h in
                await ok { h.store.closeSubItems([h.item(2).id], parentId: h.item(1).id, done: $0) }
                return [VendorMark(kind: .item, id: h.item(2).id, status: h.done, actor: .user)]
            }),
            ("an epic", { h in
                let epic: Epic = try await withCheckedThrowingContinuation { c in
                    h.store.createEpic(EpicDraft(title: "E"), projectKey: h.key, by: agent) { c.resume(with: $0) }
                }
                return [VendorMark(kind: .epic, id: epic.id.rawValue, actor: agent)]
            }),
            ("a comment of an agent", { h in
                await ok { h.store.comment(itemId: h.item(1).id, body: "b", by: agent, done: $0) }
                return [VendorMark(kind: .item, id: h.item(1).id, actor: agent)]
            }),
        ]
        for c in cases {
            let h = try await Home()
            h.seed()
            let want = try await c.run(h)
            XCTAssertEqual(h.store.writeMarks(h.key), want, c.name)
        }
    }

    func testTheDaemonReadsForTheStore() async throws {
        let h = try await Home()
        h.seed()
        let place = h.key
        func refresh(force: Bool) async -> Bool {
            await withCheckedContinuation { c in h.store.refresh([place], force: force) { c.resume(returning: $0) } }
        }
        let polled = await refresh(force: false)
        XCTAssertTrue(polled)
        XCTAssertTrue(h.asked.isEmpty, "a poll asks for nothing")

        let good = await refresh(force: true)
        XCTAssertTrue(good)
        XCTAssertEqual(h.asked.last?.projects?.map(\.storeKey), [place])
        XCTAssertEqual(h.asked.last?.wait, 20)
        XCTAssertNil(h.store.errors[place])

        h.answer = VendorRefreshAnswer(done: true, failed: [VendorFailure(place: place, error: "no token")])
        let bad = await refresh(force: true)
        XCTAssertFalse(bad)
        XCTAssertEqual(h.store.errors[place], "no token")

        h.answer = VendorRefreshAnswer(done: false)
        let late = await refresh(force: true)
        XCTAssertFalse(late, "the wait ended first")
        XCTAssertNil(h.store.errors[place])

        h.answer = VendorRefreshAnswer(done: true, failed: [VendorFailure(place: place, error: "no token")])
        let asked = h.asked.count, timers = h.timers.pending
        let written = await withCheckedContinuation { c in h.store.refreshAfterWrite(place) { c.resume(returning: $0) } }
        XCTAssertFalse(written)
        XCTAssertEqual(h.asked.count, asked + 1)
        XCTAssertEqual(h.timers.pending, timers, "no retry plan")

        _ = await withCheckedContinuation { c in
            h.store.refreshForEvents([(h.summary.ref.account.id, h.summary.ref.id)]) { c.resume(returning: $0) }
        }
        XCTAssertEqual(h.asked.last?.hint, true)
        XCTAssertNil(h.asked.last?.wait)
    }
}
