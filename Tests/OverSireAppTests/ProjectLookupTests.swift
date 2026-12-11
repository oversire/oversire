import XCTest
import OverSireCore
@testable import OverSireApp

final class ProjectLookupTests: XCTestCase {
    private func of(tracked: Bool = true, fetching: Bool = false, error: String? = nil, catalogBusy: Bool = false,
                    asked: Bool = true, inCatalog: Bool = true) -> ProjectLookup {
        .of(tracked: tracked, fetching: fetching, error: error, catalogBusy: catalogBusy, asked: asked, inCatalog: inCatalog)
    }

    func testTrackedWithNoItemsLoads() {
        XCTAssertEqual(of(), .loading)
        XCTAssertEqual(of(fetching: true, error: "403 Forbidden"), .loading)
    }

    func testFailedFetchShowsTheError() {
        XCTAssertEqual(of(error: "403 Forbidden"), .failed("403 Forbidden"))
    }

    func testUnknownKeyLooksInPlaneFirst() {
        XCTAssertEqual(of(tracked: false, asked: false), .looking)
        XCTAssertEqual(of(tracked: false, catalogBusy: true), .looking)
    }

    func testUntrackedAfterTheLookup() {
        XCTAssertEqual(of(tracked: false), .untracked(canTrack: true))
        XCTAssertEqual(of(tracked: false, inCatalog: false), .untracked(canTrack: false))
    }

    private func seeded(_ d: TestAppData, keys: [String]) {
        let ref = ProjectRef(account: AccountID(provider: .plane, id: "ocral"), id: "p1", key: "ACME")
        let items = keys.enumerated().map { i, k in
            Item(id: "i\(i)", key: k, title: "T\(i)", url: "", statusOptionId: "s1", fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        d.projectStore.seed(ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "ACME", title: "Acme", url: "", closed: false),
                                            statusOptions: [StatusOption(id: "s1", name: "Todo", color: "#000", group: "unstarted")],
                                            items: items, fetchedAt: Date()))
    }

    func testItemByKeyIgnoresCase() {
        let d = TestAppData()
        seeded(d, keys: ["ACME-1"])
        XCTAssertEqual(d.projectStore.item(key: "acme-1")?.item.id, "i0")
        XCTAssertNil(d.projectStore.item(key: "ACME-2"))
    }

    func testItemByKeySeesANewSnapshot() {
        let d = TestAppData()
        seeded(d, keys: ["ACME-1"])
        XCTAssertNil(d.projectStore.item(key: "ACME-2"))
        seeded(d, keys: ["ACME-2"])
        XCTAssertEqual(d.projectStore.item(key: "ACME-2")?.item.id, "i0")
        XCTAssertNil(d.projectStore.item(key: "ACME-1"))
    }

    func testItemByKeyKeepsTheFirstMatch() {
        let d = TestAppData()
        seeded(d, keys: ["ACME-1", "acme-1"])
        XCTAssertEqual(d.projectStore.item(key: "ACME-1")?.item.id, "i0")
    }

    func testTrackPublishesWhenTheTrackedSetChanges() {
        let d = TestAppData()
        d.projectStore.hold = true
        var got: [DataChange] = []
        d.projectStore.onChange = { got.append($0) }
        let p = ProjectSummary(ref: ProjectRef(workspace: "acme", id: "p1"), identifier: "MCPQ", title: "MCP query", url: "", closed: false)
        d.projectStore.track([p], live: [])
        XCTAssertEqual(got, [DataChange(.projects, origin: .event)])
        got = []
        d.projectStore.track([p], live: [])
        XCTAssertEqual(got, [])
    }

    // MARK: Untracked projects (OVERSIRE-823)

    private func acme(_ account: String, _ id: String, fetched: TimeInterval = 0, items: [(String, String)] = []) -> ProjectSnapshot {
        let ref = ProjectRef(account: AccountID(provider: .plane, id: account), id: id, key: "ACME")
        let list = items.map { id, key in
            Item(id: id, key: key, title: "T", url: "", statusOptionId: "s1", fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        return ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "ACME", title: id, url: "", closed: false),
                               statusOptions: [StatusOption(id: "s1", name: "Todo", color: "#000", group: "unstarted")],
                               items: list, fetchedAt: Date(timeIntervalSince1970: 1000 + fetched))
    }

    func testTrackDropsSnapshotsOfUntrackedProjects() throws {
        let d = TestAppData()
        d.projectStore.hold = true
        let old = acme("ocral", "p1"), new = acme("bt", "p2")
        d.projectStore.seed(old)
        d.projectStore.seed(new)
        d.projectStore.track([new.summary], live: [])
        XCTAssertEqual(Set(d.projectStore.snapshots.keys), [new.summary.ref.storeKey])
        d.projectStore.flush()
        let disk = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: d.tmp + "/state.json"))) as? [String: Any]
        XCTAssertEqual(Set((disk?["snapshots"] as? [String: Any])?.keys.map { $0 } ?? []), [new.summary.ref.storeKey])
    }

    func testEmptyTrackKeepsSnapshots() {
        let d = TestAppData()
        d.projectStore.hold = true
        let old = acme("ocral", "p1")
        d.projectStore.seed(old)
        d.projectStore.track([], live: [])
        XCTAssertNotNil(d.projectStore.snapshots[old.summary.ref.storeKey])
    }

    func testClientTrackKeepsSnapshots() {
        let d = TestAppData()
        d.projectStore.hold = true
        d.projectStore.client = true
        let old = acme("ocral", "p1"), new = acme("bt", "p2")
        d.projectStore.seed(old)
        d.projectStore.track([new.summary], live: [])
        XCTAssertNotNil(d.projectStore.snapshots[old.summary.ref.storeKey])
    }

    func testSnapshotByKeyPrefersTheTrackedProject() {
        let d = TestAppData()
        d.projectStore.hold = true
        let old = acme("ocral", "p1", fetched: 100), new = acme("bt", "p2")
        d.projectStore.track([new.summary], live: [])
        d.projectStore.seed(old)
        d.projectStore.seed(new)
        XCTAssertEqual(d.projectStore.snapshot("acme")?.summary.ref, new.summary.ref)
        XCTAssertEqual(d.projectStore.snapshot(old.summary.ref.storeKey)?.summary.ref, old.summary.ref)
    }

    func testSnapshotByKeyWaitsForTheTrackedProject() {
        let d = TestAppData()
        d.projectStore.hold = true
        let old = acme("ocral", "p1"), new = acme("bt", "p2")
        d.projectStore.track([new.summary], live: [])
        d.projectStore.seed(old)
        XCTAssertNil(d.projectStore.snapshot("ACME"))
    }

    func testSnapshotByKeyWithNoTrackedProjectTakesTheNewest() {
        let d = TestAppData()
        d.projectStore.hold = true
        let old = acme("ocral", "p1", fetched: 0), new = acme("bt", "p2", fetched: 50)
        d.projectStore.seed(old)
        d.projectStore.seed(new)
        for _ in 0..<5 { XCTAssertEqual(d.projectStore.snapshot("ACME")?.summary.ref, new.summary.ref) }
    }

    func testItemKeyPrefersTheTrackedProject() {
        let d = TestAppData()
        d.projectStore.hold = true
        let old = acme("ocral", "p1", items: [("i1", "ACME-1")]), new = acme("bt", "p2", items: [("i2", "ACME-1")])
        d.projectStore.track([new.summary], live: [])
        for _ in 0..<5 {
            d.projectStore.seed(old)
            d.projectStore.seed(new)
            XCTAssertEqual(d.projectStore.item(key: "ACME-1")?.item.id, "i2")
        }
    }
}
