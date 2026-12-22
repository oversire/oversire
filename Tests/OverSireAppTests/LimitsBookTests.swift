import OverSireAssistant
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// A home daemon with the accounts of agent-accounts-page/four.
@MainActor
final class LimitsFixture {
    static let t0 = ISO8601DateFormatter().date(from: "2026-12-13T09:55:00Z")!
    static let codex: AgentAccountID = "codex-4b8d0e6f1a2c9e7d5b31"
    static let max: AgentAccountID = "claude-7c1e9a40b25d3f8e3f2a"

    let daemon = FakeDaemon(machine: "mini")
    var now = LimitsFixture.t0
    var sessionReads = 0
    var limitChanges = 0
    var posts = 0
    var home: LimitsBook.Home
    private var observers: [Any] = []
    lazy var book: LimitsBook = {
        // Weak: a task of the book can run after the test ends.
        let b = LimitsBook(home: { [weak self] in self?.home ?? .noDaemon },
                           sessions: { [weak self] in self?.sessionReads += 1; return [] },
                           via: { "app@mbp" }, clock: { [weak self] in self?.now ?? LimitsFixture.t0 }, bus: bus)
        observers.append(NotificationCenter.default.addObserver(forName: LimitsBook.changed, object: b, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.posts += 1 }
        })
        return b
    }()
    private let bus = ChangeBus(schedule: { _, f in f() })

    init() throws {
        daemon.agentAccounts = try verifyFixture(AgentAccountsPage.self, "agent-accounts-page", "four")
        home = .ok(machine: "mini", client: DaemonClient(base: URL(string: "http://mini:7690")!, token: nil, http: daemon))
        observers.append(bus.observe { [weak self] c in if c.domains.contains(.limits) { self?.limitChanges += 1 } })
    }

    deinit { observers.compactMap { $0 as? NSObjectProtocol }.forEach(NotificationCenter.default.removeObserver) }

    var gets: Int { daemon.calls.filter { $0 == "GET /v1/agent-accounts" }.count }
    func card(_ id: AgentAccountID) -> AgentLimitsBoard.Card? { book.board.cards.first { $0.id == id } }
}

@MainActor
final class LimitsBookTests: XCTestCase {
    private func event(_ kind: Event.Kind, payload: [String: JSONValue]? = nil) -> Event {
        Event(seq: 1, seenAt: LimitsFixture.t0, draft: EventDraft(id: "x:\(kind.rawValue)", at: LimitsFixture.t0, kind: kind, actorType: .system,
                                                                  actor: "daemon", via: "daemon", summary: "", payload: payload))
    }

    func testRefreshBuildsTheBoardAndPostsOnce() async throws {
        let f = try LimitsFixture()
        await f.book.refresh()
        XCTAssertEqual(f.book.status, .ok)
        XCTAssertEqual(f.book.board.cards.count, 4)
        XCTAssertEqual(f.book.loadedAt, LimitsFixture.t0)
        XCTAssertEqual(f.posts, 1)
        XCTAssertEqual(f.limitChanges, 1)
    }

    func testForceRefreshSendsTheQuery() async throws {
        let f = try LimitsFixture()
        await f.book.refresh(force: true)
        XCTAssertEqual(f.daemon.requests.last { $0.url?.path == "/v1/agent-accounts" }?.url?.query, "refresh=1")
        XCTAssertEqual(f.book.status, .ok)
    }

    func testNoDaemonState() async throws {
        let f = try LimitsFixture()
        f.home = .noDaemon
        await f.book.refresh()
        XCTAssertEqual(f.book.status, .noDaemon)
        XCTAssertTrue(f.daemon.requests.isEmpty)
        XCTAssertNotNil(f.book.status.text)
    }

    func testOfflineKeepsTheLastPage() async throws {
        let f = try LimitsFixture()
        await f.book.refresh()
        f.daemon.online = false
        await f.book.refresh()
        XCTAssertEqual(f.book.status, .homeOffline("mini"))
        XCTAssertEqual(f.book.page?.accounts.count, 4)
        f.home = .offline("mini")
        await f.book.refresh()
        XCTAssertEqual(f.book.board.cards.count, 4)
    }

