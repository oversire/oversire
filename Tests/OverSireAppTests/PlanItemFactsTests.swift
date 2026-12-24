import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The data of the Map design for the tests of the tip, the strip and the pane. Today is Nov 18, 2026.
/// 431 and 440 → 432 → 435 → 436 is the critical path. 433 waits on TREBI-917 of a watched project. 441 unblocks
/// SLING-940 of a project that is not watched. 492 is a sub-item of 491.
struct PlanMapSample {
    static let calendar = Calendar.current
    static let today = calendar.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 12))!
    static let ref = ProjectRef(workspace: "w", id: "oversire")
    static let trebi = ProjectRef(workspace: "w", id: "trebi")
    static let sling = ProjectRef(workspace: "w", id: "sling")
    static let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")
    static let backlog = StatusOption(id: "backlog", name: "Backlog", color: "", group: "backlog")
    static let done = StatusOption(id: "done", name: "Done", color: "", group: "completed")

    let data: TestAppData
    let plan: PlanModel
    /// One sample for each test that reads it. A store costs time to make and to release.
    static let shared = PlanMapSample()

    static func key(_ n: Int) -> String { "OVERSIRE-\(n)" }

    static func ref(_ key: String, _ project: ProjectRef) -> ItemRef {
        ItemRef(project: project, id: key.lowercased(), key: key, url: URL(string: "https://plane/\(key)")!)
    }

    private static func ymd(_ d: Int) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: calendar.date(byAdding: .day, value: d, to: today)!)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private static func item(_ n: Int, _ epic: String?, _ status: StatusOption, _ title: String, days: Int? = nil, parent: Int? = nil) -> Item {
        let fields: [String: String] = days.map { ["Start": ymd(0), "Due": ymd($0 - 1)] } ?? [:]
        return Item(id: "i\(n)", key: key(n), title: title, url: "https://plane/OVERSIRE-\(n)", statusOptionId: status.id, fields: fields,
                    assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: today, activityAt: today, commentCount: 0,
                    lastComment: nil, mentionsMe: false, parentId: parent.map { "i\($0)" }, epicId: epic.map(EpicID.init(rawValue:)))
    }

    init() {
        let d = TestAppData()
        // No real timer runs in a test: the store gets timers that fire by hand.
        let timers = ManualTimers()
        d.projectStore.after = { timers.after($0, false, $1) }
        let epics = [
            Epic(id: EpicID(rawValue: "cs"), title: "Cloud store", state: .active, url: "u", project: Self.ref),
            Epic(id: EpicID(rawValue: "mc"), title: "Mobile client", state: .planned, url: "u", project: Self.ref),
            Epic(id: EpicID(rawValue: "c2"), title: "Contract v2", state: .planned, url: "u", project: Self.ref),
        ]
        let items = [
            Self.item(431, "cs", Self.todo, "Store schema", days: 2), Self.item(432, "cs", Self.todo, "Sync from Mac", days: 3),
            Self.item(433, "cs", Self.todo, "Conflict rules", days: 2), Self.item(434, "cs", Self.todo, "Conflict tests", days: 2),
            Self.item(439, "cs", Self.todo, "Conflict plan", days: 2),
            Self.item(435, "mc", Self.todo, "Status feed", days: 3), Self.item(436, "mc", Self.backlog, "Push alerts", days: 2),
            Self.item(437, "mc", Self.backlog, "Approve from phone", days: 2),
            Self.item(440, "c2", Self.todo, "Rename fields", days: 2), Self.item(441, "c2", Self.todo, "Schema check in CI", days: 1),
            Self.item(490, nil, Self.todo, "Docs pass", days: 7), Self.item(491, nil, Self.todo, "Release"),
            Self.item(492, nil, Self.todo, "Release notes", days: 2, parent: 491),
        ]
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: Self.ref, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                                   statusOptions: [Self.todo, Self.backlog, Self.done], items: items, fetchedAt: Self.today, epics: epics)
        d.projectStore.seed(snap)
        let blocks: [Int: [Int]] = [432: [431, 440], 433: [432], 434: [433], 439: [433], 435: [432], 436: [435], 441: [440]]
        for (n, by) in blocks {
            d.projectStore.relations.seed(Self.key(n), by.map { ItemRelation(kind: .blockedBy, item: Self.ref(Self.key($0), Self.ref)) })
        }
        // A blocker in a watched project, with its item loaded, and a dependent in a project that is not watched.
        /// Adds a relation to the ones that the key has.
        func add(_ key: String, _ relation: ItemRelation) {
            d.projectStore.relations.seed(key, (d.projectStore.relations.byKey[key] ?? []) + [relation])
        }
        add(Self.key(433), ItemRelation(kind: .blockedBy, item: Self.ref("TREBI-917", Self.trebi)))
        add(Self.key(441), ItemRelation(kind: .blocks, item: Self.ref("SLING-940", Self.sling)))
        let trebiItem = Item(id: "trebi-917", key: "TREBI-917", title: "Hub schema", url: "", statusOptionId: Self.todo.id, fields: [:],
                             assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Self.today, activityAt: Self.today,
                             commentCount: 0, lastComment: nil, mentionsMe: false)
        d.projectStore.seed(ProjectSnapshot(summary: ProjectSummary(ref: Self.trebi, identifier: "TREBI", title: "Trebi", url: "", closed: false),
                                            statusOptions: [Self.todo, Self.done], items: [trebiItem], fetchedAt: Self.today))
        data = d
        plan = PlanModel.build(data: d, snap: snap, controls: PlanControls(), today: Self.today)
    }
}

