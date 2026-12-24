import Foundation

// ─── oversire daemon ─────────────────────────────────────────────────────────
// The HTTP API of the oversire daemon on a machine, and the group of the machines of one user.
// Contract: daemon.json. The app reads /v1/events as CloudEventsPage (OverSireSync).

/// The daemon name. Unique in a group.
public struct MachineName: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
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

/// One agent session on the machine, merged from all sources.
public struct DaemonSession: Codable, Hashable, Sendable, Identifiable {
    /// The same values as AgentSession.Phase. A value from a newer daemon decodes as done.
    public enum State: String, Codable, Sendable {
        case starting, working, waiting, done, failed, limited

        public init(from decoder: Decoder) throws {
            let s = try decoder.singleValueContainer().decode(String.self)
            self = State(rawValue: s) ?? .done
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }
    }
    /// monitoring: the session works, but only a background shell runs.
    public enum Reason: String, Codable, Sendable { case question, permission, turnEnd, interrupted, error, monitoring }
    /// chat: the turns from agent-wire. terminal: the agent CLI in a terminal.
    public enum View: String, Codable, Sendable { case chat, terminal }

    /// The resume plan of a session that stopped at a usage limit.
    public enum Resume: String, Codable, Hashable, Sendable {
        case planned, unknownReset, outOfRange, off, stopped, sent, failed
    }

    /// A usage limit of the provider of the session, and the plan to resume it.
    public struct Limit: Codable, Hashable, Sendable {
        public var provider: String?
        public var code: String?
        public var message: String?
        /// nil: the reset time is not known.
        public var resetsAt: Date?
        public var resume: Resume
        /// Only with planned.
        public var resumeAt: Date?
        public var inRow: Int
        public var cap: Int

        public init(provider: String? = nil, code: String? = nil, message: String? = nil, resetsAt: Date? = nil,
                    resume: Resume, resumeAt: Date? = nil, inRow: Int = 0, cap: Int = 0) {
            self.provider = provider
            self.code = code
            self.message = message
            self.resetsAt = resetsAt
            self.resume = resume
            self.resumeAt = resumeAt
            self.inRow = inRow
            self.cap = cap
        }
    }

    public var id: String               // Orca: the pane key <tabId>:<leafId>; CLI: cli:<harness session id>; oversire: s-…
    public var machine: MachineName
    public var runtime: String          // orca, oversire or cli
    public var harness: String
    public var workspace: String?
    public var terminal: String?
    public var harnessSession: String?
    public var cwd: String
    public var repo: String?
    public var branch: String?
    public var state: State
    public var reason: Reason?
    public var question: QuestionID?
    public var prompt: String?
    public var lastMessage: String?
    public var stateSince: Date
    public var startedAt: Date?         // when the daemon first saw the session
    public var updatedAt: Date
    public var sources: [String]        // hook, orca, wire
    public var key: String?             // the start key of the order that made the session
    public var model: String?           // LaunchRequest.model; nil for a session that OverSire did not start
    public var effort: String?
    public var profile: String?         // the OverSire agent name
    public var view: View?              // nil: chat for the oversire runtime, terminal for the others
    public var overseer: String?        // LaunchRequest.overseer of the start
    public var account: AgentAccountID? // nil: not known yet, or the harness gives no account
    public var definedAccount: String?  // LaunchRequest.definedAccount of the start
    public var auto: Auto?              // nil: the daemon has no data (an old daemon)
    public var limit: Limit?            // nil: the session did not stop at a usage limit

    /// The automatic answers of the session (approvals.json).
    public struct Auto: Codable, Hashable, Sendable {
        /// false: the session switch is off.
        public var keepGoing: Bool
        public var allowed: Int?
        public var answered: Int?
        public var inRow: Int?

        public init(keepGoing: Bool, allowed: Int? = nil, answered: Int? = nil, inRow: Int? = nil) {
            self.keepGoing = keepGoing
            self.allowed = allowed
            self.answered = answered
            self.inRow = inRow
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, machine, runtime, harness, workspace, terminal, harnessSession, cwd, repo, branch
        case state, reason, question, prompt, lastMessage, stateSince, startedAt, updatedAt, sources
        case key, model, effort, profile, view, overseer, account, definedAccount, auto, limit
    }

