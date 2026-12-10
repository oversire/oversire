import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

final class ProjectPageGroupsTests: XCTestCase {
    func testDoneParentWithOpenSubItemsListsAsStarted() {
        let now = Date()
        let todo = StatusOption(id: "t", name: "Todo", color: "", group: "unstarted")
        let doing = StatusOption(id: "p", name: "In Progress", color: "", group: "started")
        let done = StatusOption(id: "d", name: "Done", color: "", group: "completed")
        func item(_ id: String, _ state: String, parent: String? = nil) -> Item {
            Item(id: id, key: "A-\(id)", title: "T\(id)", url: "u", statusOptionId: state, fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: now, activityAt: now, commentCount: 0, lastComment: nil,
                 mentionsMe: false, parentId: parent)
        }
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ProjectRef(workspace: "w", id: "p"), identifier: "A", title: "A", url: "", closed: false),
                                   statusOptions: [todo, doing, done],
                                   items: [item("1", "d"), item("2", "t", parent: "1"), item("3", "d"), item("4", "p")],
                                   fetchedAt: now)
        let groups = ProjectPage.statusGroups(snap, snap.rootItems, showDone: true, hideDoneAfterDays: 0)
        let ids = Dictionary(uniqueKeysWithValues: groups.map { ($0.0.id, $0.1.map(\.id)) })
        XCTAssertEqual(ids["p"], ["4", "1"], "the Done parent with an open sub-item lists with In Progress")
        XCTAssertEqual(ids["d"], ["3"])
        XCTAssertEqual(ids["t"], [])
    }

    func testGroupByEpic() {
        let snap = EpicFixture.snap()
        let groups = ProjectPage.epicGroups(snap: snap, items: snap.items)
        XCTAssertEqual(groups.map(\.title), ["Review desk", "Epics", "Planned", "Old", "No epic"], "open epics by target date, a done epic, then No epic")
        XCTAssertEqual(groups.map(\.id), ["desk", "e2", "plan", "old", "none"])
        XCTAssertEqual(groups.map(\.items.count), [8, 1, 0, 1, 2])
        XCTAssertNil(groups.last?.epic)
        let desk = groups[0].epic
        XCTAssertEqual(desk?.done, 6)
        XCTAssertEqual(desk?.total, 8)
        XCTAssertNotNil(desk?.lateDays)
        XCTAssertEqual(groups.last?.items.map(\.key), ["ENG-11", "ENG-12"], "an item of an unknown epic lands in No epic")
        let mine = ProjectPage.epicGroups(snap: snap, items: snap.items.filter { $0.key == "ENG-9" })
        XCTAssertEqual(mine.map(\.items.count), [0, 1, 0], "the filter drops items; the open epics stay")
    }

    func testGroupByHiddenInBoardOrWithoutEpics() {
        let with = EpicFixture.snap(), without = EpicFixture.snap(epics: false)
        XCTAssertTrue(ProjectPage.showsGroupBy(snap: with, board: false))
        XCTAssertFalse(ProjectPage.showsGroupBy(snap: with, board: true))
        XCTAssertFalse(ProjectPage.showsGroupBy(snap: without, board: false))
        XCTAssertTrue(ProjectPage.groupsByEpic(snap: with, board: false, preferred: true))
        XCTAssertFalse(ProjectPage.groupsByEpic(snap: with, board: false, preferred: false))
        XCTAssertFalse(ProjectPage.groupsByEpic(snap: with, board: true, preferred: true), "the board keeps the status columns")
        XCTAssertFalse(ProjectPage.groupsByEpic(snap: without, board: false, preferred: true))
    }
}

