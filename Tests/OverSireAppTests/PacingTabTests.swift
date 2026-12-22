import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The page of Settings › Agents › Pacing, with the global Limits book on a fake home (OVERSIRE-1146).
@MainActor
final class PacingTabTests: XCTestCase {
    private var saved: (home: () -> LimitsBook.Home, via: () -> String, sessions: () async -> [DaemonSession], held: @MainActor () -> [AgentAccountID: Int]) =
        ({ .noDaemon }, { "app" }, { [] }, { [:] })
    private var savedError: String?
    let daemon = FakeDaemon(machine: "mini")

    override func setUp() {
        _ = NSApplication.shared
        saved = (LIMITS.home, LIMITS.via, LIMITS.sessions, LIMITS.held)
        savedError = SettingsPage.paceError
        SettingsPage.paceError = nil
        LIMITS.home = { .ok(machine: "mini", client: DaemonClient(base: URL(string: "http://mini:7690")!, token: nil, http: self.daemon)) }
        LIMITS.via = { "app@mbp" }
        LIMITS.held = { [UIShots.glmAccount: 1, UIShots.maxAccount: 1] }
    }

    override func tearDown() {
        LIMITS.set(page: nil, sessions: [], status: .idle)
        (LIMITS.home, LIMITS.via, LIMITS.sessions, LIMITS.held) = saved
        SettingsPage.paceError = savedError
    }

    private func page() -> SettingsPage {
        let p = SettingsPage(.settings(.agents, tab: .pacing), data: TestAppData(), router: Router())
        _ = p.view
        return p
    }

    private func texts(_ v: NSView) -> [String] { subviews(NSTextField.self, in: v).map(\.stringValue) }
    private func segmented(_ v: NSView, _ label: String) throws -> Segmented {
        try XCTUnwrap(subviews(Segmented.self, in: v).first { $0.accessibilityLabel() == label })
    }
    private func popups(_ v: NSView) -> [PopUp] { subviews(PopUp.self, in: v) }
    private func popups(_ v: NSView, _ label: String) throws -> PopUp { try XCTUnwrap(popups(v).first { $0.accessibilityLabel() == label }) }

    private func seed(pace: PacePage?) {
        daemon.pace = pace
        LIMITS.set(page: UIShots.paceAccounts(), pace: pace, sessions: UIShots.paceSessions(), status: .ok, frozen: true)
    }

    private func puts() throws -> [PaceSettings] {
        try daemon.requests.filter { $0.httpMethod == "PUT" }.map { try DaemonClient.decode(try XCTUnwrap($0.httpBody)) as PaceSettings }
    }

    func testReserveSegmentSendsTheSettings() async throws {
        seed(pace: UIShots.pacePage("settings-pacing"))
        let p = page()
        let seg = try segmented(p.view, "5 hour window")
        XCTAssertEqual((0..<seg.segmentCount).map { seg.label(forSegment: $0) }, ["0%", "5%", "10%", "20%", "30%", "50%"])
        XCTAssertEqual(seg.selectedSegment, 3)
        XCTAssertEqual(try segmented(p.view, "Week and month").selectedSegment, 1)
        XCTAssertTrue(texts(p.view).contains("PACING") && texts(p.view).contains("How it decides"), "\(texts(p.view))")
        XCTAssertEqual(try popups(p.view, "Pacing of OpenCode GLM Coding Max").titleOfSelectedItem, "Follow")

        seg.selectedSegment = 5
        // A read of the book that an earlier test started can end here and replace the pace. Seed again at the pick.
        seed(pace: UIShots.pacePage("settings-pacing"))
        XCTAssertTrue(seg.sendAction(seg.action, to: seg.target), "the pick reaches the control")
        let sent = await Wait.until(timeout: .seconds(10)) { self.daemon.requests.contains { $0.httpMethod == "PUT" } }
        XCTAssertTrue(sent, "the pick goes to home (pace read: \(LIMITS.pace != nil), status \(LIMITS.status), error \(String(describing: SettingsPage.paceError)))")
        let body = try XCTUnwrap(try puts().first)
        XCTAssertEqual(body.reserve.fiveHour, 50)
        XCTAssertEqual(body.reserve.week, 10, "the other reserves stay")
        XCTAssertEqual(body.revision, 0, "the revision that the book read")
        XCTAssertEqual(body.via, "app@mbp")
        XCTAssertEqual(daemon.pace?.settings.reserve.fiveHour, 50)
        XCTAssertEqual(daemon.pace?.settings.revision, 1)
    }

    func testAccountOffSendsAnOverride() async throws {
        seed(pace: UIShots.pacePage("settings-pacing"))
        let p = page()
        let pick = try popups(p.view, "Pacing of Claude Max")
        XCTAssertEqual(pick.itemTitles, ["Follow", "Off", "Reserve 30%", "Reserve 40%", "Reserve 50%"])
        XCTAssertEqual(pick.indexOfSelectedItem, 0)
        XCTAssertNil(popups(p.view).first { $0.accessibilityLabel() == "Pacing of Codex Plus" }, "an account that is not read shows no pop-up")
        XCTAssertTrue(texts(p.view).contains("Not paced"), "\(texts(p.view))")
        XCTAssertTrue(texts(p.view).contains("5 h · Month Mcp"), "\(texts(p.view))")
        XCTAssertTrue(texts(p.view).contains("2 workers · 1 held start") && texts(p.view).contains("1 held start"), "\(texts(p.view))")

        pick.selectItem(at: 1)
        seed(pace: UIShots.pacePage("settings-pacing"))
        XCTAssertTrue(pick.sendAction(pick.action, to: pick.target), "the pick reaches the control")
        let sent = await Wait.until(timeout: .seconds(10)) { self.daemon.requests.contains { $0.httpMethod == "PUT" } }
        XCTAssertTrue(sent, "the pick goes to home (pace read: \(LIMITS.pace != nil), status \(LIMITS.status), error \(String(describing: SettingsPage.paceError)))")
        XCTAssertEqual(try puts().first?.accounts, [PaceAccountSetting(account: UIShots.maxAccount, off: true)])
        XCTAssertEqual(daemon.pace?.accounts.first { $0.account == UIShots.maxAccount }?.override, .follow, "the daemon computes the state; the app sends the setting only")
    }

    func testOldHomeShowsTheUpdateBanner() {
        seed(pace: nil)
        let t = texts(page().view)
        XCTAssertTrue(t.contains("The home daemon on mbp has no pacing yet. Update oversire on mbp."), "\(t)")
        XCTAssertFalse(t.contains("PACING"), "no settings on an old home")
        LIMITS.set(page: nil, pace: nil, sessions: [], status: .noDaemon, frozen: true)
        XCTAssertTrue(texts(page().view).contains { $0.contains(LimitsBook.Status.noDaemon.text!) }, "\(texts(page().view))")
        LIMITS.set(page: nil, pace: nil, sessions: [], status: .homeOffline("mbp"), frozen: true)
        XCTAssertTrue(texts(page().view).contains { $0.contains("The home daemon on mbp does not answer.") }, "\(texts(page().view))")
    }
}
