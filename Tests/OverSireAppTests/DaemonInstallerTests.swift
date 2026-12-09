import CryptoKit
import OverSireCore
import XCTest
@testable import OverSireApp

final class DaemonFakeHTTP: HTTPTransport, @unchecked Sendable {
    var routes: [String: (Int, Data)] = [:]
    /// url -> the final url after the redirects.
    var redirects: [String: String] = [:]
    private(set) var asked: [String] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!.absoluteString
        asked.append(url)
        let (code, body) = routes[url] ?? (404, Data())
        let final = redirects[url].map { URL(string: $0)! } ?? request.url!
        return (body, HTTPURLResponse(url: final, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }
}

final class DaemonFakeCommands: CommandRunner, @unchecked Sendable {
    var team = "Q56WK6TB88"
    var failing: Set<String> = []
    var status = #"{"version":"0.2.0","roles":["serve","runner"],"paired":true,"device":"D1","hub":"https://hub.test","connected":true,"since":"2026-10-01T09:00:00Z","service":{"installed":true,"running":true},"runtimes":["orca"]}"#
    private(set) var calls: [(exe: String, args: [String], stdin: Data?)] = []
    private(set) var adminScripts: [String] = []

    func run(_ exe: String, _ args: [String], stdin: Data?, timeout: Duration) async throws -> CommandOutput {
        calls.append((exe, args, stdin))
        let key = exe.hasSuffix("/oversire") ? (["daemon", "hub"].contains(args[0]) ? args[1] : args[0]) : (exe as NSString).lastPathComponent
        if failing.contains(key) { return CommandOutput(status: 1, stdout: Data(), stderr: "\(key) broke\n") }
        switch key {
        case "tar":
            let dir = URL(fileURLWithPath: args[args.firstIndex(of: "-C")! + 1])
            let bin = dir.appendingPathComponent("oversire")
            try Data("#!/bin/sh\n".utf8).write(to: bin)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        case "codesign" where args[0] == "-dv":
            return CommandOutput(status: 0, stdout: Data(), stderr: "Executable=x\nTeamIdentifier=\(team)\n")
        case "osascript":
            adminScripts.append(args[1])
        case "status":
            return CommandOutput(status: 0, stdout: Data(status.utf8), stderr: "")
        default: break
        }
        return CommandOutput(status: 0, stdout: Data(), stderr: "")
    }
}

final class DaemonInstallerTests: XCTestCase {
    let archive = Data("archive bytes".utf8)
    var http: DaemonFakeHTTP!
    var commands: DaemonFakeCommands!
    var dir: URL!
    /// The test link folder. It is never the real /usr/local/bin (OVERSIRE-711).
    var links: URL!
    var codeAsked = 0

