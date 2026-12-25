import Foundation

// The Verify broker and ledger types. Contract: verify-run.json. Times are ISO 8601 text.

public enum VerifyRunState: String, Codable, Hashable, Sendable, CaseIterable {
    case queued, running, passed, failed, cancelled, timedOut, error

    /// True when the run has ended. Only `passed` can answer a later request from the cache.
    public var isDone: Bool { self != .queued && self != .running }
}

/// How one request got its result.
public enum VerifyAnswer: String, Codable, Hashable, Sendable, CaseIterable { case ran, shared, cached }

public enum VerifyPushCheck: String, Codable, Hashable, Sendable, CaseIterable { case warn, block, off }

/// Which runs go to other machines.
public enum VerifyPlace: String, Codable, Hashable, Sendable, CaseIterable { case heavy, all, none }

public struct VerifyToolchain: Codable, Hashable, Sendable {
    public var name: String
    public var version: String
    /// `mise`, `go.mod`, `go.work` or `.xcode-version` when a file of the repo pins the version.
    public var source: String?

    public init(name: String, version: String, source: String? = nil) {
        self.name = name
        self.version = version
        self.source = source
    }
}

/// One run of a test command on a machine. `command` is on home and loopback answers only.
public struct VerifyRun: Codable, Hashable, Sendable, Identifiable {
    public struct Answers: Codable, Hashable, Sendable {
        public var ran: Int
        public var shared: Int
        public var cached: Int

        public init(ran: Int, shared: Int, cached: Int) {
            self.ran = ran
            self.shared = shared
            self.cached = cached
        }
    }

    public var id: String
    public var key: String
    public var repo: String
    /// The folder of the command on the machine that runs it.
    public var dir: String?
    /// The folder of the command from the repo root. Absent for the root.
    public var path: String?
    public var command: String?
    /// The first words that name the tool, for example `go test`.
    public var tool: String
    public var tree: String?
    public var head: String?
    public var clean: Bool?
    public var full: Bool
    public var machine: String
    public var requester: String
    public var session: String?
    public var item: String?
    public var state: VerifyRunState
    public var queuedAt: Date
    public var startedAt: Date?
    public var endedAt: Date?
    public var durationMs: Int?
    public var exit: Int?
    public var failedTests: [String]?
    public var waiters: Int?
    public var answers: Answers?
    public var toolchains: [VerifyToolchain]?
    public var reason: String?
    /// The tests that a test map selected.
    public var selection: VerifySelection?
    /// Set by the machine that gave a placed run back to its requester: prepare, toolchain, deps, tool or exit.
    public var envFault: String?
    /// Only while the run is running: no output and no CPU time for a time.
    public var stall: VerifyStall?
    /// The parts of the run. Lists and frames do not have them.
    public var spans: [VerifySpan]?
    /// The median of the last passes of the same command.
    public var usualMs: Int?
    /// The folder of the request, when another machine ran it.
    public var fromDir: String?

    public init(id: String, key: String, repo: String, dir: String? = nil, path: String? = nil, command: String? = nil, tool: String,
                tree: String? = nil, head: String? = nil, clean: Bool? = nil, full: Bool, machine: String, requester: String,
                session: String? = nil, item: String? = nil, state: VerifyRunState, queuedAt: Date, startedAt: Date? = nil,
                endedAt: Date? = nil, durationMs: Int? = nil, exit: Int? = nil, failedTests: [String]? = nil,
                waiters: Int? = nil, answers: Answers? = nil, toolchains: [VerifyToolchain]? = nil, reason: String? = nil,
                selection: VerifySelection? = nil, envFault: String? = nil, stall: VerifyStall? = nil,
                spans: [VerifySpan]? = nil, usualMs: Int? = nil, fromDir: String? = nil) {
        self.id = id
        self.key = key
        self.repo = repo
        self.dir = dir
        self.path = path
        self.command = command
        self.tool = tool
        self.tree = tree
        self.head = head
        self.clean = clean
        self.full = full
        self.machine = machine
        self.requester = requester
        self.session = session
        self.item = item
        self.state = state
        self.queuedAt = queuedAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationMs = durationMs
        self.exit = exit
        self.failedTests = failedTests
        self.waiters = waiters
        self.answers = answers
        self.toolchains = toolchains
        self.reason = reason
        self.selection = selection
        self.envFault = envFault
        self.stall = stall
        self.spans = spans
        self.usualMs = usualMs
        self.fromDir = fromDir
    }

