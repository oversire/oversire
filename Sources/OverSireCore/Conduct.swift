import Foundation

// ─── Conductor runs ─────────────────────────────────────────────────────────
// The JSON form is in Contract/schema/conduct.json. A run is one scope of work on one integration
// branch: an epic or a parent item, with one worker for each leaf ticket. A conductor session drives it.
// The home daemon keeps the record (OVERSIRE-1152).

/// The id of a run: `r-` and the short id of the epic, or the key of the parent in lower case.
public struct ConductRunID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }
}

/// What a run covers. Open set: a reader keeps a value that it does not know.
public struct ConductScopeKind: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// The leaf tickets of an epic.
    public static let epic: ConductScopeKind = "epic"
    /// The children of a parent item.
    public static let parent: ConductScopeKind = "parent"
}

/// What a worker is. Open set.
public struct ConductWorkerKind: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// A native subagent of the conductor.
    public static let subagent: ConductWorkerKind = "subagent"
    /// An `oversire worker` session, for another harness, account or machine.
    public static let session: ConductWorkerKind = "session"
}

/// Gate 2, after a merge into the run branch. Open set.
public struct ConductMergeGate: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// Only when the merge touches files that merged tickets touch.
    public static let touched: ConductMergeGate = "touched"
    public static let each: ConductMergeGate = "each"
    public static let off: ConductMergeGate = "off"
}

/// What gate 3 does after the full suites. Open set.
public struct ConductFinishMode: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// A local merge of the run branch to main.
    public static let merge: ConductFinishMode = "merge"
    /// The run waits for the user.
    public static let stop: ConductFinishMode = "stop"
}

/// The state of a run. Open set: an old app decodes a new state of a newer daemon.
public struct ConductState: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// Starts go, when a slot and the pace allow.
    public static let running: ConductState = "running"
    /// No new start. Running workers go on.
    public static let paused: ConductState = "paused"
    /// Gate 3 runs.
    public static let finishing: ConductState = "finishing"
    /// The run needs the user.
    public static let waiting: ConductState = "waiting"
    /// Merged to main.
    public static let done: ConductState = "done"
    /// A person or the conductor ended the run.
    public static let stopped: ConductState = "stopped"

    /// The run can still go on.
    public var isOpen: Bool { [.running, .paused, .finishing, .waiting].contains(self) }
}

/// The state of a worker. Open set.
public struct ConductWorkerState: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let open: ConductWorkerState = "open"
    public static let starting: ConductWorkerState = "starting"
    public static let working: ConductWorkerState = "working"
    /// It waits for the pace, until `until`.
    public static let parked: ConductWorkerState = "parked"
    public static let reported: ConductWorkerState = "reported"
    public static let blocked: ConductWorkerState = "blocked"
    public static let merged: ConductWorkerState = "merged"
    public static let skipped: ConductWorkerState = "skipped"

    /// The worker holds a slot of the run.
    public var holdsSlot: Bool { [.starting, .working, .parked].contains(self) }
}

/// The epic or the parent item of a run.
public struct ConductScope: Codable, Hashable, Sendable {
    private enum CodingKeys: String, CodingKey { case kind, project, epic, shortID = "shortId", key, item, title }

    public var kind: ConductScopeKind
    public var project: String
    /// The id of the epic in its tracker. Only with the kind `epic`.
    public var epic: String?
    /// The short id of the epic, for example `4a44bd`. Only with the kind `epic`.
    public var shortID: String?
    /// The key of the parent, or of an epic on a tracker that has epic keys.
    public var key: String?
    /// The item of the event rows: the event key of the epic, or the key of the parent.
    public var item: String
    public var title: String

    public init(kind: ConductScopeKind, project: String, item: String, title: String, epic: String? = nil, shortID: String? = nil, key: String? = nil) {
        self.kind = kind
        self.project = project
        self.item = item
        self.title = title
        self.epic = epic
        self.shortID = shortID
        self.key = key
    }
}

/// The gate settings of a run. Gate 1 is the localized tests of the spec; each worker runs it.
public struct ConductGates: Codable, Hashable, Sendable {
    public var merge: ConductMergeGate
    public var finish: ConductFinishMode
    /// The extra commands of gate 3, as `<repo>:<command line>`.
    public var extra: [String]?

    public init(merge: ConductMergeGate, finish: ConductFinishMode, extra: [String]? = nil) {
        self.merge = merge
        self.finish = finish
        self.extra = extra
    }
}

/// The session that drives the run.
public struct ConductConductor: Codable, Hashable, Sendable {
    public var session: String?
    public var harness: String?
    public var model: String?
    /// The defined account id, `<harness>:<id>`.
    public var account: String?

    public init(session: String? = nil, harness: String? = nil, model: String? = nil, account: String? = nil) {
        self.session = session
        self.harness = harness
        self.model = model
        self.account = account
    }
}

