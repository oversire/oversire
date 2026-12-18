import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The artifacts of an item on each machine of the group (OVERSIRE-702).
@MainActor
final class ArtifactBookTests: XCTestCase {
    private let http = ArtifactFakeHTTP()
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func book() -> ArtifactBook {
        ArtifactBook(clients: { [http] in
            [ArtifactBook.Source(machine: "mba", client: DaemonClient(base: URL(string: "http://mba:7690")!, token: nil, http: http)),
             ArtifactBook.Source(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: http))]
        }, now: { [self] in clock })
    }

    private func row(_ name: String, _ machine: String) -> ArtifactRow {
        ArtifactRow(id: "acme-142.\(name)", name: name, tickets: ["ACME-142"], machine: machine, kind: "html", tier: "A", latest: 1, target: "mac",
                    copy: ArtifactCopy(target: "mac", state: .published, version: 1, at: clock),
                    local: "http://127.0.0.1:7690/artifacts/\(name)", path: "/tmp/\(name)", comments: 0, updatedAt: clock)
    }

    /// Waits until `ok` holds, then asserts it.
    private func until(_ ok: () async -> Bool) async {
        let held = await Wait.until { await ok() }
        XCTAssertTrue(held, "the condition did not hold in time")
    }

    func testTwoMachinesGiveTheRowsByNameThenMachine() async {
        http.rows["mba"] = [row("b", "mba"), row("a", "mba")]
        http.rows["mbp"] = [row("a", "mbp")]
        let b = book()
        b.load("ACME-142")
        await until { b.rows("ACME-142").count == 3 }
        XCTAssertEqual(b.rows("ACME-142").map { "\($0.name)@\($0.machine)" }, ["a@mba", "a@mbp", "b@mba"])
        XCTAssertNil(b.error("ACME-142"))
        XCTAssertEqual(http.reads().count, 2, "each machine reads the key once")
        XCTAssertTrue(http.reads().allSatisfy { $0.contains("item=ACME-142") })
    }

    func testFrameReadsItsTickets() async {
        http.rows["mba"] = [row("a", "mba")]
        let b = book()
        await b.changed(ArtifactFrame(id: "acme-142.a", tickets: ["ACME-142"]), from: "mba")
        XCTAssertEqual(http.reads().count, 1)
        XCTAssertTrue(http.reads()[0].contains("mba"))
        XCTAssertTrue(http.reads()[0].contains("item=ACME-142"))
        XCTAssertEqual(b.rows("ACME-142").map(\.machine), ["mba"])
    }

    func testAFailedReadKeepsTheRowsAndSetsTheError() async {
        http.rows["mba"] = [row("a", "mba")]
        http.rows["mbp"] = [row("b", "mbp")]
        let b = book()
        b.load("ACME-142")
        await until { b.rows("ACME-142").count == 2 }
        http.getStatus["mba"] = 500
        b.load("ACME-142", force: true)
        await until { b.error("ACME-142") != nil }
        XCTAssertEqual(b.rows("ACME-142").count, 2, "the old rows of the machine stay")
        XCTAssertEqual(b.error("ACME-142"), "mba: The daemon is busy")
        // A read that works clears the error.
        http.getStatus["mba"] = nil
        b.load("ACME-142", force: true)
        await until { b.error("ACME-142") == nil && http.reads().count == 6 }
        XCTAssertEqual(b.rows("ACME-142").count, 2)
    }

    func testAnOldDaemonGivesNoRowsAndNoError() async {
        http.getStatus["mba"] = 404
        http.rows["mbp"] = [row("b", "mbp")]
        let b = book()
        b.load("ACME-142")
        await until { b.rows("ACME-142").count == 1 && http.reads().count == 2 }
        XCTAssertNil(b.error("ACME-142"))
        XCTAssertEqual(b.rows("ACME-142").map(\.machine), ["mbp"])
    }

    func testTheGateUsesTheClock() async {
        let b = book()
        b.load("ACME-142")
        await until { http.reads().count == 2 }
        b.load("ACME-142")
        XCTAssertEqual(http.reads().count, 2, "no second read inside the gate")
        clock = clock.addingTimeInterval(31)
        b.load("ACME-142")
        await until { http.reads().count == 4 }
        b.load("OTHER-1", force: true)
        await until { http.reads().count == 6 }
    }

    func testALogGapReadsEachLoadedKeyOfTheMachine() async {
        let b = book()
        b.load("ACME-142")
        b.load("OTHER-1")
        await until { http.reads().count == 4 }
        await b.refresh(machine: "mbp")
        let urls = http.reads().suffix(2)
        XCTAssertEqual(urls.count, 2)
        XCTAssertTrue(urls.allSatisfy { $0.contains("mbp") }, "\(urls)")
        XCTAssertEqual(Set(urls.compactMap { URL(string: $0)?.query?.components(separatedBy: "=").last }), ["ACME-142", "OTHER-1"])
    }

    func testNoReadsKeepsTheSeededRows() {
        let b = book()
        b.reads = false
        b.load("ACME-142")
        XCTAssertTrue(http.reads().isEmpty)
        let posts = expectation(forNotification: ArtifactBook.changed, object: b)
        b.set("ACME-142", ["mba": [row("a", "mba")]])
        wait(for: [posts], timeout: 1)
        XCTAssertEqual(b.rows("ACME-142").map(\.name), ["a"])
        b.clear()
        XCTAssertTrue(b.rows("ACME-142").isEmpty)
    }
}
