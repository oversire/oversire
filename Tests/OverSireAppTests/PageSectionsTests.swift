import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The rows of single pages: stable ids, and a hash that changes only for the row that changed.
final class PageSectionsTests: XCTestCase {
    private func ids(_ s: [PageSection]?) -> [String] { PageSection.flatten(s ?? []).map(\.id) }

    private func pr(_ n: Int, title: String = "Fix", mine: Bool = false) -> ChangeRequest {
        ChangeRequest(number: n, title: title, state: "OPEN", author: .init(login: "a"), headRefName: "b\(n)", baseRefName: "main", url: "",
                      createdAt: "2026-10-20T09:00:00Z", updatedAt: "2026-10-20T10:00:00Z", reviewDecision: nil, additions: 1,
                      deletions: 0, isDraft: false, labels: [], body: nil, mine: mine)
    }

    private func listRows(_ page: Page, section: String, row: String) -> PageRow? {
        page.sections()?.first { $0.id == section }?.rows.first { $0.id == row }
    }

    /// The ids of the rows in the runs table.
    private func tableIds(_ page: Page) -> [String] {
        (listRows(page, section: "runs", row: "list")!.make() as! StickyListCard).reconciler.ids
    }

    func testRunsPageChangesOnlyTheChangedRun() {
        let data = TestAppData()
        data.grouped = [("o/a", [Run.sample(1), Run.sample(2)]), ("o/b", [Run.sample(3)])]
        let page = RunsPage(.runs(.all), data: data, router: Router())
        let before = page.sections()!
        data.grouped[1] = ("o/b", [Run.sample(3, status: "in_progress", conclusion: nil)])
        let after = page.sections()!
        XCTAssertNotEqual(PageSection.fingerprint(before), PageSection.fingerprint(after))
        XCTAssertEqual(ids(before), ids(after))
        XCTAssertTrue(page.watches.contains(.runs))
        XCTAssertFalse(page.watches.contains(.logs))
    }

    private var savedDefaults: UserDefaults?

    override func setUp() {
        savedDefaults = RunsPage.defaults
        RunsPage.defaults = UserDefaults(suiteName: "oversire-tests-\(UUID())")!
    }

    override func tearDown() { RunsPage.defaults = savedDefaults ?? .standard }

    func testRunsPageSameDataSameFingerprint() throws {
        let data = TestAppData()
        data.grouped = [("o/a", [Run.sample(1)])]
        data.verify.set(findings: [], runs: [try sampleRun("vr_1", state: .failed, repo: "o/a"), try sampleRun("vr_2", state: .running)], available: [])
        let page = RunsPage(.runs(.all), data: data, router: Router())
        XCTAssertEqual(PageSection.fingerprint(page.sections()!), PageSection.fingerprint(page.sections()!))
    }

    func testRunsPageHasOneTableForBothKinds() throws {
        let data = TestAppData()
        data.grouped = [("o/a", [Run.sample(1)])]
        var v = try sampleRun("vr_1", state: .passed, repo: "o/a")
        v.startedAt = Date()
        data.verify.set(findings: [], runs: [v], available: [])
        let page = RunsPage(.runs(.all), data: data, router: Router())
        let sections = page.sections()!
        XCTAssertNil(sections.first { $0.id == "verify" })
        XCTAssertEqual(tableIds(page), ["vr_1", "o/a#1"])
    }

    func testRunsPageSourceFilterPersists() throws {
        let data = TestAppData()
        data.grouped = [("o/a", [Run.sample(1)])]
        data.verify.set(findings: [], runs: [try sampleRun("vr_1", state: .passed, repo: "o/a")], available: [])
        RunsPage.defaults.set("verify", forKey: "runsSource")
        let page = RunsPage(.runs(.all), data: data, router: Router())
        XCTAssertEqual(tableIds(page), ["vr_1"])
    }

    func testPRsPageRowIdsAreRepoAndNumber() {
        let data = TestAppData()
        data.prGrouped = [("o/a", [pr(7), pr(8, mine: true)])]
        let page = PRsPage(.prs, data: data, router: Router())
        let list = listRows(page, section: "prs", row: "table")
        XCTAssertNotNil(list)
        let before = list!.hash
        data.prGrouped = [("o/a", [pr(7, title: "Fix it"), pr(8, mine: true)])]
        XCTAssertNotEqual(listRows(page, section: "prs", row: "table")!.hash, before)
        XCTAssertFalse(page.watches.contains(.queue))
    }

