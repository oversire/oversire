import OverSireCore
import XCTest
@testable import OverSireApp

/// All the views of type T under `v`.
func subviews<T: NSView>(_: T.Type, in v: NSView) -> [T] {
    v.subviews.flatMap { ($0 as? T).map { [$0] } ?? [] + subviews(T.self, in: $0) }
}

@MainActor
final class LimitsTabTests: XCTestCase {
    private var saved = TABS

    override func setUp() {
        _ = NSApplication.shared
        saved = TABS
        TABS.limits = true
    }

    override func tearDown() { TABS = saved }

    static func page() throws -> AgentAccountsPage { try verifyFixture(AgentAccountsPage.self, "agent-accounts-page", "four") }

    /// Berlin, so that a time in a text does not depend on the zone of the machine that runs the tests.
    private static let berlin: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()

    private func panel(_ page: AgentAccountsPage?, pace: PacePage? = nil, sessions: [DaemonSession] = [], status: LimitsBook.Status,
                       held: [AgentAccountID: Int] = [:]) -> TabVC {
        let bus = ChangeBus(schedule: { _, _ in })
        let book = LimitsBook(clock: { LimitsFixture.t0 }, bus: bus, calendar: Self.berlin, locale: Locale(identifier: "en_GB"))
        book.held = { held }
        book.set(page: page, pace: pace, sessions: sessions, status: status, frozen: true)
        let vc = TabVC(grouped: [], prGrouped: [], updated: Date(), loading: false, tab: .limits, repo: nil, bus: bus)
        vc.limits = book
        _ = vc.view
        return vc
    }

    /// The pace of the four accounts of the fixture: Claude Max at the reserve, Claude Max and Codex ahead, Claude Pro on pace.
    private func pacePage(on: Bool = true) -> PacePage {
        var settings = PaceSettings.defaults
        settings.on = on
        let now = LimitsFixture.t0
        func w(_ ref: String, _ minutes: Int, _ used: Double, _ line: Double, _ state: PaceLevel, reset: TimeInterval) -> PaceWindow {
            PaceWindow(ref: ref, minutes: minutes, used: used, line: on ? line : 0, reserve: ref == "five_hour" ? 20 : 10, headroom: 100 - used,
                       state: on ? state : .off, resetsAt: now.addingTimeInterval(reset))
        }
        func s(_ id: String, _ state: PaceLevel, _ worst: String?, line: Double = 0, used: Double = 0, _ windows: [PaceWindow]) -> PaceState {
            PaceState(account: AgentAccountID(rawValue: id), harness: "claude", machines: ["mbp"], state: on ? state : .off, worst: worst, line: on ? line : 0,
                      used: used, reserve: settings.reserve, windows: windows)
        }
        return PacePage(settings: settings, accounts: [
            s("claude-19af0c3d5e7b2a4c6d80", .atReserve, "five_hour", [w("five_hour", 300, 100, 60, .atReserve, reset: 72 * 60), w("weekly", 10080, 58, 40, .onPace, reset: 4 * 86400)]),
            s(LimitsFixture.codex.rawValue, .ahead, "weekly", [w("five_hour", 300, 23, 30, .onPace, reset: 3 * 3600), w("weekly", 10080, 93, 50, .ahead, reset: 3 * 86400 + 2 * 3600)]),
            s(LimitsFixture.max.rawValue, .ahead, "five_hour", line: 55, used: 82, [w("five_hour", 300, 82, 55, .ahead, reset: 72 * 60), w("weekly", 10080, 64, 40, .onPace, reset: 4 * 86400),
                                                                                     w("weekly/opus", 10080, 41, 40, .onPace, reset: 4 * 86400)]),
            s("claude-e2d4f6a8c0b1d3e5f7a9", .onPace, nil, [w("five_hour", 300, 0, 10, .onPace, reset: 0), w("weekly", 10080, 12.5, 30, .onPace, reset: 5 * 86400)]),
        ], home: "mini", at: now)
    }

