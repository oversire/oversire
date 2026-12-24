import XCTest
import OverSireCore
import OverSireSync
@testable import OverSireApp

final class ConfigFileTests: XCTestCase {
    private final class Disk {
        var data: Data?
        var writes = 0
        var failWrites = false
    }

    private func json(_ s: String) -> Data { Data(s.utf8) }

    private func object(_ d: Data?) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(d)) as? [String: Any])
    }

    private func make(_ disk: Disk) -> ConfigFile {
        ConfigFile(path: "config.json", read: { _ in disk.data }, write: { d, _ in
            if disk.failWrites { throw CocoaError(.fileWriteUnknown) }
            disk.data = d
            disk.writes += 1
        })
    }

    func testSaveMergesExternalEdit() throws {
        let base = json(#"{"pollInterval":30,"projects":{"settings":{"TREBI":{"github":[]}}}}"#)
        let disk = Disk()
        disk.data = base
        let file = make(disk)
        file.noteRead(base)
        disk.data = json(#"{"pollInterval":30,"projects":{"settings":{"TREBI":{"github":["trebi-ai"]}}}}"#)
        let ours = json(#"{"pollInterval":60,"projects":{"settings":{"TREBI":{"github":[]}}}}"#)
        let saved = try XCTUnwrap(file.save(ours))
        let out = try object(disk.data)
        XCTAssertEqual(out["pollInterval"] as? Int, 60)
        let settings = try XCTUnwrap((out["projects"] as? [String: Any])?["settings"] as? [String: Any])
        XCTAssertEqual((settings["TREBI"] as? [String: Any])?["github"] as? [String], ["trebi-ai"])
        XCTAssertEqual(saved.took, ["projects"])
    }

    func testSaveWithNoExternalEditWritesOurs() throws {
        let base = json(#"{"pollInterval":30}"#)
        let disk = Disk()
        disk.data = base
        let file = make(disk)
        file.noteRead(base)
        let ours = json(#"{"pollInterval":60}"#)
        let saved = try XCTUnwrap(file.save(ours))
        XCTAssertEqual(disk.data, ours)
        XCTAssertEqual(saved.took, [])
        XCTAssertNil(file.fresh(), "the own write is not an external edit")
    }

    func testBrokenBlocksSave() {
        let disk = Disk()
        let file = make(disk)
        file.markBroken("bad")
        XCTAssertNil(file.save(json("{}")))
        XCTAssertEqual(disk.writes, 0)
        file.markBroken(nil)
        XCTAssertNotNil(file.save(json("{}")))
        XCTAssertEqual(disk.writes, 1)
    }

    func testInvalidExternalFileWritesNothing() throws {
        let disk = Disk()
        let file = make(disk)
        file.noteRead(json(#"{"a":1}"#))
        disk.data = json("{ not json")
        XCTAssertNil(file.save(json(#"{"a":2}"#)))
        XCTAssertEqual(disk.writes, 0)
        disk.data = json(#"{"a":1,"b":2}"#)
        XCTAssertNotNil(file.save(json(#"{"a":2}"#)))
        let out = try object(disk.data)
        XCTAssertEqual(out["a"] as? Int, 2)
        XCTAssertEqual(out["b"] as? Int, 2)
    }

    func testFailedWriteKeepsLast() {
        let disk = Disk()
        let file = make(disk)
        let base = json(#"{"a":1}"#)
        file.noteRead(base)
        disk.failWrites = true
        XCTAssertNil(file.save(json(#"{"a":2}"#)))
        XCTAssertEqual(file.last, base)
    }

    func testFreshIsNilWhenFileIsMissing() {
        let file = make(Disk())
        XCTAssertNil(file.fresh())
    }
}

final class ConfigMergeTests: XCTestCase {
    private func json(_ s: String) -> Data { Data(s.utf8) }

    private func merge(_ b: String?, _ o: String, _ t: String) throws -> [String: Any] {
        let d = ConfigMerge.merge(base: b.map(json), ours: json(o), theirs: json(t))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    }

    private func settings(_ o: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap((o["projects"] as? [String: Any])?["settings"] as? [String: Any])
    }

    func testProjectSettingsKeys() throws {
        let base = #"{"projects":{"settings":{"TREBI":{"github":[]},"OVERSIRE":{"root":"/a"}}}}"#
        let ours = #"{"projects":{"settings":{"TREBI":{"github":[]},"OVERSIRE":{"root":"/b"}}}}"#
        let theirs = #"{"projects":{"settings":{"TREBI":{"github":["x/y"]},"OVERSIRE":{"root":"/a"}}}}"#
        let s = try settings(try merge(base, ours, theirs))
        XCTAssertEqual((s["TREBI"] as? [String: Any])?["github"] as? [String], ["x/y"])
        XCTAssertEqual((s["OVERSIRE"] as? [String: Any])?["root"] as? String, "/b")
    }

    func testOursWinsWhenBothChangeAKey() throws {
        let out = try merge(#"{"a":1}"#, #"{"a":2}"#, #"{"a":3}"#)
        XCTAssertEqual(out["a"] as? Int, 2)
    }

    func testTheirsKeepsKeysThatOursDoesNotKnow() throws {
        let out = try merge(#"{"a":1}"#, #"{"a":1}"#, #"{"a":1,"extra":{"x":true}}"#)
        XCTAssertEqual((out["extra"] as? [String: Any])?["x"] as? Bool, true)
    }

    func testTheirsRemovesAKey() throws {
        let out = try merge(#"{"a":1,"b":2}"#, #"{"a":1,"b":2}"#, #"{"a":1}"#)
        XCTAssertNil(out["b"])
    }

    func testOursRemovesAKeyThatTheyDidNotChange() throws {
        let out = try merge(#"{"a":1,"b":2}"#, #"{"a":1}"#, #"{"a":1,"b":2,"c":3}"#)
        XCTAssertNil(out["b"])
        XCTAssertEqual(out["c"] as? Int, 3)
    }

    func testNoBaseTakesTheirKeysThatOursLacks() throws {
        let out = try merge(nil, #"{"a":1}"#, #"{"a":2,"b":3}"#)
        XCTAssertEqual(out["a"] as? Int, 1)
        XCTAssertEqual(out["b"] as? Int, 3)
    }

    func testProjectsWithOnlyTheirChangeTakesTheWholeObject() throws {
        let base = #"{"projects":{"pollMinutes":5}}"#
        let out = try merge(base, base, #"{"projects":{"pollMinutes":9}}"#)
        XCTAssertEqual((out["projects"] as? [String: Any])?["pollMinutes"] as? Int, 9)
    }

    func testBothChangeProjectsKeepsOursAndMergesSettings() throws {
        let base = #"{"projects":{"pollMinutes":5,"settings":{}}}"#
        let ours = #"{"projects":{"pollMinutes":7,"settings":{}}}"#
        let theirs = #"{"projects":{"pollMinutes":9,"settings":{"A":{"github":["o/r"]}}}}"#
        let out = try merge(base, ours, theirs)
        XCTAssertEqual((out["projects"] as? [String: Any])?["pollMinutes"] as? Int, 7)
        XCTAssertNotNil(try settings(out)["A"])
    }

    func testInvalidInputGivesOurs() {
        let ours = json(#"{"a":1}"#)
        XCTAssertEqual(ConfigMerge.merge(base: nil, ours: ours, theirs: json("[")), ours)
    }
}

final class ConfigAdoptTests: XCTestCase {
    private var saved: (PICKED: [String], poll: TimeInterval, cfg: ProjectsConfig, mode: AppMode, accounts: [AccountConfig], machines: MachinesConfig)!

    override func setUp() {
        saved = (PICKED_REPOS, POLL_NORMAL, PROJECTS_CFG, MODE, ACCOUNTS, MACHINES)
        MODE = .full
    }

    override func tearDown() {
        PICKED_REPOS = saved.PICKED
        POLL_NORMAL = saved.poll
        PROJECTS_CFG = saved.cfg
        MODE = saved.mode
        ACCOUNTS = saved.accounts
        MACHINES = saved.machines
        ENV.load(saved.accounts)
    }

    func testAdoptLiveSetsTheSafeGlobals() {
        var c = AppConfig(repos: ["a/b"])
        c.pollInterval = 2
        var p = ProjectsConfig()
        var l = p.local("TREBI")
        l.github = ["trebi-ai"]
        p.setLocal("TREBI", l)
        c.projects = p
        let repos = PICKED_REPOS, links = PROJECTS_CFG.local("TREBI").github
        let restart = adoptLive(c, mode: .full)
        XCTAssertEqual(restart, [])
        XCTAssertEqual(POLL_NORMAL, 5, "the clamp of loadConfig applies")
        XCTAssertEqual(PICKED_REPOS, repos, "the daemon owns the shared keys")
        XCTAssertEqual(PROJECTS_CFG.local("TREBI").github, links)
    }

    func testAdoptLiveNamesTheRestartParts() {
        var c = AppConfig(repos: [])
        c.mode = .client
        var m = MachinesConfig()
        m.enabled = !MACHINES.enabled
        c.machines = m
        var r = RelayConfig()
        r.workerURL = "https://example.test"
        c.relay = r
        XCTAssertEqual(adoptLive(c, mode: .full), [.mode, .relay, .machines])
        XCTAssertEqual(MODE, .full)
        XCTAssertEqual(MACHINES.enabled, saved.machines.enabled)
    }
}