    public init(id: String, machine: MachineName, runtime: String, harness: String, workspace: String? = nil,
                terminal: String? = nil, harnessSession: String? = nil, cwd: String, repo: String? = nil, branch: String? = nil,
                state: State, reason: Reason? = nil, question: QuestionID? = nil, prompt: String? = nil,
                lastMessage: String? = nil, stateSince: Date, startedAt: Date? = nil, updatedAt: Date, sources: [String], key: String? = nil,
                model: String? = nil, effort: String? = nil, profile: String? = nil, view: View? = nil,
                overseer: String? = nil, account: AgentAccountID? = nil, definedAccount: String? = nil, auto: Auto? = nil,
                limit: Limit? = nil) {
        self.id = id
        self.machine = machine
        self.runtime = runtime
        self.harness = harness
        self.workspace = workspace
        self.terminal = terminal
        self.harnessSession = harnessSession
        self.cwd = cwd
        self.repo = repo
        self.branch = branch
        self.state = state
        self.reason = reason
        self.question = question
        self.prompt = prompt
        self.lastMessage = lastMessage
        self.stateSince = stateSince
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.sources = sources
        self.key = key
        self.model = model
        self.effort = effort
        self.profile = profile
        self.view = view
        self.overseer = overseer
        self.account = account
        self.definedAccount = definedAccount
        self.auto = auto
        self.limit = limit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        machine = try c.decode(MachineName.self, forKey: .machine)
        runtime = try c.decode(String.self, forKey: .runtime)
        harness = try c.decode(String.self, forKey: .harness)
        workspace = try c.decodeIfPresent(String.self, forKey: .workspace)
        terminal = try c.decodeIfPresent(String.self, forKey: .terminal)
        harnessSession = try c.decodeIfPresent(String.self, forKey: .harnessSession)
        cwd = try c.decode(String.self, forKey: .cwd)
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        state = try c.decode(State.self, forKey: .state)
        reason = try? c.decodeIfPresent(Reason.self, forKey: .reason)
        question = try c.decodeIfPresent(QuestionID.self, forKey: .question)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        lastMessage = try c.decodeIfPresent(String.self, forKey: .lastMessage)
        stateSince = try c.decode(Date.self, forKey: .stateSince)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        sources = try c.decode([String].self, forKey: .sources)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        effort = try c.decodeIfPresent(String.self, forKey: .effort)
        profile = try c.decodeIfPresent(String.self, forKey: .profile)
        view = try c.decodeIfPresent(View.self, forKey: .view)
        overseer = try c.decodeIfPresent(String.self, forKey: .overseer)
        account = try c.decodeIfPresent(AgentAccountID.self, forKey: .account)
        definedAccount = try c.decodeIfPresent(String.self, forKey: .definedAccount)
        auto = try c.decodeIfPresent(Auto.self, forKey: .auto)
        limit = try c.decodeIfPresent(Limit.self, forKey: .limit)
    }
}

/// One model of an agent CLI. The fields match ModelInfo of AgentBinder and agent-wire.
public struct AgentModel: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String?
    public var description: String?
    public var isDefault: Bool
    /// The reasoning efforts that the model takes, as Orca lists them. nil: the source does not list them.
    public var efforts: [String]?

    public init(id: String, name: String? = nil, description: String? = nil, isDefault: Bool = false, efforts: [String]? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.isDefault = isDefault
        self.efforts = efforts
    }
}

/// GET /v1/agents/{agent}/models, or GET /v1/runtimes/{id}/agents/{agent}/models: the models of one CLI or of one agent kind.
public struct AgentModels: Codable, Hashable, Sendable {
    public var agent: String
    public var models: [AgentModel]
    public var source: String           // wire, orca, or none when the source cannot list
    public var reason: String?          // why the list is empty

    public init(agent: String, models: [AgentModel], source: String, reason: String? = nil) {
        self.agent = agent
        self.models = models
        self.source = source
        self.reason = reason
    }
}

/// An agent kind that a runtime detects and can start, for example opencode in Orca.
public struct RuntimeAgent: Codable, Hashable, Sendable {
    private enum CodingKeys: String, CodingKey { case id, name, isDefault = "default" }

    public var id: String               // the value of LaunchRequest.runtimeAgent
    public var name: String             // text for the user
    /// The runtime marks the kind as its default agent.
    public var isDefault: Bool