    func testRunPageWatchesItsRepoOnly() {
        let data = TestAppData()
        data.grouped = [("o/a", [Run.sample(1)])]
        let page = RunPage(.run(repo: "o/a", id: "1"), data: data, router: Router())
        XCTAssertEqual(page.shownRepos, ["o/a"])
        let print = page.fingerprint()
        XCTAssertEqual(print, page.fingerprint())
        data.grouped = [("o/a", [Run.sample(1, status: "in_progress", conclusion: nil)])]
        XCTAssertNotEqual(print, page.fingerprint())
    }

    func testItemPageWatchesItsItem() {
        let page = ItemPage(.item("SLING-4", .overview), data: TestAppData(), router: Router())
        XCTAssertTrue(page.shownItems?.contains("SLING-4") == true)
        XCTAssertTrue(page.watches.contains(.relations))
        let session = ItemPage(.item("SLING-4", .subitems), data: TestAppData(), router: Router())
        XCTAssertFalse(session.watches.contains(.relations))
    }

    func testQueueIndexEmptyHasStableRows() {
        let page = QueueIndexPage(.work(.lanes), data: TestAppData(), router: Router())
        let a = page.sections()!, b = page.sections()!
        XCTAssertEqual(PageSection.fingerprint(a), PageSection.fingerprint(b))
        XCTAssertTrue(ids(a).contains("queues/empty"))
    }

    /// OVERSIRE-1095: a row of Work › Queues opens Plan › Queue of its project.
    @MainActor
    func testQueueIndexRowOpensPlanQueue() throws {
        _ = NSApplication.shared
        let d = TestAppData()
        let ref = ProjectRef(account: AccountID(provider: "plane", id: "ws"), id: "p1", key: "SLING")
        let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")
        let items = (1...3).map { n in
            Item(id: "i\(n)", key: "SLING-\(n)", title: "Item \(n)", url: "", statusOptionId: todo.id, fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false),
                                   statusOptions: [todo], items: items, fetchedAt: Date())
        d.projectStore.seed(snap)
        d.projectStore.track([snap.summary], live: [])
        let saved = AGENTS
        defer { AGENTS = saved; ProjectPage.pending = [:] }
        d.queue.seed(QueueLane(project: ref.storeKey, identifier: "SLING",
                               entries: items.prefix(2).map { QueueEntry(key: $0.key, title: $0.title, added: Date()) }))
        AGENTS.slots[ref.storeKey] = 2
        let router = Router()
        let page = QueueIndexPage(.work(.lanes), data: d, router: router)
        let sections = page.sections()!
        XCTAssertEqual(ids(sections), ["top/header", "queues/list"], "one list with the projects that have a queue")
        let list = try XCTUnwrap(listRows(page, section: "queues", row: "list"))
        let row = try XCTUnwrap((list.make() as? ListCard)?.list.arrangedSubviews.first as? Row)
        XCTAssertEqual(row.accessibilityLabel(), "SLING: 0 of 2 slots busy, 3 up next. Opens Plan › Queue")
        XCTAssertTrue(row.accessibilityPerformPress(), "Return and Space open the row")
        XCTAssertEqual(router.current, .project("SLING"))
        XCTAssertEqual(ProjectPage.pending["SLING"], PlanFocus(segment: .queue, key: nil, epic: nil), "the project page opens on Plan › Queue")
    }

    func testProjectPageMissingProject() {
        let page = ProjectPage(.project("NOPE"), data: TestAppData(), router: Router())
        XCTAssertEqual(ids(page.sections()), ["top/header", "top/lookup"])
    }

    @MainActor
    func testProjectPageHasAPlanePart() {
        let d = TestAppData()
        let page = ProjectPage(.project("SLING"), data: d, router: Router())
        XCTAssertTrue(page.parts.isEmpty, "an untracked project has no part")
        let ref = ProjectRef(account: AccountID(provider: "plane", id: "ws"), id: "p1", key: "SLING")
        d.projectStore.track([ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false)], live: [])
        XCTAssertEqual(page.parts.map(\.id), ["plane"])
        XCTAssertEqual(page.parts.first?.title, "Plane project SLING")
    }
}

