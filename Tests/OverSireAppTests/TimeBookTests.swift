import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// A daemon that gives one page and spans in two pages. It counts its calls and fails while `failure` is set.
private final class FakeTime: TimeReader, @unchecked Sendable {
    private let lock = NSLock()
    private var _queries: [AgentTimeQuery] = []
    private var _afters: [Int?] = []
    private var _failure: Error?
    private var _ties: [AgentSpanTieRequest] = []
    let machine = "devbox"
    var tieReady = true
    var ties: [AgentSpanTieRequest] { lock.withLock { _ties } }
    var queries: [AgentTimeQuery] { lock.withLock { _queries } }
    var afters: [Int?] { lock.withLock { _afters } }
    var failure: Error? { get { lock.withLock { _failure } } set { lock.withLock { _failure = newValue } } }

    func agentTime(_ q: AgentTimeQuery) async throws -> AgentTimePage {
        lock.withLock { _queries.append(q) }
        if let failure { throw failure }
        return AgentTimePage(key: q.key, total: AgentTimeSplit(model: 5), activeMs: 5, idleMs: 0, openMs: 5)
    }

    func agentSpans(_ q: AgentSpanQuery, after: Int?) async throws -> AgentSpanPage {
        lock.withLock { _afters.append(after) }
        if let failure { throw failure }
        let t = Date(timeIntervalSince1970: after == nil ? 100 : 50)
        let s = AgentSpan(id: "claude:\(after ?? 0)", start: t, end: t.addingTimeInterval(1), machine: "mini", harness: "claude", session: "s1",
                          kind: .model, source: "transcript")
        return AgentSpanPage(spans: [s], next: 7, more: after == nil)
    }

    func tieTime(_ r: AgentSpanTieRequest) async throws -> AgentSpanTieResult {
        lock.withLock { _ties.append(r) }
        if let failure { throw failure }
        return AgentSpanTieResult(item: r.item, session: r.session, spans: 2, usage: 1)
    }

    func timeTieReady() async throws -> Bool { tieReady }
}

@MainActor
final class TimeBookTests: XCTestCase {
    private let clock = ManualSchedule()
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private lazy var bus = ChangeBus(schedule: clock.schedule)

    private func book(_ r: (any TimeReader)?) -> TimeBook {
        TimeBook(reader: { r }, bus: bus, now: { self.t0.addingTimeInterval(self.clock.now) }, schedule: clock.schedule)
    }

    private func event(_ kind: OverSireCore.Event.Kind, item: String, parent: String? = nil, time: Bool = true) -> OverSireCore.Event {
        let d = EventDraft(id: "e1", at: t0, kind: kind, item: item, parentItem: parent, actorType: .agent, actor: "claude", via: "daemon@mba",
                           summary: "x", payload: time ? ["time": .object(["model": .int(5)])] : [:])
        return OverSireCore.Event(seq: 1, seenAt: t0, draft: d)
    }

    private func load(_ b: TimeBook, _ q: AgentTimeQuery, force: Bool = false) async {
        b.load(q, force: force)
        await b.settled(q)
    }

    func testCachesByQuery() async {
        let fake = FakeTime()
        let b = book(fake)
        let q = AgentTimeQuery(key: "K-1")
        await load(b, q)
        await load(b, q)
        XCTAssertEqual(fake.queries.count, 1)
        clock.advance(61)
        await load(b, q)
        XCTAssertEqual(fake.queries.count, 2)
        XCTAssertEqual(b.page(q)?.activeMs, 5)
    }

    func testSpansReadAllPagesInStartOrder() async {
        let fake = FakeTime()
        let b = book(fake)
        let q = AgentSpanQuery(key: "K-1")
        b.loadSpans(q)
        await b.settledSpans(q)
        XCTAssertEqual(fake.afters, [nil, 7])
        XCTAssertEqual(b.spans(q)?.map(\.id), ["claude:7", "claude:0"])
    }