    public init(id: String, name: String, isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

/// GET /v1/runtimes/{id}/agents: the agent kinds that a runtime detects. An empty list has a reason.
public struct RuntimeAgentsPage: Codable, Hashable, Sendable {
    public var runtime: String
    public var agents: [RuntimeAgent]
    public var reason: String?

    public init(runtime: String, agents: [RuntimeAgent], reason: String? = nil) {
        self.runtime = runtime
        self.agents = agents
        self.reason = reason
    }
}

/// GET /v1/sessions.
public struct DaemonSessionsPage: Codable, Hashable, Sendable {
    public var sessions: [DaemonSession]
    public init(sessions: [DaemonSession]) { self.sessions = sessions }
}

/// The answer of `GET /v1/worktree-bindings`.
public struct WorktreeBindingsPage: Codable, Hashable, Sendable {
    public var bindings: [WorktreeBinding]
    public init(bindings: [WorktreeBinding]) { self.bindings = bindings }
}

/// The item that a worktree with no binding is likely for.
public struct WorktreeGuess: Codable, Hashable, Sendable {
    public enum From: String, Codable, Sendable { case cwd, branch, prompt }
    public var key: String
    public var from: From
    public init(key: String, from: From) {
        self.key = key
        self.from = from
    }
}

/// One git worktree on the machine of a daemon.
public struct WorktreeInfo: Codable, Hashable, Sendable {
    public var path: String
    public var repo: String
    public var branch: String
    public var base: String
    public var uncommitted: Int
    public var ahead: Int
    public var session: String?
    public var guess: WorktreeGuess?

    public init(path: String, repo: String, branch: String, base: String, uncommitted: Int = 0, ahead: Int = 0,
                session: String? = nil, guess: WorktreeGuess? = nil) {
        self.path = path
        self.repo = repo
        self.branch = branch
        self.base = base
        self.uncommitted = uncommitted
        self.ahead = ahead
        self.session = session
        self.guess = guess
    }

    public var changed: Bool { uncommitted > 0 || ahead > 0 }
}

/// The answer of `GET /v1/worktrees`.
public struct WorktreesPage: Codable, Hashable, Sendable {
    public var worktrees: [WorktreeInfo]
    public var at: Date
    public init(worktrees: [WorktreeInfo], at: Date) {
        self.worktrees = worktrees
        self.at = at
    }
}

/// The environment of the agent process. The `oversire hook` command sends it with each hook call.
public struct HookEnv: Codable, Hashable, Sendable {
    public var paneKey: String?
    public var tabId: String?
    public var worktreeId: String?
    public var terminalHandle: String?
    public var worktreePath: String?
    public var pwd: String?
    public var ppid: Int?
    public var oversireSession: String?

    public init(paneKey: String? = nil, tabId: String? = nil, worktreeId: String? = nil, terminalHandle: String? = nil,
                worktreePath: String? = nil, pwd: String? = nil, ppid: Int? = nil, oversireSession: String? = nil) {
        self.paneKey = paneKey
        self.tabId = tabId
        self.worktreeId = worktreeId
        self.terminalHandle = terminalHandle
        self.worktreePath = worktreePath
        self.pwd = pwd
        self.ppid = ppid
        self.oversireSession = oversireSession
    }
}

/// The hook state of one harness on the machine.
public struct HarnessHooks: Codable, Hashable, Sendable {
    /// untrusted: Codex did not approve the hooks yet.
    public enum State: String, Codable, Sendable { case installed, missing, untrusted, outdated, unsupported }

    /// Why the hooks do not work. An open set: a later value still decodes.
    public struct Problem: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(stringLiteral value: String) { rawValue = value }
        public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }

        /// A hook calls a binary that is missing. The state is then outdated.
        public static let exeMissing: Problem = "exe-missing"
        /// Sessions of the harness ran, but no hook call came for 15 min.
        public static let stale: Problem = "stale"
        /// The user removed the hooks. The daemon does not install them again.
        public static let removed: Problem = "removed"
    }

    public var name: String
    public var hooks: State
    public var problem: Problem?
    /// The missing binary, with exeMissing.
    public var exe: String?
    /// The last hook call of the harness that the daemon got.
    public var lastCall: Date?

    public init(name: String, hooks: State, problem: Problem? = nil, exe: String? = nil, lastCall: Date? = nil) {
        self.name = name
        self.hooks = hooks
        self.problem = problem
        self.exe = exe
        self.lastCall = lastCall
    }
}

/// The hook switches of one machine. GET and PUT /v1/hooks/settings, loopback only.
public struct HookSettings: Codable, Hashable, Sendable {
    /// The hooks refuse gh and glab CI polls and name the oversire ci command.
    public var ciRedirect: Bool
    /// The hooks refuse test commands and name the oversire verify command. Nil: an old daemon.
    public var verifyRedirect: Bool?

    public init(ciRedirect: Bool, verifyRedirect: Bool? = nil) {
        self.ciRedirect = ciRedirect
        self.verifyRedirect = verifyRedirect
    }
}

/// GET /v1/whoami on a daemon.
public struct DaemonInfo: Codable, Hashable, Sendable {
    public struct Listen: Codable, Hashable, Sendable {
        public var loopback: String         // host:port
        public var tailscale: String?
        /// The base of the web links, for example http://mbp.tail1234.ts.net:7690.
        public var web: String?

