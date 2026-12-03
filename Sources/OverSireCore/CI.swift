import Foundation

// ─── CI model ────────────────────────────────────────────────────────────────

// An ID that the vendor sends as a number or as a string.
private func flexibleID<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) throws -> String {
    if let n = try? c.decode(Int.self, forKey: key) { return String(n) }
    return try c.decode(String.self, forKey: key)
}

public struct Run: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let displayTitle: String
    public let status: String
    public let conclusion: String?
    public let headBranch: String
    public let headSha: String
    public let event: String
    public let url: String
    public let updatedAt: String
    public let createdAt: String
    public let startedAt: String?
    public let number: Int
    public let workflowName: String?
    public let actorLogin: String?
    public var attempt: Int? = nil
    /// The git tree of the head commit. Two runs on one tree run the same files.
    public var headTreeId: String? = nil
    /// The workflow file, for example `.github/workflows/release.yml`.
    public var workflowPath: String? = nil
    public var workflowId: String? = nil

    public init(id: String, name: String, displayTitle: String, status: String, conclusion: String?, headBranch: String,
                headSha: String, event: String, url: String, updatedAt: String, createdAt: String, startedAt: String?,
                number: Int, workflowName: String?, actorLogin: String?, attempt: Int? = nil, headTreeId: String? = nil,
                workflowPath: String? = nil, workflowId: String? = nil) {
        self.id = id
        self.name = name
        self.displayTitle = displayTitle
        self.status = status
        self.conclusion = conclusion
        self.headBranch = headBranch
        self.headSha = headSha
        self.event = event
        self.url = url
        self.updatedAt = updatedAt
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.number = number
        self.workflowName = workflowName
        self.actorLogin = actorLogin
        self.attempt = attempt
        self.headTreeId = headTreeId
        self.workflowPath = workflowPath
        self.workflowId = workflowId
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, displayTitle, status, conclusion, headBranch, headSha, event, url
        case updatedAt, createdAt, startedAt, number, workflowName, actorLogin, attempt
        case headTreeId, workflowPath, workflowId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try flexibleID(c, .id)
        name = try c.decode(String.self, forKey: .name)
        displayTitle = try c.decode(String.self, forKey: .displayTitle)
        status = try c.decode(String.self, forKey: .status)
        conclusion = try c.decodeIfPresent(String.self, forKey: .conclusion)
        headBranch = try c.decode(String.self, forKey: .headBranch)
        headSha = try c.decode(String.self, forKey: .headSha)
        event = try c.decode(String.self, forKey: .event)
        url = try c.decode(String.self, forKey: .url)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt)
        number = try c.decode(Int.self, forKey: .number)
        workflowName = try c.decodeIfPresent(String.self, forKey: .workflowName)
        actorLogin = try c.decodeIfPresent(String.self, forKey: .actorLogin)
        attempt = try c.decodeIfPresent(Int.self, forKey: .attempt)
        headTreeId = try c.decodeIfPresent(String.self, forKey: .headTreeId)
        workflowPath = try c.decodeIfPresent(String.self, forKey: .workflowPath)
        workflowId = try c.decodeIfPresent(String.self, forKey: .workflowId)
    }

    public var isFailure: Bool { status == "completed" && conclusion == "failure" }

    /// When the run started. A run with no valid `startedAt` uses `createdAt`.
    public var startDate: Date? { parseISO(startedAt) ?? parseISO(createdAt) }

    /// "waiting", "requested" and "pending" count as queued.
    public var phase: RunStatus { RunStatus(rawValue: status) ?? .queued }
    public var outcome: RunConclusion? { conclusion.flatMap(RunConclusion.init(rawValue:)) }

    // The mean duration of the completed runs of the same workflow in the last 3 days.
    public func estimatedTotal(history: [Run], now: Date = Date()) -> TimeInterval? {
        let wf = workflowName ?? name
        let cutoff = now.addingTimeInterval(-3 * 24 * 3600)
        let durs = history.compactMap { r -> TimeInterval? in
            guard (r.workflowName ?? r.name) == wf, r.status == "completed",
                  let s = r.startDate, s >= cutoff,
                  let e = parseISO(r.updatedAt) else { return nil }
            let d = e.timeIntervalSince(s)
            return d > 0 ? d : nil
        }
        guard !durs.isEmpty else { return nil }
        return durs.reduce(0, +) / Double(durs.count)
    }
}

extension Array where Element == Run {
    // Puts the workflows of one trigger (same commit, branch, event, actor) into one row.
    // A second run of a workflow already in a row starts a new row. This keeps repeat dispatches apart.
    public func grouped() -> [[Run]] {
        var groups: [[Run]] = []
        var indexByKey: [String: Int] = [:]
        for run in self {
            let key = "\(run.displayTitle)|\(run.headSha)|\(run.headBranch)|\(run.event)|\(run.actorLogin ?? "")"
            if let i = indexByKey[key], !groups[i].contains(where: { $0.workflowName == run.workflowName }) {
                groups[i].append(run)
            } else {
                indexByKey[key] = groups.count
                groups.append([run])
            }
        }
        return groups
    }
}

