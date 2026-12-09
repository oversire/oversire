import CryptoKit
import OverSireCore
import XCTest
@testable import OverSireApp

final class DaemonSetupTests: XCTestCase {
    actor Outlet: EventOutlet {
        var rows: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { rows += drafts }
        func link(_ l: [ItemLink]) async {}
    }

    private var dir: URL!
    private var links: URL!
    private var commands: DaemonFakeCommands!
    private var outlet: Outlet!
    private var desk: EventDesk!
    private var defaults: UserDefaults!
    private var suite: String!
    private var asked: [AlertConfirm.Spec] = []

    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory
        dir = tmp.appendingPathComponent("setup-bin-\(UUID().uuidString)")
        links = tmp.appendingPathComponent("setup-links-\(UUID().uuidString)")
        commands = DaemonFakeCommands()
        outlet = Outlet()
        desk = EventDesk(outlet: outlet)
        desk.machine = { "mba" }
        suite = "DaemonSetupTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        asked = []
        // An old app version put a real file in the link folder.
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        let old = links.appendingPathComponent("oversire")
        try Data("#!/bin/sh\n".utf8).write(to: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: old.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: links.path)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: links)
        defaults.removePersistentDomain(forName: suite)
    }

    private func setup(answer: Int = 1) -> DaemonSetup {
        let archive = Data("archive bytes".utf8)
        let base = "https://github.com/oversire/cli/releases/download/v0.2.0/"
        let sum = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let http = DaemonFakeHTTP()
        http.routes = [
            "\(base)oversire_0.2.0_darwin_arm64.tar.gz": (200, archive),
            "\(base)checksums.txt": (200, Data("\(sum)  oversire_0.2.0_darwin_arm64.tar.gz\n".utf8)),
        ]
        http.redirects["https://github.com/oversire/cli/releases/latest"] = "https://github.com/oversire/cli/releases/tag/v0.2.0"
        http.routes["https://github.com/oversire/cli/releases/latest"] = (200, Data())
        let installer = DaemonInstaller(http: http, commands: commands, dir: dir, linkDir: links, arch: "arm64")
        return DaemonSetup(installer: installer, confirm: { [self] spec in asked.append(spec); return answer }, desk: { [desk] in desk! }, defaults: defaults)
    }

    func testMigrateOnceLinksWithoutAskingInAWritableFolder() async throws {
        let s = setup()
        await s.migrateOnce()
        XCTAssertTrue(asked.isEmpty, "a writable folder needs no dialog")
        XCTAssertNil(s.error)
        XCTAssertTrue(commands.adminScripts.isEmpty)
        let sh = try XCTUnwrap(commands.calls.last)
        XCTAssertEqual(sh.exe, "/bin/sh")
        XCTAssertTrue(sh.args[1].contains("/bin/ln -sf '\(dir.path)/oversire' '\(links.path)/oversire'"), sh.args[1])
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.count, 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.kind, .daemonMoved)
        XCTAssertEqual(row.payload?["reason"], .string("app-install"))
        XCTAssertEqual(row.payload?["from"], .string(links.appendingPathComponent("oversire").path))
        XCTAssertEqual(row.payload?["to"], .string(dir.appendingPathComponent("oversire").path))
        XCTAssertEqual(row.payload?["version"], .string("0.2.0"))
    }

    func testMigrateOnceAsksOnlyOnce() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: links.path)
        let s = setup(answer: 1)
        await s.migrateOnce()
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.buttons, ["Link", "Not now"])
        XCTAssertTrue(commands.adminScripts.isEmpty, "Not now runs no admin script")
        await s.migrateOnce()
        XCTAssertEqual(asked.count, 1, "the second launch does not ask again")
        XCTAssertTrue(commands.adminScripts.isEmpty)
    }

    func testLinkAnswerRunsTheAdminScript() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: links.path)
        let s = setup(answer: 0)
        await s.migrateOnce()
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(commands.adminScripts.count, 1)
        XCTAssertTrue(try XCTUnwrap(commands.adminScripts.first).contains("/bin/ln -sf"))
    }

    func testNothingToMoveWritesNoEvent() async throws {
        try FileManager.default.removeItem(at: links.appendingPathComponent("oversire"))
        let s = setup()
        await s.migrateOnce()
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(commands.calls.isEmpty)
        XCTAssertTrue(asked.isEmpty)
    }
}