        public init(loopback: String, tailscale: String? = nil, web: String? = nil) {
            self.loopback = loopback
            self.tailscale = tailscale
            self.web = web
        }
    }

    public var machine: MachineName
    public var version: String
    public var contract: Int
    public var roles: [String]              // serve, runner
    public var runtimes: [ProviderID]
    public var harnesses: [HarnessHooks]
    public var group: String?               // nil before the machine has a group
    public var home: MachineName?
    public var device: String?              // set only on a call with a credential
    public var update: DaemonUpdate?
    public var features: [String]?          // launch-env, agent-secrets, app-calls, mirror, member-calls, mirror-ci, ci, ci-history, ci-redirect, ci-stats, verify, verify-findings, verify-findings-ai, links, cloud-alerts, approvals, arbor, keep-going, usage, agent-defs, prices, agent-time, agent-time-tie, cli-clients, usage-limit
    public var listen: Listen
    public var alerts: DaemonAlerts?
    /// The Arbor hub of this machine. Nil on an old daemon.
    public var arbor: ArborInfo?

    public static let launchEnv = "launch-env"
    public static let launchTabs = "launch-tabs"
    public static let agentSecrets = "agent-secrets"
    public static let appCalls = "app-calls"
    public static let mirror = "mirror"
    public static let memberCalls = "member-calls"
    public static let mirrorCI = "mirror-ci"
    public static let ci = "ci"
    public static let ciHistory = "ci-history"
    public static let verifyFindings = "verify-findings"
    public static let ciStats = "ci-stats"
    public static let verifyFindingsAI = "verify-findings-ai"
    public static let ciRedirect = "ci-redirect"
    public static let verify = "verify"
    public static let verifyPlacement = "verify-placement"
    public static let links = "links"
    public static let testMaps = "test-maps"
    public static let appOpen = "app-open"
    public static let cloudAlerts = "cloud-alerts"
    public static let approvals = "approvals"
    public static let arbor = "arbor"
    public static let keepGoing = "keep-going"
    public static let usage = "usage"
    public static let agentDefs = "agent-defs"
    public static let prices = "prices"
    public static let agentTime = "agent-time"
    public static let agentTimeTie = "agent-time-tie"
    public static let cliClients = "cli-clients"
    public static let usageLimit = "usage-limit"
    public static let vendorAccounts = "vendor-accounts"
    public static let vendorData = "vendor-data"
    /// The daemon has a table of actions (OVERSIRE-1252).
    public static let actions = "actions"

    public func has(_ feature: String) -> Bool { features?.contains(feature) ?? false }

    public init(machine: MachineName, version: String, contract: Int, roles: [String], runtimes: [ProviderID],
                harnesses: [HarnessHooks], group: String? = nil, home: MachineName? = nil, device: String? = nil,
                update: DaemonUpdate? = nil, features: [String]? = nil, listen: Listen, alerts: DaemonAlerts? = nil,
                arbor: ArborInfo? = nil) {
        self.machine = machine
        self.version = version
        self.contract = contract
        self.roles = roles
        self.runtimes = runtimes
        self.harnesses = harnesses
        self.group = group
        self.home = home
        self.device = device
        self.update = update
        self.features = features
        self.listen = listen
        self.alerts = alerts
        self.arbor = arbor
    }
}

/// The body of PUT /v1/vendor-accounts: the vendor accounts of the app of this machine. Loopback only.
public struct VendorAccountsSync: Codable, Sendable, Equatable {
    public var accounts: [VendorAccountSecret]
    /// Nil keeps the stored links of the daemon.
    public var projects: [VendorProjectLink]?

    public init(accounts: [VendorAccountSecret], projects: [VendorProjectLink]? = nil) {
        self.accounts = accounts
        self.projects = projects
    }
}

/// One vendor account. No description and no mirror shows the token.
public struct VendorAccountSecret: Codable, Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public var account: AccountID
    public var values: [String: String]
    /// Nil keeps the stored token of the daemon.
    public var token: String?

    public init(account: AccountID, values: [String: String], token: String? = nil) {
        self.account = account
        self.values = values
        self.token = token
    }

    public var description: String { "\(account.provider.rawValue):\(account.id)" }
    public var customMirror: Swift.Mirror { Swift.Mirror(self, children: ["account": account, "values": values]) }
}

/// The tracker account of a project identifier.
public struct VendorProjectLink: Codable, Sendable, Equatable {
    public var identifier: String
    public var account: AccountID

    public init(identifier: String, account: AccountID) {
        self.identifier = identifier
        self.account = account
    }
}

public struct VendorAccountsSyncResult: Codable, Sendable, Equatable {
    /// The number of accounts that the daemon keeps.
    public var accounts: Int
    public var refused: [VendorAccountRefusal]

