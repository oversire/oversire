import AppKit
import XCTest
import OverSireCore
import OverSireTestKit
import OverSireSync
@testable import OverSireApp

final class FakeProvidersTests: XCTestCase {
    private func seeded(_ caps: Set<Capability> = [.projectSettings, .relations]) async throws -> (FakeTracker, ProjectSummary) {
        let t = FakeTracker(capabilities: caps)
        _ = try await t.create(ItemDraft(title: "First fake item"), in: t.project)
        _ = try await t.create(ItemDraft(title: "Second fake item"), in: t.project)
        return (t, try await t.projects()[0])
    }

    func testSnapshotHasTheFakeItems() async throws {
        let (t, summary) = try await seeded()
        let snap = try await ProjectStore.snapshot(t, summary, limit: 50, previous: nil)
        XCTAssertEqual(Set(snap.items.map(\.title)), ["First fake item", "Second fake item"])
        XCTAssertEqual(snap.statusOptions.count, 4)
        XCTAssertNil(snap.intake, "a tracker with no intake has no intake list")
    }

    @MainActor
    func testProjectsTabShowsTheFakeItems() async throws {
        let (t, summary) = try await seeded()
        let snap = try await ProjectStore.snapshot(t, summary, limit: 50, previous: nil)
        let rows = snap.items.map { ProjectItemRow(item: $0, snap: snap, unread: false, last: nil, w: 600, expanded: false) }
        let text = rows.flatMap { texts($0) }.joined(separator: "\n")
        XCTAssertTrue(text.contains("First fake item"), text)
        XCTAssertTrue(text.contains("Second fake item"), text)

        let header = ProjectHeader(snap: snap, live: false, refreshing: false, filter: nil, updated: "now", w: 600,
                                   folded: false, canReorder: false)
        let tip = header.subviews.compactMap { ($0 as? Badge)?.toolTip }.first { $0.contains("ntake") }
        XCTAssertEqual(tip, "Intake is off for this project, or OverSire cannot read it")
    }

    func testKeysUseTheTrackerFormats() {
        let hash = KeyFormat(pattern: "#([0-9]+)\\b")
        XCTAssertEqual(WorkstreamIndex.key(in: "fix #42 now", known: [], formats: [hash]), "42")
        XCTAssertNil(WorkstreamIndex.key(in: "fix #42 now", known: [], formats: [.projectDash]))
        XCTAssertEqual(WorkstreamIndex.key(inBranch: "fake-3/fix", known: ["FAKE"], formats: [.projectDash]), "FAKE-3")
        XCTAssertNil(WorkstreamIndex.key(inBranch: "other-3/fix", known: ["FAKE"], formats: [.projectDash]))
    }

    private func texts(_ v: NSView) -> [String] {
        ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts)
    }
}

final class ConfigSafetyTests: XCTestCase {
    func testNoSaveBeforeLoad() throws {
        let before = FileManager.default.contents(atPath: CONFIG_PATH)
        REPO_COLORS["config-safety-test"] = 1
        saveConfig()
        XCTAssertFalse(CONFIG_READ)
        XCTAssertEqual(FileManager.default.contents(atPath: CONFIG_PATH), before, "a test process must not write the user config")
    }

    // OVERSIRE-962: a load with save: false blocks each later save of the process.
    func testLoadWithoutSaveBlocksEachSave() {
        var g = ConfigGate()
        XCTAssertFalse(g.canSave, "a new gate cannot save")
        g.load(save: true, usable: true)
        XCTAssertTrue(g.canSave)

        var shots = ConfigGate()
        shots.load(save: false, usable: true)
        XCTAssertTrue(shots.read)
        XCTAssertFalse(shots.canSave)
        shots.load(save: true, usable: true)
        XCTAssertFalse(shots.canSave, "a later load does not turn saves on")

        var broken = ConfigGate()
        broken.load(save: true, usable: false)
        XCTAssertFalse(broken.canSave)

        var good = ConfigGate()
        good.load(save: true, usable: true)
        good.load(save: true, usable: false)
        XCTAssertTrue(good.read, "a failed read keeps read")

        XCTAssertFalse(CONFIG_GATE.canSave, "the test process does not save")
    }

    private let plane = AccountConfig(account: AccountID(provider: .plane, id: "ocral"), values: ["workspace": "ocral"])