@MainActor
final class PlanItemFactsTests: XCTestCase {
    private var plan: PlanModel!

    /// The tip needs fonts and the appearance of the app.
    override class func setUp() {
        _ = NSApplication.shared
        super.setUp()
    }

    override func setUp() {
        super.setUp()
        plan = PlanMapSample.shared.plan
    }

    private func facts(_ n: Int) -> PlanItemFacts { PlanItemFacts(key: PlanMapSample.key(n), model: plan, showCritical: true)! }

    /// "Dec 20 – Dec 21" in the en_US locale, with a fixed today.
    func testSlackTagAndForecast() {
        XCTAssertEqual(plan.schedule.end, 10, "the demo schedule: Nov 18 plus 10 days")
        let critical = facts(431)
        XCTAssertEqual(critical.slack, "◆ critical")
        XCTAssertEqual(critical.forecast, "\(plan.date(0)) – \(plan.date(1))")
        XCTAssertEqual(facts(490).slack, "slack 3 d", "7 days of 10: 3 days of slack")
        XCTAssertEqual(facts(490).forecast, "\(plan.date(0)) – \(plan.date(6))")
        XCTAssertEqual(facts(432).forecast, "\(plan.date(2)) – \(plan.date(4))", "the forecast starts when its blockers end")
        XCTAssertNil(critical.parent)
        XCTAssertEqual(facts(492).parent, "part of 491", "a sub-item names its parent")
    }

    func testUnblocksLater() {
        let f = facts(432)
        XCTAssertEqual(f.blocks.map(\.key), ["OVERSIRE-433", "OVERSIRE-435"], "2 direct")
        XCTAssertEqual(f.unblocksLater, 3, "5 downstream: 433, 435, 434, 439 and 436")
        XCTAssertEqual(facts(436).unblocksLater, 0)
        XCTAssertTrue(f.unblocksOutside.isEmpty)
        XCTAssertEqual(facts(441).unblocksOutside.map(\.key), ["SLING-940"], "the item unblocks an item of another project")
        XCTAssertEqual(facts(441).unblocksOutside.first?.sub, "other project · state unknown")
    }

    func testWaitsOutsideNote() {
        let f = facts(433)
        XCTAssertTrue(f.waitsOutside)
        XCTAssertEqual(f.waits.last?.key, "TREBI-917")
        XCTAssertEqual(f.waits.last?.sub, "other project · open", "the blocker is loaded and open")
        XCTAssertFalse(facts(432).waitsOutside, "432 waits on items of this project only")
        let tip = PlanItemTip(.item(PlanMapSample.key(433)), model: plan, showCritical: true, jump: { _ in })
        let callout = tip.descendant { $0.accessibilityLabel() == PlanOutsideFacts.waitsNote }
        XCTAssertNotNil(callout, "the tip says that the forecast does not count the blocker")
    }

    func testOutsideFactsUnknownState() {
        let sling = PlanOutsideFacts(key: "sling-940", model: plan)!
        XCTAssertEqual(sling.key, "SLING-940")
        XCTAssertEqual(sling.project, "SLING", "no snapshot is loaded, so the prefix of the key names the project")
        XCTAssertNil(sling.title)
        XCTAssertEqual(sling.state, "state unknown")
        XCTAssertFalse(sling.watched)
        XCTAssertEqual(sling.waitsOn, ["OVERSIRE-441"], "441 unblocks it")
        XCTAssertEqual(sling.blocks, [])

        let trebi = PlanOutsideFacts(key: "TREBI-917", model: plan)!
        XCTAssertEqual(trebi.project, "Trebi")
        XCTAssertEqual(trebi.title, "Hub schema")
        XCTAssertEqual(trebi.state, "Todo")
        XCTAssertTrue(trebi.watched)
        XCTAssertEqual(trebi.blocks, ["OVERSIRE-433"], "433 waits on it")
        XCTAssertEqual(trebi.waitsOn, [])

        XCTAssertNil(PlanOutsideFacts(key: "OVERSIRE-433", model: plan), "a node of the project is not an outside item")
        XCTAssertNil(PlanOutsideFacts(key: "SLING-1", model: plan), "no link to the project")
    }

    /// The tip of an outside item names the project and the state. Its links go to the items of the project.
    func testOutsideTipLinksToTheProject() {
        var jumps: [String] = []
        let tip = PlanItemTip(.outside("SLING-940"), model: plan, showCritical: true, jump: { jumps.append($0) })
        XCTAssertEqual(tip.accessibilityLabel(), "SLING-940, item, SLING, state unknown")
        let link = tip.descendant { $0.accessibilityLabel()?.hasPrefix("Go to OVERSIRE-441 ") == true } as? ActionButton
        XCTAssertNotNil(link, "the tip links to 441, the item that it waits on")
        link?.onClick?()
        XCTAssertEqual(jumps, ["OVERSIRE-441"])
        let blocker = PlanItemTip(.outside("TREBI-917"), model: plan, showCritical: true, jump: { _ in })
        XCTAssertEqual(blocker.accessibilityLabel(), "TREBI-917, Hub schema, Trebi, Todo")
        XCTAssertNotNil(blocker.descendant { $0.accessibilityLabel()?.contains("does not wait for this item") == true },
                        "a blocker says that the forecast does not wait for it")
    }
}
