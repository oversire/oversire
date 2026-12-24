import OverSireCore
import XCTest
import OverSireTestKit
@testable import OverSireApp

final class ActivityTests: XCTestCase {
    private func entry(_ id: String, project: String?, source: FeedEntry.Source = .tracker, at: Date = Date()) -> FeedEntry {
        var e = FeedEntry(id: id, source: source, title: id, body: "", at: at, route: nil)
        e.projectKey = project
        return e
    }

    private lazy var list = [entry("a", project: "SLING"), entry("b", project: "TREBI", source: .mention),
                             entry("c", project: nil, source: .run), entry("d", project: nil, source: .agent)]

    func testIntakeLineShowsTheIDOrTheFallback() {
        var e = entry("i", project: "TREBI", source: .intake)
        XCTAssertEqual(e.shownID, "TREBI-–", "no UUID while the number loads")
        e.intakeKey = "TREBI-471"
        XCTAssertEqual(e.shownID, "TREBI-471")
        XCTAssertEqual(FeedLine(e, layout: FeedLine.intakeLayout) {}.accessibilityLabel()?.hasPrefix("TREBI-471 "), true)
    }

    func testEmptyFilterPassesAll() {
        let f = FeedFilter()
        XCTAssertFalse(f.isOn)
        XCTAssertEqual(list.filter(f.pass).count, 4)
    }

    func testProjectFilter() {
        XCTAssertEqual(list.filter(FeedFilter(projects: ["SLING"]).pass).map(\.id), ["a"])
        XCTAssertEqual(list.filter(FeedFilter(projects: ["SLING", "TREBI"]).pass).map(\.id), ["a", "b"])
        XCTAssertEqual(list.filter(FeedFilter(projects: [FeedFilter.noProject]).pass).map(\.id), ["c", "d"])
    }

    func testSourceFilter() {
        XCTAssertEqual(list.filter(FeedFilter(sources: ["GitHub", "Orca"]).pass).map(\.id), ["c", "d"])
        XCTAssertEqual(list.filter(FeedFilter(projects: [FeedFilter.noProject], sources: ["Orca"]).pass).map(\.id), ["d"])
    }

    func testCounts() {
        XCTAssertEqual(ActivityPage.counts(list) { $0.source.rawValue }, ["Tracker": 1, "Mention": 1, "GitHub": 1, "Orca": 1])
        XCTAssertEqual(ActivityPage.counts(list) { $0.projectKey ?? FeedFilter.noProject }, ["SLING": 1, "TREBI": 1, FeedFilter.noProject: 2])
    }