    public init(accounts: Int, refused: [VendorAccountRefusal] = []) {
        self.accounts = accounts
        self.refused = refused
    }
}

/// A row that the daemon did not take.
public struct VendorAccountRefusal: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable { case needsToken, noTokenAllowed }

    public var account: AccountID
    public var reason: Reason

    public init(account: AccountID, reason: Reason) {
        self.account = account
        self.reason = reason
    }
}

/// One action that a CLI command asks the app to run (app-call.json AppCall). The local daemon sends it.
public struct AppCall: Codable, Hashable, Sendable {
    public var id: String
    public var action: String
    public var args: JSONValue
    /// The agent that ran the command. Nil: a human.
    public var agent: String?
    /// The command words without the args, for example `item create`. The app does not use it.
    public var command: String?
    /// The paired CLI on another machine that sent the call. Nil: the CLI of this Mac.
    public var client: MemberCaller?

    public init(id: String, action: String, args: JSONValue = .object([:]), agent: String? = nil, command: String? = nil,
                client: MemberCaller? = nil) {
        self.id = id
        self.action = action
        self.args = args
        self.agent = agent
        self.command = command
        self.client = client
    }
}

/// The body of PUT /v1/app/settings (daemon.json AppOpenSettings).
public struct AppOpenSettings: Codable, Hashable, Sendable {
    public var autoOpen: Bool
    public var via: String?

    public init(autoOpen: Bool, via: String? = nil) {
        self.autoOpen = autoOpen
        self.via = via
    }
}

/// The last open of the app by the daemon (daemon.json AppOpenRecord).
public struct AppOpenRecord: Codable, Hashable, Sendable {
    public enum Result: String, Codable, Sendable { case ok, timeout, failed }

    public var at: Date
    public var command: String?
    public var agent: String?
    public var result: Result
    public var waitMs: Int?

    public init(at: Date, command: String? = nil, agent: String? = nil, result: Result, waitMs: Int? = nil) {
        self.at = at
        self.command = command
        self.agent = agent
        self.result = result
        self.waitMs = waitMs
    }
}

/// The answer of GET /v1/app (daemon.json AppOpenState).
public struct AppOpenState: Codable, Hashable, Sendable {
    public var connected: Bool
    public var canOpen: Bool
    public var autoOpen: Bool
    public var opening: Bool
    public var last: AppOpenRecord?

    public init(connected: Bool, canOpen: Bool, autoOpen: Bool, opening: Bool, last: AppOpenRecord? = nil) {
        self.connected = connected
        self.canOpen = canOpen
        self.autoOpen = autoOpen
        self.opening = opening
        self.last = last
    }
}

/// The body of POST /v1/app/open (daemon.json AppOpenRequest).
public struct AppOpenRequest: Codable, Hashable, Sendable {
    public var command: String?
    public var agent: String?

    public init(command: String? = nil, agent: String? = nil) {
        self.command = command
        self.agent = agent
    }
}

/// The answer of the app to one AppCall (app-call.json AppCallResult).
public struct AppCallResult: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case ok, failed, notAllowed }

    public var id: String
    public var status: Status
    public var summary: String
    public var data: JSONValue?

    public init(id: String, status: Status, summary: String, data: JSONValue? = nil) {
        self.id = id
        self.status = status
        self.summary = summary
        self.data = data
    }
}

extension DaemonClient {
    /// POST /v1/app-calls/{id}/result on the local daemon.
    public func send(_ result: AppCallResult) async throws {
        _ = try await send(json("POST", "/v1/app-calls/\(Self.escape(result.id))/result", result))
    }
}

/// The app that sent a member call (app-call.json MemberCaller). The daemon fills it from the credential.
public struct MemberCaller: Codable, Hashable, Sendable {
    public var machine: String
    public var name: String
    public var device: String?

    public init(machine: String, name: String, device: String? = nil) {
        self.machine = machine
        self.name = name
        self.device = device
    }
}

/// The body of POST /v1/member-calls (app-call.json MemberCallRequest).
public struct MemberCallRequest: Codable, Hashable, Sendable {
    public var action: String
    public var args: JSONValue

    public init(action: String, args: JSONValue = .object([:])) {
        self.action = action
        self.args = args
    }
}

/// The `oversire` command that sent a member call (app-call.json MemberCall.cli).
public struct MemberCLI: Codable, Hashable, Sendable {
    /// `<harness> <session>`. Nil: a human ran the command.
    public var agent: String?

    public init(agent: String? = nil) { self.agent = agent }
}

