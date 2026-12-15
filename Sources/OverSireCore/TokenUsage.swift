import Foundation

// ─── Token usage ────────────────────────────────────────────────────────────
// The JSON form is in Contract/schema/token-usage.json.
// The names start with Token: billing.json already has UsageRow (cloud AI credits).

/// The six token kinds. `reasoning` is a part of `output`.
public struct TokenCounts: Codable, Hashable, Sendable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite5m: Int
    public var cacheWrite1h: Int
    public var reasoning: Int

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, reasoning: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.reasoning = reasoning
    }

    /// Does not add `reasoning`: it is in `output` already.
    public var total: Int { input + output + cacheRead + cacheWrite5m + cacheWrite1h }
}

/// What the session did. Open set: a reader keeps a value that it does not know.
public struct UsagePhase: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let plan: UsagePhase = "plan"
    public static let specCheck: UsagePhase = "specCheck"
    public static let work: UsagePhase = "work"
    public static let review: UsagePhase = "review"
    /// The main session that drives subagents.
    public static let orchestration: UsagePhase = "orchestration"
    public static let other: UsagePhase = "other"

    static let known: Set<UsagePhase> = [.plan, .specCheck, .work, .review, .orchestration, .other]

    /// A value that is not known shows as `other`.
    public var shown: UsagePhase { Self.known.contains(self) ? self : .other }
}

/// The usage of one model message. A harness with no message id: one model of one turn.
public struct TokenUsage: Codable, Hashable, Sendable, Identifiable {
    /// `<harness>:<message id>`.
    public var id: String
    public var at: Date
    public var machine: MachineName
    public var harness: String
    public var model: String
    /// The harness session id.
    public var session: String
    public var phase: UsagePhase
    public var tokens: TokenCounts
    public var runtime: String?
    public var agent: String?
    /// The defined account, `<harness>:<id>`. Absent: not linked.
    public var account: String?
    public var observedAccount: AgentAccountID?
    public var subagent: String?
    public var subagentType: String?
    /// At most 200 code points. It stays in the group.
    public var subagentTask: String?
    public var role: String?
    public var item: String?
    public var parentItem: String?
    public var project: String?
    public var repo: String?
    /// How the daemon found the item: the tie values of `AgentSpan`.
    public var tie: String?

    public init(id: String, at: Date, machine: MachineName, harness: String, model: String, session: String,
                phase: UsagePhase, tokens: TokenCounts, runtime: String? = nil, agent: String? = nil,
                account: String? = nil, observedAccount: AgentAccountID? = nil, subagent: String? = nil,
                subagentType: String? = nil, subagentTask: String? = nil, role: String? = nil, item: String? = nil,
                parentItem: String? = nil, project: String? = nil, repo: String? = nil, tie: String? = nil) {
        self.id = id
        self.at = at
        self.machine = machine
        self.harness = harness
        self.model = model
        self.session = session
        self.phase = phase
        self.tokens = tokens
        self.runtime = runtime
        self.agent = agent
        self.account = account
        self.observedAccount = observedAccount
        self.subagent = subagent
        self.subagentType = subagentType
        self.subagentTask = subagentTask
        self.role = role
        self.item = item
        self.parentItem = parentItem
        self.project = project
        self.repo = repo
        self.tie = tie
    }
}

/// The body of `POST /v1/usage/rows`. At most 500 rows.
public struct TokenUsageAppend: Codable, Hashable, Sendable {
    public static let maxRows = 500
    public var rows: [TokenUsage]
    public init(rows: [TokenUsage]) { self.rows = rows }
}

public struct TokenUsageAppendResult: Codable, Hashable, Sendable {
    public var accepted: Int
    public var head: Int
    public init(accepted: Int, head: Int) {
        self.accepted = accepted
        self.head = head
    }
}

/// The answer of `GET /v1/usage/rows`.
public struct TokenUsageRowsPage: Codable, Hashable, Sendable {
    public var rows: [TokenUsage]
    public var next: Int
    public var more: Bool
    public init(rows: [TokenUsage], next: Int, more: Bool) {
        self.rows = rows
        self.next = next
        self.more = more
    }
}

/// The total of one group of rows. `cost` is optional.
public struct TokenUsageGroup: Codable, Hashable, Sendable {
    /// Dimension to value. No value: the empty string.
    public var key: [String: String]
    public var tokens: TokenCounts
    public var messages: Int
    public var first: Date
    public var last: Date
    public var models: [String]
    /// The count of distinct sessions and subagents in the group.
    public var agents: Int?
    /// Only with the dimension `session`.
    public var subagentType: String?
    public var subagentTask: String?
    public var phase: UsagePhase?
    /// Only with `cost=1` on a home with the feature `prices`.
    public var cost: UsageCost?

    public init(key: [String: String], tokens: TokenCounts, messages: Int, first: Date, last: Date, models: [String],
                agents: Int? = nil, subagentType: String? = nil, subagentTask: String? = nil, phase: UsagePhase? = nil,
                cost: UsageCost? = nil) {
        self.key = key
        self.tokens = tokens
        self.messages = messages
        self.first = first
        self.last = last
        self.models = models
        self.agents = agents
        self.subagentType = subagentType
        self.subagentTask = subagentTask
        self.phase = phase
        self.cost = cost
    }
}

public struct TokenUsageTotal: Codable, Hashable, Sendable {
    public var tokens: TokenCounts
    public var messages: Int
    /// Only with `cost=1` on a home with the feature `prices`.
    public var cost: UsageCost?
    public init(tokens: TokenCounts, messages: Int, cost: UsageCost? = nil) {
        self.tokens = tokens
        self.messages = messages
        self.cost = cost
    }
}

/// The answer of `GET /v1/usage`. `cost` is optional on `total` and on each group.
public struct TokenUsagePage: Codable, Hashable, Sendable {
    public var since: Date
    public var until: Date
    public var tz: String
    public var by: [String]
    public var total: TokenUsageTotal
    public var groups: [TokenUsageGroup]
    public var more: Bool

    public init(since: Date, until: Date, tz: String, by: [String], total: TokenUsageTotal, groups: [TokenUsageGroup], more: Bool) {
        self.since = since
        self.until = until
        self.tz = tz
        self.by = by
        self.total = total
        self.groups = groups
        self.more = more
    }
}
