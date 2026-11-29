import OverSireCore
import XCTest
@testable import OverSireApp

final class ItemTrailTests: XCTestCase {
    private let snap = EpicFixture.snap(subs: true)

    private func trail(_ key: String, _ snap: ProjectSnapshot? = nil) -> ItemTrail {
        let s = snap ?? self.snap
        return ItemTrail.build(snap: s, item: s.items.first { $0.key == key }!, shortIDs: EpicShortIDs(s.epics ?? []))
    }

    func testFullTrail() {
        let t = trail("ENG-13")
        XCTAssertEqual(t.parts, [.project(identifier: "ENG", title: "Board"),
                                 .epic(project: "ENG", id: "desk", title: "Review desk", shortID: "desk"),
                                 .parent(key: "ENG-8", title: "Item 8"),
                                 .current(key: "ENG-13")])
        XCTAssertEqual(t.subtitle, "Board › Review desk › ENG-8")
    }

    func testTrailLeavesOutMissingParts() {
        let t = trail("ENG-11")
        XCTAssertEqual(t.parts, [.project(identifier: "ENG", title: "Board"), .current(key: "ENG-11")])
        XCTAssertEqual(t.subtitle, "Board")
        XCTAssertNil(t.siblings)
    }

    func testOwnEpicHasNoParent() {
        XCTAssertEqual(trail("ENG-8").subtitle, "Board › Review desk")
    }

    func testParentNotLoadedHasNoTitle() {
        let kept = snap.items.filter { $0.key != "ENG-8" }
        let s = ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: kept, fetchedAt: snap.fetchedAt,
                                index: [ItemStub(id: "i8", parentId: nil, stateId: nil, activityAt: nil, key: "ENG-8")], epics: snap.epics)
        XCTAssertTrue(trail("ENG-13", s).parts.contains(.parent(key: "ENG-8", title: nil)))
    }

    func testSiblingsAtEnds() {
        let first = trail("ENG-13").siblings
        XCTAssertEqual(first, .init(index: 1, count: 3, previous: nil, next: "ENG-14"))
        let last = trail("ENG-15").siblings
        XCTAssertEqual(last, .init(index: 3, count: 3, previous: "ENG-14", next: nil))
    }
}
