import Foundation
import Security

extension Bundle {
    var version: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
}

/// Downloads signed, notarized releases from GitHub. It installs and restarts only on a click.
@MainActor
final class Updater {
    enum State: Equatable {
        case idle, checking
        case downloading(String, Int)  // version, percent
        case ready(String)  // verified and staged, waits for install()
    }

    /// Gives the tag of the latest release.
    typealias Latest = @Sendable () async throws -> String
    typealias Download = @Sendable (URL, _ progress: @escaping @Sendable (Double) -> Void) async throws -> URL

    private struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static let interval: TimeInterval = 3600
    // The keys of the app, so an update that the app staged stays ready.
    private static let stagedKey = "updateStaged"  // [path, version]
    private static let notifiedKey = "updateNotified"
    private static let updatedKey = "updatedTo"

    let current: String
    private let appURL: URL
    private let defaults: UserDefaults
    private let latest: Latest
    private let download: Download
    private(set) var state = State.idle { didSet { if state != oldValue { changed() } } }
    var changed: () -> Void = {}
    /// Called one time for each version that becomes ready.
    var ready: (String) -> Void = { _ in }
    /// Called one time at the start after an update that did not install, with the text for the user.
    var failed: (String) -> Void = { _ in }
    private var staged: URL?
    private var lastCheck = Date.distantPast
    private var loop: Task<Void, Never>?
    private var running: Task<String, Never>?

    init(current: String, appURL: URL, defaults: UserDefaults, latest: Latest? = nil, download: @escaping Download = Updater.fetch) {
        self.current = current
        self.appURL = appURL
        self.defaults = defaults
        self.download = download
        self.latest = latest ?? Self.github
    }