    func testAnOldHomeState() async throws {
        let f = try LimitsFixture()
        f.daemon.agentAccounts = nil
        await f.book.refresh()
        XCTAssertEqual(f.book.status, .oldHome("mini"))
        XCTAssertEqual(f.book.board, .empty)
    }

    func testRefreshReadsThePace() async throws {
        let f = try LimitsFixture()
        f.daemon.pace = try verifyFixture(PacePage.self, "pace-page", "mixed")
        await f.book.refresh()
        XCTAssertEqual(f.book.pace?.accounts.map(\.state), [.atReserve, .ahead, .ahead, .unread])
        XCTAssertEqual(f.daemon.calls.filter { $0 == "GET /v1/pace" }.count, 1)
    }

    func testAnOldHomeHasNoPace() async throws {
        let f = try LimitsFixture()
        f.daemon.pace = try verifyFixture(PacePage.self, "pace-page", "mixed")
        await f.book.refresh()
        XCTAssertNotNil(f.book.pace)
        f.daemon.pace = nil
        await f.book.refresh()
        XCTAssertEqual(f.book.status, .ok)
        XCTAssertNil(f.book.pace)
        XCTAssertEqual(f.book.page?.accounts.count, 4)
    }

    func testAMemberKeepsTheHomeText() async throws {
        let f = try LimitsFixture()
        let http = RecordedHTTP()
        http.on("GET", "http://mbp:7690/v1/agent-accounts", 409, #"{"error":"mini is home","home":"mini"}"#)
        f.home = .ok(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: http))
        await f.book.refresh()
        XCTAssertEqual(f.book.status, .failed("mini is home"))
    }

    func testAcknowledgeSendsViaAndMerges() async throws {
        let f = try LimitsFixture()
        await f.book.refresh()
        XCTAssertEqual(f.card(LimitsFixture.codex)?.state, .open)
        let e = await f.book.acknowledge(LimitsFixture.codex)
        XCTAssertNil(e)
        XCTAssertEqual(f.daemon.agentAckRequests.last?.via, "app@mbp")
        XCTAssertEqual(f.daemon.agentAckRequests.last?.account, LimitsFixture.codex)
        XCTAssertEqual(f.daemon.agentAckRequests.last?.level, .high)
        XCTAssertEqual(f.card(LimitsFixture.codex)?.state, .acknowledged)
        XCTAssertEqual(f.gets, 2, "a read after the change")
    }

    func testUndoOpensTheCardAgain() async throws {
        let f = try LimitsFixture()
        await f.book.refresh()
        XCTAssertEqual(f.card(LimitsFixture.max)?.state, .acknowledged)
        let e = await f.book.undo(LimitsFixture.max)
        XCTAssertNil(e)
        XCTAssertEqual(f.daemon.agentAckRequests.last?.undo, true)
        XCTAssertEqual(f.card(LimitsFixture.max)?.state, .open)
    }

    func testAcknowledgeAllSendsNoAccount() async throws {
        let f = try LimitsFixture()
        await f.book.refresh()
        let e = await f.book.acknowledgeAll()
        XCTAssertNil(e)
        XCTAssertNil(f.daemon.agentAckRequests.last?.account)
        XCTAssertEqual(f.daemon.agentAckRequests.last?.level, .reached)
        XCTAssertNil(f.book.board.worstOpen)
    }

    func testAFailedAckKeepsTheCardOpen() async throws {
        let f = try LimitsFixture()
        await f.book.refresh()
        f.daemon.online = false
        let e = await f.book.acknowledge(LimitsFixture.codex)
        XCTAssertNotNil(e)
        XCTAssertEqual(f.book.lastError, e)
        XCTAssertEqual(f.card(LimitsFixture.codex)?.state, .open)
    }

