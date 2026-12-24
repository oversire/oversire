import XCTest
import OverSireCore
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

final class WorktreeBindingBookTests: XCTestCase {
    func b(_ key: String, parent: String? = nil) -> WorktreeBinding {
        WorktreeBinding(key: key, machine: "mbp", root: "/w", group: ".wt/\(key.lowercased())", parent: parent)
    }

    func testChildrenOfAParentAreSortedByKey() {
        let d = TestAppData()
        for r in [b("P-3", parent: "P"), b("P-2", parent: "P"), b("Q-1", parent: "Q")] { d.bindings.seed(r) }
        XCTAssertEqual(d.bindings.children(of: "p").map(\.key), ["P-2", "P-3"])
        XCTAssertEqual(d.bindings.owner(of: "/w/.wt/p-2/oversire", machine: "mbp")?.key, "P-2")
        XCTAssertNil(d.bindings.owner(of: "/w/.wt/p-2", machine: "mba"))
    }

    func testARemoteChangeReloadsTheRecords() async throws {
        let d = TestAppData()
        XCTAssertNil(d.bindings.binding("P-1"))
        try await d.writes.store.put(b("P-1"))
        let seen = expectation(forNotification: WorktreeBindingBook.changed, object: d.bindings)
        d.writes.changed(WorktreeBinding.collection)
        await fulfillment(of: [seen], timeout: 2)
        XCTAssertEqual(d.bindings.binding("p-1")?.group, ".wt/p-1")
    }

    func testTheBlockHasTheBindingLines() {
        let md = PlaneWriteBack.blockMarkdown(Workstream(key: "P-2"), binding: b("P-2", parent: "P"))
        XCTAssertTrue(md.contains("- Worktree: `.wt/p-2` on mbp"), md)
        XCTAssertTrue(md.contains("- Review in: P"), md)
        XCTAssertTrue(md.hasSuffix("- Open in OverSire: oversire://item/P-2"), md)
    }
}