    private func texts(_ vc: TabVC) -> [String] { subviews(NSTextField.self, in: vc.doc).map(\.stringValue) }
    private func buttons(_ v: NSView) -> [NSButton] { subviews(NSButton.self, in: v) }

    func testTabShowsWhenPaired() {
        var t = TabVisibility()
        XCTAssertTrue(t.showsLimits(paired: true))
        XCTAssertFalse(t.showsLimits(paired: false))
        t.limits = false
        XCTAssertFalse(t.showsLimits(paired: true))
        t.limits = true
        XCTAssertTrue(t.showsLimits(paired: false))
    }

    func testOldConfigHasNoLimitsKey() throws {
        let t = try JSONDecoder().decode(TabVisibility.self, from: Data(#"{"actions":true,"prs":false}"#.utf8))
        XCTAssertNil(t.limits)
        XCTAssertFalse(t.prs)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TabVisibility())) as? [String: Any]
        XCTAssertNil(json?["limits"])
        var on = TabVisibility()
        on.limits = false
        let back = try JSONDecoder().decode(TabVisibility.self, from: JSONEncoder().encode(on))
        XCTAssertEqual(back.limits, false)
    }

    func testLabelsCarryTheMark() throws {
        var p = try Self.page()
        p.accounts.removeAll { $0.level == .reached }
        let board = AgentLimitsBoard(page: p, sessions: [], now: LimitsFixture.t0)
        XCTAssertEqual(TabVC.labels([.actions, .projects, .limits], unread: 2, limits: board), ["Actions", "Projects 2", "Limits ◆"])
        XCTAssertEqual(TabVC.labels([.projects, .limits], unread: 0, limits: .empty), ["Projects", "Limits"])
    }

    func testOneCardForEachAccount() throws {
        let vc = panel(try Self.page(), status: .ok)
        XCTAssertEqual(subviews(LimitCard.self, in: vc.doc).count, 4)
        let header = try XCTUnwrap(subviews(LimitsHeaderRow.self, in: vc.doc).first)
        let all = try XCTUnwrap(buttons(header).first { $0.title == "Acknowledge all" })
        XCTAssertEqual(all.accessibilityLabel(), "Acknowledge all accounts")
        XCTAssertTrue(texts(vc).contains("AGENT ACCOUNTS · 4"))
        XCTAssertEqual(vc.tabBar?.label(forSegment: Tab.visible.firstIndex(of: .limits)!), "Limits ■")
    }

    func testAcknowledgedCardShowsUndo() throws {
        let vc = panel(try Self.page(), status: .ok)
        let undo = try XCTUnwrap(buttons(vc.doc).first { $0.title == "✓ Acknowledged · Undo" })
        XCTAssertEqual(undo.accessibilityLabel(), "Undo acknowledge of Claude Max at Warn")
        let ack = buttons(vc.doc).filter { $0.title == "Acknowledge" }.compactMap { $0.accessibilityLabel() }
        XCTAssertTrue(ack.contains("Acknowledge Codex Plus at High"), "\(ack)")
    }

    func testCardIsOneVoiceOverGroup() throws {
        let vc = panel(try Self.page(), status: .ok)
        let cards = subviews(LimitCard.self, in: vc.doc)
        XCTAssertEqual(cards.map(\.card.id), vc.limits.board.cards.map(\.id))
        for c in cards {
            XCTAssertTrue(c.isAccessibilityElement())
            XCTAssertEqual(c.accessibilityRole(), .group)
            XCTAssertEqual(c.accessibilityLabel(), c.card.voice)
        }
    }

    func testNoDaemonShowsTheMachinesButton() {
        let vc = panel(nil, status: .noDaemon)
        XCTAssertEqual(subviews(LimitsNoticeRow.self, in: vc.doc).count, 1)
        XCTAssertTrue(texts(vc).contains(LimitsBook.Status.noDaemon.text!))
        XCTAssertEqual(buttons(vc.doc).map(\.title), ["Machines ›"])
    }