@MainActor
final class ProjectListEpicRowTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var savedTab: Any?

    override func setUp() {
        _ = NSApplication.shared
        suite = "oversire-fold-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        savedTab = UserDefaults.standard.object(forKey: ProjectTab.key)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        UserDefaults.standard.set(savedTab, forKey: ProjectTab.key)
    }

    private func page(_ snap: ProjectSnapshot, folded: Bool?) -> ProjectPage {
        let d = TestAppData()
        d.projectStore.seed(snap)
        let page = ProjectPage(.project(snap.summary.identifier), data: d, router: Router())
        page.foldDefaults = defaults
        page.showList(folded: folded, showDone: true)
        return page
    }

    private func card(_ page: ProjectPage) -> StickyListCard {
        let row = page.sections()?.first { $0.id == "items" }?.rows.first { $0.id == "table" }
        let card = row!.make() as! StickyListCard
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        card.translatesAutoresizingMaskIntoConstraints = false
        win.contentView!.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: win.contentView!.leadingAnchor), card.trailingAnchor.constraint(equalTo: win.contentView!.trailingAnchor),
            card.topAnchor.constraint(equalTo: win.contentView!.topAnchor), card.bottomAnchor.constraint(equalTo: win.contentView!.bottomAnchor),
        ])
        win.contentView!.layoutSubtreeIfNeeded()
        withExtendedLifetime(win) {}
        return card
    }

    private func all<V: NSView>(_ type: V.Type, in v: NSView) -> [V] {
        ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { all(type, in: $0) }
    }

    func testToggleAllFoldsAndOpens() {
        XCTAssertEqual(ProjectPage.toggleAll(["a", "b"], folded: []), ["a", "b"])
        XCTAssertEqual(ProjectPage.toggleAll(["a", "b"], folded: ["a"]), ["a", "b"], "some folded: fold all")
        XCTAssertEqual(ProjectPage.toggleAll(["a", "b"], folded: ["a", "b"]), [])
        XCTAssertEqual(ProjectPage.toggleAll([], folded: []), [])
    }

    func testEpicRowAlignsWithItemRows() {
        let card = card(page(EpicFixture.snap(), folded: false))
        let heads = all(ColumnGroupHead.self, in: card.list), lines = all(ItemLine.self, in: card.list)
        XCTAssertFalse(heads.isEmpty)
        XCTAssertFalse(lines.isEmpty)
        func x(_ v: NSView, _ col: String, _ root: NSView) -> CGFloat? {
            let box = (v as? ColumnGroupHead)?.cells.boxes[col] ?? (v as? ItemLine)?.cells.boxes[col]
            return box.map { root.convert($0.bounds, from: $0).minX }
        }
        for col in ["status", "key", "sub", "session", "who"] {
            let line = x(lines[0], col, card)
            XCTAssertNotNil(line, col)
            for h in heads { XCTAssertEqual(x(h, col, card), line, "\(col) of an epic row lines up with the item rows") }
        }
        let old = heads.first { $0.accessibilityLabel()?.hasPrefix("Old") == true }
        XCTAssertNotNil(old)
        let words = old.map { all(NSButton.self, in: $0).map(\.title) } ?? []
        XCTAssertEqual(words, ["Old"], "the done epic row has only the title link, no Open or Close epic button")
    }

    func testFoldStateKeptPerProject() {
        let snap = EpicFixture.snap()
        _ = page(snap, folded: true)
        XCTAssertFalse(defaults.stringArray(forKey: ProjectPage.foldKey("ENG"))?.isEmpty ?? true)
        XCTAssertNil(defaults.stringArray(forKey: ProjectPage.foldKey("OPS")))

        let again = card(page(snap, folded: nil))
        XCTAssertTrue(all(ItemLine.self, in: again.list).isEmpty, "a new page for ENG reads the folded groups")
        XCTAssertFalse(all(ColumnGroupHead.self, in: again.list).isEmpty)

        let ops = ProjectSnapshot(summary: ProjectSummary(ref: ProjectRef(workspace: "w", id: "p2"), identifier: "OPS", title: "Ops", url: "", closed: false),
                                  statusOptions: snap.statusOptions, items: snap.items, fetchedAt: snap.fetchedAt, epics: snap.epics)
        XCTAssertFalse(all(ItemLine.self, in: card(page(ops, folded: nil)).list).isEmpty, "another project is not folded")
    }
}