    override func setUpWithError() throws {
        http = DaemonFakeHTTP()
        commands = DaemonFakeCommands()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("bin-\(UUID().uuidString)")
        links = FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)")
        let base = "https://github.com/oversire/cli/releases/download/v0.2.0/"
        let sum = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        http.routes = [
            "https://github.com/oversire/cli/releases/latest": (200, Data()),
            "\(base)oversire_0.2.0_darwin_arm64.tar.gz": (200, archive),
            "\(base)checksums.txt": (200, Data("\(String(repeating: "0", count: 64))  oversire_0.2.0_linux_amd64.tar.gz\n\(sum)  oversire_0.2.0_darwin_arm64.tar.gz\n".utf8)),
        ]
        http.redirects["https://github.com/oversire/cli/releases/latest"] = "https://github.com/oversire/cli/releases/tag/v0.2.0"
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: links)
    }

    var installer: DaemonInstaller { DaemonInstaller(http: http, commands: commands, dir: dir, linkDir: links, arch: "arm64") }

    /// A real file where an old app version put the CLI.
    func writeOldCopy() throws {
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        let old = links.appendingPathComponent("oversire")
        try Data("#!/bin/sh\n".utf8).write(to: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: old.path)
    }

    func install(keepAwake: Bool = false, pair: Bool = true) async throws -> DaemonStatus {
        let pairing = DaemonInstaller.Pairing(hub: "https://hub.test", name: "mini") {
            self.codeAsked += 1
            return "ABCD-2345"
        }
        return try await installer.install(keepAwake: keepAwake, pairing: pair ? pairing : nil)
    }

    func testInstallsChecksPairsAndStarts() async throws {
        let status = try await install(keepAwake: true)
        XCTAssertEqual(status.summary, "Online · v0.2.0")
        XCTAssertTrue(installer.isInstalled)
        let calls = commands.calls.map { c in
            [(c.exe as NSString).lastPathComponent] + c.args.map { $0.contains("oversire-download-") ? "<tmp>" : $0 }
        }
        XCTAssertEqual(calls, [
            ["tar", "-xzf", "<tmp>", "-C", "<tmp>", "oversire"],
            ["codesign", "--verify", "--strict", "<tmp>"],
            ["codesign", "-dv", "<tmp>"],
            ["oversire", "hub", "pair", "-", "--hub", "https://hub.test", "--name", "mini"],
            ["oversire", "daemon", "install", "--keep-awake"],
            ["oversire", "daemon", "status", "--json"],
        ])
        XCTAssertEqual(commands.calls[3].exe, dir.appendingPathComponent("oversire").path)
        let pair = try XCTUnwrap(commands.calls.first { $0.args.contains("pair") })
        XCTAssertEqual(pair.stdin, Data("ABCD-2345\n".utf8))
        XCTAssertFalse(commands.calls.contains { $0.args.contains("ABCD-2345") }, "the code never goes in argv")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["oversire"], "only the binary is in the folder")
        XCTAssertFalse(http.asked.contains { $0.contains("api.github.com") }, "no API call, so no rate limit")
    }

    func testBadChecksumInstallsNothing() async throws {
        http.routes[http.routes.keys.first { $0.hasSuffix(".tar.gz") }!] = (200, Data("other bytes".utf8))
        await XCTAssertThrowsErrorAsync(try await install(), "SHA-256")
        XCTAssertTrue(commands.calls.isEmpty)
        XCTAssertEqual(codeAsked, 0, "no pairing code is made")
        XCTAssertFalse(installer.isInstalled)
    }

    func testOtherTeamInstallsNothing() async throws {
        commands.team = "ABCDE12345"
        await XCTAssertThrowsErrorAsync(try await install(), "not signed by the OverSire team")
        XCTAssertFalse(installer.isInstalled)
        XCTAssertEqual(codeAsked, 0)
    }

    func testBrokenSignatureInstallsNothing() async throws {
        commands.failing = ["codesign"]
        await XCTAssertThrowsErrorAsync(try await install(), "codesign broke")
        XCTAssertFalse(installer.isInstalled)
    }

    func testMissingAssetAndFailedPair() async throws {
        http.redirects["https://github.com/oversire/cli/releases/latest"] = "https://github.com/oversire/cli/releases/tag/v0.3.0"
        await XCTAssertThrowsErrorAsync(try await install(), "The release v0.3.0 has no oversire_0.3.0_darwin_arm64.tar.gz")
        http.redirects["https://github.com/oversire/cli/releases/latest"] = "https://github.com/oversire/cli/releases"
        await XCTAssertThrowsErrorAsync(try await install(), "GitHub has no release of oversire/cli")
        http.redirects["https://github.com/oversire/cli/releases/latest"] = "https://github.com/oversire/cli/releases/tag/v0.2.0"
        commands.failing = ["pair"]
        await XCTAssertThrowsErrorAsync(try await install(), "Cannot pair oversire: pair broke")
    }

    func testInstallWithoutPairing() async throws {
        _ = try await install(pair: false)
        XCTAssertEqual(codeAsked, 0)
        XCTAssertFalse(commands.calls.contains { $0.args.contains("pair") })
        XCTAssertTrue(commands.calls.contains { $0.args == ["daemon", "install"] })
    }

    func testReadOnlyUserFolderFails() async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        await XCTAssertThrowsErrorAsync(try await install(pair: false), "Cannot write to \(dir.path). Give your user write access to it.")
        XCTAssertTrue(commands.adminScripts.isEmpty, "an update never asks for a password")
    }

    func testLayoutOfAnOldInstall() throws {
        try writeOldCopy()
        let old = installer.layout()
        XCTAssertEqual(old.oldFile?.path, links.appendingPathComponent("oversire").path)
        XCTAssertTrue(old.needsMove)
        XCTAssertFalse(old.needsLink)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: installer.exe.path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o755])
        let both = installer.layout()
        XCTAssertFalse(both.needsMove)
        XCTAssertTrue(both.needsLink, "a real file in both folders needs the link")
        try FileManager.default.removeItem(at: links.appendingPathComponent("oversire"))
        try FileManager.default.createSymbolicLink(at: links.appendingPathComponent("oversire"), withDestinationURL: installer.exe)
        let linked = installer.layout()
        XCTAssertNil(linked.oldFile)
        XCTAssertTrue(linked.linked)
        XCTAssertFalse(linked.needsLink)
    }

    func testInstalledFindsTheOldCopy() async throws {
        XCTAssertFalse(installer.isInstalled)
        try writeOldCopy()
        XCTAssertTrue(installer.isInstalled)
        _ = try await installer.status()
        XCTAssertEqual(commands.calls.last?.exe, links.appendingPathComponent("oversire").path)
        XCTAssertEqual(commands.calls.last?.args, ["daemon", "status", "--json"])
    }

    func testMoveInstallsInTheUserFolder() async throws {
        try writeOldCopy()
        let i = installer
        let status = try await i.moveToUserDir()
        XCTAssertEqual(status.version, "0.2.0")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: i.exe.path))
        let start = try XCTUnwrap(commands.calls.first { $0.args.first == "daemon" && $0.args.last == "install" })
        XCTAssertEqual(start.exe, i.exe.path)
        XCTAssertEqual(start.args, ["daemon", "install"], "no --keep-awake: the CLI keeps the setting")
        XCTAssertTrue(commands.adminScripts.isEmpty)
        try await i.linkOnPath()
        let sh = try XCTUnwrap(commands.calls.last)
        XCTAssertEqual(sh.exe, "/bin/sh")
        XCTAssertTrue(sh.args[1].contains("/bin/ln -sf '\(i.exe.path)' '\(links.path)/oversire'"), sh.args[1])
        XCTAssertTrue(commands.adminScripts.isEmpty, "a writable folder needs no password")
    }

    func testMoveWithRootFolderAsksOnceForTheLink() async throws {
        try writeOldCopy()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: links.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: links.path) }
        let i = installer
        XCTAssertTrue(i.linkNeedsAdmin)
        _ = try await i.moveToUserDir()
        XCTAssertTrue(commands.adminScripts.isEmpty, "the move needs no password")
        try await i.linkOnPath()
        XCTAssertEqual(commands.adminScripts.count, 1)
        XCTAssertTrue(try XCTUnwrap(commands.adminScripts.first).contains("/bin/ln -sf '\(i.exe.path)'"))
    }

    func testLinkInWritableFolder() async throws {
        let links = dir.appendingPathComponent("links")
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        let i = DaemonInstaller(http: http, commands: commands, dir: dir, linkDir: links, arch: "arm64")
        _ = try await install(pair: false)
        XCTAssertFalse(i.onPath)
        try await i.linkOnPath()
        XCTAssertTrue(commands.adminScripts.isEmpty, "a writable folder needs no password")
        let sh = try XCTUnwrap(commands.calls.last)
        XCTAssertEqual(sh.exe, "/bin/sh")
        XCTAssertEqual(sh.args, ["-c", "/bin/mkdir -p '\(links.path)' && /bin/ln -sf '\(dir.path)/oversire' '\(links.path)/oversire'"])
        try FileManager.default.createSymbolicLink(at: links.appendingPathComponent("oversire"), withDestinationURL: i.exe)
        XCTAssertTrue(i.onPath)
    }

    func testLinkInRootFolderAsksForAdmin() async throws {
        let links = dir.appendingPathComponent("links")
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: links.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: links.path) }
        try await DaemonInstaller(http: http, commands: commands, dir: dir, linkDir: links, arch: "arm64").linkOnPath()
        let script = try XCTUnwrap(commands.adminScripts.first)
        XCTAssertTrue(script.contains("/bin/ln -sf '\(dir.path)/oversire' '\(links.path)/oversire'"), script)
        XCTAssertTrue(script.hasSuffix("with administrator privileges"), script)
    }

    func testShellQuote() {
        XCTAssertEqual(DaemonInstaller.shellQuote("/a b/it's"), #"'/a b/it'\''s'"#)
    }

    func testStatusSummary() async throws {
        let none = try await installer.status()
        XCTAssertNil(none, "no status before the install")
        _ = try await install()
        commands.status = #"{"version":"0.2.0","paired":true,"connected":false,"lastError":"401 from the hub","service":{"installed":true,"running":true}}"#
        let s = try await installer.status()
        XCTAssertEqual(s?.summary, "Offline · 401 from the hub")
        commands.status = #"{"version":"0.2.0","roles":["serve"],"paired":false,"connected":false,"service":{"installed":true,"running":true}}"#
        let serve = try await installer.status()
        XCTAssertEqual(serve?.summary, "Running · v0.2.0")
        commands.status = #"{"version":"0.2.0","paired":false,"connected":false,"service":{"installed":true,"running":false}}"#
        let stopped = try await installer.status()
        XCTAssertEqual(stopped?.summary, "Stopped")
    }

    func testChecksumLine() throws {
        XCTAssertEqual(try DaemonInstaller.checksum(of: "a.tar.gz", in: "\(String(repeating: "A", count: 64))  a.tar.gz\n"),
                       String(repeating: "a", count: 64))
        XCTAssertThrowsError(try DaemonInstaller.checksum(of: "a.tar.gz", in: "abc  a.tar.gz\n"))
    }

    func testRecordsShowTheRunners() {
        var r = CloudAIRecords()
        r.runners = [RunnerState(device: "D1", version: "0.2.0", contract: 1, runtimes: ["orca"], online: true, lastSeen: Date()),
                     RunnerState(device: "D2", version: "0.2.0", contract: 1, runtimes: [], online: false, lastSeen: Date())]
        XCTAssertEqual(r.runnerStatus, "1 of 2 runners online · No work orders")
    }
}

private func XCTAssertThrowsErrorAsync<T>(_ expr: @autoclosure () async throws -> T, _ contains: String,
                                          file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expr()
        XCTFail("no error", file: file, line: line)
    } catch {
        XCTAssertTrue("\(error)".contains(contains), "\(error)", file: file, line: line)
    }
}
