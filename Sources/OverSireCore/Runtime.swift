import Foundation

// ─── Agent runtime model ─────────────────────────────────────────────────────

/// One agent session in a runtime workspace, as the app tracks it for an item.
public struct AgentSession: Hashable, Sendable {
    public enum Phase: Hashable, Sendable { case starting, working, waiting, done, failed, limited }

    public var phase: Phase
    public var since: Date
    public var card: String?        // workspace id
    public var paneKey: String?     // session id
    public var agent: AgentName
    public var repo: String
    public var prompt: String?
    public var message: String?     // the error of a failed start, else the last agent reply
    public var key: String?         // the start key of the session, for example enhance:K-1
    public var startedAt: Date?     // the start of the session; `since` is the start of the phase
    public var profile: String?     // the agent of an OverSire start, for example claude-max
    public var model: String?
    public var effort: String?
    public var view: DaemonSession.View?   // the view that the daemon gives; nil: the default of the runtime
    public var overseer: String?    // the session id of the Claude session that oversees this session
    public var auto: DaemonSession.Auto?   // the automatic answers; nil: the daemon gives no data
    public var limit: DaemonSession.Limit? // the usage limit and the resume plan; nil: no limit
    public var machine: String?     // the machine of the daemon that gave the session

    public init(phase: Phase, since: Date, card: String? = nil, paneKey: String? = nil, agent: AgentName = .claude,
                repo: String = "", prompt: String? = nil, message: String? = nil, key: String? = nil, startedAt: Date? = nil,
                profile: String? = nil, model: String? = nil, effort: String? = nil, view: DaemonSession.View? = nil,
                overseer: String? = nil, auto: DaemonSession.Auto? = nil, limit: DaemonSession.Limit? = nil, machine: String? = nil) {
        self.phase = phase
        self.since = since
        self.card = card
        self.paneKey = paneKey
        self.agent = agent
        self.repo = repo
        self.prompt = prompt
        self.message = message
        self.key = key
        self.startedAt = startedAt
        self.profile = profile
        self.model = model
        self.effort = effort
        self.view = view
        self.overseer = overseer
        self.auto = auto
        self.limit = limit
        self.machine = machine
    }

    /// The session waits, or its turn ended with a question.
    public var needsInput: Bool { phase == .waiting || (phase == .done && Self.question(in: message) != nil) }

    /// The last paragraph of a reply whose last sentence is a question. A "?" in a code block does not count.
    public static func question(in message: String?) -> String? {
        guard let message else { return nil }
        var prose: [String] = []
        var code = false
        for line in message.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                code.toggle()
                prose.append("")
            } else {
                prose.append(code ? "" : line)
            }
        }
        if code { return nil }
        let paragraphs = prose.joined(separator: "\n").components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let last = paragraphs.last, message.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(last.suffix(1)) else { return nil }
        let end = last.trimmingCharacters(in: CharacterSet(charactersIn: "*_\"')”’ "))
        return end.hasSuffix("?") ? last : nil
    }

    // Needs input first, done last.
    public var rank: Int {
        switch phase {
        case .waiting: return 0
        case .working: return 1
        case .limited: return 2
        case .starting: return 3
        case .failed: return 4
        case .done: return 5
        }
    }
}

/// A runtime workspace (an Orca card: a worktree with its sessions).
public struct Workspace: Hashable, Sendable {
    /// worktree: a git worktree of its own. folder: a card on a shared folder. main: the main checkout of a repo.
    public enum Kind: Hashable, Sendable { case worktree, folder, main }

    public let id: String
    public let repo: String
    public let path: String
    public let name: String
    public let comment: String?
    public let liveTerminals: Int
    public let lastActivity: Date
    public let agents: [AgentSession]
    public var kind: Kind = .worktree
    public var branch = ""

    public init(id: String, repo: String, path: String, name: String, comment: String?, liveTerminals: Int,
                lastActivity: Date, agents: [AgentSession], kind: Kind = .worktree, branch: String = "") {
        self.id = id
        self.repo = repo
        self.path = path
        self.name = name
        self.comment = comment
        self.liveTerminals = liveTerminals
        self.lastActivity = lastActivity
        self.agents = agents
        self.kind = kind
        self.branch = branch
    }

    /// An agent works, waits for input or is limited in the workspace.
    public var hasLiveAgent: Bool {
        agents.contains { $0.phase == .working || $0.phase == .waiting || $0.phase == .starting || $0.phase == .limited }
    }
}

public struct RuntimeRepo: Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let folder: Bool

    public init(id: String, name: String, path: String, folder: Bool) {
        self.id = id
        self.name = name
        self.path = path
        self.folder = folder
    }
}

