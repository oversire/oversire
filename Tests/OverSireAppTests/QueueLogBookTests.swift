import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// A daemon that gives one page, as an old daemon does: it ignores the filters. It counts its calls and fails while
/// `failure` is set.
private final class FakeQueueEvents: QueueEventReader, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    private var _failure: Error?
    private var _since: [Date] = []
    var calls: Int { lock.withLock { _calls } }
    var failure: Error? { get { lock.withLock { _failure } } set { lock.withLock { _failure = newValue } } }
    /// The `since` of each call.
    var since: [Date] { lock.withLock { _since } }
    let rows: [Event]

    init(_ rows: [Event]) { self.rows = rows }

    func eventRows(kinds: [String], project: String?, since: Date?, after: Int64, limit: Int?) async throws -> Event.Page {
        lock.withLock {
            _calls += 1
            _since.append(since ?? .distantPast)
        }
        if let failure { throw failure }
        return Event.Page(events: rows, next: 1, head: 1, more: false)
    }
}

@MainActor
final class QueueLogBookTests: XCTestCase {
    private let clock = ManualSchedule()
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private let day: TimeInterval = 86_400

    private func startOfDay(_ d: Date) -> Date { Calendar.current.startOfDay(for: d) }

    private func row(_ id: String, project: String, minutes: TimeInterval, kind: Event.Kind = .queuePicked) -> Event {
        let at = t0.addingTimeInterval(minutes * 60)
        return Event(seq: 1, seenAt: at, draft: EventDraft(id: id, at: at, kind: kind, item: "K-1", project: project, actorType: .system,
                                                           actor: "queue", via: "daemon", summary: id))
    }

    private func book(_ events: FakeQueueEvents) -> QueueLogBook {
        QueueLogBook(reader: { events }, bus: ChangeBus(schedule: clock.schedule),
                     now: { self.t0.addingTimeInterval(self.clock.now) }, schedule: clock.schedule)
    }

    func testRowsOfTheProjectOnly() async {
        let events = FakeQueueEvents([row("a", project: "car", minutes: 0), row("b", project: "SLING", minutes: 5),
                                      row("c", project: "CAR", minutes: 10, kind: .itemViewed)])
        let b = book(events)
        XCTAssertNil(b.rows("CAR"), "no read, no rows")
        b.load("car")
        await b.settled("CAR")
        XCTAssertEqual(b.rows("CAR")?.map(\.id), ["a"], "the rows of the project and its kinds, newest first")
        XCTAssertEqual(b.rows("car")?.map(\.id), ["a"], "the project has no case")
        XCTAssertNil(b.rows("SLING"), "the other project is not read")
        XCTAssertEqual(events.since, [startOfDay(t0)])
    }

    func testAReceivedFrameAddsARow() async {
        let events = FakeQueueEvents([row("a", project: "CAR", minutes: 0)])
        let b = book(events)
        b.load("CAR")
        await b.settled("CAR")
        let post = { (e: Event) in NotificationCenter.default.post(name: EventDesk.received, object: e) }
        post(row("other", project: "SLING", minutes: 1))
        post(row("viewed", project: "CAR", minutes: 2, kind: .itemViewed))
        post(row("held", project: "CAR", minutes: 3, kind: .queueHeld))
        let added = await Wait.until(timeout: .seconds(1)) { b.rows("CAR")?.count == 2 }
        XCTAssertTrue(added, "the frame of the project adds its row")
        XCTAssertEqual(b.rows("CAR")?.map(\.id), ["held", "a"], "a row of another kind stays out")
        XCTAssertNil(b.rows("SLING"), "a frame of another project makes no book")
        XCTAssertEqual(events.calls, 1, "a frame starts no read")
    }

    func testFailedReadKeepsTheOldRows() async {
        let events = FakeQueueEvents([row("a", project: "CAR", minutes: 0)])
        let b = book(events)
        b.load("CAR")
        await b.settled("CAR")
        events.failure = ProviderError.transport("daemon down")
        b.load("CAR", force: true)
        await b.settled("CAR")
        XCTAssertEqual(b.rows("CAR")?.map(\.id), ["a"], "a failed read keeps the rows")
    }

    func testRowsOfYesterdayAreDropped() async {
        let events = FakeQueueEvents([row("yesterday", project: "CAR", minutes: -day / 60), row("today", project: "CAR", minutes: 0)])
        let b = book(events)
        b.load("CAR")
        await b.settled("CAR")
        XCTAssertEqual(b.rows("CAR")?.map(\.id), ["today"], "the row of yesterday is out")
        XCTAssertEqual(events.since, [startOfDay(t0)], "the read starts at the day of now")
        clock.advance(2 * day)
        b.load("CAR", force: true)
        await b.settled("CAR")
        XCTAssertEqual(events.since, [startOfDay(t0), startOfDay(t0.addingTimeInterval(2 * day))], "the new read starts at the new day")
        XCTAssertEqual(b.rows("CAR")?.map(\.id), [], "the row is from an old day now")
    }

    /// OVERSIRE-1101: the log of the Queue page has the `autopilot.*` rows. An `autopilot.*_all` row has no project: each project keeps it.
    func testAnAutopilotAllRowShowsInEachProject() async {
        let all = Event(seq: 2, seenAt: t0, draft: EventDraft(id: "all", at: t0, kind: .autopilotPausedAll, item: nil, project: nil, actorType: .human,
                                                              actor: "fritz", via: "app@mbp", summary: "All projects paused until Mon 09:00"))
        let kept = QueueLogBook.keep([row("a", project: "car", minutes: 0), all, row("other", project: "SLING", minutes: 1, kind: .autopilotPaused)], project: "CAR", since: startOfDay(t0))
        XCTAssertEqual(Set(kept.map(\.id)), ["a", "all"], "the rows of the project and the rows of all projects")
        XCTAssertTrue(QueueLogBook.kinds.contains("autopilot.*"))

        let events = FakeQueueEvents([row("a", project: "CAR", minutes: 0)])
        let b = book(events)
        b.load("CAR")
        await b.settled("CAR")
        NotificationCenter.default.post(name: EventDesk.received, object: all)
        let added = await Wait.until(timeout: .seconds(1)) { b.rows("CAR")?.count == 2 }
        XCTAssertTrue(added, "a frame of all projects adds its row to the book")
        XCTAssertNil(b.rows("SLING"), "a frame makes no book")
    }
}
