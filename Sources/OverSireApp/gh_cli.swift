import Cocoa
import GitHubKit
import OverSireCore


// The gh CLI and the GitHub client for the rate limit.
let GH = GitHubClient.defaultPath
/// The rate budgets of all GitHub clients. The CI keepers read it.
let RATE_METER = RateMeter()
let GITHUB = GitHubClient(commands: ProcessRunner(environment: GitHubClient.environment), http: URLSessionTransport.noRedirects, gh: GH,
                          meter: RATE_METER)

// ─── Helpers ─────────────────────────────────────────────────────────────────

private let _fetchErrQ = DispatchQueue(label: "com.oversire.app.fetchErr")
private var _lastFetchError: String? = nil
var lastFetchError: String? {
    get { _fetchErrQ.sync { _lastFetchError } }
    set { _fetchErrQ.sync { _lastFetchError = newValue } }
}

// Runs gh with optional stdin, so request bodies with secrets never appear in argv.
func ghRun(_ args: [String], input: Data? = nil, timeout: TimeInterval? = nil) throws -> CommandOutput {
    try ProcessRunner(environment: GitHubClient.environment).runSync(GH, args, stdin: input, timeout: timeout)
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

/// The code host and CI accounts of repo owners. AppEnvironment gives the real ones.
protocol RepoAccounts: AnyObject {
    func codeHost(owner: String) -> (any CodeHost)?
    func ci(owner: String) -> (any CIProvider)?
}

/// Optional adapter features that RepoClient uses when an adapter has them.
protocol RepoAddressing: Provider { func repoRef(_ path: String) -> RepoRef }
protocol KnownJobFailures: CIProvider { func failures(_ r: RunRef, jobs: [Job]) async throws -> [Failure] }
protocol RawLogReading: CIProvider { func rawLog(_ j: JobRef) async throws -> String }

/// The CI reads of the keepers. RepoClient conforms.
protocol CIDetailReading: Sendable {
    func run(_ repo: String, id: String) async -> Run?
    func jobs(_ repo: String, runId: String) async -> [Job]?
    func failures(_ repo: String, runId: String, jobs: [Job]) async -> [Failure]
    func rawLog(_ repo: String, jobId: String) async -> String?
    func checks(_ repo: String, sha: String) async -> [CICheck]?
    /// One page (100 runs, newest first) of the runs created from the UTC day of `since` to the UTC day of `until`.
    /// `more` is true when the page is full. nil on a client, or when the call fails.
    func history(_ repo: String, since: Date, until: Date?, page: Int) async -> (runs: [Run], more: Bool)?
    /// The jobs of all attempts of a run. nil on a client, or when the call fails.
    func allJobs(_ repo: String, runId: String) async -> [Job]?
}

extension CIDetailReading {
    func history(_ repo: String, since: Date, until: Date?, page: Int) async -> (runs: [Run], more: Bool)? { nil }
    func allJobs(_ repo: String, runId: String) async -> [Job]? { nil }
}

/// CI and pull request calls for repos named "owner/name". A failed list call sets lastFetchError.
struct RepoClient {
    /// Set on a client: the details of a run come from the home through `mirror.read`, never from a local login.
    static var home: ((_ what: String, _ args: [String: JSONValue]) async throws -> JSONValue)?

    let accounts: RepoAccounts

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

    private func ci(_ repo: String) throws -> any CIProvider {
        guard let c = accounts.ci(owner: repoOwner(repo)) else { throw ProviderError.unauthorized }
        return c
    }

    private func host(_ repo: String) throws -> any CodeHost {
        guard let h = accounts.codeHost(owner: repoOwner(repo)) else { throw ProviderError.unauthorized }
        return h
    }

    /// The code host of a repo, when it can delete branches.
    func branchHost(_ repo: String) -> (host: any BranchDeleting, ref: RepoRef)? {
        guard let h = (try? host(repo)) as? any BranchDeleting, h.capabilities.contains(.deleteBranch) else { return nil }
        return (h, Self.repoRef(h, repo))
    }

    /// The code host of a repo, when it can open and update change requests.
    func changeHost(_ repo: String) -> (host: any ChangeOpening, ref: RepoRef)? {
        guard let h = (try? host(repo)) as? any ChangeOpening, h.capabilities.contains(.openChange) else { return nil }
        return (h, Self.repoRef(h, repo))
    }

    /// The code host of a repo, when it can read the files of a change request.
    func changeFiles(_ repo: String) -> (host: any ChangeFilesReading, ref: RepoRef)? {
        guard let h = (try? host(repo)) as? any ChangeFilesReading, h.capabilities.contains(.changeFiles) else { return nil }
        return (h, Self.repoRef(h, repo))
    }

    static func repoRef(_ p: any Provider, _ path: String) -> RepoRef {
        (p as? any RepoAddressing)?.repoRef(path) ?? RepoRef(account: p.account, path: path, url: URL(string: "https://github.com/\(path)")!)
    }

    static func runRef(_ p: any Provider, _ path: String, id: String) -> RunRef {
        RunRef(account: p.account, repo: repoRef(p, path), id: id)
    }

    /// nil means the fetch failed, which a targeted refresh must not treat as "no runs".
    func runs(_ repo: String) async -> [Run]? {
        switch await Result(awaiting: { let c = try ci(repo); return try await c.runs(RunQuery(repo: Self.repoRef(c, repo), limit: RUNS_PER_REPO)) }) {
        case .success(let runs):
            lastFetchError = nil
            return runs
        case .failure(let e):
            log.warning("Runs of \(repo, privacy: .public) failed: \(e.message, privacy: .public)")
            lastFetchError = GitHubClient.hint(e)
            return nil
        }
    }

    func run(_ repo: String, id: String) async -> Run? {
        try? await Result(awaiting: { let c = try ci(repo); return try await c.run(Self.runRef(c, repo, id: id)) }).get()
    }

    func commitMessage(_ repo: String, sha: String) async -> String? {
        guard !sha.isEmpty else { return nil }
        if Self.home != nil {
            let text = await readHome("commitMessage", ["repo": .string(repo), "sha": .string(sha)], as: String.self)
            return text?.isEmpty == false ? text : nil
        }
        return try? await Result(awaiting: { let h = try host(repo); return try await h.commitMessage(Self.repoRef(h, repo), sha: sha) }).get()
    }

    func jobs(_ repo: String, runId: String) async -> [Job]? {
        if Self.home != nil { return await readHome("jobs", ["repo": .string(repo), "runId": .string(runId)], as: [Job].self) }
        return try? await Result(awaiting: { let c = try ci(repo); return try await c.jobs(Self.runRef(c, repo, id: runId)) }).get()
    }

    func history(_ repo: String, since: Date, until: Date?, page: Int) async -> (runs: [Run], more: Bool)? {
        // Only a provider that reads by date and gives all attempts (GitHub Actions) has a history.
        guard Self.home == nil, let c = try? ci(repo), c is any AllAttemptJobs else { return nil }
        let size = RunQuery.pageSize
        let q = RunQuery(repo: Self.repoRef(c, repo), limit: size, since: since, until: until, page: page)
        guard let runs = try? await c.runs(q) else { return nil }
        return (runs, runs.count >= size)
    }

    func allJobs(_ repo: String, runId: String) async -> [Job]? {
        guard Self.home == nil else { return nil }
        return try? await Result(awaiting: {
            let c = try ci(repo)
            guard let a = c as? any AllAttemptJobs else { return try await c.jobs(Self.runRef(c, repo, id: runId)) }
            return try await a.allJobs(Self.runRef(c, repo, id: runId))
        }).get()
    }

    func failures(_ repo: String, runId: String, jobs: [Job]) async -> [Failure] {
        if Self.home != nil {
            guard let list = try? JSONValue.encoded(jobs) else { return [] }
            return await readHome("failures", ["repo": .string(repo), "runId": .string(runId), "jobs": list], as: [Failure].self) ?? []
        }
        return (try? await Result(awaiting: {
            let c = try ci(repo)
            let r = Self.runRef(c, repo, id: runId)
            if let k = c as? any KnownJobFailures { return try await k.failures(r, jobs: jobs) }
            return try await c.failures(r)
        }).get()) ?? []
    }

    /// The end of the raw job log.
    func rawLog(_ repo: String, jobId: String) async -> String? {
        if Self.home != nil { return await readHome("jobLog", ["repo": .string(repo), "jobId": .string(jobId)], as: String.self) }
        return try? await Result(awaiting: {
            let c = try ci(repo)
            let j = JobRef(run: Self.runRef(c, repo, id: ""), id: jobId)
            if let raw = c as? any RawLogReading { return try await raw.rawLog(j) }
            guard let l = c as? any LogReading else { throw ProviderError.unsupported(.logs) }
            return try await l.log(j, lines: 400).joined(separator: "\n")
        }).get()
    }

    /// The status checks of a commit that are not runs of the CI provider. nil on a client, or when the call fails.
    func checks(_ repo: String, sha: String) async -> [CICheck]? {
        guard Self.home == nil, let h = (try? host(repo)) as? any CommitChecking, h.capabilities.contains(.commitChecks) else { return nil }
        return try? await h.checks(Self.repoRef(h, repo), sha: sha)
    }

    func pipelines(_ repo: String) async throws -> [Pipeline] {
        let c = try ci(repo)
        return try await c.pipelines(Self.repoRef(c, repo))
    }

    /// The display name of the CI provider of the repo, and its capabilities. nil on a client.
    func ciInfo(_ repo: String) -> (name: String, capabilities: Set<Capability>)? {
        guard Self.home == nil, let c = try? ci(repo) else { return nil }
        return (ENV.descriptor(c.account)?.displayName ?? c.account.provider.rawValue, c.capabilities)
    }

    /// nil on success, else the error text.
    func perform(_ a: RunAction, repo: String, id: String) async -> String? {
        if case .failure(let e) = await Result(awaiting: { let c = try ci(repo); try await c.perform(a, on: Self.runRef(c, repo, id: id)) }) {
            return GitHubClient.hint(e)
        }
        return nil
    }

    /// nil on success, else the error text.
    func rerunJob(repo: String, runId: String, jobId: String) async -> String? {
        let r = await Result(awaiting: {
            let c = try ci(repo)
            guard let jr = c as? any JobRerunning else { throw ProviderError.unsupported(.rerunJob) }
            try await jr.rerun(JobRef(run: Self.runRef(c, repo, id: runId), id: jobId))
        })
        if case .failure(let e) = r { return GitHubClient.hint(e) }
        return nil
    }

    func changes(_ repo: String) async -> [ChangeRequest] {
        switch await Result(awaiting: { let h = try host(repo); return try await h.changes(Self.repoRef(h, repo), ChangeFilter(limit: 20)) }) {
        case .success(let list):
            lastFetchError = nil
            return list
        case .failure(let e):
            log.warning("PRs of \(repo, privacy: .public) failed: \(e.message, privacy: .public)")
            lastFetchError = GitHubClient.hint(e)
            return []
        }
    }

    /// nil on success, else the error text. The PR tab shows lastFetchError in its error banner.
    @discardableResult
    func perform(_ action: ChangeAction, repo: String, number: Int) async -> String? {
        let r = await Result(awaiting: {
            let h = try host(repo)
            let url = Self.repoRef(h, repo).url.appendingPathComponent("pull/\(number)")
            try await h.perform(action, on: ChangeRef(repo: Self.repoRef(h, repo), number: number, url: url))
        })
        if case .failure(let e) = r {
            lastFetchError = GitHubClient.hint(e)
            log.warning("PR action \(action) for \(repo)#\(number) failed: \(e.message, privacy: .public)")
            return GitHubClient.hint(e)
        }
        return nil
    }

    /// The login of the token owner.
    func me(owner: String = "") async -> String? {
        switch await Result(awaiting: {
            guard let h = accounts.codeHost(owner: owner) else { throw ProviderError.unauthorized }
            return try await h.probe()
        }) {
        case .success(let me): return me.person.login
        case .failure(let e):
            lastFetchError = GitHubClient.hint(e)
            return nil
        }
    }
}

extension RepoClient: CIDetailReading {}

/// A variable so a test can give it fake accounts.
var REPO_CLIENT = RepoClient(accounts: ENV)

// ─── Run Detail Fetching ─────────────────────────────────────────────────────

// Lazily-fetched run detail data. Main-thread access only.
var commitMsgCache: [String: String] = [:]       // head sha → full commit message
var failureCache: [String: [Failure]] = [:]      // run id → failure summaries (stable once completed)
var jobsCache: [String: (updatedAt: String, jobs: [Job])] = [:]  // run id → jobs at that run update
var detailFetchInFlight = Set<String>()

// ─── GitHub rate limit ───────────────────────────────────────────────────────

extension RateLimit {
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
        Task {
            guard let rl = try? await GITHUB.rateLimit() else { return }
            DispatchQueue.main.async { self.latest = rl; self.onChange?() }
        }
    }
}
