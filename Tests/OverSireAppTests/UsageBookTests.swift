import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

private func usagePage(tokens: Int) -> TokenUsagePage {
    TokenUsagePage(since: Date(timeIntervalSince1970: 0), until: Date(timeIntervalSince1970: 1), tz: "UTC", by: [],
                   total: TokenUsageTotal(tokens: TokenCounts(input: tokens), messages: 1), groups: [], more: false)
}

/// A daemon that gives one page. It counts its calls and fails while `failure` is set.
private final class FakeUsage: UsageReader, @unchecked Sendable {
    private let lock = NSLock()
    private var _queries: [UsageQuery] = []
    private var _failure: Error?
    let machine = "devbox"
    var queries: [UsageQuery] { lock.withLock { _queries } }
    var failure: Error? { get { lock.withLock { _failure } } set { lock.withLock { _failure = newValue } } }

    func usage(_ q: UsageQuery) async throws -> TokenUsagePage {
        lock.withLock { _queries.append(q) }
        if let failure { throw failure }
        return usagePage(tokens: 10)
    }
}

@MainActor
final class UsageBookTests: XCTestCase {
    private let clock = ManualSchedule()
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private lazy var bus = ChangeBus(schedule: clock.schedule)

    private func book(_ r: (any UsageReader)?) -> UsageBook {
        UsageBook(reader: { r }, bus: bus, now: { self.t0.addingTimeInterval(self.clock.now) }, schedule: clock.schedule,
                  zone: TimeZone(identifier: "Europe/Berlin")!)
    }

    private func event(_ kind: Event.Kind, item: String, parent: String? = nil, tokens: Bool = true) -> Event {
        let d = EventDraft(id: "e1", at: t0, kind: kind, item: item, parentItem: parent, actorType: .agent, actor: "claude", via: "daemon@mba",
                           summary: "x", payload: tokens ? ["tokens": .object(["input": .int(5)])] : [:])
        return Event(seq: 1, seenAt: t0, draft: d)
    }

    private func load(_ b: UsageBook, _ q: UsageQuery, force: Bool = false) async {
        b.load(q, force: force)
        await b.settled(q)
    }

    private let item = UsageQuery(by: [.item, .phase], item: "K-1", tree: true)

    func testCachesByQuery() async {
        let fake = FakeUsage()
        let b = book(fake)
        await load(b, item)
        await load(b, item)
        XCTAssertEqual(fake.queries.count, 1)
        clock.advance(61)
        await load(b, item)
        XCTAssertEqual(fake.queries.count, 2)
        XCTAssertEqual(b.page(item)?.total.tokens.input, 10)
    }

    func testReadsInTheZoneOfTheMac() async {
        let fake = FakeUsage()
        let b = book(fake)
        await load(b, item)
        XCTAssertEqual(fake.queries.first?.tz, "Europe/Berlin")
        XCTAssertNotNil(b.page(item), "the page is found with the query that has no zone")
    }

    func testDifferentQueriesReadApart() async {
        let fake = FakeUsage()
        let b = book(fake)
        var other = item
        other.by = [.session, .item]
        await load(b, item)
        await load(b, other)
        XCTAssertEqual(fake.queries.count, 2)
        XCTAssertNotNil(b.page(item))
        XCTAssertNotNil(b.page(other))
        XCTAssertEqual(b.cached, 2)
    }

