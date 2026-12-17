import OverSireCore
import XCTest
@testable import OverSireApp

final class RunsEntryTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
    private func at(_ min: Double) -> Date { t0.addingTimeInterval(min * 60) }

    private func gh(_ id: Int, _ min: Double, repo: String = "o/a", status: String = "completed", conclusion: String? = "success", event: String = "push") -> RunsEntry {
        let u = iso(at(min))
        let r = Run(id: "\(id)", name: "CI", displayTitle: "Run \(id)", status: status, conclusion: conclusion, headBranch: "main", headSha: "abc",
                    event: event, url: "", updatedAt: iso(at(min + 2)), createdAt: u, startedAt: u, number: id, workflowName: "CI", actorLogin: nil)
        return .gh(repo: repo, run: r)
    }

    private func verify(_ id: String, _ min: Double, state: VerifyRunState = .passed, repo: String = "o/a", item: String? = "O-1") throws -> VerifyRun {
        var r = try sampleRun(id, state: state, repo: repo, queuedAt: at(min - 1), item: item)
        r.startedAt = at(min)
        return r
    }

    private func list(_ e: [RunsEntry], latest: Bool = false, verify v: [VerifyRun] = []) -> [RunsEntry] {
        var grouped: [(String, [Run])] = []
        for case .gh(let repo, let r) in e {
            if let i = grouped.firstIndex(where: { $0.0 == repo }) { grouped[i].1.append(r) } else { grouped.append((repo, [r])) }
        }
        return RunsEntry.entries(grouped: grouped, verify: v, latestOnly: latest)
    }

    func testSortsBothKindsByStartNewestFirst() throws {
        let out = list([gh(1, 0), gh(2, 20)], verify: [try verify("vr_a", 10), try verify("vr_b", 30)])
        XCTAssertEqual(out.map(\.id), ["vr_b", "o/a#2", "vr_a", "o/a#1"])
    }

    func testRunningRowsSortByTheirStart() throws {
        let out = list([gh(1, -90, status: "in_progress", conclusion: nil)], verify: [try verify("vr_a", -30)])
        XCTAssertEqual(out.map(\.id), ["vr_a", "o/a#1"])
    }

    private func sample() throws -> [RunsEntry] {
        let v = [try verify("a", 1, state: .running, repo: "oversire/cli"), try verify("b", 2, state: .queued, repo: "oversire/oversire", item: nil),
                 try verify("c", 3, state: .failed, repo: "trebi-ai/trebi"), try verify("d", 4, state: .passed, repo: "oversire/cli")]
        return list([gh(1, 5, repo: "oversire/oversire", conclusion: "failure"), gh(2, 6, repo: "trebi-ai/trebi", status: "in_progress", conclusion: nil)], verify: v)
    }

    func testFiltersMatchBothKinds() throws {
        let e = try sample()
        func ids(_ f: Route.RunFilter) -> [String] {
            e.filter { RunsPage.matches(f, entry: $0, linked: $0.source == .verify && $0.linkedKey(WorkstreamIndex()) != nil) }.map(\.id).sorted()
        }
        XCTAssertEqual(ids(.all), ["a", "b", "c", "d", "oversire/oversire#1", "trebi-ai/trebi#2"])
        XCTAssertEqual(ids(.running), ["a", "b", "trebi-ai/trebi#2"])
        XCTAssertEqual(ids(.failed), ["c", "oversire/oversire#1"])
        XCTAssertEqual(ids(.linked), ["a", "c", "d"])
        XCTAssertEqual(ids(.unlinked), ["b", "oversire/oversire#1", "trebi-ai/trebi#2"])
    }

    func testVerifyRunWithNoItemLinksByHead() throws {
        var r = try verify("vr_h", 1, item: nil)
        r.head = "c98449ed"
        let ws = WorkstreamIndex()
        XCTAssertNil(RunsEntry.verify(r).linkedKey(ws))
        ws.seed(checkouts: [Checkout(path: "/w/main", repo: "o/a", branch: "main", head: "c98449ed", key: nil, cardId: nil),
                            Checkout(path: "/w/.wt/o-9/a", repo: "o/a", branch: "o-9/x", head: "c98449ed", key: "O-9", cardId: nil)])
        XCTAssertEqual(RunsEntry.verify(r).linkedKey(ws), "O-9")
        r.item = "O-1"
        XCTAssertEqual(RunsEntry.verify(r).linkedKey(ws), "O-1")
    }

    func testCountsCoverBothKinds() throws {
        let e = list([gh(1, 5, conclusion: "failure"), gh(2, 6)], verify: [try verify("a", 1, state: .running), try verify("b", 2), try verify("c", 3, state: .failed)])
        XCTAssertEqual(RunsEntry.counts(e, ws: WorkstreamIndex()), [5, 1, 2, 3, 2])
    }

    func testOrgFilterOverBothKinds() throws {
        let e = try sample()
        let out = RunsEntry.filtered(e, org: "trebi-ai", source: .all)
        XCTAssertEqual(Set(out.map(\.id)), ["c", "trebi-ai/trebi#2"])
        XCTAssertEqual(RunsEntry.filtered(e, org: "nobody", source: .all).count, e.count)
    }

    func testSourceFilterAndEmptySourceShowsAll() throws {
        let e = try sample()
        XCTAssertEqual(Set(RunsEntry.filtered(e, org: nil, source: .verify).map(\.id)), ["a", "b", "c", "d"])
        XCTAssertEqual(RunsEntry.filtered(e, org: nil, source: .github).count, 2)
        let only = e.filter { $0.source == .github }
        XCTAssertEqual(RunsEntry.filtered(only, org: nil, source: .verify).count, 2)
        XCTAssertEqual(RunsEntry.sourceCounts(e), [.all: 6, .github: 2, .verify: 4])
    }

    func testClockTodayAndOtherDay() {
        let utc = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-12-04T15:00:00Z")!
        XCTAssertEqual(RunsFormat.clock(ISO8601DateFormatter().date(from: "2026-12-04T14:38:00Z")!, now: now, zone: utc), "14:38")
        XCTAssertEqual(RunsFormat.clock(ISO8601DateFormatter().date(from: "2026-12-03T22:14:00Z")!, now: now, zone: utc), "Dec 3, 22:14")
    }

    func testDetailEndedRunningQueued() throws {
        let now = at(9)
        // Ended: started at 0, updated at 2 min.
        var ended = try verify("e", 0)
        ended.durationMs = 112_000
        XCTAssertEqual(RunsFormat.detail(.verify(ended), now: now), "9m ago · ran 1m 52s")
        XCTAssertEqual(RunsFormat.detail(gh(1, 0), now: now), "9m ago · ran 2m 0s")
        XCTAssertEqual(RunsFormat.detail(.verify(try verify("r", 7, state: .running)), now: at(9).addingTimeInterval(10)), "2m ago · 2m 10s so far")
        XCTAssertEqual(RunsFormat.detail(gh(2, 6, status: "in_progress", conclusion: nil), now: now), "3m ago · 3m 0s so far")
        XCTAssertEqual(RunsFormat.detail(.verify(try verify("q", 6, state: .queued)), now: now), "3m ago · waiting")
        XCTAssertEqual(RunsFormat.detail(gh(3, 6, status: "queued", conclusion: nil), now: now), "3m ago · queued")
    }

    func testSourceText() throws {
        let a = RunsFormat.source(gh(1, 0, event: "pull_request"))
        XCTAssertEqual(a.title, "GitHub Actions")
        XCTAssertEqual(a.sub, "pull request")
        var v = try verify("v", 0)
        v.machine = "mini"
        let b = RunsFormat.source(.verify(v))
        XCTAssertEqual(b.title, "Verify")
        XCTAssertEqual(b.sub, "on mini")
    }

    func testAStalledVerifyRunTellsNoOutput() throws {
        var r = try verify("s", 0, state: .running)
        r.stall = VerifyStall(since: at(5), hint: "No output and no CPU for 5 min.")
        XCTAssertEqual(RunsFormat.detail(.verify(r), now: at(25)), "25m ago · no output for 20m 0s")
        r.state = .passed
        r.durationMs = 60_000
        XCTAssertEqual(RunsFormat.detail(.verify(r), now: at(25)), "25m ago · ran 1m 0s")
    }
}
