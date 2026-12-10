import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// A daemon that records its queries. A query with `after` 0 gets `pages` pages, each with one row.
private final class RecordingEvents: ItemEventReader, @unchecked Sendable {
    private let lock = NSLock()
    private var _queries: [Event.Query] = []
    var queries: [Event.Query] { lock.withLock { _queries } }
    let more: Bool

    init(more: Bool = false) { self.more = more }

    func events(_ q: Event.Query) async throws -> Event.Page {
        lock.withLock { _queries.append(q) }
        let at = Date(timeIntervalSince1970: 1_793_000_000 + Double(q.after))
        let e = Event(seq: q.after + 1, seenAt: at, draft: EventDraft(id: "\(q.item)-\(q.after)", at: at, kind: .commentCreated, item: q.item, actorType: .human, actor: "a",
                                                                       via: "t", summary: "x"))
        return Event.Page(events: [e], next: q.after + 1, head: 9, more: more)
    }
}

@MainActor
final class EpicBurnUpsTests: XCTestCase {
    private let clock = ManualSchedule()

    private func burnUps(_ events: RecordingEvents) -> EpicBurnUps {
        EpicBurnUps(reader: { events }, bus: ChangeBus(schedule: clock.schedule), now: { Date(timeIntervalSince1970: 1_793_000_000) }, schedule: clock.schedule)
    }

    func testFetchReadsTheTreeWithKinds() async {
        let events = RecordingEvents()
        let b = burnUps(events)
        b.load("EPIC-A", members: ["K-1", "K-2"])
        await b.settled("EPIC-A")
        XCTAssertEqual(events.queries.count, 2)
        for q in events.queries {
            XCTAssertTrue(q.tree)
            XCTAssertEqual(q.kinds, EpicBurnUps.memberKinds)
        }
        XCTAssertEqual(Set(events.queries.map(\.item)), ["K-1", "K-2"])
        XCTAssertEqual(b.rows("EPIC-A")?.count, 2)
    }

    func testFetchPagesUpToTwoPages() async {
        let events = RecordingEvents(more: true)
        let b = burnUps(events)
        b.load("EPIC-A", members: ["K-1"])
        await b.settled("EPIC-A")
        XCTAssertEqual(events.queries.map(\.after), [0, 1], "the daemon says more, but the read stops at 2 pages")
        XCTAssertEqual(b.rows("EPIC-A")?.count, 2)
    }

    func testReceivedAddsAMemberRow() async {
        let b = burnUps(RecordingEvents())
        b.load("EPIC-A", members: ["K-1"])
        await b.settled("EPIC-A")
        let at = Date()
        func frame(_ id: String, kind: Event.Kind = "pr.opened", item: String, parent: String? = nil) -> Event {
            Event(seq: 50, seenAt: at, draft: EventDraft(id: id, at: at, kind: kind, item: item, parentItem: parent, actorType: .human, actor: "a", via: "t", summary: id))
        }
        b.received(frame("mine", item: "k-1"))
        b.received(frame("sub", item: "K-1A", parent: "K-1"))
        b.received(frame("other", item: "K-9"))
        b.received(frame("prompt", kind: "prompt.sent", item: "K-1"))
        XCTAssertEqual(Set(b.rows("EPIC-A")?.map(\.id) ?? []), ["K-1-0", "mine", "sub"])
    }
}
