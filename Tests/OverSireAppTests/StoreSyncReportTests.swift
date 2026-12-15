import XCTest
import OverSireCore
import OverSireSync
@testable import OverSireApp

final class StoreSyncReportTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    private func held(at: Date, ops: Int = 340, replica: String = "cloud") -> StoreSyncHealth {
        let hold = StoreHold(collection: "agent-accounts", message: "agent-accounts does not sync", since: t0,
                             retryAt: t0.addingTimeInterval(3600), version: "1")
        return StoreSyncHealth(at: at, replica: replica, held: [hold], heldOps: ops, lastSync: at)
    }

    private func good(at: Date) -> StoreSyncHealth { StoreSyncHealth(at: at, replica: "cloud", lastSync: at) }

    func testAHoldOpensAProblemAndARecoveryClearsIt() throws {
        let problems = ProblemTracker(path: nil, now: { [t0] in t0 })
        let report = StoreSyncReport()
        let line = try XCTUnwrap(report.entry(held(at: t0)))
        problems.record(line)
        XCTAssertEqual(line.level, .error)
        XCTAssertEqual(line.subject, "agent-accounts")
        XCTAssertEqual(problems.open.first?.message,
                       "The store does not sync agent-accounts: the cloud refuses it (agent-accounts does not sync). 340 changes wait.")

        XCTAssertNil(report.entry(held(at: t0.addingTimeInterval(60))), "the same state writes no new line")
        XCTAssertNotNil(report.entry(held(at: t0.addingTimeInterval(3600))), "the line repeats each hour, so the problem stays open")

        let ok = try XCTUnwrap(report.entry(good(at: t0.addingTimeInterval(4000))))
        XCTAssertEqual(ok.level, .ok)
        XCTAssertEqual(ok.message, "The store syncs again.")
        problems.record(ok)
        XCTAssertTrue(problems.open.isEmpty, "a full recovery clears the problem")
        XCTAssertNil(report.entry(good(at: t0.addingTimeInterval(4100))))
    }

    func testAFailureShowsAfterFiveMinutes() throws {
        let report = StoreSyncReport()
        _ = report.entry(good(at: t0))
        func failing(_ after: TimeInterval) -> StoreSyncHealth {
            StoreSyncHealth(at: t0.addingTimeInterval(after), replica: "cloud", lastSync: t0, failingSince: t0, error: "unavailable")
        }
        XCTAssertNil(report.entry(failing(60)), "a short outage shows nothing")
        let line = try XCTUnwrap(report.entry(failing(300)))
        XCTAssertEqual(line.message, "The store does not sync: unavailable.")
        XCTAssertNil(line.subject)
    }

    func testTheFirstGoodHealthClearsAnOldProblemQuietly() throws {
        let line = try XCTUnwrap(StoreSyncReport().entry(good(at: t0)))
        XCTAssertEqual(line.level, .ok)
        XCTAssertEqual(line.verbose, true)
        XCTAssertEqual(line.problemKey, "sync|Store sync|")
    }

    func testTheTextNamesTheHomeMac() {
        let m = StoreSyncReport.message(held(at: t0, ops: 1, replica: "member:g1/mini"))
        XCTAssertEqual(m, "The store does not sync agent-accounts: the home Mac mini refuses it (agent-accounts does not sync). 1 change waits.")
    }
}
