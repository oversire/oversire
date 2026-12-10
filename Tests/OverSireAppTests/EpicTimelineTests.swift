import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class EpicTimelineTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private let epic = "EPIC-A"

    private func row(_ id: String, _ kind: Event.Kind, item: String, parent: String? = nil, at: TimeInterval = 0, actor: String = "ada") -> Event {
        Event(seq: 1, seenAt: t0, draft: EventDraft(id: id, at: t0.addingTimeInterval(at), kind: kind, item: item, parentItem: parent, actorType: .human, actor: actor,
                                                    via: "t", summary: "\(kind.rawValue) \(item)"))
    }

    private func lines(_ epicRows: [Event], _ memberRows: [Event] = [], members: Set<String> = ["SLING-1"], scope: EpicTimeline.Scope = .items) -> [EpicTimeline.Line] {
        EpicTimeline.lines(epicKey: epic, epicRows: epicRows, memberRows: memberRows, members: members, scope: scope)
    }

    func testFoldsSameMinuteAdds() {
        let adds = [687, 689, 183, 686, 688].enumerated().map { row("a\($0.offset)", .epicItemAdded, item: "SLING-\($0.element)", parent: epic, at: Double($0.offset)) }
        let out = lines(adds)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].text, "Added 5 items: SLING-687, 689, 183, 686, 688")
        XCTAssertEqual(out[0].item, epic)
        XCTAssertEqual(out[0].who, "ada")
    }

    func testAddsInOtherMinutesStaySeparate() {
        let out = lines([row("a", .epicItemAdded, item: "SLING-1", parent: epic), row("b", .epicItemAdded, item: "SLING-2", parent: epic, at: 120)])
        XCTAssertEqual(out.map(\.id), ["b", "a"])
    }

    func testRemoveAndReAddCancel() {
        let out = lines([row("r", .epicItemRemoved, item: "SLING-1", parent: epic, at: 1), row("a", .epicItemAdded, item: "SLING-1", parent: epic, at: 2)])
        XCTAssertTrue(out.isEmpty)
    }

    func testCancelKeepsTheOtherKeys() {
        let out = lines([row("r", .epicItemRemoved, item: "SLING-1", parent: epic), row("a1", .epicItemAdded, item: "SLING-1", parent: epic),
                         row("a2", .epicItemAdded, item: "SLING-2", parent: epic)])
        XCTAssertEqual(out.map(\.id), ["a2"], "one add stays as its own row")
    }

    func testScopeEpicOnlyHidesMemberRows() {
        let state = row("s", .itemStateChanged, item: "SLING-1", at: 5)
        let created = row("c", .epicCreated, item: epic)
        XCTAssertEqual(lines([created], [state], scope: .epic).map(\.id), ["c"])
        XCTAssertEqual(lines([created], [state], scope: .items).map(\.id), ["s", "c"])
    }

    func testViewsAreNotNews() {
        XCTAssertTrue(lines([], [row("v", .itemViewed, item: "SLING-1")]).isEmpty)
    }

    func testSubItemIsIndented() {
        let out = lines([], [row("m", .itemStateChanged, item: "SLING-1", at: 1), row("s", .itemStateChanged, item: "SLING-9", parent: "SLING-1", at: 2),
                             row("e", .epicUpdated, item: epic, at: 3)])
        XCTAssertEqual(out.map(\.indent), [false, true, false])
    }

    func testNewestFirstAndLimit() {
        let rows = (0..<5).map { row("r\($0)", .commentCreated, item: "SLING-1", at: Double($0) * 100) }
        let out = EpicTimeline.lines(epicKey: epic, epicRows: [], memberRows: rows, members: ["SLING-1"], scope: .items, limit: 2)
        XCTAssertEqual(out.map(\.id), ["r4", "r3"])
    }

    func testScopeIsKeptPerEpic() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "EpicTimelineTests"))
        d.removePersistentDomain(forName: "EpicTimelineTests")
        XCTAssertEqual(EpicTimeline.scope(for: "EPIC-A", defaults: d), .items)
        EpicTimeline.setScope(.epic, for: "EPIC-A", defaults: d)
        XCTAssertEqual(EpicTimeline.scope(for: "epic-a", defaults: d), .epic)
        XCTAssertEqual(EpicTimeline.scope(for: "EPIC-B", defaults: d), .items)
        d.removePersistentDomain(forName: "EpicTimelineTests")
    }
}

@MainActor
final class EpicPageTimelineTests: XCTestCase {
    private func buttons(_ v: NSView) -> [ActionButton] { ((v as? ActionButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }

    override func tearDown() {
        JOURNAL.reads = true
        EPIC_BURNUPS.enabled = true
        super.tearDown()
    }

    func testItemKeyOpensTheItem() throws {
        let d = TestAppData()
        d.projectStore.seed(EpicFixture.snap())
        let router = Router()
        let page = EpicPage(.epic("ENG", EpicFixture.deskId.rawValue, .timeline), data: d, router: router)
        let key = try XCTUnwrap(d.projectStore.epic("ENG", EpicFixture.deskId)).epic.eventKey
        let at = Date()
        JOURNAL.reads = false
        EPIC_BURNUPS.enabled = false
        JOURNAL.seed(key, [Event(seq: 1, seenAt: at, draft: EventDraft(id: "c", at: at, kind: .epicCreated, item: key, actorType: .human, actor: "ada", via: "t", summary: "Review desk"))])
        EPIC_BURNUPS.seed(key, [Event(seq: 2, seenAt: at, draft: EventDraft(id: "s", at: at, kind: .itemStateChanged, item: "ENG-1", actorType: .human, actor: "ada",
                                                                            via: "t", summary: "ENG-1 moved to Done"))])
        let rows = try XCTUnwrap(page.sections()?.last?.rows)
        let view = try XCTUnwrap(rows.first { $0.id == "timeline" }).make()
        let link = try XCTUnwrap(buttons(view).first { $0.title == "ENG-1" })
        link.onClick?()
        XCTAssertEqual(router.current, .item("ENG-1", .overview))
    }
}