    func testTurnEndedMakesItemOld() async {
        let b = book(FakeUsage())
        await load(b, item)
        clock.advance(0.25)
        var got: [DataChange] = []
        let o = bus.observe { got.append($0) }
        b.received(event(.commentCreated, item: "K-1"))
        XCTAssertFalse(b.isStale(item), "a comment does nothing")
        b.received(event(.turnEnded, item: "k-1", tokens: false))
        XCTAssertFalse(b.isStale(item), "a turn with no tokens does nothing")
        b.received(event(.turnEnded, item: "K-1"))
        XCTAssertTrue(b.isStale(item))
        clock.advance(0.25)
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got.first?.domains, .usage)
        XCTAssertEqual(got.first?.items, ["K-1"])
        withExtendedLifetime(o) {}
    }

    func testStaleQueryReadsAgainAtOnce() async {
        let fake = FakeUsage()
        let b = book(fake)
        await load(b, item)
        b.received(event(.subagentEnded, item: "K-1"))
        await load(b, item)
        XCTAssertEqual(fake.queries.count, 2, "no 60 s wait")
        XCTAssertFalse(b.isStale(item))
    }

    func testFrameForAnotherItemLeavesItemQueryAlone() async {
        let b = book(FakeUsage())
        await load(b, item)
        b.received(event(.sessionEnded, item: "K-2"))
        XCTAssertFalse(b.isStale(item))
        b.received(event(.sessionEnded, item: "K-2", parent: "K-1"))
        XCTAssertTrue(b.isStale(item), "the parent item counts")
    }

    func testFrameMakesInsightsOld() async {
        let b = book(FakeUsage())
        let insights = UsageQuery(by: [.day, .model])
        await load(b, insights)
        await load(b, item)
        b.received(event(.turnEnded, item: "K-9"))
        XCTAssertTrue(b.isStale(insights))
        XCTAssertFalse(b.isStale(item))
    }

    func testFrameMakesEpicOld() async {
        let b = book(FakeUsage())
        let epic = UsageQuery(by: [.item, .phase], epic: "EPIC-1A2B")
        await load(b, epic)
        clock.advance(0.25)
        var got: [DataChange] = []
        let o = bus.observe { got.append($0) }
        b.received(event(.turnEnded, item: "K-9"))
        XCTAssertTrue(b.isStale(epic))
        clock.advance(0.25)
        XCTAssertEqual(got.first?.items, ["K-9", "EPIC-1A2B"])
        withExtendedLifetime(o) {}
    }

    func testStatuses() async {
        let none = book(nil)
        await load(none, item)
        XCTAssertEqual(none.status(item), .noDaemon)
        XCTAssertNil(none.page(item))

        let old = FakeUsage()
        old.failure = ProviderError.notFound
        let b1 = book(old)
        await load(b1, item)
        XCTAssertEqual(b1.status(item), .oldDaemon("devbox"))
        XCTAssertEqual(b1.status(item).text, "The daemon on devbox does not keep token usage yet. Update oversire on devbox.")

        let off = FakeUsage()
        off.failure = ProviderError.vendor(code: "503", message: "The home daemon on mini does not answer.")
        let b2 = book(off)
        await load(b2, item)
        XCTAssertEqual(b2.status(item), .homeOffline("The home daemon on mini does not answer."))

        let bad = FakeUsage()
        bad.failure = ProviderError.vendor(code: "400", message: "tree needs item")
        let b3 = book(bad)
        await load(b3, item)
        XCTAssertEqual(b3.status(item), .failed("Tree needs item."))

        let ok = book(FakeUsage())
        XCTAssertEqual(ok.status(item), .idle)
        await load(ok, item)
        XCTAssertEqual(ok.status(item), .ok)
    }

    func testAFailedReadKeepsThePage() async {
        let fake = FakeUsage()
        let b = book(fake)
        await load(b, item)
        fake.failure = ProviderError.transport("daemon down")
        await load(b, item, force: true)
        XCTAssertNotNil(b.page(item))
        XCTAssertEqual(b.status(item), .ok, "a page shows, with its old data")
    }

    func testKeepsLimit() async {
        let b = book(FakeUsage())
        let queries = (1...65).map { UsageQuery(by: [.day], limit: $0) }
        for q in queries { await load(b, q) }
        XCTAssertEqual(b.cached, UsageBook.keep)
        XCTAssertFalse(b.has(queries[0]), "the oldest goes")
        XCTAssertTrue(b.has(queries[64]))
    }

    func testSeedDoesNotRead() async {
        let fake = FakeUsage()
        let b = book(fake)
        b.reads = false
        let seeded = usagePage(tokens: 77)
        b.seed(item, seeded)
        await load(b, item)
        XCTAssertEqual(fake.queries.count, 0)
        XCTAssertEqual(b.page(item), seeded)
        XCTAssertEqual(b.status(item), .ok)
        let old = UsageQuery(by: [.day])
        b.seed(old, nil, status: .oldDaemon("devbox"))
        XCTAssertEqual(b.status(old), .oldDaemon("devbox"))
        XCTAssertNil(b.page(old))
    }

    func testAccountChangePostsUsage() {
        let b = book(nil)
        let center = NotificationCenter()
        var labels = ["claude:max=Claude · Max"]
        b.watchAccounts(signature: { labels }, center: center)
        clock.advance(0.25)
        var got: [DataChange] = []
        let o = bus.observe { got.append($0) }

        center.post(name: AgentCatalog.changed, object: nil)
        clock.advance(0.25)
        XCTAssertTrue(got.isEmpty, "the same labels post nothing")

        labels = ["claude:max=Claude · Max 20x"]
        center.post(name: AgentCatalog.changed, object: nil)
        clock.advance(0.25)
        XCTAssertEqual(got.map(\.domains), [.usage], "a new label posts the usage domain for all keys")
        XCTAssertEqual(got.first?.items, [])

        labels = ["claude:max=Claude · Max 20x", "codex:x=Codex · X"]
        bus.post(DataChange(.limits, origin: .event))
        clock.advance(0.25)
        XCTAssertEqual(got.count, 2, "a Limits change with new accounts posts too")
        XCTAssertTrue(got.last?.domains.contains(.limits) == true)
        withExtendedLifetime(o) {}
    }
}