/// What a start made: the workspace, the terminal and how far the prompt got.
public struct Launch: Hashable, Sendable {
    public let card: String
    public let handle: String
    public let paneKey: String
    public let turnStarted: Bool
    /// The runtime gave back the live session of the start key. It started no session.
    public let reused: Bool
    /// A note for the user, for example why the agent opened in its own tab.
    public let note: String?

    public init(card: String, handle: String, paneKey: String, turnStarted: Bool, reused: Bool = false, note: String? = nil) {
        self.card = card
        self.handle = handle
        self.paneKey = paneKey
        self.turnStarted = turnStarted
        self.reused = reused
        self.note = note
    }
}

/// A place where a runtime runs sessions: this Mac, a paired server or a cloud.
public struct RuntimeEnvironment: Hashable, Sendable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable { case local, ssh, cloud }

    public let id: String
    public let name: String
    public let kind: Kind

    public init(id: String, name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    public static let local = RuntimeEnvironment(id: "local", name: "This Mac", kind: .local)
}

/// One terminal of a workspace. A terminal can hold an agent session.
public struct RuntimeSession: Hashable, Sendable {
    public let ref: SessionRef
    public let title: String
    public let paneKey: String
    public let orphaned: Bool

    public init(ref: SessionRef, title: String, paneKey: String, orphaned: Bool) {
        self.ref = ref
        self.title = title
        self.paneKey = paneKey
        self.orphaned = orphaned
    }
}

/// Where the sessions of a runbook run open. tab: each step is a new pane in one tab of the main workspace.
/// workspace: each step gets its own workspace.
public enum SessionPlace: String, Codable, Sendable, CaseIterable {
    case tab
    case workspace
}

/// A tab of the main workspace. The runtime makes the tab with `title` when no tab with `key` is open.
public struct LaunchTab: Codable, Hashable, Sendable {
    public var key: String                // names the tab, for example epic:<id> or item:K-1
    public var title: String

    public init(key: String, title: String) {
        self.key = key
        self.title = title
    }
}

/// Start an agent in a workspace of the runtime. The JSON form is in Contract/schema/actions.json.
public struct LaunchRequest: Hashable, Sendable, Codable {
    public var repo: String              // the repo path or remote URL in the runtime
    public var item: ItemRef?
    public var name: String?             // the workspace name; default: the item key
    public var note: String?             // the workspace note; default: the item URL
    public var branch: String?
    public var agent: AgentName
    public var prompt: String
    public var environment: String?      // deprecated: the daemon ignores it
    public var command: String?          // the resolved start command; nil: the runtime default
    public var title: String?            // the terminal title
    public var baseBranch: String?
    public var inPlace: Bool?            // true: a new terminal in the folder `repo`, no workspace
    public var key: String?              // the start key: one live session for each key, for example enhance:K-1
    public var model: String?            // the vendor model id; nil: the CLI default
    public var effort: String?           // low, medium, high, max; nil: the CLI default
    public var profile: String?          // the OverSire agent name, display only; agent stays the base CLI
    public var definedAccount: String?   // the AgentAccountDef id of the agent; home adds its env at the start
    public var mode: String?             // the permission mode of the agent (AgentMode raw value)
    public var env: [String: String]?    // plain env of the agent process
    public var envSecrets: [String: AgentSecretRef]?   // secret env: the runner gets the values from home
    public var overseer: String?         // the session id of the Claude session that oversees the agent
    public var tab: LaunchTab?           // tab mode: a new pane in this tab of the main workspace of `repo`; `title` names the pane
    public var workDir: String?          // only with tab: the absolute folder where the agent starts
    public var runtimeAgent: String?     // an agent kind of the runtime: the runtime starts that kind itself; `agent` holds the same id

    public init(repo: String, item: ItemRef? = nil, name: String? = nil, note: String? = nil, branch: String? = nil,
                agent: AgentName, prompt: String, environment: String? = nil, command: String? = nil, title: String? = nil,
                baseBranch: String? = nil, inPlace: Bool? = nil, key: String? = nil,
                model: String? = nil, effort: String? = nil, profile: String? = nil,
                definedAccount: String? = nil, mode: String? = nil,
                env: [String: String]? = nil, envSecrets: [String: AgentSecretRef]? = nil,
                overseer: String? = nil, tab: LaunchTab? = nil, workDir: String? = nil, runtimeAgent: String? = nil) {
        self.repo = repo
        self.item = item
        self.name = name
        self.note = note
        self.branch = branch
        self.agent = agent
        self.prompt = prompt
        self.environment = environment
        self.command = command
        self.title = title
        self.baseBranch = baseBranch
        self.inPlace = inPlace
        self.key = key
        self.model = model
        self.effort = effort
        self.profile = profile
        self.definedAccount = definedAccount
        self.mode = mode
        self.env = env
        self.envSecrets = envSecrets
        self.overseer = overseer
        self.tab = tab
        self.workDir = workDir
        self.runtimeAgent = runtimeAgent
    }

