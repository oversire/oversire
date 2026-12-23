import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

// OVERSIRE-617
@MainActor
final class PRLandingTests: XCTestCase {
    private var saved = ProjectsConfig()

    override func setUp() async throws { await MainActor.run { saved = PROJECTS_CFG } }
    override func tearDown() async throws { await MainActor.run { PROJECTS_CFG = saved } }

    private struct Rig {
        let rig: EpicRig
        let landing: PRLanding
        let source: FakeReviewSource
        let host: FakeCodeHost
        var summary: ReviewSummary
    }

    private func pr(_ n: Int, _ state: ReviewPRState = .open) -> ReviewPR {
        ReviewPR(repo: "fake/app", folder: "app", number: n, url: "https://code.fake/fake/app/pull/\(n)", branch: "FAKE-1/work", base: "main", headSha: "sha\(n)", state: state)
    }

    private func change(_ n: Int, state: String) -> ChangeRequest {
        ChangeRequest(number: n, title: "T", state: state, author: .init(login: "me"), headRefName: "FAKE-1/work", baseRefName: "main",
                      url: "https://code.fake/fake/app/pull/\(n)", createdAt: "2026-10-01T10:00:00Z", updatedAt: "2026-10-01T10:00:00Z",
                      reviewDecision: nil, additions: 0, deletions: 0, isDraft: false, labels: [], body: nil, mine: true)
    }

    private func make(prs: [ReviewPR], owner: Bool = true, mode: ReviewModeChoice = .pr, listed: Bool = true) async throws -> Rig {
        var l = ProjectLocalSettings()
        l.review.mode = mode
        PROJECTS_CFG.setLocal("FAKE", l)
        let rig = try await EpicRig()
        let source = FakeReviewSource(machine: "mba")
        let summary = ReviewSummary(key: "FAKE-1", kind: .code, machine: "mba", state: .ready, root: "/w", updatedAt: Date(), mode: .pr, prs: prs)
        source.seed([ReviewDetail(summary: summary)])
        let host = FakeCodeHost()
        let landing = PRLanding(store: rig.d.projectStore, events: rig.d.projectStore.events)
        landing.mayAct = { owner }
        landing.reviews = { listed ? [summary] : [] }
        landing.source = { _ in source }
        landing.host = { _ in (host, host.repo) }
        landing.itemKey = { _, _ in "FAKE-1" }
        return Rig(rig: rig, landing: landing, source: source, host: host, summary: summary)
    }

    private func status(_ r: Rig) -> String? { r.rig.d.projectStore.item(key: "FAKE-1")?.item.statusOptionId }

    func testMergedSetsDoneAndCallsUpdate() async throws {
        let r = try await make(prs: [pr(1)])
        let res = await r.landing.landed(key: "FAKE-1", pr: pr(1), caller: nil)
        XCTAssertEqual(res, PRLandingResult(key: "FAKE-1", merged: true, done: true, removed: true))
        XCTAssertEqual(status(r), "s-done")
        XCTAssertEqual(r.source.prUpdates.count, 1)
        XCTAssertEqual(r.source.prUpdates.first?.update.prs.map(\.state), [.merged])
        XCTAssertEqual(r.source.prUpdates.first?.update.cleanup, true)

        let rows = await r.rig.rows(count: 2).filter { $0.kind == .itemStateChanged }
        XCTAssertEqual(rows.count, 1, "one state row")
        XCTAssertEqual(rows.first?.actorType, .system)
        XCTAssertEqual(rows.first?.actor, "pr-landing")
        XCTAssertEqual(rows.first?.payload?["reason"], .string("pr-merged"))
    }

    func testCleanupOffIsSent() async throws {
        let r = try await make(prs: [pr(1)])
        var l = PROJECTS_CFG.local("FAKE")
        l.review.cleanup = false
        PROJECTS_CFG.setLocal("FAKE", l)
        _ = await r.landing.landed(key: "FAKE-1", pr: pr(1), caller: nil)
        XCTAssertEqual(r.source.prUpdates.first?.update.cleanup, false)
    }

    func testPartialMergeWaits() async throws {
        let r = try await make(prs: [pr(1), pr(2)])
        let first = await r.landing.landed(key: "FAKE-1", pr: pr(1), caller: nil)
        XCTAssertEqual(first.merged, false)
        XCTAssertEqual(first.done, false)
        XCTAssertNotEqual(status(r), "s-done")
        XCTAssertEqual(r.source.prUpdates.last?.update.prs.map(\.state), [.merged, .open], "the daemon learns the state")

        let second = await r.landing.landed(key: "FAKE-1", pr: pr(2), caller: nil)
        XCTAssertEqual(second.done, true)
        XCTAssertEqual(status(r), "s-done")
        let rows = await r.rig.rows(count: 2).filter { $0.kind == .itemStateChanged }
        XCTAssertEqual(rows.count, 1)
    }