    func testAnUnknownAccountRefreshes() async throws {
        let f = try LimitsFixture()
        await f.book.refresh()
        var p = try XCTUnwrap(f.daemon.agentAccounts)
        p.accounts.removeAll { $0.id == LimitsFixture.codex }
        f.daemon.agentAccounts = p
        let e = await f.book.acknowledge(LimitsFixture.codex)
        XCTAssertEqual(e, "No agent account \(LimitsFixture.codex.rawValue).")
        XCTAssertEqual(f.gets, 2)
        XCTAssertNil(f.card(LimitsFixture.codex))
    }

    func testSetLevelsRefusesABadPairWithNoCall() async throws {
        let f = try LimitsFixture()
        let e = await f.book.setLevels(warnAt: 90, highAt: 90)
        XCTAssertEqual(e, "Warn must be below High.")
        XCTAssertTrue(f.daemon.requests.isEmpty)
    }

    func testSetLevelsWritesHome() async throws {
        let f = try LimitsFixture()
        await f.book.refresh()
        let e = await f.book.setLevels(warnAt: 60, highAt: 85)
        XCTAssertNil(e)
        XCTAssertEqual(f.daemon.agentAccounts?.levels, AgentLimitLevels(warnAt: 60, highAt: 85))
        XCTAssertEqual(f.book.page?.levels, AgentLimitLevels(warnAt: 60, highAt: 85))
        let put = try XCTUnwrap(f.daemon.requests.first { $0.httpMethod == "PUT" }?.httpBody)
        XCTAssertEqual(try DaemonClient.decode(put) as AgentLimitLevels, AgentLimitLevels(warnAt: 60, highAt: 85, via: "app@mbp"))
    }

    func testSetPaceSendsTheRevisionAndRetriesOnce() async throws {
        let f = try LimitsFixture()
        f.daemon.pace = try verifyFixture(PacePage.self, "pace-page", "mixed")
        await f.book.refresh()
        var s = try XCTUnwrap(f.book.pace?.settings)
        s.reserve.fiveHour = 30
        // Another program changed the settings on home after the book read them.
        f.daemon.pace?.settings.revision = 4
        let e = await f.book.setPace(s)
        XCTAssertNil(e)
        let puts = f.daemon.requests.filter { $0.httpMethod == "PUT" }
        XCTAssertEqual(puts.count, 2, "the old revision gets a 409, then the book reads again and sends one more time")
        let sent = try puts.map { try DaemonClient.decode(try XCTUnwrap($0.httpBody)) as PaceSettings }
        XCTAssertEqual(sent.map(\.revision), [0, 4])
        XCTAssertEqual(sent.map(\.via), ["app@mbp", "app@mbp"])
        XCTAssertEqual(f.daemon.pace?.settings.reserve.fiveHour, 30)
        XCTAssertEqual(f.daemon.pace?.settings.revision, 5)
        // The time of the change has a fraction of a second on the wire: compare each other field.
        var shown = try XCTUnwrap(f.book.pace?.settings)
        var home = try XCTUnwrap(f.daemon.pace?.settings)
        shown.updatedAt = nil
        home.updatedAt = nil
        XCTAssertEqual(shown, home, "the book shows what home has")
        XCTAssertNil(f.book.lastError)
    }

    func testSetPaceKeepsTheHomeText() async throws {
        let f = try LimitsFixture()
        let http = RecordedHTTP()
        http.on("PUT", "http://mbp:7690/v1/pace/settings", 409, #"{"error":"mini is home","home":"mini"}"#)
        f.home = .ok(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: http))
        var s = PaceSettings.defaults
        s.on = false
        let e = await f.book.setPace(s)
        XCTAssertEqual(e, "mini is home")
        XCTAssertEqual(f.book.lastError, "mini is home")
        XCTAssertEqual(http.requests.map { "\($0.httpMethod ?? "GET") \($0.url!.path)" }, ["PUT /v1/pace/settings", "GET /v1/pace"], "the book reads once more, then keeps the text of home")
    }