/// One action for the source app, from a client app (app-call.json MemberCall). The home daemon sends it.
public struct MemberCall: Codable, Hashable, Sendable {
    public var id: String
    public var action: String
    public var args: JSONValue
    public var from: MemberCaller
    /// Set when an `oversire` command sent the call. Nil: a click of a client app.
    public var cli: MemberCLI?

    public init(id: String, action: String, args: JSONValue = .object([:]), from: MemberCaller, cli: MemberCLI? = nil) {
        self.id = id
        self.action = action
        self.args = args
        self.from = from
        self.cli = cli
    }
}

/// The frame of the daemon on the WebSocket of the source app (app-call.json MemberCallFrame).
public struct MemberCallFrame: Codable, Hashable, Sendable {
    public var type: String
    public var call: MemberCall

    public init(call: MemberCall) {
        self.type = "memberCall"
        self.call = call
    }
}

extension DaemonClient {
    /// How long a member call waits. The relay waits 60 s for the source app.
    public static let memberCallTimeout: TimeInterval = 65

    /// POST /v1/member-calls on the home daemon. The reply is the AppCallResult of the source app.
    /// 503: the source app is not open. 504: it did not answer. 429: it is busy. 409 with `home`: StoreNotHome.
    /// 403: forbidden, with the daemon text. The daemon text is the message of each error.
    public func memberCall(_ r: MemberCallRequest) async throws -> AppCallResult {
        var req = try json("POST", "/v1/member-calls", r)
        req.timeoutInterval = Self.memberCallTimeout
        return try await mirrorCall(req)
    }

    /// POST /v1/member-calls/{id}/result on the home daemon. Only the source app answers.
    public func send(memberResult result: AppCallResult, id: String) async throws {
        var req = try json("POST", "/v1/member-calls/\(Self.escape(id))/result", result)
        req.timeoutInterval = 30
        _ = try await send(req)
    }
}

/// What fixes a failed update. An open set, as `UpdateStatus.fix` in daemon.json.
public struct UpdateFix: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// The folder of the binary is not writable. Move the install to ~/.local/bin.
    public static let move = UpdateFix(rawValue: "move")
}

/// UpdateStatus of daemon.json: the last self-update check of a daemon. POST /v1/update answers it too.
public struct DaemonUpdate: Codable, Hashable, Sendable {
    public var checkedAt: Date
    public var latest: String?
    /// The version that the check installed. The daemon restarts with it.
    public var installed: String?
    public var error: String?
    public var fix: UpdateFix?

    public init(checkedAt: Date, latest: String? = nil, installed: String? = nil, error: String? = nil, fix: UpdateFix? = nil) {
        self.checkedAt = checkedAt
        self.latest = latest
        self.installed = installed
        self.error = error
        self.fix = fix
    }
}

/// The kind of a credential holder. Open set: a roster with an unknown kind still decodes.
public struct DeviceKind: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// A machine of the group.
    public static let daemon: DeviceKind = "daemon"
    /// An app on a machine without a daemon.
    public static let app: DeviceKind = "app"
    /// An oversire CLI with no daemon on its machine.
    public static let cli: DeviceKind = "cli"
}

/// One machine (daemon) of the group.
public struct GroupMember: Codable, Hashable, Sendable {
    public var machine: MachineName
    public var host: String
    public var addrs: [String]
    public var port: Int
    public var roles: [String]
    public var joinedAt: Date
    public var lastSeen: Date?
    /// The CLI version. nil: a CLI before 0.2.2.
    public var version: String?

    public init(machine: MachineName, host: String, addrs: [String], port: Int, roles: [String], joinedAt: Date, lastSeen: Date? = nil,
                version: String? = nil) {
        self.machine = machine
        self.host = host
        self.addrs = addrs
        self.port = port
        self.roles = roles
        self.joinedAt = joinedAt
        self.lastSeen = lastSeen
        self.version = version
    }

    /// The URLs that the other members dial, in order: the IPv4 addresses, the name, then the IPv6 addresses.
    /// The daemon listens only on loopback and the tailnet, so a tailnet address wins over the name, which can resolve to a LAN address.
    /// The name is the MagicDNS name or an IP literal of `host`, else its first label. It is never `.local`.
    public var dialURLs: [URL] {
        let v4 = addrs.filter { !$0.contains(":") }
        let v6 = addrs.filter { $0.contains(":") }
        var seen = Set<String>()
        return (v4 + [dialName] + v6).filter { !$0.isEmpty }.map { $0.contains(":") ? "[\($0)]" : $0 }
            .filter { seen.insert($0).inserted }
            .compactMap { URL(string: "http://\($0):\(port)") }
    }

    /// The first of `dialURLs`.
    public var dialURL: URL? { dialURLs.first }

