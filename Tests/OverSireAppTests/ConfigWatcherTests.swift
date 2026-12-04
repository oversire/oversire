import OverSireCore
import OverSireSync
import XCTest
@testable import OverSireApp

/// The config watcher and the live reload (OVERSIRE-666). No real delay: the watch and the timer are fakes.
private final class FakeWatch: FileWatching {
    var onChange: (() -> Void)?
    var watched: String?
    func watch(_ path: String, _ onChange: @escaping () -> Void) -> AnyObject {
        watched = path
        self.onChange = onChange
        return NSObject()
    }
    func fire() { onChange?() }
}

private final class Timers {
    var queued: [() -> Void] = []
    func schedule(_ t: TimeInterval, _ f: @escaping () -> Void) { queued.append(f) }
    func run() {
        let all = queued
        queued = []
        all.forEach { $0() }
    }
}

private final class Disk {
    var data: Data?
    func file() -> ConfigFile {
        ConfigFile(path: "config.json", read: { _ in self.data }, write: { d, _ in self.data = d })
    }
}

@MainActor
final class ConfigWatcherTests: XCTestCase {
    private let disk = Disk()
    private let watch = FakeWatch()
    private let timers = Timers()
    private var applied: [AppConfig] = []
    private lazy var file = disk.file()
    private lazy var watcher = ConfigWatcher(file: file, watch: watch, delay: 0.3, schedule: timers.schedule) { [unowned self] in applied.append($0) }

    private func json(_ s: String) -> Data { Data(s.utf8) }

    private func start(_ initial: String = #"{"repos":[],"pollInterval":30}"#) {
        disk.data = json(initial)
        file.noteRead(json(initial))
        watcher.start()
    }

    func testStartWatchesTheFile() {
        start()
        XCTAssertEqual(watch.watched, "config.json")
    }