    // OVERSIRE-524: a file with no mode is Full. An old file keeps working.
    func testModeIsFullWhenAbsent() throws {
        let old = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"repos":[]}"#.utf8))
        XCTAssertNil(old.mode)
        XCTAssertEqual(old.accountsToLoad().count, AppEnvironment.accounts(from: old).count)
        var c = AppConfig(repos: [])
        c.accounts = [plane]
        XCTAssertEqual(c.accountsToLoad().map(\.account.id), ["ocral"])
        c.mode = .full
        XCTAssertEqual(c.accountsToLoad().map(\.account.id), ["ocral"])
        let json = try JSONEncoder().encode(AppConfig(repos: []))
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("\"mode\""), "Full writes no mode key")
    }

    func testClientLoadsNoAccounts() throws {
        var c = AppConfig(repos: ["o/r"], orgs: ["o"])
        c.accounts = [plane]
        c.mode = .client
        XCTAssertTrue(c.accountsToLoad().isEmpty, "no accounts, no repo accounts")
        let back = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.mode, .client)
        XCTAssertEqual(back.accounts?.map(\.account.id), ["ocral"], "the file keeps the accounts")
    }
}

final class LiveSyncTests: XCTestCase {
    private func ev(_ id: String, _ kind: EventKind, _ action: String, _ subject: SubjectRef) -> ProviderEvent {
        ProviderEvent(id: id, provider: "fake", account: AccountID(provider: "fake", id: "o"), kind: kind,
                      action: action, subject: subject, at: Date())
    }

    func testPlanFromEventsOfAnyProvider() {
        let host = AccountID(provider: "fake-host", id: "o")
        let repo = RepoRef(account: host, path: "o/kept", url: URL(string: "https://host.fake/o/kept")!)
        let other = RepoRef(account: host, path: "o/other", url: URL(string: "https://host.fake/o/other")!)
        let tracker = FakeTracker(account: "ws")
        let item = ItemRef(project: tracker.project, id: "i1", key: "FAKE-1", url: URL(string: "https://tracker.fake/FAKE-1")!)
        let plan = RefreshPlan([
            ev("1", .run, "completed", .run(RunRef(account: host, repo: repo, id: "9"))),
            ev("2", .run, "in_progress", .run(RunRef(account: host, repo: repo, id: "10"))),
            ev("3", .change, "updated", .change(ChangeRef(repo: other, number: 3, url: other.url))),
            ev("4", .item, "updated", .item(item)),
        ], resyncs: [AccountID(provider: "fake-tracker", id: "ws2")], knownRepos: ["O/Kept"])
        XCTAssertEqual(plan.repos, ["O/Kept"], "unknown repos drop")
        XCTAssertEqual(plan.completedRuns.map(\.1), ["9"])
        XCTAssertTrue(plan.includePRs)
        XCTAssertEqual(plan.projects.map { "\($0.workspace)/\($0.project ?? "*")" }, ["ws2/*", "ws/p1"])
    }

    func testPlanCollectsCompletedJobRuns() {
        let host = AccountID(provider: "fake-host", id: "o")
        let repo = RepoRef(account: host, path: "o/kept", url: URL(string: "https://host.fake/o/kept")!)
        let other = RepoRef(account: host, path: "o/other", url: URL(string: "https://host.fake/o/other")!)
        func job(_ id: String, _ run: String, _ r: RepoRef, _ action: String) -> ProviderEvent {
            ev(id, .job, action, .job(JobRef(run: RunRef(account: host, repo: r, id: run), id: "j\(id)")))
        }
        let plan = RefreshPlan([
            job("1", "9", repo, "completed"),
            job("2", "10", repo, "in_progress"),
            job("3", "11", other, "completed"),
            job("4", "9", repo, "completed"),
        ], knownRepos: ["O/Kept"])
        XCTAssertEqual(plan.jobRuns.map(\.1), ["9"])
        XCTAssertEqual(plan.startedJobRuns.map(\.1), ["10"])
        XCTAssertEqual(plan.repos, ["O/Kept"])
    }

    func testCIFrameFromHomeSetsWatches() async throws {
        let ci = FakeCI()
        let poller = InterestPoller(providers: { _ in ci }, clock: ManualClock(), degraded: { false })
        _ = poller.events()
        var leads = true
        let feed = CIWatchFeed(poller: poller, tracked: { ["Acme/App"] }, leads: { leads })
        let frame = CIFrame(watches: [CIWatch(repo: "acme/app", ref: "abc", ttl: 600, sha: "abc"),
                                      CIWatch(repo: "other/repo", ref: "def", ttl: 600, sha: "def")])

        feed.received(frame, fromHome: false)
        leads = false
        feed.received(frame, fromHome: true)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(ci.commitPolls.isEmpty, "a member link, or an app that does not lead, sets no watches")

        leads = true
        feed.received(frame, fromHome: true)
        await until("one interest poll") { ci.commitPolls.count == 1 }
        XCTAssertEqual(ci.commitPolls.first?.interest, CIInterest(repo: "Acme/App", sha: "abc"), "only tracked repos, in the spelling of the app")
        await poller.stop()
    }