    private var dialName: String {
        if host.hasSuffix(".ts.net") || Self.isIPLiteral(host) { return host }
        return String((host.isEmpty ? machine.rawValue : host).prefix { $0 != "." })
    }

    private static func isIPLiteral(_ s: String) -> Bool {
        if s.contains(":") { return true }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }
}

/// One credential holder: a daemon, an app or a CLI.
public struct GroupDevice: Codable, Hashable, Sendable {
    public var deviceId: String
    public var name: String
    public var kind: DeviceKind
    public var machine: MachineName
    public var issuedBy: MachineName
    public var issuedAt: Date
    /// The last call of the device to this daemon. Nil: no call yet, or an old daemon.
    public var lastSeen: Date?

    public init(deviceId: String, name: String, kind: DeviceKind, machine: MachineName, issuedBy: MachineName, issuedAt: Date,
                lastSeen: Date? = nil) {
        self.deviceId = deviceId
        self.name = name
        self.kind = kind
        self.machine = machine
        self.issuedBy = issuedBy
        self.issuedAt = issuedAt
        self.lastSeen = lastSeen
    }
}

/// The "My machines" group. It never holds the secret. Only a JoinResult holds it.
public struct Group: Codable, Hashable, Sendable {
    public struct Removed: Codable, Hashable, Sendable {
        public var machine: MachineName
        public var at: Date

        public init(machine: MachineName, at: Date) {
            self.machine = machine
            self.at = at
        }
    }

    public struct Cloud: Codable, Hashable, Sendable {
        public var hub: String
        public var account: String

        public init(hub: String, account: String) {
            self.hub = hub
            self.account = account
        }
    }

    public var id: String
    public var name: String
    public var home: MachineName
    public var version: Int
    public var members: [GroupMember]
    public var devices: [GroupDevice]
    public var revoked: [String]
    public var removed: [Removed]
    public var cloud: Cloud?
    /// Increases at each change of the home. Nil means 0.
    public var homeEpoch: Int?

    public init(id: String, name: String, home: MachineName, version: Int, members: [GroupMember], devices: [GroupDevice],
                revoked: [String] = [], removed: [Removed] = [], cloud: Cloud? = nil, homeEpoch: Int? = nil) {
        self.id = id
        self.name = name
        self.home = home
        self.version = version
        self.members = members
        self.devices = devices
        self.revoked = revoked
        self.removed = removed
        self.cloud = cloud
        self.homeEpoch = homeEpoch
    }
}

/// A join code that a member made.
public struct GroupInvite: Codable, Hashable, Sendable {
    public var code: String
    public var via: MachineName
    public var expiresAt: Date

    public init(code: String, via: MachineName, expiresAt: Date) {
        self.code = code
        self.via = via
        self.expiresAt = expiresAt
    }
}

/// The body of POST /v1/group/join and POST /v1/group/requests. `code` is nil for a request that waits for approval.
public struct JoinRequest: Codable, Hashable, Sendable {
    public var code: String?
    public var machine: MachineName
    public var host: String
    public var addrs: [String]?
    public var port: Int?
    public var roles: [String]?
    public var kind: DeviceKind
    public var nonce: String

    public init(code: String? = nil, machine: MachineName, host: String, addrs: [String]? = nil, port: Int? = nil,
                roles: [String]? = nil, kind: DeviceKind, nonce: String) {
        self.code = code
        self.machine = machine
        self.host = host
        self.addrs = addrs
        self.port = port
        self.roles = roles
        self.kind = kind
        self.nonce = nonce
    }
}

/// A join request that waits for approval. Both sides show `confirm`.
public struct JoinPending: Codable, Hashable, Sendable {
    public var request: String
    public var confirm: String
    public var expiresAt: Date

    public init(request: String, confirm: String, expiresAt: Date) {
        self.request = request
        self.confirm = confirm
        self.expiresAt = expiresAt
    }
}

/// The token is opaque to clients.
public struct DeviceCredential: Codable, Hashable, Sendable {
    public var deviceId: String
    public var token: String

    public init(deviceId: String, token: String) {
        self.deviceId = deviceId
        self.token = token
    }
}

/// An accepted join. Only a result for kind daemon holds the secret.
public struct JoinResult: Codable, Hashable, Sendable {
    public var group: Group
    public var secret: String?
    public var credential: DeviceCredential

    public init(group: Group, secret: String? = nil, credential: DeviceCredential) {
        self.group = group
        self.secret = secret
        self.credential = credential
    }
}

/// One open pause of a session. The fields match SessionQuestion. An item can have the kind approve.
public struct DaemonQuestion: Codable, Hashable, Sendable, Identifiable {
    public enum Via: String, Codable, Sendable { case form, permission, turn, waiting, askReply }
    public enum Source: String, Codable, Sendable { case hook, screen, transcript, mail }