    func testOldHomeText() {
        let vc = panel(nil, status: .oldHome("mini"))
        XCTAssertTrue(texts(vc).contains("The home daemon on mini has no agent limits yet. Update oversire on mini."))
        XCTAssertEqual(buttons(vc.doc).map(\.title), ["Machines ›"])
    }

    func testNoAccountsText() throws {
        var p = try Self.page()
        p.accounts = []
        p.acks = []
        let vc = panel(p, status: .ok)
        XCTAssertTrue(texts(vc).contains { $0.hasPrefix("No agent account yet.") })
        XCTAssertTrue(subviews(LimitCard.self, in: vc.doc).isEmpty)
        XCTAssertFalse(buttons(vc.doc).contains { $0.title == "Acknowledge all" })
    }

    func testOfflineWithAPageKeepsTheCards() throws {
        let vc = panel(try Self.page(), status: .homeOffline("mini"))
        XCTAssertEqual(subviews(LimitCard.self, in: vc.doc).count, 4)
        XCTAssertTrue(texts(vc).contains("▲ The home daemon on mini does not answer."))
    }

    func testTopBarHasRefreshAndNoRepoPopup() throws {
        let vc = panel(try Self.page(), status: .ok)
        let bar = try XCTUnwrap(vc.tabBar?.superview)
        XCTAssertTrue(subviews(NSPopUpButton.self, in: bar).isEmpty)
        XCTAssertEqual(buttons(bar).filter { $0.title == "Refresh" }.count, 1)
        XCTAssertEqual(vc.tabBar?.toolTip(forSegment: Tab.visible.firstIndex(of: .limits)!), vc.limits.board.tabHelp)
    }

    func testShotScenesMatchTheArtboard() throws {
        let now = LimitsFixture.t0
        let sessions = UIShots.limitsSessions(now: now)
        let mixed = AgentLimitsBoard(page: try XCTUnwrap(UIShots.limitsPage("limits-mixed", now: now)), sessions: sessions, now: now)
        XCTAssertEqual(mixed.cards.map { [$0.harness, $0.plan ?? ""] }, [["Codex", "Plus"], ["Claude", "Max"], ["Claude", "Pro"], ["grok", "API key"]])
        XCTAssertEqual(mixed.tabLabel, "Limits ◆")
        XCTAssertEqual(mixed.cards.map(\.sessions.count), [1, 3, 0, 1])
        XCTAssertEqual(mixed.noLimitsText, "Gemini, OpenCode and Cursor read no limits.")
        let acked = AgentLimitsBoard(page: try XCTUnwrap(UIShots.limitsPage("limits-acked", now: now)), sessions: sessions, now: now)
        XCTAssertEqual(acked.tabLabel, "Limits")
        XCTAssertEqual(acked.cards.prefix(2).map(\.state), [.acknowledged, .acknowledged])
        let empty = AgentLimitsBoard(page: try XCTUnwrap(UIShots.limitsPage("limits-empty", now: now)), sessions: [], now: now)
        XCTAssertTrue(empty.cards.isEmpty)
        XCTAssertNil(UIShots.limitsPage("limits-nodaemon", now: now))
    }

    // MARK: Pace (OVERSIRE-1146)

    private func heads(_ vc: TabVC) -> [String?] { subviews(LimitCard.self, in: vc.doc).map { subviews(NSTextField.self, in: $0).first?.stringValue } }

