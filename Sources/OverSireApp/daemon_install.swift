import CryptoKit
import Foundation
import OverSireCore

// Installs the oversire CLI from its GitHub release: checks the SHA-256 and the Developer ID signature,
// puts it only in ~/.local/bin (no password), pairs it with the hub when asked, and starts the daemon service.
// /usr/local/bin holds a link, never a file. The service and the hooks run the binary by its full path.

/// The answer of `oversire daemon status --json`.
struct DaemonStatus: Decodable, Equatable {
    struct Service: Decodable, Equatable {
        var installed: Bool
        var running: Bool
    }
    var version: String
    var roles: [String]?
    var paired: Bool
    var device: String?
    var hub: String?
    var connected: Bool
    var since: String?
    var lastError: String?
    var service: Service
    var runtimes: [String]?

    var summary: String {
        guard service.running else { return service.installed ? "Stopped" : "Installed, not started" }
        guard paired else { return "Running · v\(version)" }
        if connected { return "Online · v\(version)" }
        return lastError.map { "Offline · \($0)" } ?? "Offline"
    }
}

struct InstallError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

struct DaemonInstaller {
    static let repo = "oversire/cli"
    static let teamID = "Q56WK6TB88"
    /// The folder on the default PATH. Root owns it on many Macs, so a write there needs a password.
    static let pathDir = URL(fileURLWithPath: "/usr/local/bin")
    static let userDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")

    /// The folder of the old oversire-runner config. Its presence means an old install to update.
    static let legacyConfig = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/oversire-runner")

    /// A hub pairing. `code` runs only after the checks pass.
    struct Pairing {
        var hub: String
        var name: String
        var code: () async throws -> String
    }

    let http: any HTTPTransport
    let commands: any CommandRunner
    let dir: URL
    /// Add to PATH puts a link here.
    let linkDir: URL
    /// The goreleaser arch name: arm64 or amd64.
    let arch: String

    init(http: any HTTPTransport, commands: any CommandRunner, dir: URL = DaemonInstaller.userDir, linkDir: URL = DaemonInstaller.pathDir,
         arch: String = DaemonInstaller.hostArch) {
        self.http = http
        self.commands = commands
        self.dir = dir
        self.linkDir = linkDir
        self.arch = arch
    }