    func testLimitsEventsReadAgain() async throws {
        let f = try LimitsFixture()
        f.book.received(event(.ciCompleted))
        f.book.received(event(.limitsAcknowledged))
        let one = await Wait.until { f.gets == 1 }
        XCTAssertTrue(one)
        _ = await Wait.until { !f.book.busy }
        XCTAssertEqual(f.gets, 1, "ci.completed reads nothing")
        f.book.received(event(.settingsChanged, payload: ["section": .string("verify")]))
        f.book.received(event(.settingsChanged, payload: ["section": .string("limits")]))
        let two = await Wait.until { f.gets == 2 }
        XCTAssertTrue(two)
        _ = await Wait.until { !f.book.busy }
        XCTAssertEqual(f.gets, 2)
        f.book.received(event(.paceChanged))
        f.book.received(event(.settingsChanged, payload: ["section": .string("pace")]))
        let four = await Wait.until { f.gets == 4 }
        XCTAssertTrue(four)
        _ = await Wait.until { !f.book.busy }
        XCTAssertEqual(f.gets, 4)
    }

    func testDue() async throws {
        let f = try LimitsFixture()
        XCTAssertTrue(f.book.due(now: LimitsFixture.t0))
        await f.book.refresh()
        let t0 = LimitsFixture.t0
        XCTAssertFalse(f.book.due(now: t0.addingTimeInterval(299)))
        XCTAssertTrue(f.book.due(now: t0.addingTimeInterval(300)))
        f.book.opened()
        XCTAssertFalse(f.book.due(now: t0.addingTimeInterval(59)))
        XCTAssertTrue(f.book.due(now: t0.addingTimeInterval(60)))
        f.book.closed()
        XCTAssertFalse(f.book.due(now: t0.addingTimeInterval(60)))
    }

    func testSessionsReadOnlyWhileVisible() async throws {
        let f = try LimitsFixture()
        await f.book.refresh()
        XCTAssertEqual(f.sessionReads, 0)
        f.now = LimitsFixture.t0.addingTimeInterval(30)
        f.book.opened()
        let read = await Wait.until { f.sessionReads == 1 && f.gets == 2 }
        XCTAssertTrue(read)
    }

    func testStepsKeepACustomValue() {
        XCTAssertEqual(LimitsBook.steps([60, 70, 80], keeping: 75), [60, 70, 75, 80])
        XCTAssertEqual(LimitsBook.steps([60, 70, 80], keeping: 70), [60, 70, 80])
    }
}

@MainActor
final class LimitActionsTests: XCTestCase {
    private func spec(_ f: LimitsFixture, _ id: String) -> ActionSpec {
        let book = f.book
        return LimitActions(link: ActionLink(TestAppData()), limits: { withExtendedLifetime(f) { book } }).specs.first { $0.id == id }!
    }

    func testShowGivesThePage() async throws {
        let f = try LimitsFixture()
        let r = await spec(f, "limits.show").perform(ActionArgs())
        guard case .ok(let summary, let data?, _) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data["accounts"]?.array?.count, 4)
        XCTAssertEqual(data["worstOpen"], .string("reached"))
        XCTAssertEqual(summary, "4 accounts. 3 are at Warn or higher, 2 are not acknowledged.")
    }

    func testAckWithNoAccountAcknowledgesAll() async throws {
        let f = try LimitsFixture()
        let r = await spec(f, "limits.ack").perform(ActionArgs())
        XCTAssertEqual(r, .ok(summary: "All accounts acknowledged."))
        XCTAssertEqual(f.daemon.agentAckRequests.count, 1)
        XCTAssertNil(f.daemon.agentAckRequests.last?.account)
        let undo = await spec(f, "limits.ack").perform(ActionArgs(.object(["undo": .bool(true)])))
        XCTAssertEqual(undo, .notAllowed("Give the account to undo."))
    }

    func testSetLevelsRefusesABadPair() async throws {
        let f = try LimitsFixture()
        let r = await spec(f, "limits.setLevels").perform(ActionArgs(.object(["warnAt": .int(90), "highAt": .int(85)])))
        XCTAssertEqual(r, .notAllowed("Warn must be below High."))
        XCTAssertTrue(f.daemon.requests.isEmpty)
    }
}