    func testTwoMergesAtOnceGiveOneDone() async throws {
        let r = try await make(prs: [pr(1), pr(2)])
        async let a = r.landing.landed(key: "FAKE-1", pr: pr(1), caller: nil)
        async let b = r.landing.landed(key: "FAKE-1", pr: pr(2), caller: nil)
        _ = await (a, b)
        XCTAssertEqual(status(r), "s-done")
        XCTAssertEqual(r.source.prUpdates.last?.update.prs.map(\.state), [.merged, .merged])
        let rows = await r.rig.rows(count: 2).filter { $0.kind == .itemStateChanged }
        XCTAssertEqual(rows.count, 1)
    }

    func testNotTheOwnerDoesNothing() async throws {
        let r = try await make(prs: [pr(1)], owner: false)
        let res = await r.landing.landed(key: "FAKE-1", pr: pr(1), caller: nil)
        XCTAssertEqual(res, PRLandingResult(key: "FAKE-1", merged: false, done: false, removed: false))
        await r.landing.ended([change(1, state: "MERGED")], repo: "fake/app")
        await r.landing.reconcile()
        XCTAssertNotEqual(status(r), "s-done")
        XCTAssertEqual(r.source.prUpdates.count, 0)
    }

    func testALandingIsOpenUntilItsDoneWorks() async throws {
        let r = try await make(prs: [pr(1)])
        let item = try XCTUnwrap(r.rig.d.projectStore.item(key: "FAKE-1")?.item.id)
        r.rig.fake.failWrites(to: item, times: 2)
        let failed = await r.landing.landed(key: "FAKE-1", pr: pr(1), caller: nil)
        XCTAssertFalse(failed.done)
        XCTAssertTrue(r.landing.hasOpen)
        await r.landing.reconcile()
        XCTAssertFalse(r.landing.hasOpen)
    }

    func testReconcileAfterARestart() async throws {
        let r = try await make(prs: [])
        let c = try await r.host.open(r.host.repo, ChangeDraft(head: "FAKE-1/work", base: "main", title: "T", body: "B"))
        // The PR merged while the app was closed. The review still lists it as open.
        try await r.host.perform(.merge(.squash), on: ChangeRef(repo: r.host.repo, number: c.number, url: r.host.repo.url))
        let open = ReviewPR(repo: "fake/app", folder: "app", number: c.number, url: c.url, branch: "FAKE-1/work", base: "main", headSha: c.headSha ?? "")
        var s = r.summary
        s.prs = [open]
        let landing = PRLanding(store: r.rig.d.projectStore, events: r.rig.d.projectStore.events)
        landing.mayAct = { true }
        landing.reviews = { [s] }
        landing.source = { _ in r.source }
        landing.host = { _ in (r.host, r.host.repo) }
        await landing.reconcile()
        XCTAssertEqual(status(r), "s-done")
        XCTAssertEqual(r.source.prUpdates.last?.update.prs.map(\.state), [.merged])
    }

    func testReconcileSkipsAnOpenPR() async throws {
        let r = try await make(prs: [pr(1)])
        await r.landing.reconcile()
        XCTAssertNotEqual(status(r), "s-done")
        XCTAssertEqual(r.source.prUpdates.count, 0)
    }

    func testFallbackMatchByBody() async throws {
        let r = try await make(prs: [], listed: false)
        await r.landing.ended([change(7, state: "MERGED"), change(8, state: "CLOSED")], repo: "fake/app")
        XCTAssertEqual(status(r), "s-done", "the item of the body counts in pull request mode")

        let local = try await make(prs: [], mode: .local, listed: false)
        await local.landing.ended([change(7, state: "MERGED")], repo: "fake/app")
        XCTAssertNotEqual(status(local), "s-done", "a local project ignores the merge")
    }

    func testRetryAfterTheUpdateFails() async throws {
        let r = try await make(prs: [pr(1)])
        r.source.failure = ProviderError.transport("offline")
        let first = await r.landing.landed(key: "FAKE-1", pr: pr(1), caller: nil)
        XCTAssertEqual(first.done, true, "Done does not wait for the daemon")
        XCTAssertEqual(first.removed, false)
        XCTAssertEqual(status(r), "s-done")

        r.source.failure = nil
        await r.landing.reconcile()
        XCTAssertEqual(r.source.prUpdates.count, 2, "the update ran again")
        let again = await r.landing.landed(key: "FAKE-1", pr: pr(1), caller: nil)
        XCTAssertEqual(again.removed, true)
        XCTAssertEqual(r.source.prUpdates.count, 2, "a synced landing sends nothing more")
        let rows = await r.rig.rows(count: 2).filter { $0.kind == .itemStateChanged }
        XCTAssertEqual(rows.count, 1, "Done is set once")
    }

    func testTheCallerReachesTheDaemon() async throws {
        let r = try await make(prs: [pr(1)])
        let caller = MergeCaller(session: "s1", paneKey: "p1", harnessSession: "h1")
        _ = await r.landing.landed(key: "FAKE-1", pr: pr(1), caller: caller)
        XCTAssertEqual(r.source.prUpdates.first?.update.caller, caller)
    }
}
