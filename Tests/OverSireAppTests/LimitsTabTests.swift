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

    private func panel(_ page: AgentAccountsPage?, status: LimitsBook.Status) -> TabVC {
        let bus = ChangeBus(schedule: { _, _ in })
        let book = LimitsBook(clock: { LimitsFixture.t0 }, bus: bus)
        book.set(page: page, sessions: [], status: status, frozen: true)
        let vc = TabVC(grouped: [], prGrouped: [], updated: Date(), loading: false, tab: .limits, repo: nil, bus: bus)
        vc.limits = book
        _ = vc.view
        return vc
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
}