    static var hostArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "amd64"
        #endif
    }

    var exe: URL { dir.appendingPathComponent("oversire") }
    var isInstalled: Bool { installed != nil }

    /// Where the CLI is in the folders. `oldFile` is a real file in linkDir: an install of an old app version.
    struct Layout: Equatable {
        var oldFile: URL?
        /// `dir/oversire` runs.
        var user: Bool
        /// `linkDir/oversire` is a link to `dir/oversire`.
        var linked: Bool
        var needsMove: Bool { oldFile != nil && !user }
        var needsLink: Bool { user && !linked }
    }

    func layout() -> Layout {
        let fm = FileManager.default
        let link = linkDir.appendingPathComponent("oversire")
        let type = (try? fm.attributesOfItem(atPath: link.path))?[.type] as? FileAttributeType
        return Layout(oldFile: type == .typeRegular ? link : nil, user: fm.isExecutableFile(atPath: exe.path),
                      linked: type == .typeSymbolicLink && onPath)
    }

    /// The binary that runs now: the one in `dir`, else an old file in linkDir.
    var installed: URL? {
        FileManager.default.isExecutableFile(atPath: exe.path) ? exe : layout().oldFile
    }

    var linkNeedsAdmin: Bool { !FileManager.default.isWritableFile(atPath: linkDir.path) }

    /// Puts the latest release in `dir` and starts it, when the CLI is only an old file in linkDir. No password.
    func moveToUserDir() async throws -> DaemonStatus {
        if layout().needsMove { return try await install(keepAwake: false, pairing: nil) }
        return try await status() ?? { throw InstallError("oversire daemon status gave no answer") }()
    }

    /// Installs the latest release, pairs it with the hub when `pairing` is set, and starts the service.
    func install(keepAwake: Bool = false, pairing: Pairing? = nil) async throws -> DaemonStatus {
        let rel = try await latest()
        let archive = "oversire_\(rel.version)_darwin_\(arch).tar.gz"
        let data = try await get(rel.asset(archive), missing: "The release v\(rel.version) has no \(archive)")
        let want = try Self.checksum(of: archive, in: String(decoding: try await get(rel.asset("checksums.txt")), as: UTF8.self))
        let got = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard got == want else { throw InstallError("The SHA-256 of \(archive) does not match checksums.txt") }

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("oversire-download-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let tarball = tmp.appendingPathComponent(archive)
        try data.write(to: tarball)
        try await must("/usr/bin/tar", ["-xzf", tarball.path, "-C", tmp.path, "oversire"], what: "unpack")
        let staged = tmp.appendingPathComponent("oversire")
        try await verify(staged)
        try place(staged)

        if let pairing {
            try await must(exe.path, ["hub", "pair", "-", "--hub", pairing.hub, "--name", pairing.name],
                           stdin: Data((try await pairing.code() + "\n").utf8), what: "pair")
        }
        try await must(exe.path, ["daemon", "install"] + (keepAwake ? ["--keep-awake"] : []), what: "install")
        return try await status() ?? { throw InstallError("oversire daemon status gave no answer") }()
    }

    /// Moves the checked binary into `dir`.
    private func place(_ staged: URL) throws {
        let fm = FileManager.default
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil, fm.isWritableFile(atPath: dir.path) else {
            throw InstallError("Cannot write to \(dir.path). Give your user write access to it.")
        }
        let next = dir.appendingPathComponent(".oversire-\(UUID().uuidString)")
        try fm.copyItem(at: staged, to: next)
        // A rename in the same folder replaces the old binary in one step.
        _ = try fm.replaceItemAt(exe, withItemAt: next)
    }

    /// The `oversire` command in linkDir runs this install.
    var onPath: Bool {
        let link = linkDir.appendingPathComponent("oversire")
        return FileManager.default.isExecutableFile(atPath: link.path) && link.resolvingSymlinksInPath().path == exe.resolvingSymlinksInPath().path
    }

    /// The login shell of the user finds an `oversire` command.
    func shellFinds() async -> Bool {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let out = try? await commands.run(shell, ["-ilc", "command -v oversire"], stdin: nil, timeout: .seconds(5))
        return out?.status == 0
    }

    /// Links linkDir/oversire to the install, so that a terminal finds it. Root owns /usr/local/bin on many Macs: then it asks for a password.
    func linkOnPath() async throws {
        let link = linkDir.appendingPathComponent("oversire")
        let sh = "/bin/mkdir -p \(Self.shellQuote(linkDir.path)) && /bin/ln -sf \(Self.shellQuote(exe.path)) \(Self.shellQuote(link.path))"
        if FileManager.default.isWritableFile(atPath: linkDir.path) {
            try await must("/bin/sh", ["-c", sh], what: "link")
        } else {
            try await admin(sh, what: "link")
        }
    }

    private func admin(_ sh: String, what: String) async throws {
        let script = "do shell script \"\(sh.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        try await must("/usr/bin/osascript", ["-e", script], what: what)
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Nil when the CLI is not installed.
    func status() async throws -> DaemonStatus? {
        guard let bin = installed else { return nil }
        let out = try await must(bin.path, ["daemon", "status", "--json"], what: "status")
        return try JSONDecoder().decode(DaemonStatus.self, from: out.stdout)
    }

    /// Stops the service. The binary and its config stay.
    func uninstall() async throws {
        guard let bin = installed else { return }
        try await must(bin.path, ["daemon", "uninstall"], what: "uninstall")
    }

    /// The trust boundary: only a binary that our team signed runs.
    func verify(_ binary: URL) async throws {
        try await must("/usr/bin/codesign", ["--verify", "--strict", binary.path], what: "check the signature of")
        let info = try await must("/usr/bin/codesign", ["-dv", binary.path], what: "read the signature of")
        guard info.stderr.split(whereSeparator: \.isNewline).contains("TeamIdentifier=\(Self.teamID)") else {
            throw InstallError("oversire is not signed by the OverSire team")
        }
    }

    /// The hex digest of `name` in a goreleaser checksums.txt.
    static func checksum(of name: String, in text: String) throws -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count == 2, parts[1] == name, parts[0].count == 64 { return parts[0].lowercased() }
        }
        throw InstallError("checksums.txt has no line for \(name)")
    }

    struct Release {
        let tag: String
        var version: String { tag.hasPrefix("v") ? String(tag.dropFirst()) : tag }
        func asset(_ name: String) -> URL { URL(string: "https://github.com/\(DaemonInstaller.repo)/releases/download/\(tag)/\(name)")! }
    }

    /// GitHub sends releases/latest to releases/tag/<tag>. This is not an API call, so the limit of 60 calls in one hour does not apply.
    func latest() async throws -> Release {
        var req = URLRequest(url: URL(string: "https://github.com/\(Self.repo)/releases/latest")!)
        req.httpMethod = "HEAD"
        let (_, res) = try await http.send(req)
        guard (200..<300).contains(res.statusCode), let url = res.url, url.deletingLastPathComponent().lastPathComponent == "tag" else {
            throw InstallError("GitHub has no release of \(Self.repo) (\(res.statusCode))")
        }
        return Release(tag: url.lastPathComponent)
    }

    private func get(_ url: URL, missing: String? = nil) async throws -> Data {
        let (data, res) = try await http.send(URLRequest(url: url))
        if res.statusCode == 404, let missing { throw InstallError(missing) }
        guard (200..<300).contains(res.statusCode) else { throw InstallError("\(url.host ?? "GitHub") returned \(res.statusCode)") }
        return data
    }

    @discardableResult
    private func must(_ exe: String, _ args: [String], stdin: Data? = nil, what: String) async throws -> CommandOutput {
        let out = try await commands.run(exe, args, stdin: stdin, timeout: .seconds(60))
        guard out.status == 0 else {
            let why = out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw InstallError("Cannot \(what) oversire\(why.isEmpty ? "" : ": \(why)")")
        }
        return out
    }
}
