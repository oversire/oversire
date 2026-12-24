import XCTest
import OverSireCore
@testable import OverSireSync

final class BackoffTests: XCTestCase {
    func testBackoffAndRecentIDs() {
        var b = Backoff()
        XCTAssertEqual([b.next(jitter: 0), b.next(jitter: 0), b.next(jitter: 0)], [.seconds(1), .seconds(2), .seconds(4)])
        for _ in 0..<10 { _ = b.next(jitter: 0) }
        XCTAssertEqual(b.next(jitter: 0), .seconds(60))
        b.reset()
        XCTAssertEqual(b.next(jitter: 0.2).timeInterval, 1.2, accuracy: 1e-9)

        var ids = RecentIDs(capacity: 2)
        XCTAssertTrue(ids.insert("a"))
        XCTAssertFalse(ids.insert("a"))
        ids.insert("b")
        ids.insert("c")
        XCTAssertFalse(ids.contains("a"), "the oldest id leaves")
        XCTAssertTrue(ids.contains("c"))
    }

    func testRecentIDsInsertContentsOf() {
        var ids = RecentIDs(capacity: 3)
        ids.insert(contentsOf: ["a", "b", "c"])
        ids.insert(contentsOf: ["d", "a", "e"])
        XCTAssertFalse(ids.contains("a"))
        XCTAssertFalse(ids.contains("b"))
        XCTAssertTrue(["c", "d", "e"].allSatisfy(ids.contains))
    }
}