final class PopoverReconcileTests: XCTestCase {
    override func setUp() { _ = NSApplication.shared }

    private func panel(_ bus: ChangeBus, tab: Tab = .actions) -> TabVC {
        let vc = TabVC(grouped: [], prGrouped: [], updated: Date(), loading: false, tab: tab, repo: nil, bus: bus)
        _ = vc.view
        return vc
    }

    func testOtherTabDataDoesNotRebuild() {
        let clock = ManualSchedule()
        let bus = ChangeBus(schedule: clock.schedule)
        let vc = panel(bus)
        XCTAssertEqual(vc.builds, 1)
        bus.post(DataChange(.projects))
        clock.advance(1)
        XCTAssertEqual(vc.builds, 1)
        bus.post(DataChange(.runs, repos: ["o/a"]))
        clock.advance(1)
        XCTAssertEqual(vc.builds, 2)
    }

    func testProjectsTabWatchesProjects() {
        let clock = ManualSchedule()
        let bus = ChangeBus(schedule: clock.schedule)
        let vc = panel(bus, tab: .projects)
        bus.post(DataChange(.runs))
        clock.advance(1)
        XCTAssertEqual(vc.builds, 1)
        bus.post(DataChange(.projects, projects: ["ocral/p1"]))
        clock.advance(1)
        XCTAssertEqual(vc.builds, 2)
    }

    @MainActor
    func testLimitsChangeRebuildsOnlyTheLimitsTab() throws {
        let saved = TABS
        defer { TABS = saved }
        TABS.limits = true
        let clock = ManualSchedule()
        let bus = ChangeBus(schedule: clock.schedule)
        let book = LimitsBook(clock: { LimitsFixture.t0 }, bus: bus)
        func make(_ tab: Tab) -> TabVC {
            let vc = TabVC(grouped: [], prGrouped: [], updated: Date(), loading: false, tab: tab, repo: nil, bus: bus)
            vc.limits = book
            _ = vc.view
            return vc
        }
        let limits = make(.limits), actions = make(.actions)
        let i = try XCTUnwrap(Tab.visible.firstIndex(of: .limits))
        XCTAssertEqual(actions.tabBar?.label(forSegment: i), "Limits")
        book.set(page: try LimitsTabTests.page(), sessions: [], status: .ok, frozen: true)
        clock.advance(1)
        XCTAssertEqual(limits.builds, 2)
        XCTAssertEqual(actions.builds, 1)
        XCTAssertEqual(actions.tabBar?.label(forSegment: i), "Limits ■")
    }

    func testPollWithNoChangeDoesNotRebuild() {
        let vc = panel(ChangeBus(schedule: { _, _ in }))
        vc.update(grouped: [], prGrouped: [], updated: Date(), loading: false)
        XCTAssertEqual(vc.builds, 1)
        vc.update(grouped: [], prGrouped: [], updated: Date(), loading: true)
        XCTAssertEqual(vc.builds, 2)
    }
}

/// The window tells a page when it comes to the front (OVERSIRE-463).
final class PageViewedTests: XCTestCase {
    private final class Counting: Page {
        var views = 0
        override func viewed() { views += 1 }
    }

    @MainActor
    func testDisplayOfARouteInAVisibleWindowCallsViewed() {
        _ = NSApplication.shared
        var pages: [Counting] = []
        let w = AppWindow(data: TestAppData()) { r, d, router in
            let p = Counting(r, data: d, router: router)
            pages.append(p)
            return p
        }
        defer { w.window?.orderOut(nil) }
        w.window?.orderFront(nil)
        XCTAssertNil(w.frontProject)
        w.go(.project("SLING"))
        XCTAssertEqual(pages.last?.views, 1)
        XCTAssertEqual(w.frontProject, "SLING")
        w.go(.project("SLING"))
        XCTAssertEqual(pages.last?.views, 2, "the same page counts as a view")
        w.window?.orderOut(nil)
        XCTAssertNil(w.frontProject)
        w.go(.project("OTHER"))
        XCTAssertEqual(pages.last?.views, 0, "a hidden window gives no view")
    }
}
