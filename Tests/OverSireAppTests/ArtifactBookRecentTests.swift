import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The Recent rows of the Artifacts page (OVERSIRE-977).
@MainActor
final class ArtifactBookRecentTests: XCTestCase {
    private let http = ArtifactFakeHTTP()
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func book() -> ArtifactBook {
        ArtifactBook(clients: { [http] in
            [ArtifactBook.Source(machine: "mba", client: DaemonClient(base: URL(string: "http://mba:7690")!, token: nil, http: http)),
             ArtifactBook.Source(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: http))]
        }, now: { [self] in clock })
    }

    private func copy(_ state: ArtifactCopyState, _ v: Int = 1) -> ArtifactCopy {
        ArtifactCopy(target: "mac", state: state, version: v, at: clock)
    }

    private func row(_ name: String, _ machine: String, at: Date? = nil, draft: Date? = nil, tickets: [String] = ["ACME-142"],
                     project: String? = nil, copy: ArtifactCopy? = nil) -> ArtifactRow {
        ArtifactRow(id: "acme-142.\(name)", name: name, tickets: tickets, project: project, machine: machine, kind: "html", tier: "A",
                    latest: copy?.version ?? 0, target: "mac", copy: copy, local: "http://127.0.0.1:7690/artifacts/\(name)",
                    comments: 0, updatedAt: at ?? clock, draft: draft.map { ArtifactDraft(files: 1, bytes: 10, at: $0) },
                    live: draft == nil ? nil : "http://127.0.0.1:7690/artifacts/\(name)/live")
    }

    private func until(_ ok: () async -> Bool) async {
        let held = await Wait.until { await ok() }
        XCTAssertTrue(held, "the condition did not hold in time")
    }

    func testMergeAndOrder() {
        let b = book()
        // A saved row with an older draft sorts at its save time; a newer draft sorts at the draft time.
        b.setRecent([
            "mba": [row("old", "mba", at: clock.addingTimeInterval(-3600), draft: clock.addingTimeInterval(-7200)),
                    row("new", "mba", at: clock.addingTimeInterval(-600), draft: clock.addingTimeInterval(-60))],
            "mbp": [row("mid", "mbp", at: clock.addingTimeInterval(-300))],
        ])
        XCTAssertEqual(b.recentRows(nil).map(\.name), ["new", "mid", "old"])
        XCTAssertEqual(b.recentRows(nil).map(\.machine), ["mba", "mbp", "mba"], "the machines merge")
        // A tie sorts by id.
        b.setRecent(["mba": [row("b", "mba"), row("a", "mba")]])
        XCTAssertEqual(b.recentRows(nil).map(\.name), ["a", "b"])
    }

    func testFilters() {
        let b = book()
        b.setRecent(["mba": [
            row("a", "mba", project: "ACME"),
            row("b", "mba", tickets: ["ACME-7"], project: nil),
            row("c", "mba", tickets: ["OTHER-1"]),
            row("d", "mba", tickets: [], project: "OTHER"),
        ]])
        XCTAssertEqual(b.recentRows(ArtifactsFilter(project: "ACME")).map(\.name), ["a", "b"], "the project comes from the row or from a ticket key")
        XCTAssertEqual(b.recentRows(ArtifactsFilter(ticket: "ACME-7")).map(\.name), ["b"])
        XCTAssertEqual(b.recentRows(ArtifactsFilter(ticket: "FRITZ-1")).map(\.name), [])

        let now = clock
        b.setRecent(["mba": [
            row("draft", "mba", at: now.addingTimeInterval(-600), draft: now),
            row("none", "mba"),
            row("wait", "mba", copy: copy(.waiting)),
            row("pub", "mba", copy: copy(.published)),
            row("refused", "mba", copy: copy(.refused)),
            row("failed", "mba", copy: copy(.failed)),
        ]])
        XCTAssertEqual(b.recentRows(ArtifactsFilter(state: .draftChanged)).map(\.name), ["draft"])
        XCTAssertEqual(b.recentRows(ArtifactsFilter(state: .noVersion)).map(\.name), ["draft", "none"])
        XCTAssertEqual(b.recentRows(ArtifactsFilter(state: .waiting)).map(\.name), ["wait"])
        XCTAssertEqual(b.recentRows(ArtifactsFilter(state: .published)).map(\.name), ["pub"])
        XCTAssertEqual(b.recentRows(ArtifactsFilter(state: .notPublished)).map(\.name), ["failed", "refused"])
        // draftChanged is false when the draft is older than the save.
        b.setRecent(["mba": [row("old", "mba", at: now, draft: now.addingTimeInterval(-60))]])
        XCTAssertEqual(b.recentRows(ArtifactsFilter(state: .draftChanged)).map(\.name), [])
    }

    func testFrameReadsRecent() async {
        http.rows["mba"] = [row("a", "mba")]
        http.rows["mbp"] = [row("b", "mbp")]
        let b = book()
        b.loadRecent()
        await until { b.recentRows(nil).count == 2 && http.reads().count == 2 }
        await b.changed(ArtifactFrame(id: "acme-142.a", tickets: []), from: "mba")
        await until { http.reads().count == 3 }
        XCTAssertTrue(http.reads().last?.contains("mba") == true, http.reads().last ?? "")
        XCTAssertTrue(http.reads().last?.contains("limit=100") == true, http.reads().last ?? "")
    }

    func testReadErrorKeepsRows() async {
        http.rows["mba"] = [row("a", "mba")]
        http.rows["mbp"] = [row("b", "mbp")]
        let b = book()
        b.loadRecent()
        await until { b.recentRows(nil).count == 2 }
        http.getStatus["mba"] = 500
        b.loadRecent(force: true)
        await until { b.recentErrors["mba"] != nil }
        XCTAssertEqual(b.recentRows(nil).count, 2, "the old rows of the machine stay")
        XCTAssertEqual(b.recentErrors["mba"], "The daemon is busy")
        // A read that works clears the error.
        http.getStatus["mba"] = nil
        b.loadRecent(force: true)
        await until { b.recentErrors["mba"] == nil && http.reads().count == 6 }
        XCTAssertEqual(b.recentRows(nil).count, 2)
        // An old daemon gives no rows and no error.
        http.getStatus["mba"] = 404
        b.loadRecent(force: true)
        await until { b.recentRows(nil).map(\.machine) == ["mbp"] }
        XCTAssertNil(b.recentErrors["mba"])
        XCTAssertEqual(b.recentRows(nil).map(\.machine), ["mbp"])
    }

    func testReadsOffAndClear() {
        let b = book()
        b.reads = false
        b.loadRecent()
        XCTAssertTrue(http.reads().isEmpty)
        let posts = expectation(forNotification: ArtifactBook.changed, object: b)
        b.setRecent(["mba": [row("a", "mba")]])
        wait(for: [posts], timeout: 1)
        XCTAssertEqual(b.recentRows(nil).map(\.name), ["a"])
        b.clear()
        XCTAssertTrue(b.recentRows(nil).isEmpty)
        XCTAssertFalse(b.recentRead)
    }

    func testTheGateUsesTheClock() async {
        let b = book()
        b.loadRecent()
        await until { http.reads().count == 2 }
        b.loadRecent()
        XCTAssertEqual(http.reads().count, 2, "no second read inside the gate")
        clock = clock.addingTimeInterval(31)
        b.loadRecent()
        await until { http.reads().count == 4 }
        b.loadRecent(force: true)
        await until { http.reads().count == 6 }
    }
}
