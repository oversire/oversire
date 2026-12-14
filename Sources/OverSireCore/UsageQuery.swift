import Foundation

// ─── Usage query ────────────────────────────────────────────────────────────
// The parameters of GET /v1/usage. The Go type is `wire.UsageQuery`. The app book uses the struct as a cache key.

/// A dimension to group by. Open set: a reader keeps a value that it does not know.
public struct UsageDimension: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let agent: UsageDimension = "agent"
    public static let account: UsageDimension = "account"
    public static let item: UsageDimension = "item"
    public static let epic: UsageDimension = "epic"
    public static let project: UsageDimension = "project"
    public static let model: UsageDimension = "model"
    public static let phase: UsageDimension = "phase"
    public static let day: UsageDimension = "day"
    /// Gives the key `{session, subagent}`.
    public static let session: UsageDimension = "session"
    public static let subagent: UsageDimension = "subagent"
    public static let harness: UsageDimension = "harness"
    public static let machine: UsageDimension = "machine"
    /// `main` or `subagent`.
    public static let scope: UsageDimension = "scope"
}

public struct UsageQuery: Hashable, Sendable {
    /// The filter value for a row with no account.
    public static let unknownAccount = "unknown"
    /// The filter value for a row with no agent.
    public static let noAgent = "-"

    public var by: [UsageDimension]
    public var agent, account, item, epic, project, model, phase, harness, machine, session, scope, day: String?
    /// With `item`: the item, its sub-items and its parent links.
    public var tree: Bool
    /// Ask home for the `cost` object. Only a home with the feature `prices` answers it.
    public var cost: Bool
    public var since, until: Date?
    /// The zone of the `day` dimension. Empty: the zone of home.
    public var tz: String?
    public var limit: Int?

    public init(by: [UsageDimension] = [], agent: String? = nil, account: String? = nil, item: String? = nil, epic: String? = nil,
                project: String? = nil, model: String? = nil, phase: String? = nil, harness: String? = nil, machine: String? = nil,
                session: String? = nil, scope: String? = nil, day: String? = nil, tree: Bool = false, cost: Bool = false,
                since: Date? = nil, until: Date? = nil, tz: String? = nil, limit: Int? = nil) {
        self.by = by
        self.agent = agent
        self.account = account
        self.item = item
        self.epic = epic
        self.project = project
        self.model = model
        self.phase = phase
        self.harness = harness
        self.machine = machine
        self.session = session
        self.scope = scope
        self.day = day
        self.tree = tree
        self.cost = cost
        self.since = since
        self.until = until
        self.tz = tz
        self.limit = limit
    }

    /// Dates are RFC 3339 in UTC. An empty value is left out.
    public var queryItems: [URLQueryItem] {
        var out: [URLQueryItem] = []
        func add(_ name: String, _ v: String?) {
            if let v, !v.isEmpty { out.append(URLQueryItem(name: name, value: v)) }
        }
        add("by", by.map(\.rawValue).joined(separator: ","))
        add("agent", agent)
        add("account", account)
        add("item", item)
        add("epic", epic)
        add("project", project)
        add("model", model)
        add("phase", phase)
        add("harness", harness)
        add("machine", machine)
        add("session", session)
        add("scope", scope)
        add("day", day)
        if tree { add("tree", "1") }
        if cost { add("cost", "1") }
        add("since", since.map(Self.time))
        add("until", until.map(Self.time))
        add("tz", tz)
        add("limit", limit.map(String.init))
        return out
    }

    private static func time(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }
}