    public var workspaceName: String? { name ?? item?.key }
}

public protocol AgentRuntime: Provider {
    func environments() async throws -> [RuntimeEnvironment]
    /// nil: the environment of the account.
    func repos(in env: RuntimeEnvironment?) async throws -> [RuntimeRepo]
    func workspaces() async throws -> [Workspace]
    func sessions(_ w: WorkspaceRef) async throws -> [RuntimeSession]
    func launch(_ r: LaunchRequest) async throws -> Launch
}

/// Lists the agent kinds that a runtime detects, and the models of each kind.
public protocol RuntimeAgentListing: AgentRuntime {
    /// The agent kinds of the runtime, for example opencode and omp in Orca.
    func runtimeAgents() async throws -> [RuntimeAgent]
    /// The models of one agent kind on one runtime. `repo`: the models can differ by workspace; nil: no workspace.
    func models(agent: String, runtime: String, repo: String?) async throws -> AgentModels
}

public protocol SessionIO: AgentRuntime {
    /// True when the agent started a turn.
    @discardableResult func send(_ s: SessionRef, text: String) async throws -> Bool
    /// The last lines that the screen shows, without empty lines.
    func tail(_ s: SessionRef, lines: Int) async throws -> [String]
    /// The scroll back as text.
    func output(_ s: SessionRef, lines: Int) async throws -> [String]
    func close(_ s: SessionRef) async throws
}

/// Shows a session in the runtime UI on this Mac.
public protocol Revealing: AgentRuntime {
    func reveal(_ s: SessionRef) async throws
}

/// A local file for the host of a workspace.
public struct HostFile: Sendable, Equatable {
    public var name: String      // the file name on the host; the adapter makes it safe
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

/// Writes files on the host of a workspace. The result is the host path of each file, in order.
public protocol HostFileWriting: AgentRuntime {
    /// `dir` is a host folder, for example /tmp/oversire/<session-id>. `progress` gives (bytes sent, total bytes).
    func writeFiles(_ files: [HostFile], workspacePath: String, dir: String,
                    progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [String]
}

/// What a removal did. `warning` is a note of the runtime, for example a kept branch.
public struct WorkspaceRemoval: Hashable, Sendable, Codable {
    public let warning: String?

    public init(warning: String? = nil) { self.warning = warning }
}

/// Removes a workspace. A worktree goes from the runtime and from git. A folder card closes, and the folder stays.
/// The main checkout of a repo cannot be removed.
public protocol WorkspaceRemoving: AgentRuntime {
    /// `force` removes a worktree with changes. `runHooks` runs the archive hooks of the repo; a failed hook stops the removal.
    func remove(_ w: Workspace, force: Bool, runHooks: Bool) async throws -> WorkspaceRemoval
}


/// A change of a whole run.
public enum RunbookAction: String, Sendable, CaseIterable {
    case approve, pause, resume, stop
}

/// A change of one step of a run.
public enum StepAction: Hashable, Sendable {
    case done(StepDone)
    case retry
    case skip
    /// Only for a step that did not start.
    case patch(StepPatch)
}

/// The daemon refused a start (400). `problems` are the runbook problems, if any.
public struct RunbookRefusal: Error, Hashable, Sendable, LocalizedError {
    public let message: String
    public let problems: [RunbookProblem]

    public init(message: String, problems: [RunbookProblem] = []) {
        self.message = message
        self.problems = problems
    }

    public var errorDescription: String? { ([message] + problems.map(\.text)).joined(separator: " ") }
}

/// Runs runbooks on the machine: one session for each step (OVERSIRE-349).
/// A wrong state throws `ProviderError.vendor(code: "409", ...)`; an unknown run throws `.notFound`.
public protocol RunbookRunning: AgentRuntime {
    /// Throws `RunbookRefusal` for a runbook with problems.
    func startRunbook(_ s: RunbookStart) async throws -> RunbookRun
    /// `item` nil: all items. `open`: only the runs that can go on.
    func runbookRuns(item: String?, open: Bool) async throws -> [RunbookRun]
    func runbookRun(_ id: RunbookRunID) async throws -> RunbookRun
    func act(_ a: RunbookAction, on id: RunbookRunID) async throws -> RunbookRun
    func act(_ a: StepAction, step: String, on id: RunbookRunID) async throws -> RunbookRun
}