    /// The run is running and has a stall mark. A reader ignores the mark for another state.
    public var isStalled: Bool { state == .running && stall != nil }
}

/// A running run with no output and no CPU time for a time. The machine that runs the command sets it.
public struct VerifyStall: Codable, Hashable, Sendable {
    /// The last output or CPU time of the command.
    public var since: Date
    public var hint: String
    /// macOS only: the screen of that machine was locked at the last check.
    public var screenLocked: Bool?

    public init(since: Date, hint: String, screenLocked: Bool? = nil) {
        self.since = since
        self.hint = hint
        self.screenLocked = screenLocked
    }
}

/// The tests that a test map selected for a request.
public struct VerifySelection: Codable, Hashable, Sendable {
    /// off: no selection. cached: all units passed before. some, all: the units that run. full: --full or --fresh.
    public enum Mode: String, Codable, Hashable, Sendable { case off, cached, some, all, full }

    public var mode: Mode
    public var reason: String?
    public var suite: String?
    public var revision: Int?
    public var argv: [String]?
    public var runKey: String?
    public var units: [UnitState]?
    public var unmapped: Int?

    public init(mode: Mode, reason: String? = nil, suite: String? = nil, revision: Int? = nil, argv: [String]? = nil,
                runKey: String? = nil, units: [UnitState]? = nil, unmapped: Int? = nil) {
        self.mode = mode
        self.reason = reason
        self.suite = suite
        self.revision = revision
        self.argv = argv
        self.runKey = runKey
        self.units = units
        self.unmapped = unmapped
    }
}

/// One test unit of a selection.
public struct UnitState: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable { case run, cached, passed, failed, suspect }

    public var name: String
    public var key: String
    public var state: State
    public var passAt: Date?
    public var passMachine: String?

    public init(name: String, key: String, state: State, passAt: Date? = nil, passMachine: String? = nil) {
        self.name = name
        self.key = key
        self.state = state
        self.passAt = passAt
        self.passMachine = passMachine
    }
}

/// The body of POST /v1/verify. `env` is for loopback only and is never stored.
public struct VerifyRequest: Codable, Hashable, Sendable {
    public var argv: [String]
    /// An absolute path on the machine of the CLI.
    public var dir: String
    public var env: [String: String]?
    public var full: Bool?
    public var fresh: Bool?
    public var session: String?
    public var harness: String?
    /// The ticket of the session that asks, from the ticket ledger.
    public var item: String?

    public init(argv: [String], dir: String, env: [String: String]? = nil, full: Bool? = nil, fresh: Bool? = nil,
                session: String? = nil, harness: String? = nil, item: String? = nil) {
        self.argv = argv
        self.dir = dir
        self.env = env
        self.full = full
        self.fresh = fresh
        self.session = session
        self.harness = harness
        self.item = item
    }
}

public struct VerifyRunAnswer: Codable, Hashable, Sendable {
    public var run: VerifyRun
    public var answer: VerifyAnswer
    /// The id of this request in the waiter list.
    public var waiter: String

    public init(run: VerifyRun, answer: VerifyAnswer, waiter: String) {
        self.run = run
        self.answer = answer
        self.waiter = waiter
    }
}

public struct VerifyRunsPage: Codable, Hashable, Sendable {
    public var runs: [VerifyRun]
    public var next: String?

    public init(runs: [VerifyRun], next: String? = nil) {
        self.runs = runs
        self.next = next
    }
}

/// The log of a run from a byte offset.
public struct VerifyLog: Codable, Hashable, Sendable {
    public var run: String
    public var data: String
    public var next: Int
    public var done: Bool
    public var spans: [VerifySpan]?

    public init(run: String, data: String, next: Int, done: Bool, spans: [VerifySpan]? = nil) {
        self.run = run
        self.data = data
        self.next = next
        self.done = done
        self.spans = spans
    }
}

/// One part of a run that its output names: a package, a file or a suite.
public struct VerifySpan: Codable, Hashable, Sendable {
    public var name: String
    /// running, passed, cached, failed or skipped.
    public var state: String
    public var startedAt: Date?
    public var durationMs: Int?

    public init(name: String, state: String, startedAt: Date? = nil, durationMs: Int? = nil) {
        self.name = name
        self.state = state
        self.startedAt = startedAt
        self.durationMs = durationMs
    }
}