    func testFilterSaves() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "ActivityTests"))
        defer { d.removePersistentDomain(forName: "ActivityTests") }
        XCTAssertEqual(FeedFilter.load(d), FeedFilter())
        let f = FeedFilter(projects: ["SLING", FeedFilter.noProject], sources: ["AI"])
        f.save(d)
        XCTAssertEqual(FeedFilter.load(d), f)
    }

    @MainActor
    func testActivityRowHasNoUnreadState() {
        let row = FeedLine(entry("a", project: "SLING")) {}
        XCTAssertEqual(row.accessibilityLabel(), "Tracker: a. ")
        XCTAssertNil(FeedLine.layout.columns.first { $0.id == "unread" }, "no unread dot")
    }

    func testIntakeCountForEachProject() {
        let items = [entry("1", project: "SLING", source: .intake), entry("2", project: "TREBI", source: .intake),
                     entry("3", project: "SLING", source: .intake), entry("4", project: nil, source: .intake)]
        let c = IntakeListPage.counts(items)
        XCTAssertEqual(c.map(\.project), ["SLING", FeedFilter.noProject, "TREBI"])
        XCTAssertEqual(c.map(\.count), [2, 1, 1])
    }

    func testIntakeAddedToday() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 86400 * 20000 + 3600)
        let items = [entry("1", project: "A", at: now.addingTimeInterval(-60)), entry("2", project: "A", at: now.addingTimeInterval(-3599)),
                     entry("3", project: "A", at: now.addingTimeInterval(-3601))]
        XCTAssertEqual(IntakeListPage.addedToday(items, now: now, calendar: utc), 2, "midnight is the boundary")
    }

    // MARK: Removed items

    private let ref = ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "OVERSIRE")

    private func plane(_ id: String, key: String) -> Item {
        Item(id: id, key: key, title: "Title of \(key)", url: "https://app.plane.so/ocral/browse/\(key)/", statusOptionId: nil, fields: [:],
             assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil,
             mentionsMe: false)
    }

    private func snap(_ items: [Item]) -> ProjectSnapshot {
        ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                        statusOptions: [], items: items, fetchedAt: Date())
    }

    @MainActor
    func testAwayEntryOpensTheProject() {
        let d = TestAppData()
        let before = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "ENG", title: "Engine", url: "https://plane/eng", closed: false),
                                     statusOptions: [], items: [plane("u1", key: "ENG-1")], fetchedAt: Date() - 300)
        let after = ProjectSnapshot(summary: before.summary, statusOptions: [], items: [plane("u1", key: "ENG-1")], fetchedAt: Date())
        d.projectStore.absorb(before)
        d.projectStore.absorb(after, away: ["u1"])
        let e = ActivityFeed.entries(d).first { $0.title == "1 item changed while you were away" }
        XCTAssertEqual(e?.route, .project("ENG"))
        XCTAssertEqual(e?.body, "Engine")
        XCTAssertEqual(e?.projectKey, "ENG")
        XCTAssertNil(e?.groupKey, "the line does not fold into an item group")
    }

    @MainActor
    func testOldEntryGetsTheKeyFromItsLink() throws {
        let d = TestAppData()
        let old = ActivityEntry.make(projectKey: "gone/p9", itemId: "u-36", change: .removed, actor: nil,
                                     url: "https://app.plane.so/ocral/browse/OVERSIRE-36/", at: Date())
        XCTAssertNil(old.itemKey)
        try (String(decoding: JSONEncoder().encode(old), as: UTF8.self) + "\n").write(toFile: d.tmp + "/activity.jsonl", atomically: true, encoding: .utf8)
        let e = try XCTUnwrap(ActivityFeed.entries(d).first)
        XCTAssertEqual(e.itemKey, "OVERSIRE-36")
        XCTAssertEqual(e.projectKey, "OVERSIRE")
        XCTAssertFalse(e.title.contains("A removed item"))
    }

    @MainActor
    func testARemovedItemKeepsItsTitle() throws {
        let d = TestAppData()
        d.projectStore.absorb(snap([plane("u-1", key: "OVERSIRE-1"), plane("u-2", key: "OVERSIRE-2")]))
        d.projectStore.absorb(snap([plane("u-1", key: "OVERSIRE-1")]), gone: ["u-2"])
        let saved = try XCTUnwrap(d.projectStore.activity(limit: 10, project: nil).first)
        XCTAssertEqual(saved.itemKey, "OVERSIRE-2")
        XCTAssertEqual(saved.title, "Title of OVERSIRE-2")
        let e = try XCTUnwrap(ActivityFeed.entries(d).first)
        XCTAssertEqual(e.title, "Title of OVERSIRE-2")
        XCTAssertEqual(e.itemKey, "OVERSIRE-2")
        XCTAssertEqual(e.projectKey, "OVERSIRE")
        XCTAssertTrue(FeedLine(e) {}.accessibilityLabel()?.hasPrefix("OVERSIRE-2 Tracker: ") == true)
    }

    @MainActor
    func testNoRemovedEntryWhenTheItemStillExists() async throws {
        let fake = FakeTracker()
        let there = try await fake.create(ItemDraft(title: "Still there"), in: fake.project)
        let kept = Item(id: there.id, key: "FAKE-1", title: "Still there", url: "https://tracker.fake/FAKE-1", statusOptionId: nil, fields: [:], assignees: [], labels: [],
                        author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        let gone = Item(id: "no-such-id", key: "FAKE-99", title: "Gone", url: "https://tracker.fake/FAKE-99", statusOptionId: nil, fields: [:], assignees: [], labels: [],
                        author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        let summary = ProjectSummary(ref: fake.project, identifier: "FAKE", title: "Fake", url: "", closed: false)
        let before = ProjectSnapshot(summary: summary, statusOptions: [], items: [kept, gone], fetchedAt: Date())
        let after = ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date())
        let found = await ProjectStore.gone(fake, before, after)
        XCTAssertEqual(found, ["no-such-id"], "only the item that Plane does not find counts as removed")

        let d = TestAppData()
        d.projectStore.absorb(before)
        d.projectStore.absorb(after, gone: found)
        XCTAssertEqual(d.projectStore.activity(limit: 10, project: nil).map(\.itemKey), ["FAKE-99"])
    }

    @MainActor
    func testAnItemThatComesBackIsNotAdded() {
        let d = TestAppData()
        let one = plane("u-1", key: "OVERSIRE-1"), two = plane("u-2", key: "OVERSIRE-2")
        d.projectStore.absorb(snap([one, two]))
        d.projectStore.absorb(snap([one]))
        d.projectStore.absorb(snap([one, two, plane("u-3", key: "OVERSIRE-3")]))
        XCTAssertEqual(d.projectStore.activity(limit: 10, project: nil).map(\.itemKey), ["OVERSIRE-3"],
                       "the item limit dropped OVERSIRE-2 for one poll; only OVERSIRE-3 is new")
    }

    func testChurnRowsAreDropped() {
        let t0 = Date(timeIntervalSince1970: 1000)
        func row(_ item: String, _ c: ItemChange, _ s: Double) -> ActivityEntry {
            ActivityEntry.make(projectKey: "p", itemId: item, change: c, actor: nil, url: "", at: t0 + s)
        }
        let rows = [row("a", .added, 5), row("a", .removed, 4), row("a", .added, 3), row("a", .closed, 2), row("a", .added, 1),
                    row("b", .removed, 6), row("c", .added, 7)].sorted { $0.at > $1.at }
        let kept = ProjectStore.withoutChurn(rows).map { "\($0.itemId) \($0.change.text)" }
        XCTAssertEqual(kept, ["c Added", "b Removed", "a Closed", "a Added"])
    }

    @MainActor
    func testUnreadCountFollowsTheReadMarks() {
        let d = TestAppData()
        d.projectStore.absorb(snap([plane("u-1", key: "OVERSIRE-1")]))
        d.projectStore.absorb(snap([plane("u-1", key: "OVERSIRE-1"), plane("u-2", key: "OVERSIRE-2")]))
        XCTAssertEqual(d.projectStore.unreadCount(), 1)
        XCTAssertTrue(d.projectStore.isUnread(itemId: "u-2"))
        d.projectStore.markRead(itemId: "u-2")
        XCTAssertEqual(d.projectStore.unreadCount(), 0)
        XCTAssertFalse(d.projectStore.isUnread(itemId: "u-2"))
    }

    @MainActor
    func testAMarkOfTheOtherMacMakesTheItemRead() async throws {
        let d = TestAppData()
        let marks = ReadMarks(writes: d.writes)
        let store = ProjectStore(trackers: ENV, notifier: ProjectNotifier(), statePath: d.tmp + "/state.json",
                                 activityPath: d.tmp + "/activity.jsonl", marks: marks)
        store.absorb(snap([plane("u-1", key: "OVERSIRE-1")]))
        store.absorb(snap([plane("u-1", key: "OVERSIRE-1"), plane("u-2", key: "OVERSIRE-2")]))
        XCTAssertEqual(store.unreadCount(), 1)

        try await d.writes.store.put(ReadMark(id: "OVERSIRE-2", readAt: Date(timeIntervalSince1970: 0)))
        d.writes.changed(ReadMark.collection)
        _ = await Wait.until(timeout: .seconds(1)) { store.unreadCount() == 0 }
        XCTAssertEqual(store.unreadCount(), 0)
    }

    /// The one-time move of the marks of an older app.
    @MainActor
    func testTheOldMarksMoveOneTime() throws {
        let d = TestAppData()
        let state = d.tmp + "/old-state.json", looks = d.tmp + "/looks.json"
        let old = ProjectStore(trackers: ENV, notifier: ProjectNotifier(), statePath: state, activityPath: d.tmp + "/old.jsonl")
        old.absorb(snap([plane("u-1", key: "OVERSIRE-1")]))
        old.markActivityRead("x")   // makes the save due
        old.flush()
        var disk = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: state))) as? [String: Any])
        disk["readItems"] = ["u-1", "u-gone"]
        try JSONSerialization.data(withJSONObject: disk).write(to: URL(fileURLWithPath: state))
        let at = Date(timeIntervalSince1970: 1000)
        ["OVERSIRE-7": at].write(atPath: looks)

        let marks = ReadMarks(writes: d.writes, looksPath: looks)
        _ = ProjectStore(trackers: ENV, notifier: ProjectNotifier(), statePath: state, activityPath: d.tmp + "/old.jsonl", marks: marks)
        XCTAssertTrue(marks.isRead("OVERSIRE-1"))
        XCTAssertEqual(marks.lastLook("oversire-7"), at)
        XCTAssertFalse(marks.isRead("OVERSIRE-7"), "a look is not a read")

        // With a mark in the store, nothing moves again.
        ["OVERSIRE-8": at].write(atPath: looks)
        marks.move(read: [], at: at)
        XCTAssertNil(marks.lastLook("OVERSIRE-8"))
    }
}
