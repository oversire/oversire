import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class EpicBoardTests: XCTestCase {
    private let none: (String) -> (needsInput: Bool, working: Bool) = { _ in (false, false) }

    /// Four epics: e1 active with an open item, e2 with all items done, e3 planned with no item, e4 done.
    private func rig() async throws -> (EpicRig, ProjectSnapshot) {
        let rig = try await EpicRig(items: 3, epics: ["Active", "Ready", "Planned", "Finished"], tracking: false)
        let past = Date().addingTimeInterval(-3 * 86_400)
        let e = try await rig.fake.epics(in: rig.fake.project)
        _ = try await rig.fake.updateEpic(e[0], EpicPatch(state: .active, targetDate: past))
        _ = try await rig.fake.updateEpic(e[1], EpicPatch(state: .active))
        _ = try await rig.fake.updateEpic(e[2], EpicPatch(state: .planned))
        _ = try await rig.fake.updateEpic(e[3], EpicPatch(state: .done))
        try await rig.fake.setEpic(e[0].id, for: rig.items[0])
        try await rig.fake.setEpic(e[1].id, for: rig.items[1])
        try await rig.fake.update(rig.items[1], ItemPatch(status: "s-done"))
        try await rig.track()
        let found = await rig.snapshot()
        let snap = try XCTUnwrap(found)
        return (rig, snap)
    }

    func testSections() async throws {
        let (_, snap) = try await rig()
        // Auto-close off: nothing is marked, so the ready epic stays in Ready to close.
        let groups = EpicBoard.build([snap], filter: .init(), sessions: none, autoClosed: { _ in nil }, now: Date())
        XCTAssertEqual(groups.map(\.0), [.inProgress, .readyToClose, .planned])
        XCTAssertEqual(groups[0].1.map(\.epic.title), ["Active"])
        XCTAssertEqual(groups[1].1.map(\.epic.title), ["Ready"])
        let all = EpicBoard.build([snap], filter: .init(showDone: true), sessions: none, now: Date())
        XCTAssertEqual(all.last?.0, .done)
        XCTAssertEqual(all.last?.1.map(\.epic.title), ["Finished"])
    }

    func testClosedAutomaticallyToday() async throws {
        let (_, snap) = try await rig()
        let now = Date()
        let today = EpicBoard.build([snap], filter: .init(), sessions: none, autoClosed: { $0.title == "Finished" ? now : nil }, now: now)
        XCTAssertEqual(today.map(\.0), [.inProgress, .closedAuto, .readyToClose, .planned])
        let row = try XCTUnwrap(today[1].1.first)
        XCTAssertEqual(row.epic.title, "Finished")
        XCTAssertEqual(row.action, .reopen)
        let old = now.addingTimeInterval(-86_400 * 1.5)
        let yesterday = EpicBoard.build([snap], filter: .init(), sessions: none, autoClosed: { $0.title == "Finished" ? old : nil }, now: now)
        XCTAssertEqual(yesterday.map(\.0), [.inProgress, .readyToClose, .planned])
        let shown = EpicBoard.build([snap], filter: .init(showDone: true), sessions: none, autoClosed: { $0.title == "Finished" ? old : nil }, now: now)
        XCTAssertEqual(shown.last?.0, .done)
        XCTAssertEqual(shown.last?.1.first?.action, .open)
    }

    func testFilters() async throws {
        let (_, snap) = try await rig()
        let late = EpicBoard.build([snap], filter: .init(late: true), sessions: none, now: Date())
        XCTAssertEqual(late.flatMap(\.1).map(\.epic.title), ["Active"])
        let other = EpicBoard.build([snap], filter: .init(project: "NOPE"), sessions: none, now: Date())
        XCTAssertTrue(other.isEmpty)
        let this = EpicBoard.build([snap], filter: .init(project: snap.summary.identifier.lowercased()), sessions: none, now: Date())
        XCTAssertEqual(this.flatMap(\.1).count, 3)
    }

    func testRowAction() async throws {
        let (rig, snap) = try await rig()
        let rows = EpicBoard.build([snap], filter: .init(showDone: true), sessions: none, now: Date()).flatMap(\.1)
        let closed = EpicBoard.build([snap], filter: .init(), sessions: none, autoClosed: { $0.title == "Finished" ? Date() : nil }, now: Date()).flatMap(\.1)
        XCTAssertEqual(closed.first { $0.epic.title == "Finished" }?.action, .reopen)
        let by = Dictionary(uniqueKeysWithValues: rows.map { ($0.epic.title, $0) })
        XCTAssertEqual(by["Active"]?.action, .startNext(rig.items[0].key))
        XCTAssertEqual(by["Ready"]?.action, .close)
        XCTAssertEqual(by["Planned"]?.action, .open)
        XCTAssertEqual(by["Finished"]?.action, .open)
        XCTAssertTrue(by["Active"]?.dueText.contains("late") == true)
        XCTAssertEqual(by["Ready"]?.progressText, "1 of 1 done")
        let busy = EpicBoard.build([snap], filter: .init(), sessions: { $0 == rig.items[0].key ? (true, false) : (false, false) }, now: Date())
        XCTAssertEqual(busy[0].1[0].sessionText, "▲ 1 needs input")
    }

    @MainActor
    func testRowShortIDAndCopyKeys() async throws {
        let (rig, _) = try await rig()
        let page = EpicsPage(.work(.epics), data: rig.d, router: Router())
        _ = page.view
        let ids = rig.d.projectStore.epicShortIDs
        let rows = page.scroll.rows.compactMap { $0.view as? Row }.filter { $0.copyID != nil }
        XCTAssertEqual(rows.count, 3)
        let byID = Dictionary(uniqueKeysWithValues: rig.d.projectStore.allEpics.map { (ids[$0.epic], $0.epic.url) })
        for r in rows { XCTAssertEqual(r.copyLink, byID[r.copyID ?? ""], "copyID \(r.copyID ?? "nil")") }
    }

    private func shell(_ page: EpicsPage) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = page.view
        w.contentView?.layoutSubtreeIfNeeded()
        return w
    }

    @MainActor
    func testRowsShareTheColumnLayout() async throws {
        let long = String(repeating: "A very long epic title that goes past the column ", count: 4)
        let rig = try await EpicRig(items: 1, epics: [long, "Short"])
        let page = EpicsPage(.work(.epics), data: rig.d, router: Router())
        let w = shell(page)
        let rows = page.scroll.rows.compactMap { $0.view as? TableRow }
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.cells.layout.id == "epics-1" })
        w.contentView?.layoutSubtreeIfNeeded()
        let xs = try rows.map { r -> CGFloat in
            let box = try XCTUnwrap(r.cells.boxes["progress"])
            return r.convert(box.bounds, from: box).minX
        }
        XCTAssertEqual(xs[0], xs[1], accuracy: 0.5)
        let ends = try rows.map { r -> CGFloat in
            let box = try XCTUnwrap(r.cells.boxes["action"])
            return r.convert(box.bounds, from: box).maxX
        }
        XCTAssertEqual(ends[0], ends[1], accuracy: 0.5)
    }

    @MainActor
    func testLeadShowsTheName() async throws {
        let rig = try await EpicRig(items: 1, epics: ["Led"])
        _ = try await rig.fake.updateEpic(rig.epic, EpicPatch(lead: "bob"))
        await rig.reload()
        let store = rig.d.projectStore
        let key = rig.fake.project.storeKey
        XCTAssertNil(store.memberName("bob", projectKey: key), "the first read starts the member list")
        await withCheckedContinuation { c in store.options(projectKey: key) { _ in c.resume() } }
        XCTAssertEqual(store.memberName("bob", projectKey: key), "Bob Stone")
        let page = EpicsPage(.work(.epics), data: rig.d, router: Router())
        _ = shell(page)
        let texts = page.scroll.rows.compactMap { $0.view as? TableRow }.flatMap { $0.allLabels }
        XCTAssertTrue(texts.contains { $0.hasSuffix("lead Bob Stone") }, "\(texts)")
        XCTAssertFalse(texts.contains { $0.contains("lead bob") })
    }
}

private extension NSView {
    var allLabels: [String] {
        ((self as? NSTextField)?.stringValue).map { [$0] } ?? [] + subviews.flatMap(\.allLabels)
    }
}
