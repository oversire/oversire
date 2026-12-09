import OverSireCore
import XCTest
import ServiceManagement
@testable import OverSireApp

final class FakeLoginItem: LoginItemService {
    var state: LoginItemState
    /// The state after `register()`.
    var afterRegister: LoginItemState = .on
    var registers = 0, unregisters = 0
    var fails = false

    init(_ state: LoginItemState) { self.state = state }

    func register() throws {
        registers += 1
        if fails { throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "no"]) }
        state = afterRegister
    }

    func unregister() throws {
        unregisters += 1
        state = .off
    }

    func openSystemSettings() {}
}

final class StartupSettingsTests: XCTestCase {
    actor Outlet: EventOutlet {
        var rows: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { rows += drafts }
        func link(_ l: [ItemLink]) async {}
    }

    private func desk(_ outlet: Outlet) -> EventDesk {
        let d = EventDesk(outlet: outlet)
        d.machine = { "mba" }
        return d
    }

    func testLoginStateMapsStatus() {
        XCTAssertEqual(LoginItem.state(.enabled, inApplications: true), .on)
        XCTAssertEqual(LoginItem.state(.notRegistered, inApplications: true), .off)
        XCTAssertEqual(LoginItem.state(.notFound, inApplications: true), .off)
        XCTAssertEqual(LoginItem.state(.requiresApproval, inApplications: true), .needsApproval)
        XCTAssertEqual(LoginItem.state(.enabled, inApplications: false), .unavailable("Move OverSire to Applications to use this."))
    }

    func testOnlyApplicationsFoldersRegister() {
        let home = "/Users/me"
        XCTAssertTrue(LoginItem.inApplications(URL(fileURLWithPath: "/Applications/OverSire.app"), home: home))
        XCTAssertTrue(LoginItem.inApplications(URL(fileURLWithPath: "/Users/me/Applications/OverSire.app"), home: home))
        XCTAssertFalse(LoginItem.inApplications(URL(fileURLWithPath: "/Users/me/Projects/x/OverSire.app"), home: home))
        XCTAssertFalse(LoginItem.inApplications(URL(fileURLWithPath: "/Applications2/OverSire.app"), home: home))
    }

    func testFirstLaunchRegistersOnce() {
        var g = GeneralConfig()
        let s = FakeLoginItem(.off)
        XCTAssertTrue(LoginItem.registerFirstTime(&g, service: s))
        XCTAssertTrue(g.loginItemAsked)
        XCTAssertEqual(s.registers, 1)
        s.state = .off   // the user removed it in System Settings
        XCTAssertFalse(LoginItem.registerFirstTime(&g, service: s))
        XCTAssertEqual(s.registers, 1)
    }

    func testFirstLaunchWaitsOutsideApplications() {
        var g = GeneralConfig()
        let s = FakeLoginItem(.unavailable("x"))
        XCTAssertFalse(LoginItem.registerFirstTime(&g, service: s))
        XCTAssertFalse(g.loginItemAsked)
        XCTAssertEqual(s.registers, 0)
    }

    func testLoginItemAskedKeepsOldConfig() throws {
        let g = try JSONDecoder().decode(GeneralConfig.self, from: Data("{}".utf8))
        XCTAssertFalse(g.loginItemAsked)
    }

    @MainActor func testSetLoginItemWritesOneRow() async {
        let outlet = Outlet(), d = desk(outlet)
        let s = FakeLoginItem(.off)
        let on = LoginItem.set(true, service: s, desk: d)
        XCTAssertEqual(on.summary, "Open OverSire at login: on.")
        let same = LoginItem.set(true, service: s, desk: d)
        XCTAssertEqual(same.summary, "Open OverSire at login: on.")
        await d.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .settingsChanged)
        XCTAssertEqual(rows.first?.payload?["section"], .string("startup"))
        XCTAssertEqual(rows.first?.payload?["keys"], .array([.string("loginItem")]))
        XCTAssertEqual(rows.first?.payload?["from"], .string("mba"))
        XCTAssertEqual(s.registers, 1)

