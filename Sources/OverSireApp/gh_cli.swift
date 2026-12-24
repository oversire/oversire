import Cocoa
import OverSireCore

// ─── The gh CLI ──────────────────────────────────────────────────────────────

/// The first gh found. Else the first path, so that the first call says "not found".
let GH: String = {
    let paths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
    return paths.first { FileManager.default.isExecutableFile(atPath: $0) } ?? paths[0]
}()

/// Only the variables that gh needs for its login and config.
let GH_ENVIRONMENT: [String: String] = {
    let env = ProcessInfo.processInfo.environment
    let allow = ["PATH", "HOME", "LANG", "SHELL", "GH_TOKEN", "GITHUB_TOKEN", "GH_CONFIG_DIR",
                 "XDG_CONFIG_HOME", "XDG_DATA_HOME", "GNUPGHOME", "SSH_AUTH_SOCK"]
    var out: [String: String] = [:]
    for key in allow { if let v = env[key] { out[key] = v } }
    if out["PATH"] == nil { out["PATH"] = "/usr/bin:/bin:/opt/homebrew/bin" }
    if out["HOME"] == nil { out["HOME"] = NSHomeDirectory() }
    return out
}()

// ─── Helpers ─────────────────────────────────────────────────────────────────

private let _fetchErrQ = DispatchQueue(label: "com.oversire.app.fetchErr")
private var _lastFetchError: String? = nil
var lastFetchError: String? {
    get { _fetchErrQ.sync { _lastFetchError } }
    set { _fetchErrQ.sync { _lastFetchError = newValue } }
}

// Runs gh with optional stdin, so request bodies with secrets never appear in argv.
func ghRun(_ args: [String], input: Data? = nil, timeout: TimeInterval? = nil) throws -> CommandOutput {
    try ProcessRunner(environment: GH_ENVIRONMENT).runSync(GH, args, stdin: input, timeout: timeout)
}

func ghStr(_ args: String...) -> String? {
    guard FileManager.default.isExecutableFile(atPath: GH) else {
        let msg = "GitHub CLI not found at \(GH)"
        log.error("\(msg)"); lastFetchError = msg
        return nil
    }
    guard let res = try? ghRun(Array(args)), res.ok else { return nil }
    let s = String(data: res.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    return s?.isEmpty == false ? s : nil
}

// ─── Repo calls ──────────────────────────────────────────────────────────────

/// CI and pull request reads for repos named "owner/name". The home daemon answers them through `mirror.read`.
struct RepoClient: Sendable {
    static var home: ((_ what: String, _ args: [String: JSONValue]) async throws -> JSONValue)?

    /// nil when the home fails. The words are in `MemberActions`.
    private func readHome<T: Codable & Sendable>(_ what: String, _ args: [String: JSONValue], as type: T.Type = T.self) async -> T? {
        guard let home = Self.home else { return nil }
        do {
            return try MirrorCodec.value(MirrorRows<T>.self, from: try await home(what, args)).rows
        } catch {
            log.warning("Read \(what, privacy: .public) from the home failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func run(_ repo: String, id: String) async -> Run? {
        await readHome("run", ["repo": .string(repo), "runId": .string(id)])
    }

    /// The files of a pull request.
    func files(_ repo: String, number: Int) async throws -> [ChangeFile] {
        guard let home = Self.home else { throw ProviderError.notFound }
        let value = try await home("changeFiles", ["repo": .string(repo), "number": .int(number)])
        return try MirrorCodec.value(MirrorRows<[ChangeFile]>.self, from: value).rows
    }

    func commitMessage(_ repo: String, sha: String) async -> String? {
        guard !sha.isEmpty else { return nil }
        let text = await readHome("commitMessage", ["repo": .string(repo), "sha": .string(sha)], as: String.self)
        return text?.isEmpty == false ? text : nil
    }

    func jobs(_ repo: String, runId: String) async -> [Job]? {
        await readHome("jobs", ["repo": .string(repo), "runId": .string(runId)])
    }

    func failures(_ repo: String, runId: String, jobs: [Job]) async -> [Failure] {
        guard let list = try? JSONValue.encoded(jobs) else { return [] }
        return await readHome("failures", ["repo": .string(repo), "runId": .string(runId), "jobs": list]) ?? []
    }

    /// The end of the job log.
    func rawLog(_ repo: String, jobId: String) async -> String? {
        await readHome("jobLog", ["repo": .string(repo), "jobId": .string(jobId)])
    }
}

var REPO_CLIENT = RepoClient()

// ─── Run Detail Fetching ─────────────────────────────────────────────────────

// Lazily-fetched run detail data. Main-thread access only.
var commitMsgCache: [String: String] = [:]       // head sha → full commit message
var failureCache: [String: [Failure]] = [:]      // run id → failure summaries (stable once completed)
var jobsCache: [String: (updatedAt: String, jobs: [Job])] = [:]  // run id → jobs at that run update
var detailFetchInFlight = Set<String>()

// ─── GitHub rate limit ───────────────────────────────────────────────────────

/// The GitHub quota of REST and GraphQL.
struct RateLimit: Decodable {
    struct Bucket: Decodable {
        let limit: Int, used: Int, reset: TimeInterval
        var fraction: Double { limit > 0 ? Double(used) / Double(limit) : 0 }
    }

    let resources: [String: Bucket]

    // Runs use REST and PRs use GraphQL. The UI shows the bucket nearest its limit.
    var buckets: [(name: String, bucket: Bucket)] {
        [("REST", resources["core"]), ("GraphQL", resources["graphql"])].compactMap { n, b in b.map { (n, $0) } }
    }
    var fraction: Double { buckets.map { $0.bucket.fraction }.max() ?? 0 }
    var percent: Int { Int((fraction * 100).rounded()) }

    var color: NSColor { fraction >= 0.9 ? C_FAILURE : fraction >= 0.7 ? C_QUEUED : .secondaryLabelColor }

    // REST and GraphQL sit side by side. The colour still follows the fuller bucket.
    var footerLabel: String {
        buckets.map { name, bucket in
            let short = name == "GraphQL" ? "GQL" : name
            return "\(short) \(Int((bucket.fraction * 100).rounded()))%"
        }.joined(separator: " · ")
    }

    var tooltip: String {
        let f = DateFormatter(); f.dateFormat = "h:mm a"
        let lines = buckets.map { n, b in
            "\(n): \(b.used) / \(b.limit) (\(Int((b.fraction * 100).rounded()))%), resets \(f.string(from: Date(timeIntervalSince1970: b.reset)))"
        }
        return (["GitHub API quota used this hour"] + lines).joined(separator: "\n")
    }
}

// Reads the quota every 10 minutes. The rate_limit endpoint does not count against it.
final class RateLimitMonitor {
    private(set) var latest: RateLimit?
    var onChange: (() -> Void)?
    private var timer: Timer?

    func start() {
        fetch()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.fetch() }
        timer?.tolerance = 60
    }

    func fetch() {
        DispatchQueue.global(qos: .utility).async {
            guard let out = try? ghRun(["api", "rate_limit"], timeout: 60), out.ok,
                  let rl = try? JSONDecoder().decode(RateLimit.self, from: out.stdout) else { return }
            DispatchQueue.main.async { self.latest = rl; self.onChange?() }
        }
    }
}