extension Run {
    /// A run that waits to start for longer than this is stuck.
    public static let stuckAfter: TimeInterval = 3600

    /// The run has not started: queued, pending, requested or waiting.
    public var waitsToStart: Bool { ["queued", "pending", "requested", "waiting"].contains(status) }

    /// The run waits to start for more than `stuckAfter`. A `waiting` run (deployment approval) is not counted.
    public func queuedTooLong(now: Date = Date()) -> Bool {
        guard waitsToStart, status != "waiting", let s = startDate else { return false }
        return now.timeIntervalSince(s) > Self.stuckAfter
    }

    /// True when this run is stuck among the runs of its repo.
    public func isStuck(among runs: [Run], now: Date = Date()) -> Bool {
        runs.stuck(now: now).covers(self)
    }
}

/// A run that does not start and will not start.
public struct StuckRun: Hashable, Sendable {
    public enum Reason: String, Hashable, Sendable { case queuedTooLong = "queued-too-long", superseded }
    public let run: Run
    public let reason: Reason
    /// The newest completed run of the same workflow and branch that was created after `run` and finished after `run.startDate`.
    public let newer: Run?
    /// When the wait started: `run.startDate`.
    public let since: Date
}

extension Array where Element == StuckRun {
    /// True when the list has this run attempt.
    public func covers(_ r: Run) -> Bool { contains { $0.run.id == r.id && $0.run.attempt == r.attempt } }
}

extension Array where Element == Run {
    /// The stuck runs of one repo, longest wait first.
    /// A run is stuck when it waits too long, or when a newer run of the same workflow and branch finished after the run was queued.
    public func stuck(now: Date = Date()) -> [StuckRun] {
        func workflow(_ r: Run) -> String { r.workflowName ?? r.name }
        let done = filter { $0.status == "completed" }
        var out: [StuckRun] = []
        for r in self where r.waitsToStart {
            guard let since = r.startDate else { continue }
            let created = parseISO(r.createdAt)
            let newer = done.filter { d in
                guard workflow(d) == workflow(r), d.headBranch == r.headBranch,
                      let end = parseISO(d.updatedAt), end > since else { return false }
                if let created, let dc = parseISO(d.createdAt) { return dc > created }
                return d.number > r.number
            }.max { (parseISO($0.updatedAt) ?? .distantPast) < (parseISO($1.updatedAt) ?? .distantPast) }
            if let newer {
                out.append(StuckRun(run: r, reason: .superseded, newer: newer, since: since))
            } else if r.queuedTooLong(now: now) {
                out.append(StuckRun(run: r, reason: .queuedTooLong, newer: nil, since: since))
            }
        }
        return out.sorted { $0.since < $1.since }
    }
}

public struct Step: Codable, Hashable, Sendable {
    public let name: String
    public let status: String?
    public let conclusion: String?
    public let startedAt: String?
    public let completedAt: String?

    public init(name: String, status: String?, conclusion: String?, startedAt: String?, completedAt: String?) {
        self.name = name
        self.status = status
        self.conclusion = conclusion
        self.startedAt = startedAt
        self.completedAt = completedAt
    }
}

public struct Job: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let status: String?
    public let conclusion: String?
    public let url: String?
    public let startedAt: String?
    public let completedAt: String?
    public let runnerName: String?
    public let steps: [Step]?
    /// The attempt of the run that the job belongs to.
    public var attempt: Int? = nil
    /// When the job entered the queue.
    public var createdAt: String? = nil
    public var labels: [String] = []

    public init(id: String, name: String, status: String?, conclusion: String?, url: String?, startedAt: String?,
                completedAt: String?, runnerName: String?, steps: [Step]?, attempt: Int? = nil, createdAt: String? = nil,
                labels: [String] = []) {
        self.id = id
        self.name = name
        self.status = status
        self.conclusion = conclusion
        self.url = url
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.runnerName = runnerName
        self.steps = steps
        self.attempt = attempt
        self.createdAt = createdAt
        self.labels = labels
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, status, conclusion, url, startedAt, completedAt, runnerName, steps, attempt, createdAt, labels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try flexibleID(c, .id)
        name = try c.decode(String.self, forKey: .name)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        conclusion = try c.decodeIfPresent(String.self, forKey: .conclusion)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt)
        completedAt = try c.decodeIfPresent(String.self, forKey: .completedAt)
        runnerName = try c.decodeIfPresent(String.self, forKey: .runnerName)
        steps = try c.decodeIfPresent([Step].self, forKey: .steps)
        attempt = try c.decodeIfPresent(Int.self, forKey: .attempt)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        labels = try c.decodeIfPresent([String].self, forKey: .labels) ?? []
    }

    /// Empty `labels` stay out, so the docs that exist keep their bytes and hashes.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(conclusion, forKey: .conclusion)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(startedAt, forKey: .startedAt)
        try c.encodeIfPresent(completedAt, forKey: .completedAt)
        try c.encodeIfPresent(runnerName, forKey: .runnerName)
        try c.encodeIfPresent(steps, forKey: .steps)
        try c.encodeIfPresent(attempt, forKey: .attempt)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        if !labels.isEmpty { try c.encode(labels, forKey: .labels) }
    }
}