    public var id: QuestionID
    public var session: String              // DaemonSession.id
    public var terminal: String?
    public var harness: String
    public var via: Via
    public var items: [QuestionItem]
    public var answerable: Bool
    public var source: Source
    public var askedAt: Date
    public var expiresAt: Date?             // permissions only
    public var keepGoing: KeepGoingPlan?    // nil: Keep going is off, or the daemon has no plan

    public init(id: QuestionID, session: String, terminal: String? = nil, harness: String, via: Via, items: [QuestionItem],
                answerable: Bool, source: Source, askedAt: Date, expiresAt: Date? = nil, keepGoing: KeepGoingPlan? = nil) {
        self.id = id
        self.session = session
        self.terminal = terminal
        self.harness = harness
        self.via = via
        self.items = items
        self.answerable = answerable
        self.source = source
        self.askedAt = askedAt
        self.expiresAt = expiresAt
        self.keepGoing = keepGoing
    }
}

/// GET /v1/questions.
public struct DaemonQuestionsPage: Codable, Hashable, Sendable {
    public var questions: [DaemonQuestion]
    public init(questions: [DaemonQuestion]) { self.questions = questions }
}

/// POST /v1/questions/{id}/answer. The body of the call is a RunnerAnswer.
public struct DaemonAnswerResult: Codable, Hashable, Sendable {
    public enum Result: String, Codable, Sendable { case sent, alreadyAnswered, gone, error }

    public var result: Result
    public var code: String?                // with error, for example form_changed
    public var message: String?

    public init(result: Result, code: String? = nil, message: String? = nil) {
        self.result = result
        self.code = code
        self.message = message
    }
}

/// The body of POST /v1/sessions/{id}/ask.
public struct SessionAsk: Codable, Hashable, Sendable {
    public var text: String
    public var timeoutSec: Int?
    public var readOnly: Bool?

    public init(text: String, timeoutSec: Int? = nil, readOnly: Bool? = nil) {
        self.text = text
        self.timeoutSec = timeoutSec
        self.readOnly = readOnly
    }
}

/// The body of POST /v1/sessions/{id}/handover. The daemon moves the session at the end of the turn.
public struct SessionHandover: Codable, Hashable, Sendable {
    public var view: DaemonSession.View

    public init(view: DaemonSession.View) { self.view = view }
}

/// The answer of POST /v1/sessions/{id}/ask. A 409 or 504 has error and screenTail, no reply.
public struct SessionAskReply: Codable, Hashable, Sendable {
    public var reply: String?
    public var turnEndedAt: Date?
    public var screenTail: String?
    public var error: String?               // busy, timeout
    public var message: String?

    public init(reply: String? = nil, turnEndedAt: Date? = nil, screenTail: String? = nil, error: String? = nil, message: String? = nil) {
        self.reply = reply
        self.turnEndedAt = turnEndedAt
        self.screenTail = screenTail
        self.error = error
        self.message = message
    }
}

/// GET /v1/orders/{id}: the state of a direct work order, and its result when it ended.
public struct DaemonOrderState: Codable, Hashable, Sendable {
    public var state: WorkOrder.State
    public var result: WorkOrderResult?

    public init(state: WorkOrder.State, result: WorkOrderResult? = nil) {
        self.state = state
        self.result = result
    }
}

/// The body of POST /v1/leases/{name} on the home daemon. Only the app on the home machine gets the lease.
public struct LeaseRequest: Codable, Hashable, Sendable {
    public var holder: String          // the store device id of the app
    public var holderName: String
    public var ttlSeconds: Int         // 30 to 600
    public var take: Bool?             // the daemon ignores it; nil is not encoded. Apps before OVERSIRE-1019 send it

    public init(holder: String, holderName: String, ttlSeconds: Int, take: Bool? = nil) {
        self.holder = holder
        self.holderName = holderName
        self.ttlSeconds = ttlSeconds
        self.take = take
    }
}

/// A named lease on the home daemon. The epoch increases at each new holder.
public struct Lease: Codable, Hashable, Sendable {
    public var name: String
    public var holder: String
    public var holderName: String
    public var epoch: Int
    public var until: Date
    /// "daemon": the holder takes the vendor data from the home daemon. Nil: the holder reads the vendors.
    public var reads: String?

    public init(name: String, holder: String, holderName: String, epoch: Int, until: Date, reads: String? = nil) {
        self.name = name
        self.holder = holder
        self.holderName = holderName
        self.epoch = epoch
        self.until = until
        self.reads = reads
    }
}