        _ = LoginItem.set(false, service: s, desk: d)
        XCTAssertEqual(s.unregisters, 1)
        await d.settled()
        let all = await outlet.rows.count
        XCTAssertEqual(all, 2)
    }

    @MainActor func testSetLoginItemNeedsApprovalSummary() async {
        let s = FakeLoginItem(.off)
        s.afterRegister = .needsApproval
        let r = LoginItem.set(true, service: s, desk: desk(Outlet()))
        XCTAssertTrue(r.summary.contains("System Settings"), r.summary)
    }

    @MainActor func testSetLoginItemErrors() async {
        let outlet = Outlet(), d = desk(outlet)
        let gone = LoginItem.set(true, service: FakeLoginItem(.unavailable("Move OverSire to Applications to use this.")), desk: d)
        XCTAssertEqual(gone, .notAllowed("Move OverSire to Applications to use this."))
        let s = FakeLoginItem(.off)
        s.fails = true
        let failed = LoginItem.set(true, service: s, desk: d)
        XCTAssertEqual(failed, .failed("macOS did not accept the change: no"))
        await d.settled()
        let rows = await outlet.rows
        XCTAssertTrue(rows.isEmpty)
    }

    func testModelNeedsApproval() {
        let m = StartupModel(login: .needsApproval, state: nil, machine: "mba")
        XCTAssertEqual(m.loginPill, "Needs approval")
        XCTAssertNil(StartupModel(login: .on, state: nil, machine: "mba").loginPill)
    }

    func testModelAutoOffCaution() {
        let off = AppOpenState(connected: false, canOpen: true, autoOpen: false, opening: false)
        XCTAssertEqual(StartupModel(login: .on, state: off, machine: "mba").caution, "Off: agents get exit 3 while the app is closed.")
        let on = AppOpenState(connected: false, canOpen: true, autoOpen: true, opening: false)
        XCTAssertNil(StartupModel(login: .on, state: on, machine: "mba").caution)
    }

    func testModelLastLine() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let at = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 0, minute: 17))!
        let last = AppOpenRecord(at: at, command: "item create", agent: "claude s1", result: .ok, waitMs: 6000)
        let s = AppOpenState(connected: true, canOpen: true, autoOpen: true, opening: false, last: last)
        let m = StartupModel(login: .on, state: s, machine: "mbp", now: at.addingTimeInterval(3600), calendar: cal)
        XCTAssertEqual(m.last, "Last time: 00:17, for oversire item create, by claude on mbp. The app was ready in 6 s.")
        let old = StartupModel(login: .on, state: s, machine: "mbp", now: at.addingTimeInterval(86400 * 2), calendar: cal)
        XCTAssertEqual(old.last, "Last time: Dec 9, 00:17, for oversire item create, by claude on mbp. The app was ready in 6 s.")
        let human = AppOpenRecord(at: at, command: "app open", result: .timeout)
        let t = StartupModel(login: .on, state: AppOpenState(connected: false, canOpen: true, autoOpen: true, opening: false, last: human),
                             machine: "mbp", now: at, calendar: cal)
        XCTAssertEqual(t.last, "Last time: 00:17, for oversire app open on mbp. The app did not connect in time.")
        XCTAssertNil(StartupModel(login: .on, state: AppOpenState(connected: false, canOpen: true, autoOpen: true, opening: false), machine: "mbp").last)
    }

    func testModelOldDaemon() {
        let m = StartupModel(login: .on, state: nil, machine: "mba")
        XCTAssertNil(m.autoOpen)
        XCTAssertFalse(m.autoOpenEnabled)
        XCTAssertEqual(m.autoOpenNote, "Update oversire to use this.")
        XCTAssertNil(m.caution)
        XCTAssertNil(m.last)
    }

    func testBackgroundLaunchShowsNoWindow() {
        var g = GeneralConfig()
        XCTAssertFalse(LaunchArgs.showsWindow(g, args: ["oversire"]))
        g.openWindowAtLaunch = true
        XCTAssertTrue(LaunchArgs.showsWindow(g, args: ["oversire"]))
        XCTAssertFalse(LaunchArgs.showsWindow(g, args: ["oversire", "--background"]))
        g.showIn = .dock
        XCTAssertTrue(LaunchArgs.showsWindow(g, args: ["oversire"]))
        XCTAssertFalse(LaunchArgs.showsWindow(g, args: ["oversire", "--background"]))
        XCTAssertTrue(LaunchArgs.background(["oversire", "--background"]))
    }
}