public struct VerifyLoad: Codable, Hashable, Sendable {
    public var machine: String
    public var slots: Int
    public var running: Int
    public var queued: Int
    public var takeRemote: Bool
    public var toolchains: [VerifyToolchain]?
    /// owner/name of the repos that have a slot checkout.
    public var warm: [String]?
    /// The managers that can install a pinned toolchain here: mise, go.
    public var installs: [String]?

    public init(machine: String, slots: Int, running: Int, queued: Int, takeRemote: Bool,
                toolchains: [VerifyToolchain]? = nil, warm: [String]? = nil, installs: [String]? = nil) {
        self.machine = machine
        self.slots = slots
        self.running = running
        self.queued = queued
        self.takeRemote = takeRemote
        self.toolchains = toolchains
        self.warm = warm
        self.installs = installs
    }
}

/// The Verify settings of one machine.
public struct VerifyMachineSettings: Codable, Hashable, Sendable {
    public var slots: Int
    public var takeRemote: Bool

    public init(slots: Int, takeRemote: Bool) {
        self.slots = slots
        self.takeRemote = takeRemote
    }
}

/// The Verify placement of the group. Home keeps it. An empty `order` keeps the old sort.
public struct VerifyPlacement: Codable, Hashable, Sendable {
    public var order: [String]
    public var place: VerifyPlace
    public var updatedAt: Date?
    /// The machine of the change.
    public var updatedBy: String?

    public init(order: [String] = [], place: VerifyPlace = .heavy, updatedAt: Date? = nil, updatedBy: String? = nil) {
        self.order = order
        self.place = place
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
    }
}

/// A frame of GET /v1/connect: the placement changed.
public struct VerifyPlacementFrame: Codable, Hashable, Sendable {
    public var type: String
    public var placement: VerifyPlacement

    public init(type: String = "verifyPlacement", placement: VerifyPlacement) {
        self.type = type
        self.placement = placement
    }
}

/// The request of a machine to the home ledger.
public struct VerifyClaim: Codable, Hashable, Sendable {
    public var key: String
    public var repo: String
    public var machine: String
    public var tree: String?
    public var full: Bool?
    public var fresh: Bool?

    public init(key: String, repo: String, machine: String, tree: String? = nil, full: Bool? = nil, fresh: Bool? = nil) {
        self.key = key
        self.repo = repo
        self.machine = machine
        self.tree = tree
        self.full = full
        self.fresh = fresh
    }
}

public struct VerifyClaimAnswer: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable { case cached, running, claimed }

    public var state: State
    public var run: VerifyRun?
    /// Set only for `claimed`. An old home sends none.
    public var placement: VerifyPlacement?

    public init(state: State, run: VerifyRun? = nil, placement: VerifyPlacement? = nil) {
        self.state = state
        self.run = run
        self.placement = placement
    }
}

/// A requester sends it to the machine that runs the test.
public struct VerifyRemote: Codable, Hashable, Sendable {
    /// The claimed record.
    public var run: VerifyRun
    public var argv: [String]
    /// Only the listed names.
    public var env: [String: String]?
    /// The commit on the hidden ref.
    public var head: String
    /// An upload of uncommitted files follows.
    public var files: Bool?
    /// The folder of the main repo in the slot. Only for a run with linked repos.
    public var path: String?
    /// The linked repos. Link n (from 1) has its commit on `refs/oversire/verify/<key>-<n>`.
    public var links: [VerifyRemoteLink]?
    /// The default branch of the repo. The target sets `refs/heads/<base>` and `refs/remotes/origin/<base>` of the mirror to `baseHead`. With `baseHead`, or none of the two.
    public var base: String?
    /// The tip of the default branch, on `refs/oversire/verify/<key>-base`.
    public var baseHead: String?
    /// The prepare command of the repo. The target runs it in the main checkout after the installs of the lockfiles.
    public var prepare: String?
    /// The request is fresh: the target runs the prepare command again.
    public var fresh: Bool?

    public init(
        run: VerifyRun, argv: [String], env: [String: String]? = nil, head: String, files: Bool? = nil,
        path: String? = nil, links: [VerifyRemoteLink]? = nil, base: String? = nil, baseHead: String? = nil,
        prepare: String? = nil, fresh: Bool? = nil
    ) {
        self.run = run
        self.argv = argv
        self.env = env
        self.head = head
        self.files = files
        self.path = path
        self.links = links
        self.base = base
        self.baseHead = baseHead
        self.prepare = prepare
        self.fresh = fresh
    }
}