/// Why a job failed: the failed step and the annotation messages.
public struct Failure: Codable, Hashable, Sendable {
    public let job: String
    public let step: String?
    public let messages: [String]

    public init(job: String, step: String?, messages: [String]) {
        self.job = job
        self.step = step
        self.messages = messages
    }
}

public struct RunQuery: Hashable, Sendable {
    public var repo: RepoRef?
    public var pipeline: String?
    public var branch: String?
    public var limit: Int
    /// The most runs of one page, for a query with `since`.
    public static let pageSize = 100
    /// Only runs created on or after this UTC day. With `since`, `page` picks the page (from 1).
    public var since: Date? = nil
    /// With `since`: only runs created on or before this UTC day.
    public var until: Date? = nil
    public var page: Int = 1

    public init(repo: RepoRef? = nil, pipeline: String? = nil, branch: String? = nil, limit: Int = 30, since: Date? = nil,
                until: Date? = nil, page: Int = 1) {
        self.repo = repo
        self.pipeline = pipeline
        self.branch = branch
        self.limit = limit
        self.since = since
        self.until = until
        self.page = page
    }
}

public enum RunAction: String, Codable, Sendable, CaseIterable {
    case rerun, rerunFailed, cancel
}

/// Run.status holds the raw value. Other vendors map their states to these values.
public enum RunStatus: String, Codable, Sendable, CaseIterable {
    case queued, running = "in_progress", completed
}

public enum RunConclusion: String, Codable, Sendable, CaseIterable {
    case success, failure, cancelled, skipped, neutral, stale
    case timedOut = "timed_out", actionRequired = "action_required", startupFailure = "startup_failure"
}

/// A workflow or a pipeline definition.
public struct Pipeline: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String

    public init(id: String, name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }
}

public protocol CIProvider: Provider {
    func pipelines(_ r: RepoRef) async throws -> [Pipeline]
    /// Newest first.
    func runs(_ q: RunQuery) async throws -> [Run]
    func run(_ r: RunRef) async throws -> Run
    func jobs(_ r: RunRef) async throws -> [Job]
    func failures(_ r: RunRef) async throws -> [Failure]
    func perform(_ a: RunAction, on r: RunRef) async throws
}

/// Re-runs one job of a run. On the wire: RunAction `rerun` on a `job` subject.
public protocol JobRerunning: CIProvider {
    func rerun(_ j: JobRef) async throws
}

/// Starts a pipeline by hand (GitHub `workflow_dispatch`, GitLab "run pipeline").
public protocol Dispatching: CIProvider {
    /// `pipeline` is a `Pipeline.id` or its file name. Gives nil when the vendor gives no run id.
    /// Errors: `.notFound` (no pipeline, or no manual trigger), `.vendor` (a bad input), `.forbidden`, `.rateLimited`.
    func dispatch(_ repo: RepoRef, pipeline: String, ref: String, inputs: [String: String]) async throws -> RunRef?
}

/// A deployment gate that holds a run (GitHub environment protection rule, GitLab manual job).
public struct Gate: Codable, Hashable, Sendable {
    /// GitHub: the environment id.
    public var id: String
    /// The environment name.
    public var name: String
    /// True when the signed-in user is a reviewer.
    public var canApprove: Bool
    public var url: String?

    public init(id: String, name: String, canApprove: Bool, url: String? = nil) {
        self.id = id
        self.name = name
        self.canApprove = canApprove
        self.url = url
    }
}

public protocol GateApproving: CIProvider {
    /// The gates that wait for a review. Empty when no gate waits. Errors: `.notFound` (no run).
    func gates(_ run: RunRef) async throws -> [Gate]
    /// Approves the given gate ids. Errors: `.forbidden` (not a reviewer), `.vendor` (the gate does not wait now).
    func approve(_ run: RunRef, gates: [String], comment: String) async throws
}

/// What a CI adapter polls for one watch. `sha` wins over `branch`.
public struct CIInterest: Hashable, Sendable {
    public var repo: String
    public var sha: String?
    public var branch: String?

    public init(repo: String, sha: String? = nil, branch: String? = nil) {
        self.repo = repo
        self.sha = sha
        self.branch = branch
    }
}

/// One conditional poll of the runs of one commit. The page has the budget from the rate headers.
/// Errors: `ProviderError.rateLimited`, `ProviderError.notFound` (the repo is gone) and transport errors.
public protocol CommitPolling: CIProvider {
    func pollCommit(_ i: CIInterest, since: Cursor?) async throws -> EventPage
}

/// The jobs of all attempts of a run, each with `attempt`. `jobs` gives only the newest attempt.
public protocol AllAttemptJobs: CIProvider {
    func allJobs(_ r: RunRef) async throws -> [Job]
}

public protocol LogReading: CIProvider {
    /// The last lines of the job log, without time stamps and group markers.
    func log(_ j: JobRef, lines: Int) async throws -> [String]
}