    func testPaceRowLinksToThePacingTab() throws {
        let book = LimitsBook(clock: { LimitsFixture.t0 }, bus: ChangeBus(schedule: { _, _ in }))
        book.set(page: try Self.page(), pace: pacePage(), sessions: [], status: .ok, frozen: true)
        let big = limitsRows(book, w: 400, small: false)
        XCTAssertTrue(big[0] is LimitsHeaderRow && big[1] is LimitsPaceRow, "the pace line comes after the header")
        let row = try XCTUnwrap(big[1] as? LimitsPaceRow)
        XCTAssertEqual(subviews(NSTextField.self, in: row).map(\.stringValue), ["Pacing on · keep 20% for you", "▮ use · | pace line · ▨ your reserve"])
        XCTAssertEqual(buttons(row).map { $0.identifier?.rawValue }, ["limits-pacing"])
        func smallLink() throws -> [String] { buttons(try XCTUnwrap(limitsRows(book, w: 400, small: true).compactMap { $0 as? LimitsNoteRow }.first)).map(\.title) }
        XCTAssertEqual(try smallLink(), ["Pacing in Settings ›"])
        book.set(page: try Self.page(), pace: pacePage(on: false), sessions: [], status: .ok, frozen: true)
        XCTAssertEqual(try smallLink(), ["Levels in Settings ›"], "with pacing off, the link goes to the limit steps")
        book.set(page: try Self.page(), sessions: [], status: .ok, frozen: true)
        XCTAssertFalse(limitsRows(book, w: 400, small: false).contains { $0 is LimitsPaceRow }, "an old home has no pace line")
    }

    func testCardHeadShowsThePaceMark() throws {
        let vc = panel(try Self.page(), pace: pacePage(), status: .ok)
        XCTAssertEqual(subviews(LimitCard.self, in: vc.doc).map(\.card.pace?.word), ["At reserve", "Ahead", "Ahead", "On pace"], "the worst state first")
        XCTAssertEqual(heads(vc), ["‖ At reserve", "▲ Ahead", "▲ Ahead", "● On pace"])
        XCTAssertTrue(texts(vc).contains { $0.hasPrefix("The rest of the 5 hour window is your reserve. Workers on this account park. Reset ") }, "\(texts(vc))")
        XCTAssertTrue(texts(vc).contains { $0.hasPrefix("Pace allows 55% at 10:55.") }, "\(texts(vc))")
        XCTAssertEqual(heads(panel(try Self.page(), status: .ok)), ["■ Reached", "◆ High", "▲ Warn", "● OK"], "with no pace page, the head is the level of today")
    }

    func testFooterCountsWorkersAndHeldStarts() throws {
        func s(_ id: String, _ key: String?, overseer: String? = nil, _ account: AgentAccountID) -> DaemonSession {
            DaemonSession(id: id, machine: "mbp", runtime: "oversire", harness: "claude", cwd: "/tmp", state: .working, stateSince: LimitsFixture.t0,
                          updatedAt: LimitsFixture.t0, sources: ["wire"], key: key, overseer: overseer, account: account)
        }
        let sessions = [s("w1", StartKey.work("OVERSIRE-1"), LimitsFixture.codex), s("w2", nil, overseer: "OVERSIRE-90", LimitsFixture.codex),
                        s("e", StartKey.enhance("OVERSIRE-2"), LimitsFixture.max), s("u", nil, LimitsFixture.max)]
        func foot(_ sessions: [DaemonSession], held: [AgentAccountID: Int]) throws -> String? {
            subviews(LimitsPaceFooter.self, in: panel(try Self.page(), pace: pacePage(), sessions: sessions, status: .ok, held: held).doc).first
                .flatMap { subviews(NSTextField.self, in: $0).first?.stringValue }
        }
        XCTAssertEqual(try foot(sessions, held: [LimitsFixture.codex: 2]), "2 workers · 2 held starts", "a session with an overseer or a work key is a worker; Enhance is the work of the user")
        XCTAssertEqual(try foot(sessions.prefix(1).map { $0 }, held: [LimitsFixture.codex: 1]), "1 worker · 1 held start")
        XCTAssertEqual(try foot([], held: [:]), "0 workers · 0 held starts")
        XCTAssertTrue(subviews(LimitsPaceFooter.self, in: panel(try Self.page(), status: .ok).doc).isEmpty, "no pace page, no footer")
    }
}