    /// Checks 15 s after the start, then each hour.
    func start() {
        // The install script runs after the app ends, so only the next start sees its result.
        if let version = defaults.string(forKey: Self.updatedKey) {
            defaults.removeObject(forKey: Self.updatedKey)
            if Self.isNewer(version, than: current) { failed("OverSire \(version) did not install. The old version is back.") }
        }
        loop = Task { [weak self] in
            await self?.restore()
            var wait: UInt64 = 15
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                wait = 600
                guard let self else { return }
                // The wall clock, so the time in sleep counts.
                if Date().timeIntervalSince(lastCheck) >= Self.interval { await check() }
            }
        }
    }

    /// Downloads a newer release, and gives the answer for the user. A call during a check waits for that check.
    @discardableResult
    func check() async -> String {
        guard !current.hasSuffix("-dev") else { return "This is a dev build. It does not update." }
        if let running { return await running.value }
        let task = Task { await load() }
        running = task
        defer { running = nil }
        return await task.value
    }

    private func load() async -> String {
        if case .ready(let version) = state { return Self.answer(version) }
        state = .checking
        lastCheck = Date()
        do {
            let tag = try await latest()
            let version = String(tag.dropFirst())
            guard Self.isNewer(version, than: current) else {
                state = .idle
                return "OverSire \(current) is up to date."
            }
            state = .downloading(version, 0)
            let url = URL(string: "https://github.com/oversire/oversire/releases/download/\(tag)/OverSire.zip")!
            let zip = try await download(url) { done in
                Task { @MainActor [weak self] in
                    if case .downloading = self?.state { self?.state = .downloading(version, Int(done * 100)) }
                }
            }
            defer { try? FileManager.default.removeItem(at: zip) }
            let app = try await Self.stage(zip: zip, version: version, next: appURL)
            defaults.set([app.path, version], forKey: Self.stagedKey)
            becomeReady(app, version)
            return Self.answer(version)
        } catch {
            NSLog("OverSire: the update failed: %@", error.localizedDescription)
            state = .idle
            return "The update failed: \(error.localizedDescription)"
        }
    }

    private static func answer(_ version: String) -> String {
        "OverSire \(version) is ready. Restart OverSire to install it. Text that you did not send in an open page goes away."
    }

    private func becomeReady(_ app: URL, _ version: String) {
        staged = app
        state = .ready(version)
        guard defaults.string(forKey: Self.notifiedKey) != version else { return }
        defaults.set(version, forKey: Self.notifiedKey)
        ready(version)
    }

    /// A release that was staged before a quit stays ready, if the copy is still there and still verifies.
    private func restore() async {
        guard let saved = defaults.stringArray(forKey: Self.stagedKey), saved.count == 2 else { return }
        let app = URL(fileURLWithPath: saved[0]), version = saved[1]
        if Self.isNewer(version, than: current), (try? await Self.verify(app, version: version)) != nil {
            becomeReady(app, version)
        } else {
            defaults.removeObject(forKey: Self.stagedKey)
        }
    }

    /// A detached script waits for this process to exit, swaps the bundles and opens the new app. When the new app
    /// does not run after 15 seconds, the script puts the old app back.
    func install() throws {
        guard case .ready(let version) = state, let staged else { return }
        let parent = appURL.deletingLastPathComponent().path
        guard !appURL.path.contains("/AppTranslocation/"), FileManager.default.isWritableFile(atPath: parent) else {
            throw Failure("OverSire cannot replace itself in this folder. Move OverSire to Applications, then try again.")
        }
        let script = """
        pid=$1; app=$2; new=$3; backup="$2.previous"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        rm -rf "$backup"
        mv "$app" "$backup" || { open "$app"; exit 1; }
        if ! mv "$new" "$app"; then mv "$backup" "$app"; open "$app"; exit 1; fi
        open "$app"
        sleep 15
        if pgrep -f "$app/Contents/MacOS/oversire" >/dev/null; then rm -rf "$backup" "$(dirname "$new")"
        else rm -rf "$app"; mv "$backup" "$app"; open "$app"; fi
        """
        try Relauncher(appURL: appURL).relaunch(script: script, args: [staged.path]) {
            defaults.set(version, forKey: Self.updatedKey)
            defaults.removeObject(forKey: Self.stagedKey)
        }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ version: String) -> [Int] { version.prefix { $0 != "-" }.split(separator: ".").map { Int($0) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// The tag in the address of a release of this repo. Only a version tag passes, because it goes into the download address.
    nonisolated static func tag(_ location: String?) -> String? {
        let match = location?.wholeMatch(of: /https:\/\/github\.com\/oversire\/oversire\/releases\/tag\/(v[0-9]+\.[0-9]+\.[0-9]+)/)
        return match.map { String($0.1) }
    }

    private nonisolated static let transport = URLSessionTransport()

    /// The page of the latest release redirects to its tag. It uses no quota of the GitHub API.
    private nonisolated static func github() async throws -> String {
        var request = URLRequest(url: URL(string: "https://github.com/oversire/oversire/releases/latest")!)
        request.httpMethod = "HEAD"
        let (_, response) = try await transport.send(request)
        guard response.statusCode == 302 else { throw Failure("GitHub returned \(response.statusCode)") }
        guard let tag = tag(response.value(forHTTPHeaderField: "Location")) else { throw Failure("GitHub gives no release") }
        return tag
    }

    /// The download to a file that stays until the caller removes it.
    private nonisolated static func fetch(_ url: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        final class Watch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
            let progress: @Sendable (Double) -> Void
            var observation: NSKeyValueObservation?
            init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }
            func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
                observation = task.progress.observe(\.fractionCompleted) { [progress] value, _ in progress(value.fractionCompleted) }
            }
        }
        let (file, response) = try await URLSession.shared.download(from: url, delegate: Watch(progress))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure("GitHub returned \(status)") }
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        try FileManager.default.moveItem(at: file, to: kept)
        return kept
    }

    /// Unpacks the zip on the volume of the app, so the swap is a rename, and verifies it.
    private nonisolated static func stage(zip: URL, version: String, next appURL: URL) async throws -> URL {
        let dir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: appURL, create: true)
        let unzip = try run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
        guard unzip.ok else { throw Failure("unzip failed: \(unzip.text)") }
        let app = dir.appendingPathComponent("OverSire.app")
        guard FileManager.default.fileExists(atPath: app.path) else { throw Failure("OverSire.app is missing from the zip") }
        try await verify(app, version: version)
        return app
    }

    /// The signature check is the trust boundary: only a bundle that our team signed installs.
    private nonisolated static func verify(_ app: URL, version: String) async throws {
        let text = #"anchor apple generic and identifier "com.oversire.app" and certificate leaf[subject.OU] = "Q56WK6TB88""#
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else {
            throw Failure("cannot read the code signature")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else { throw Failure("the signature is not valid (\(status))") }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleShortVersionString"] as? String == version else {
            throw Failure("the bundle version is not \(version)")
        }
        let notarized = try run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])
        guard notarized.ok else { throw Failure("not notarized: \(notarized.text)") }
    }

    private nonisolated static func run(_ path: String, _ args: [String]) throws -> (ok: Bool, text: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