/// One test command of a report.
public struct ConductTest: Codable, Hashable, Sendable {
    public var cmd: String
    public var passed: Int
    public var failed: Int

    public init(cmd: String, passed: Int, failed: Int) {
        self.cmd = cmd
        self.passed = passed
        self.failed = failed
    }
}

/// A file of the work that the spec named differently.
public struct ConductDiffer: Codable, Hashable, Sendable {
    public var file: String
    public var why: String

    public init(file: String, why: String) {
        self.file = file
        self.why = why
    }
}

/// The JSON report of a worker.
public struct ConductReport: Codable, Hashable, Sendable {
    /// `done` or `blocked`.
    public var verdict: String
    public var note: String?
    /// Repo to the head commit of the worker branch.
    public var commits: [String: String]?
    public var tests: [ConductTest]?
    public var differs: [ConductDiffer]?
    /// The count of the UI shots.
    public var shots: Int
    /// What is open at the end, for example a manual check.
    public var open: [String]?

    public init(verdict: String, note: String? = nil, commits: [String: String]? = nil, tests: [ConductTest]? = nil,
                differs: [ConductDiffer]? = nil, shots: Int = 0, open: [String]? = nil) {
        self.verdict = verdict
        self.note = note
        self.commits = commits
        self.tests = tests
        self.differs = differs
        self.shots = shots
        self.open = open
    }
}

/// One command of a gate 2 or gate 3 run.
public struct ConductGateRun: Codable, Hashable, Sendable {
    public var repo: String
    public var dir: String
    public var cmd: [String]?
    /// The id of the Verify run.
    public var verify: String?
    /// `passed`, `failed` or `cached`.
    public var state: String
    public var passed: Int
    public var failed: Int

    public init(repo: String, dir: String, state: String, passed: Int, failed: Int, cmd: [String]? = nil, verify: String? = nil) {
        self.repo = repo
        self.dir = dir
        self.state = state
        self.passed = passed
        self.failed = failed
        self.cmd = cmd
        self.verify = verify
    }
}

/// The result of gate 2 or gate 3 on the run branch.
public struct ConductGate: Codable, Hashable, Sendable {
    /// 2 or 3.
    public var gate: Int
    /// `passed`, `failed` or `skipped`.
    public var state: String
    public var runs: [ConductGateRun]?
    /// Repo to the tree sha that the gate ran on.
    public var trees: [String: String]?
    public var at: Date

    public init(gate: Int, state: String, at: Date, runs: [ConductGateRun]? = nil, trees: [String: String]? = nil) {
        self.gate = gate
        self.state = state
        self.at = at
        self.runs = runs
        self.trees = trees
    }
}

/// The merge of a worker branch into the run branch.
public struct ConductMerge: Codable, Hashable, Sendable {
    /// `merged`, `conflict` or `gateFailed`.
    public var state: String
    /// Repo to the merge commit.
    public var commits: [String: String]?
    /// The files in conflict.
    public var conflicts: [String]?
    /// Gate 2 after the merge, when it ran.
    public var gate: ConductGate?
    public var at: Date

    public init(state: String, at: Date, commits: [String: String]? = nil, conflicts: [String]? = nil, gate: ConductGate? = nil) {
        self.state = state
        self.at = at
        self.commits = commits
        self.conflicts = conflicts
        self.gate = gate
    }
}

/// The end of a run: gate 3, then the merge to main or a stop.
public struct ConductFinish: Codable, Hashable, Sendable {
    /// Gate 3. Nil when it did not run.
    public var gate: ConductGate?
    /// Repo to the merge commit on main.
    public var main: [String: String]?
    /// True when the run stopped before the merge to main.
    public var stopped: Bool?
    public var note: String?
    public var at: Date

    public init(at: Date, gate: ConductGate? = nil, main: [String: String]? = nil, stopped: Bool? = nil, note: String? = nil) {
        self.at = at
        self.gate = gate
        self.main = main
        self.stopped = stopped
        self.note = note
    }
}

/// One leaf ticket of a run. A worker runs only on a leaf ticket.
public struct ConductWorker: Codable, Hashable, Sendable, Identifiable {
    public var id: String { key }
    public var key: String
    public var title: String
    /// The key of the parent item in the tracker.
    public var parent: String?
    /// The keys of the run that the ticket waits for.
    public var blockers: [String]?
    /// The open blockers of the ticket outside the run.
    public var external: [String]?
    public var repos: [String]?
    public var kind: ConductWorkerKind
    public var state: ConductWorkerState
    /// The worker group, `<root>/.wt/<key in lower case>`.
    public var group: String?
    /// The branch of the worker: the key in lower case.
    public var branch: String?
    /// The session id of a session worker, in its harness.
    public var session: String?
    /// The id of the subagent in the harness of the conductor.
    public var subagent: String?
    public var harness: String?
    public var model: String?
    /// The defined account id, `<harness>:<id>`.
    public var account: String?
    /// The wake time of a parked worker.
    public var until: Date?
    public var note: String?
    public var report: ConductReport?
    public var merge: ConductMerge?
    public var tokens: TokenCounts?
    public var started: Date?
    public var reported: Date?
    public var merged: Date?