    func testReceivedMarksItemAndTreeQueriesOld() async {
        let fake = FakeTime()
        let b = book(fake)
        let own = AgentTimeQuery(key: "K-2"), parent = AgentTimeQuery(key: "K-1"), tree = AgentTimeQuery(key: "EPIC-1", tree: true)
        let other = AgentTimeQuery(key: "K-9")
        for q in [own, parent, tree, other] { await load(b, q) }
        clock.advance(0.25)
        var posted: Set<String> = []
        let watch = bus.observe { c in posted.formUnion(c.items) }
        b.received(event(.turnEnded, item: "K-2", parent: "K-1"))
        b.received(event(.gitCommit, item: "K-9"))
        b.received(event(.turnEnded, item: "K-9", time: false))
        clock.advance(0.25)
        XCTAssertTrue(b.isStale(own))
        XCTAssertTrue(b.isStale(parent))
        XCTAssertTrue(b.isStale(tree))
        XCTAssertFalse(b.isStale(other))
        XCTAssertEqual(posted, ["K-1", "K-2", "EPIC-1"])
        withExtendedLifetime(watch) {}
        await load(b, own)
        XCTAssertEqual(fake.queries.filter { $0 == own }.count, 2, "an old page reads again")
    }

    func testOldDaemon() async {
        let fake = FakeTime()
        fake.failure = ProviderError.notFound
        let b = book(fake)
        let q = AgentTimeQuery(key: "K-1")
        await load(b, q)
        XCTAssertEqual(b.status(q), .oldDaemon("devbox"))
        XCTAssertEqual(b.status(q).text, "The daemon on devbox does not keep agent time yet. Update oversire on devbox.")
        XCTAssertNil(b.page(q))
    }

    func testHomeOfflineAndNoDaemon() async {
        let fake = FakeTime()
        fake.failure = ProviderError.vendor(code: "503", message: "Home mini is offline.")
        let b = book(fake)
        let q = AgentTimeQuery(key: "K-1")
        await load(b, q)
        XCTAssertEqual(b.status(q), .homeOffline("Home mini is offline."))
        let none = book(nil)
        await load(none, q)
        XCTAssertEqual(none.status(q), .noDaemon)
    }

    func testTieEventMarksAllQueriesOld() async {
        let fake = FakeTime()
        let b = book(fake)
        let a = AgentTimeQuery(key: "K-2"), tree = AgentTimeQuery(key: "EPIC-1", tree: true), spans = AgentSpanQuery(key: "K-9")
        for q in [a, tree] { await load(b, q) }
        b.loadSpans(spans)
        await b.settledSpans(spans)
        XCTAssertTrue(b.canTie, "the reader has agent-time-tie")
        clock.advance(0.25)
        var posted: Set<String> = []
        let watch = bus.observe { c in posted.formUnion(c.items) }
        b.received(event(.itemTimeTied, item: "K-5", time: false))
        clock.advance(0.25)
        XCTAssertTrue(b.isStale(a))
        XCTAssertTrue(b.isStale(tree))
        XCTAssertEqual(posted, ["K-2", "EPIC-1", "K-9"])
        withExtendedLifetime(watch) {}
    }

    func testTieSendsEachRequestAndMarksQueriesOld() async throws {
        let fake = FakeTime()
        let b = book(fake)
        let q = AgentTimeQuery(key: "EPIC-1", tree: true)
        await load(b, q)
        let reqs = [AgentSpanTieRequest(item: "K-1", session: "s1", agent: "main"), AgentSpanTieRequest(item: "K-1", session: "s1", agent: "a1")]
        let r = try await b.tie(reqs)
        XCTAssertEqual(r.map(\.spans), [2, 2])
        XCTAssertEqual(fake.ties, reqs)
        XCTAssertTrue(b.isStale(q))
        await load(b, q)
        XCTAssertEqual(fake.queries.count, 2, "the page reads again after the tie")
    }

    func testNoTieFeature() async {
        let fake = FakeTime()
        fake.tieReady = false
        let b = book(fake)
        await load(b, AgentTimeQuery(key: "K-1"))
        XCTAssertFalse(b.canTie)
    }
}
