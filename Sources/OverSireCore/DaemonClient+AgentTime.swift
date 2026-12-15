import Foundation

// The agent time of an item on the home daemon (agent-span.json). A member forwards the read to home.
// An old daemon answers 404: `ProviderError.notFound`. A 400, 409 or 503 keeps the daemon text: `.vendor(code:message:)`.

/// The query of `GET /v1/items/{key}/time`.
public struct AgentTimeQuery: Hashable, Sendable {
    public var key: String
    /// The sub-items, or the items of an epic, and the spans with no item of the same sessions.
    public var tree: Bool
    public var wall: Bool
    /// "" all agents, "main" the main session, any other value a subagent id.
    public var agent: String
    public var since: Date?
    public var until: Date?

    public init(key: String, tree: Bool = false, wall: Bool = false, agent: String = "", since: Date? = nil, until: Date? = nil) {
        self.key = key
        self.tree = tree
        self.wall = wall
        self.agent = agent
        self.since = since
        self.until = until
    }

    public var queryItems: [URLQueryItem] {
        var out: [URLQueryItem] = []
        if tree { out.append(URLQueryItem(name: "tree", value: "1")) }
        if wall { out.append(URLQueryItem(name: "wall", value: "1")) }
        if !agent.isEmpty { out.append(URLQueryItem(name: "agent", value: agent)) }
        if let since { out.append(URLQueryItem(name: "since", value: isoMillis(since))) }
        if let until { out.append(URLQueryItem(name: "until", value: isoMillis(until))) }
        return out
    }
}

/// The query of `GET /v1/items/{key}/spans`.
public struct AgentSpanQuery: Hashable, Sendable {
    public var key: String
    public var tree: Bool
    /// "" all agents, "main" the main session, any other value a subagent id.
    public var agent: String
    public var since: Date?
    public var until: Date?

    public init(key: String, tree: Bool = false, agent: String = "", since: Date? = nil, until: Date? = nil) {
        self.key = key
        self.tree = tree
        self.agent = agent
        self.since = since
        self.until = until
    }

    public var queryItems: [URLQueryItem] {
        AgentTimeQuery(key: key, tree: tree, agent: agent, since: since, until: until).queryItems
    }
}

extension DaemonClient {
    public static let agentSpanLimit = 1000

    public func agentTime(_ q: AgentTimeQuery) async throws -> AgentTimePage {
        try await get("/v1/items/\(Self.escape(q.key))/time" + Self.encoded(q.queryItems))
    }

    /// One page of spans: the rows after the seq `after`. Two pages are not one start order.
    public func agentSpans(_ q: AgentSpanQuery, after: Int?) async throws -> AgentSpanPage {
        var items = q.queryItems
        if let after, after > 0 { items.append(URLQueryItem(name: "after", value: String(after))) }
        items.append(URLQueryItem(name: "limit", value: String(Self.agentSpanLimit)))
        return try await get("/v1/items/\(Self.escape(q.key))/spans" + Self.encoded(items))
    }

    private static func encoded(_ items: [URLQueryItem]) -> String {
        guard !items.isEmpty else { return "" }
        var c = URLComponents()
        c.queryItems = items
        // Go reads "+" in a query as a space.
        return "?" + (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }
}