    func testCommentEventsGiveHints() {
        let tracker = FakeTracker(account: "ws")
        let item = ItemRef(project: tracker.project, id: "i1", key: "FAKE-1", url: URL(string: "https://tracker.fake/FAKE-1")!)
        let plan = RefreshPlan([
            ev("1", .comment, "workitem.comment.created", .item(item)),
            ev("2", .item, "updated", .item(ItemRef(project: tracker.project, id: "i2", key: "FAKE-2", url: URL(string: "https://tracker.fake/FAKE-2")!))),
            ev("3", .item, "workitem.comment.updated", .project(tracker.project)),
        ], knownRepos: [])
        XCTAssertEqual(plan.comments, [CommentHint(workspace: "ws", project: "p1", item: "i1"),
                                       CommentHint(workspace: "ws", project: "p1", item: nil)])
        XCTAssertEqual(plan.projects.map { "\($0.workspace)/\($0.project ?? "*")" }, ["ws/p1"], "the projects are as before")
        let none = RefreshPlan([ev("4", .item, "updated", .item(item))], knownRepos: [])
        XCTAssertTrue(none.comments.isEmpty)
    }

    func testBigTimerEventsRefreshTheirProject() {
        let account = AccountID(provider: "bigtimer", id: "bt.example.com")
        let project = ProjectRef(account: account, id: "9f3c2c1e-0000-4000-8000-000000000001", key: "ACME")
        let item = ItemRef(project: project, id: "i1", key: "ACME-1", url: URL(string: "https://bt.example.com/issues/ACME-1")!)
        func event(_ id: String, _ kind: EventKind, _ action: String) -> ProviderEvent {
            ProviderEvent(id: id, provider: "bigtimer", account: account, kind: kind, action: action, subject: .item(item), at: Date())
        }
        let plan = RefreshPlan([event("1", .item, "updated"), event("2", .comment, "created")], knownRepos: [])
        XCTAssertEqual(plan.projects.map { "\($0.workspace)/\($0.project ?? "*")" }, ["bt.example.com/\(project.id)"])
        XCTAssertEqual(plan.comments, [CommentHint(workspace: "bt.example.com", project: project.id, item: "i1")])
    }

    // OVERSIRE-524: a client reads only the daemons.
    func testClientHasOnlyDaemons() {
        XCTAssertEqual(LiveSync.sourceKinds(mode: .client, cloud: true, fallback: true, daemonReads: false), [.daemons])
        XCTAssertEqual(LiveSync.sourceKinds(mode: .full, cloud: false, fallback: false, daemonReads: false), [.polling, .daemons, .feeds])
        XCTAssertEqual(LiveSync.sourceKinds(mode: .full, cloud: true, fallback: true, daemonReads: false), [.polling, .daemons, .feeds, .cloud, .fallback])
        XCTAssertEqual(LiveSync.sourceKinds(mode: .full, cloud: true, fallback: true, daemonReads: true), [.daemons, .cloud])
        XCTAssertEqual(LiveSync.sourceKinds(mode: .full, cloud: false, fallback: false, daemonReads: true), [.daemons])
        XCTAssertEqual(LiveSync.sourceKinds(mode: .client, cloud: true, fallback: true, daemonReads: true), [.daemons])
    }

    func testTheOldCloudCursorMoves() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "oversire-tests-\(UUID())"))
        defaults.set(42, forKey: "relayCursor")
        let cursors = CursorStore(url: nil)
        LiveSync.migrateCursor(into: cursors, defaults: defaults)
        XCTAssertEqual(cursors[CloudSource.cursorKey]?.rawValue, "42")
        XCTAssertNil(defaults.object(forKey: "relayCursor"))

        defaults.set(7, forKey: "relayCursor")
        LiveSync.migrateCursor(into: cursors, defaults: defaults)
        XCTAssertEqual(cursors[CloudSource.cursorKey]?.rawValue, "42", "a newer cursor stays")
    }
}