    func testOwnSaveDoesNotReload() {
        start()
        XCTAssertNotNil(file.save(json(#"{"repos":[],"pollInterval":60}"#)))
        watch.fire()
        timers.run()
        XCTAssertTrue(applied.isEmpty)
    }

    func testExternalWriteReloads() {
        start()
        let edited = json(#"{"repos":["a/b"],"pollInterval":30}"#)
        disk.data = edited
        watch.fire()
        timers.run()
        XCTAssertEqual(applied.map(\.repos), [["a/b"]])
        XCTAssertEqual(file.last, edited)
        XCTAssertNil(file.fresh(), "the same bytes do not reload again")
    }

    func testBurstGivesOneCheck() {
        start()
        disk.data = json(#"{"repos":["a/b"]}"#)
        for _ in 0..<5 { watch.fire() }
        XCTAssertEqual(timers.queued.count, 1)
        timers.run()
        XCTAssertEqual(applied.count, 1)
    }

    func testBadFileKeepsStateAndBlocksSave() {
        start()
        let before = file.last
        disk.data = json("{ nope")
        watch.fire()
        timers.run()
        XCTAssertTrue(applied.isEmpty)
        XCTAssertNotNil(file.broken)
        XCTAssertEqual(file.last, before)
        XCTAssertNil(file.save(json(#"{"repos":[]}"#)))
        XCTAssertEqual(disk.data, json("{ nope"), "the broken file stays as it is")
        // The user fixes the file.
        disk.data = json(#"{"repos":["c/d"]}"#)
        watch.fire()
        timers.run()
        XCTAssertNil(file.broken)
        XCTAssertEqual(applied.map(\.repos), [["c/d"]])
    }

    func testStopEndsTheWatch() {
        start()
        watcher.stop()
        XCTAssertEqual(timers.queued.count, 0)
    }
}

final class ConfigDiffTests: XCTestCase {
    private func base() -> AppConfig {
        var c = AppConfig(repos: [])
        c.accounts = c.accountsToLoad()
        return c
    }

    func testNoChange() {
        XCTAssertTrue(ConfigDiff(old: base(), new: base()).isEmpty)
    }

    func testParts() {
        var repos = base()
        repos.repos = ["a/b"]
        XCTAssertTrue(ConfigDiff(old: base(), new: repos).parts.contains(.shared(.repos)))

        var links = base()
        var p = ProjectsConfig()
        var l = p.local("X")
        l.github = ["o/r"]
        p.setLocal("X", l)
        links.projects = p
        let d = ConfigDiff(old: base(), new: links)
        XCTAssertTrue(d.parts.contains(.shared(.projects)))
        XCTAssertEqual(d.projects, ["X"])

        var mode = base()
        mode.mode = .client
        XCTAssertEqual(ConfigDiff(old: base(), new: mode).parts, [.mode])
    }

    func testPollingUsesTheClamp() {
        var a = base(), b = base()
        a.pollInterval = 2
        b.pollInterval = 5
        XCTAssertTrue(ConfigDiff(old: a, new: b).isEmpty)
        b.pollInterval = 45
        XCTAssertEqual(ConfigDiff(old: a, new: b).parts, [.polling])
    }

    func testAbsentSectionIsUnchanged() {
        var old = base()
        old.tabs = TabVisibility()
        XCTAssertTrue(ConfigDiff(old: old, new: base()).isEmpty)
    }
}

@MainActor
final class ConfigReloadTests: XCTestCase {
    private final class App: ConfigApplying {
        var calls: [String] = []
        func applyRepoSelection() { calls.append("repos") }
        func applyProjectSelection() { calls.append("projects") }
        func refresh(force: Bool, completion: (() -> Void)?) { calls.append("refresh") }
        func updatePolling() { calls.append("polling") }
        func applyShowIn() { calls.append("showIn") }
        func applyWindowHotKey() -> Bool { calls.append("windowKey"); return true }
        func applyAssistantHotKey() -> Bool { calls.append("assistantKey"); return true }
        func applyCaptureHotKey() -> Bool { calls.append("captureKey"); return true }
        func showRestartNotice(_ text: String) { calls.append("notice: \(text)") }
    }

    private actor Outlet: EventOutlet {
        var rows: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { rows += drafts }
        func link(_ l: [ItemLink]) async {}
    }

    private let app = App()
    private let outlet = Outlet()
    private let clock = ManualSchedule()
    private lazy var bus = ChangeBus(schedule: clock.schedule)
    private lazy var desk: EventDesk = {
        let d = EventDesk(outlet: outlet)
        d.machine = { "mbp" }
        d.email = { "flarco@gmail.com" }
        return d
    }()
    private var saved: AppConfig!
    private var savedExtra: (repos: [String], accounts: [AccountConfig], machines: MachinesConfig, mode: AppMode, email: String?, auto: Bool)!

    override func setUp() {
        saved = currentConfig()
        savedExtra = (REPOS, ACCOUNTS, MACHINES, MODE, MY_EMAIL, AUTO_UPDATE)
        MODE = .full
    }

    override func tearDown() {
        adoptShared(saved)
        PROJECTS_CFG = saved.projects ?? ProjectsConfig()
        POLL_NORMAL = saved.pollInterval ?? 30
        POLL_ACTIVE = saved.pollActiveInterval ?? 10
        (REPOS, ACCOUNTS, MACHINES, MODE, MY_EMAIL, AUTO_UPDATE) = (savedExtra.repos, savedExtra.accounts, savedExtra.machines,
                                                                      savedExtra.mode, savedExtra.email, savedExtra.auto)
        ENV.load(savedExtra.accounts)
    }

    private func edited(_ change: (inout AppConfig) -> Void) -> AppConfig {
        var c = currentConfig()
        change(&c)
        return c
    }

    func testModeChangeNeedsRestart() async {
        let c = edited { $0.mode = .client }
        let diff = ConfigReload.apply(c, app: app, desk: desk, mode: .full, bus: bus)
        XCTAssertEqual(diff.parts, [.mode])
        XCTAssertEqual(MODE, .full)
        XCTAssertEqual(app.calls, ["notice: Restart OverSire to use the mode in config.json."])
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].payload?["restart"], .array([.string("mode")]))
    }

    func testCallsFollowUp() async {
        let c = edited {
            $0.pollInterval = 77
            var p = $0.projects ?? ProjectsConfig()
            var l = p.local("TREBI")
            l.github = ["trebi-ai"]
            p.setLocal("TREBI", l)
            $0.projects = p
        }
        var got = 0
        let o = bus.observe { _ in got += 1 }
        let diff = ConfigReload.apply(c, app: app, desk: desk, mode: .full, bus: bus)
        XCTAssertEqual(diff.projects, ["TREBI"])
        XCTAssertEqual(PROJECTS_CFG.local("TREBI").github, ["trebi-ai"])
        XCTAssertEqual(POLL_NORMAL, 77)
        XCTAssertEqual(app.calls, ["polling", "projects", "captureKey"])
        clock.advance(1)
        XCTAssertEqual(got, 1)
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].kind, .settingsReloaded)
        XCTAssertEqual(rows[0].actorType, .system)
        XCTAssertEqual(rows[0].payload?["parts"], .array([.string("polling"), .string("projects")]))
        XCTAssertEqual(rows[0].payload?["projects"], .array([.string("TREBI")]))
        XCTAssertNil(rows[0].payload?["restart"])
        withExtendedLifetime(o) {}
    }

    func testNoChangeWritesNoRow() async {
        let diff = ConfigReload.apply(currentConfig(), app: app, desk: desk, mode: .full, bus: bus)
        XCTAssertTrue(diff.isEmpty)
        XCTAssertTrue(app.calls.isEmpty)
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertTrue(rows.isEmpty)
    }

    func testRelayKeepsItsValue() {
        let before = RELAY.workerURL
        let c = edited { $0.relay = RelayConfig(enabled: true, workerURL: "https://example.test", deviceID: "d") }
        ConfigReload.apply(c, app: app, desk: desk, mode: .full, bus: bus)
        XCTAssertEqual(RELAY.workerURL, before)
        XCTAssertTrue(app.calls.contains { $0.hasPrefix("notice: Restart OverSire to use the relay") })
    }

    private func reloadFile(_ text: String, ours: String) -> (disk: Disk, file: ConfigFile, ours: Data) {
        let disk = Disk()
        let file = disk.file()
        let bytes = Data(text.utf8)
        disk.data = bytes
        file.noteRead(bytes)
        let config = try! JSONDecoder().decode(AppConfig.self, from: bytes)
        ConfigReload.apply(config, app: app, desk: desk, mode: .full, bus: bus, file: file)
        return (disk, file, Data(ours.utf8))
    }

    private func object(_ d: Data?) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: d ?? Data())) as? [String: Any] ?? [:]
    }

    func testRestartPartSurvivesSave() {
        let r = reloadFile(#"{"repos":[],"mode":"client"}"#, ours: #"{"repos":["a/b"]}"#)
        XCTAssertEqual(MODE, .full)
        XCTAssertNotNil(r.file.save(r.ours))
        let out = object(r.disk.data)
        XCTAssertEqual(out["mode"] as? String, "client")
        XCTAssertEqual(out["repos"] as? [String], ["a/b"], "the other keys are the app's")
        XCTAssertEqual(MODE, .full)
    }

    func testMachineSwitchAndRelaySurviveSave() {
        let enabled = !MACHINES.enabled
        let r = reloadFile(#"{"repos":[],"machines":{"enabled":\#(enabled)},"relay":{"enabled":true,"workerURL":"https://x.test","deviceID":"d"}}"#,
                           ours: #"{"repos":[],"machines":{"muted":["m"]}}"#)
        XCTAssertNotNil(r.file.save(r.ours))
        let out = object(r.disk.data)
        let machines = out["machines"] as? [String: Any]
        XCTAssertEqual(machines?["enabled"] as? Bool, enabled)
        XCTAssertEqual(machines?["muted"] as? [String], ["m"])
        XCTAssertEqual((out["relay"] as? [String: Any])?["workerURL"] as? String, "https://x.test")
    }

    func testFileChangeBackEndsThePending() {
        let r = reloadFile(#"{"repos":[],"mode":"client"}"#, ours: #"{"repos":[]}"#)
        let back = Data(#"{"repos":[]}"#.utf8)
        r.disk.data = back
        r.file.noteRead(back)
        ConfigReload.apply(try! JSONDecoder().decode(AppConfig.self, from: back), app: app, desk: desk, mode: .full, bus: bus, file: r.file)
        XCTAssertNotNil(r.file.save(r.ours))
        XCTAssertNil(object(r.disk.data)["mode"])
    }
}
