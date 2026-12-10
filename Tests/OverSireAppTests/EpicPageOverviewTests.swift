import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class EpicPageOverviewTests: XCTestCase {
    private func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }

    /// "Review desk" of the fixture, plus index stubs. The fixture epic has 6 done and 2 open loaded items.
    private func page(stubs: [ItemStub], tab: Route.EpicTab = .overview) -> EpicPage {
        let base = EpicFixture.snap()
        let snap = ProjectSnapshot(summary: base.summary, statusOptions: base.statusOptions, items: base.items, fetchedAt: base.fetchedAt,
                                   index: stubs, epics: base.epics)
        let d = TestAppData()
        d.projectStore.seed(snap)
        return EpicPage(.epic("ENG", EpicFixture.deskId.rawValue, tab), data: d, router: Router())
    }

    private func overview(_ page: EpicPage) throws -> NSView {
        let rows = try XCTUnwrap(page.sections()?.last?.rows)
        return try XCTUnwrap(rows.first { $0.id == "overview" }).make()
    }

    func testItemsCardListsStubMembers() throws {
        let stub = { (n: Int, key: String?) in ItemStub(id: "old\(n)", parentId: nil, stateId: "d", activityAt: nil, epicId: EpicFixture.deskId, key: key) }
        let p = page(stubs: [stub(1, "ENG-101"), stub(2, "ENG-102"), stub(3, nil)])
        let all = texts(try overview(p))
        XCTAssertFalse(all.contains("No loaded items. Use Add items."))
        p.allDone = true
        let shown = texts(try overview(p))
        XCTAssertTrue(shown.contains("ENG-101") && shown.contains("ENG-102"), "\(shown)")
        XCTAssertEqual(shown.filter { $0 == "Not loaded" }.count, 2, "a stub with no key is out")
        XCTAssertTrue(shown.contains("Show fewer done items"))
    }

    func testStubsCountInTheMoreDoneLine() throws {
        let stub = { (n: Int) in ItemStub(id: "old\(n)", parentId: nil, stateId: "d", activityAt: nil, epicId: EpicFixture.deskId, key: "ENG-10\(n)") }
        let all = texts(try overview(page(stubs: [stub(1), stub(2)])))
        XCTAssertTrue(all.contains("5 more done items"), "6 loaded and 2 stubs are done, 3 show: \(all)")
    }

    func testOverviewFillsTheColumn() throws {
        let view = try overview(page(stubs: []))
        let column = NSView(frame: NSRect(x: 0, y: 0, width: 1060, height: 900))
        column.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: column.leadingAnchor), view.trailingAnchor.constraint(equalTo: column.trailingAnchor),
                                     view.topAnchor.constraint(equalTo: column.topAnchor)])
        column.layoutSubtreeIfNeeded()
        let stack = try XCTUnwrap(view as? NSStackView)
        XCTAssertEqual(stack.arrangedSubviews.count, 2)
        let (left, right) = (stack.arrangedSubviews[0], stack.arrangedSubviews[1])
        XCTAssertEqual(view.frame.width, 1060, accuracy: 0.5)
        XCTAssertEqual(right.frame.width, EpicPage.sideWidth, accuracy: 0.5)
        XCTAssertEqual(left.frame.width, 1060 - EpicPage.sideWidth - stack.spacing, accuracy: 0.5, "the left column takes the rest")
        XCTAssertEqual(right.frame.maxX, 1060, accuracy: 0.5)
    }
}