    public init(key: String, title: String, kind: ConductWorkerKind, state: ConductWorkerState, parent: String? = nil, blockers: [String]? = nil,
                external: [String]? = nil, repos: [String]? = nil, group: String? = nil, branch: String? = nil, session: String? = nil,
                subagent: String? = nil, harness: String? = nil, model: String? = nil, account: String? = nil, until: Date? = nil,
                note: String? = nil, report: ConductReport? = nil, merge: ConductMerge? = nil, tokens: TokenCounts? = nil,
                started: Date? = nil, reported: Date? = nil, merged: Date? = nil) {
        self.key = key
        self.title = title
        self.kind = kind
        self.state = state
        self.parent = parent
        self.blockers = blockers
        self.external = external
        self.repos = repos
        self.group = group
        self.branch = branch
        self.session = session
        self.subagent = subagent
        self.harness = harness
        self.model = model
        self.account = account
        self.until = until
        self.note = note
        self.report = report
        self.merge = merge
        self.tokens = tokens
        self.started = started
        self.reported = reported
        self.merged = merged
    }
}

/// One line of the log of a run. The log keeps the newest 500 lines.
public struct ConductLogLine: Codable, Hashable, Sendable {
    public var at: Date
    /// The event kind of the line. Nil for a line with no row.
    public var kind: String?
    /// The ticket of the line, when it is about one ticket.
    public var key: String?
    public var text: String
    public var actorType: ActorType
    /// The name of the agent. Nil for a person.
    public var actor: String?

    public init(at: Date, text: String, actorType: ActorType, kind: String? = nil, key: String? = nil, actor: String? = nil) {
        self.at = at
        self.text = text
        self.actorType = actorType
        self.kind = kind
        self.key = key
        self.actor = actor
    }
}

/// The record of a run: the answer of the `/v1/runs` routes and the run of a `conductRun` frame.
/// A list or a map is optional: an answer with `null` or without the key still decodes.
public struct ConductRun: Codable, Hashable, Sendable, Identifiable {
    public var id: ConductRunID
    public var scope: ConductScope
    /// The machine of the conductor. Git runs there.
    public var machine: MachineName
    /// The workspace root. The run worktree is `<root>/.wt/<branch>/<repo>`.
    public var root: String
    public var repos: [String]?
    public var branch: String
    public var worktree: String
    /// Repo to the commit of main at the fork.
    public var base: [String: String]?
    /// `$RUN` in the prompts: the folder of the run files on the machine of the conductor.
    public var files: String
    public var slots: Int
    public var workers: ConductWorkerKind
    /// The OverSire agent name of a session worker.
    public var agent: String?
    /// The defined account id of the workers, `<harness>:<id>`.
    public var agentAccount: String?
    public var gates: ConductGates
    public var conductor: ConductConductor
    public var state: ConductState
    /// Why the run is paused, waiting or stopped.
    public var reason: String?
    /// The leaf tickets of the run, in the order of the plan.
    public var tickets: [ConductWorker]?
    /// The end of the run, when gate 3 ran.
    public var finish: ConductFinish?
    /// The log of the run, oldest first.
    public var log: [ConductLogLine]?
    /// The tokens of the run: the conductor and all its workers.
    public var tokens: TokenCounts?
    public var started: Date
    public var updated: Date
    public var ended: Date?

    public init(id: ConductRunID, scope: ConductScope, machine: MachineName, root: String, branch: String, worktree: String, files: String,
                slots: Int, workers: ConductWorkerKind, gates: ConductGates, conductor: ConductConductor, state: ConductState,
                started: Date, updated: Date, repos: [String]? = nil, base: [String: String]? = nil, agent: String? = nil,
                agentAccount: String? = nil, reason: String? = nil, tickets: [ConductWorker]? = nil, finish: ConductFinish? = nil,
                log: [ConductLogLine]? = nil, tokens: TokenCounts? = nil, ended: Date? = nil) {
        self.id = id
        self.scope = scope
        self.machine = machine
        self.root = root
        self.branch = branch
        self.worktree = worktree
        self.files = files
        self.slots = slots
        self.workers = workers
        self.gates = gates
        self.conductor = conductor
        self.state = state
        self.started = started
        self.updated = updated
        self.repos = repos
        self.base = base
        self.agent = agent
        self.agentAccount = agentAccount
        self.reason = reason
        self.tickets = tickets
        self.finish = finish
        self.log = log
        self.tokens = tokens
        self.ended = ended
    }
}
