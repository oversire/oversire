import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// A home daemon with the held run of the board "Run page, pace holds", and a book with manual timers.
@MainActor
final class ConductBookTests: XCTestCase {
    private let daemon = FakeDaemon(machine: "mini")
    private let timers = ManualTimers()
    private var changes = 0
    private lazy var bus = ChangeBus(schedule: { _, f in f() })
    private lazy var client = DaemonClient(base: URL(string: "http://mini:7690")!, token: nil, http: daemon)
    private lazy var book = ConductBook(home: { [unowned self] in self.client }, after: { [unowned self] in self.timers.after($0, $1, $2) }, bus: bus)
    private var observation: ChangeBus.Observation?

    override func setUp() async throws {
        daemon.conductRuns = [try verifyFixture(ConductRun.self, "conduct-run", "held")]
        observation = bus.observe { [weak self] c in if c.domains.contains(.conduct) { self?.changes += 1 } }
    }

    override func tearDown() { observation = nil; daemon.conductRuns = nil }

    private func event(_ kind: String) -> Event {
        Event(seq: 1, seenAt: Date(), draft: EventDraft(id: "x:\(kind)", at: Date(), kind: Event.Kind(rawValue: kind), actorType: .system, actor: "daemon", via: "daemon", summary: ""))
    }

    private var listReads: Int { daemon.calls.filter { $0 == "GET /v1/runs" }.count }
    private var runReads: Int { daemon.calls.filter { $0 == "GET /v1/runs/r-4a44bd" }.count }

    func testRefreshKeepsTheOpenRunsAndPostsOnce() async throws {
        await book.refresh()
        XCTAssertEqual(book.status, .ok)
        XCTAssertEqual(book.open.map(\.id.rawValue), ["r-4a44bd"])
        XCTAssertEqual(book.run("r-4a44bd")?.conductor.harness, "opencode")
        XCTAssertEqual(book.open(scope: "4a44bd")?.id, "r-4a44bd")
        XCTAssertNil(book.open(scope: "nope"))
        XCTAssertEqual(changes, 1)
        await book.refresh()
        XCTAssertEqual(changes, 1, "a read that changes nothing posts nothing")
        daemon.conductRuns = []
        await book.refresh()
        XCTAssertEqual(book.open, [], "a run that closed on home leaves the open runs")
    }

    func testReadsOnRunEvent() async throws {
        await book.refresh()
        let before = listReads
        book.received(event("conduct.merged"))
        await book.settled()
        XCTAssertEqual(listReads, before + 1)
        book.received(event("ci.failed"))
        await book.settled()
        XCTAssertEqual(listReads, before + 1, "a CI event is no hint for the runs")
        book.received(event("pace.held"))
        await book.settled()
        XCTAssertEqual(listReads, before + 2)
    }

    func testPollsEach60s() async throws {
        book.start()
        await book.settled()
        XCTAssertEqual(listReads, 1)
        XCTAssertEqual(timers.pending, 1)
        timers.fire(through: 60)
        await book.settled()
        XCTAssertEqual(listReads, 2)
        XCTAssertEqual(timers.pending, 1, "the book schedules again after each tick")
    }

    func testWatchReadsEach10s() async throws {
        book.watch("r-4a44bd")
        await book.settled()
        XCTAssertEqual(runReads, 1, "a watched run is read at once")
        timers.fire(through: 10)
        await book.settled()
        timers.fire(through: 10)
        await book.settled()
        XCTAssertEqual(runReads, 3)
        book.unwatch("r-4a44bd")
        timers.fire(through: 10)
        await book.settled()
        XCTAssertEqual(runReads, 3, "after unwatch no read runs")
        XCTAssertEqual(timers.pending, 0)
    }

    func testOldHomeStatus() async throws {
        daemon.conductRuns = nil
        await book.refresh()
        XCTAssertEqual(book.status, .oldHome("mini"))
        XCTAssertEqual(book.status.text, "The home daemon on mini has no runs yet. Update oversire on mini.")
    }

    func testNoDaemonAndOfflineStatus() async throws {
        await ConductBook(home: { nil }, bus: bus).refresh()
        XCTAssertEqual(ConductBook.Status.noDaemon.text, "Runs need the OverSire daemon. Set it up in Settings › Machines.")
        await book.refresh()
        daemon.online = false
        await book.refresh()
        XCTAssertEqual(book.status, .homeOffline("mini"))
        XCTAssertEqual(book.status.text, "The home daemon on mini does not answer.")
        XCTAssertEqual(book.open.count, 1, "the last good read stays")
    }

    func testA404OfAWatchedRunRemovesIt() async throws {
        await book.refresh()
        daemon.conductRuns = []
        book.watch("r-4a44bd")
        await book.settled()
        XCTAssertNil(book.run("r-4a44bd"), "the home has no such run any more")
    }
}