/// A linked repo of a run on another machine.
public struct VerifyRemoteLink: Codable, Hashable, Sendable {
    /// owner/name from origin.
    public var repo: String
    /// The folder of the linked repo in the slot.
    public var path: String
    /// The commit on the hidden ref of the link.
    public var head: String
    /// An upload of uncommitted files of the link follows.
    public var files: Bool?
    /// The default branch of the linked repo. With `baseHead`, or none of the two.
    public var base: String?
    /// The tip of the default branch of the link, on `refs/oversire/verify/<key>-<n>-base`.
    public var baseHead: String?

    public init(
        repo: String, path: String, head: String, files: Bool? = nil, base: String? = nil, baseHead: String? = nil
    ) {
        self.repo = repo
        self.path = path
        self.head = head
        self.files = files
        self.base = base
        self.baseHead = baseHead
    }
}

/// A CI job that the local commands cover. The job `*` with a workflow is all jobs of the workflow.
public struct VerifyJobCover: Codable, Hashable, Sendable {
    public var workflow: String?
    public var job: String
    /// Each entry is `[<path>:]<command line>`. An empty list: one full pass of the repo on the tree covers the job.
    public var commands: [String]

    public init(workflow: String? = nil, job: String, commands: [String]) {
        self.workflow = workflow
        self.job = job
        self.commands = commands
    }
}

/// The Verify settings of one repo. A repo with no record has the push check `warn`.
public struct VerifyRepoSettings: Codable, Hashable, Sendable {
    public var repo: String
    public var pushCheck: VerifyPushCheck
    public var jobs: [VerifyJobCover]
    /// The names of env vars in the key.
    public var env: [String]?
    /// owner/name of linked repos.
    public var links: [String]?
    public var runOn: String?
    /// A shell command that a member runs in the main checkout after the lockfiles install.
    public var prepare: String?
    /// Tool pins as `tool@version` with an exact version. The machine of the run installs each one with mise.
    public var pins: [String]?
    /// Test scripts of the repo, as paths from the repo root. The Verify gate refuses them like a test command.
    public var wrappers: [String]?
    /// The systems on which a pass counts for all of them.
    public var os: [String]?
    public var updatedAt: Date?

    public init(repo: String, pushCheck: VerifyPushCheck, jobs: [VerifyJobCover], env: [String]? = nil,
                links: [String]? = nil, runOn: String? = nil, prepare: String? = nil, pins: [String]? = nil,
                wrappers: [String]? = nil, os: [String]? = nil,
                updatedAt: Date? = nil) {
        self.repo = repo
        self.pushCheck = pushCheck
        self.jobs = jobs
        self.env = env
        self.links = links
        self.runOn = runOn
        self.prepare = prepare
        self.pins = pins
        self.wrappers = wrappers
        self.os = os
        self.updatedAt = updatedAt
    }
}

/// The answer to the pre-push hook.
public struct VerifyPushCheckAnswer: Codable, Hashable, Sendable {
    public var mode: VerifyPushCheck
    public var covered: Bool
    /// The jobs with no pass.
    public var missing: [String]?
    /// The passes that cover.
    public var runs: [String]?

    public init(mode: VerifyPushCheck, covered: Bool, missing: [String]? = nil, runs: [String]? = nil) {
        self.mode = mode
        self.covered = covered
        self.missing = missing
        self.runs = runs
    }
}

/// A record of a posted commit status.
public struct VerifyStatus: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable { case success }

    public var repo: String
    public var sha: String
    public var tree: String?
    public var job: String
    public var state: State
    /// The VerifyRun id.
    public var run: String
    public var machine: String?
    public var at: Date

    public init(repo: String, sha: String, tree: String? = nil, job: String, state: State = .success, run: String,
                machine: String? = nil, at: Date) {
        self.repo = repo
        self.sha = sha
        self.tree = tree
        self.job = job
        self.state = state
        self.run = run
        self.machine = machine
        self.at = at
    }
}

public struct VerifyStatusesPage: Codable, Hashable, Sendable {
    public var statuses: [VerifyStatus]

    public init(statuses: [VerifyStatus]) { self.statuses = statuses }
}

/// A frame of GET /v1/connect: a run that changed.
public struct VerifyFrame: Codable, Hashable, Sendable {
    public var type: String
    public var run: VerifyRun

    public init(type: String = "verify", run: VerifyRun) {
        self.type = type
        self.run = run
    }
}
