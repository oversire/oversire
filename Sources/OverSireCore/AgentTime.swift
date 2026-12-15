import Foundation

// ─── Agent time ─────────────────────────────────────────────────────────────
// The JSON form is in Contract/schema/agent-span.json.
// Each time has milliseconds. The types with a date code it themselves, so the date strategy of the caller has no effect.

/// The kind of a span. Open set: a reader keeps a value that it does not know and counts it as no kind.
public struct AgentSpanKind: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// The wait on the LLM.
    public static let model: AgentSpanKind = "model"
    /// A program on this machine.
    public static let machine: AgentSpanKind = "machine"
    /// A wait on another host.
    public static let remote: AgentSpanKind = "remote"
    /// The agent waits on the user.
    public static let you: AgentSpanKind = "you"
    /// A tool that the harness runs itself.
    public static let tool: AgentSpanKind = "tool"
    /// A session waits on its subagent. Not agent time.
    public static let subagent: AgentSpanKind = "subagent"
}

/// Milliseconds for each counted kind.
public struct AgentTimeSplit: Codable, Hashable, Sendable {
    public var model: Int
    public var machine: Int
    public var remote: Int
    public var you: Int
    public var tool: Int

    public init(model: Int = 0, machine: Int = 0, remote: Int = 0, you: Int = 0, tool: Int = 0) {
        self.model = model
        self.machine = machine
        self.remote = remote
        self.you = you
        self.tool = tool
    }

    /// The sum of the five kinds.
    public var active: Int { model + machine + remote + you + tool }

    /// 0 for `subagent` and for a kind that is not known.
    public subscript(kind: AgentSpanKind) -> Int {
        switch kind {
        case .model: model
        case .machine: machine
        case .remote: remote
        case .you: you
        case .tool: tool
        default: 0
        }
    }
}

/// One stretch of time of one agent.
public struct AgentSpan: Codable, Hashable, Sendable, Identifiable {
    /// `<origin>:<native id>`: claude, hook, cmd or visor.
    public var id: String
    public var start: Date
    public var end: Date
    public var machine: MachineName
    public var harness: String
    /// The harness session id.
    public var session: String
    public var kind: AgentSpanKind
    public var sub: String?
    /// The tool name, or the command head. Never the arguments.
    public var name: String?
    public var host: String?
    /// True when the end of a `you` span is not the time of the decision.
    public var approx: Bool?
    /// transcript, hook or daemon.
    public var source: String
    public var subagent: String?
    public var subagentType: String?
    public var model: String?
    public var turn: Int?
    public var parent: String?
    public var waitsOn: String?
    public var outputTokens: Int?
    public var phase: UsagePhase?
    public var runtime: String?
    public var agent: String?
    public var item: String?
    public var parentItem: String?
    public var project: String?
    public var repo: String?
    /// Exact: task, prompt, ledger, session, worktree. Inferred: parent, epic, action, keys, created, orchestrator, carry. Or manual.
    public var tie: String?

    public init(id: String, start: Date, end: Date, machine: MachineName, harness: String, session: String, kind: AgentSpanKind,
                sub: String? = nil, name: String? = nil, host: String? = nil, approx: Bool? = nil, source: String,
                subagent: String? = nil, subagentType: String? = nil, model: String? = nil, turn: Int? = nil, parent: String? = nil,
                waitsOn: String? = nil, outputTokens: Int? = nil, phase: UsagePhase? = nil, runtime: String? = nil, agent: String? = nil,
                item: String? = nil, parentItem: String? = nil, project: String? = nil, repo: String? = nil, tie: String? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.machine = machine
        self.harness = harness
        self.session = session
        self.kind = kind
        self.sub = sub
        self.name = name
        self.host = host
        self.approx = approx
        self.source = source
        self.subagent = subagent
        self.subagentType = subagentType
        self.model = model
        self.turn = turn
        self.parent = parent
        self.waitsOn = waitsOn
        self.outputTokens = outputTokens
        self.phase = phase
        self.runtime = runtime
        self.agent = agent
        self.item = item
        self.parentItem = parentItem
        self.project = project
        self.repo = repo
        self.tie = tie
    }

    enum CodingKeys: String, CodingKey {
        case id, start, end, machine, harness, session, kind, sub, name, host, approx, source, subagent, subagentType, model, turn, parent,
             waitsOn, outputTokens, phase, runtime, agent, item, parentItem, project, repo, tie
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        start = try c.decodeISO(forKey: .start)
        end = try c.decodeISO(forKey: .end)
        machine = try c.decode(MachineName.self, forKey: .machine)
        harness = try c.decode(String.self, forKey: .harness)
        session = try c.decode(String.self, forKey: .session)
        kind = try c.decode(AgentSpanKind.self, forKey: .kind)
        sub = try c.decodeIfPresent(String.self, forKey: .sub)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        host = try c.decodeIfPresent(String.self, forKey: .host)
        approx = try c.decodeIfPresent(Bool.self, forKey: .approx)
        source = try c.decode(String.self, forKey: .source)
        subagent = try c.decodeIfPresent(String.self, forKey: .subagent)
        subagentType = try c.decodeIfPresent(String.self, forKey: .subagentType)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        turn = try c.decodeIfPresent(Int.self, forKey: .turn)
        parent = try c.decodeIfPresent(String.self, forKey: .parent)
        waitsOn = try c.decodeIfPresent(String.self, forKey: .waitsOn)
        outputTokens = try c.decodeIfPresent(Int.self, forKey: .outputTokens)
        phase = try c.decodeIfPresent(UsagePhase.self, forKey: .phase)
        runtime = try c.decodeIfPresent(String.self, forKey: .runtime)
        agent = try c.decodeIfPresent(String.self, forKey: .agent)
        item = try c.decodeIfPresent(String.self, forKey: .item)
        parentItem = try c.decodeIfPresent(String.self, forKey: .parentItem)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        tie = try c.decodeIfPresent(String.self, forKey: .tie)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeISO(start, forKey: .start)
        try c.encodeISO(end, forKey: .end)
        try c.encode(machine, forKey: .machine)
        try c.encode(harness, forKey: .harness)
        try c.encode(session, forKey: .session)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(sub, forKey: .sub)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(host, forKey: .host)
        try c.encodeIfPresent(approx, forKey: .approx)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(subagent, forKey: .subagent)
        try c.encodeIfPresent(subagentType, forKey: .subagentType)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(turn, forKey: .turn)
        try c.encodeIfPresent(parent, forKey: .parent)
        try c.encodeIfPresent(waitsOn, forKey: .waitsOn)
        try c.encodeIfPresent(outputTokens, forKey: .outputTokens)
        try c.encodeIfPresent(phase, forKey: .phase)
        try c.encodeIfPresent(runtime, forKey: .runtime)
        try c.encodeIfPresent(agent, forKey: .agent)
        try c.encodeIfPresent(item, forKey: .item)
        try c.encodeIfPresent(parentItem, forKey: .parentItem)
        try c.encodeIfPresent(project, forKey: .project)
        try c.encodeIfPresent(repo, forKey: .repo)
        try c.encodeIfPresent(tie, forKey: .tie)
    }
}

/// The body of `POST /v1/spans/rows`. At most 500 rows.
public struct AgentSpanAppend: Codable, Hashable, Sendable {
    public static let maxRows = 500
    public var rows: [AgentSpan]
    public init(rows: [AgentSpan]) { self.rows = rows }
}

public struct AgentSpanAppendResult: Codable, Hashable, Sendable {
    public var accepted: Int
    public var head: Int
    public init(accepted: Int, head: Int) {
        self.accepted = accepted
        self.head = head
    }
}

/// The answer of `GET /v1/spans/rows`.
public struct AgentSpanRowsPage: Codable, Hashable, Sendable {
    public var rows: [AgentSpan]
    public var next: Int
    public var more: Bool
    public init(rows: [AgentSpan], next: Int, more: Bool) {
        self.rows = rows
        self.next = next
        self.more = more
    }
}

/// The body of `POST /v1/spans`: an OverSire command reports its own wait.
public struct AgentSpanReport: Codable, Hashable, Sendable {
    public var harness: String
    public var session: String
    public var start: Date
    public var end: Date
    public var kind: AgentSpanKind
    public var sub: String
    public var name: String
    public var host: String?
    public var subagent: String?

    public init(harness: String, session: String, start: Date, end: Date, kind: AgentSpanKind, sub: String, name: String,
                host: String? = nil, subagent: String? = nil) {
        self.harness = harness
        self.session = session
        self.start = start
        self.end = end
        self.kind = kind
        self.sub = sub
        self.name = name
        self.host = host
        self.subagent = subagent
    }

    enum CodingKeys: String, CodingKey { case harness, session, start, end, kind, sub, name, host, subagent }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        harness = try c.decode(String.self, forKey: .harness)
        session = try c.decode(String.self, forKey: .session)
        start = try c.decodeISO(forKey: .start)
        end = try c.decodeISO(forKey: .end)
        kind = try c.decode(AgentSpanKind.self, forKey: .kind)
        sub = try c.decode(String.self, forKey: .sub)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decodeIfPresent(String.self, forKey: .host)
        subagent = try c.decodeIfPresent(String.self, forKey: .subagent)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(harness, forKey: .harness)
        try c.encode(session, forKey: .session)
        try c.encodeISO(start, forKey: .start)
        try c.encodeISO(end, forKey: .end)
        try c.encode(kind, forKey: .kind)
        try c.encode(sub, forKey: .sub)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(host, forKey: .host)
        try c.encodeIfPresent(subagent, forKey: .subagent)
    }
}

/// The answer of `GET /v1/items/{key}/spans`: the spans in start order.
public struct AgentSpanPage: Codable, Hashable, Sendable {
    public var spans: [AgentSpan]
    public var next: Int
    public var more: Bool
    public init(spans: [AgentSpan], next: Int, more: Bool) {
        self.spans = spans
        self.next = next
        self.more = more
    }
}

/// The body of `POST /v1/spans/ties`: a manual tie, or an untie. `item` is required when `untie` is absent.
public struct AgentSpanTieRequest: Codable, Hashable, Sendable {
    public var item: String?
    /// The harness session id, or a unique prefix of 8 or more characters.
    public var session: String
    /// `main` or a subagent id. Absent: all agents.
    public var agent: String?
    public var since: Date?
    public var until: Date?
    public var untie: Bool?

    public init(item: String? = nil, session: String, agent: String? = nil, since: Date? = nil, until: Date? = nil, untie: Bool? = nil) {
        self.item = item
        self.session = session
        self.agent = agent
        self.since = since
        self.until = until
        self.untie = untie
    }

    enum CodingKeys: String, CodingKey { case item, session, agent, since, until, untie }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try c.decodeIfPresent(String.self, forKey: .item)
        session = try c.decode(String.self, forKey: .session)
        agent = try c.decodeIfPresent(String.self, forKey: .agent)
        since = try c.decodeISOIfPresent(forKey: .since)
        until = try c.decodeISOIfPresent(forKey: .until)
        untie = try c.decodeIfPresent(Bool.self, forKey: .untie)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(item, forKey: .item)
        try c.encode(session, forKey: .session)
        try c.encodeIfPresent(agent, forKey: .agent)
        try c.encodeISOIfPresent(since, forKey: .since)
        try c.encodeISOIfPresent(until, forKey: .until)
        try c.encodeIfPresent(untie, forKey: .untie)
    }
}

/// The answer of `POST /v1/spans/ties`: the count of the rows that the request changed.
public struct AgentSpanTieResult: Codable, Hashable, Sendable {
    public var item: String?
    /// The full harness session id.
    public var session: String
    public var spans: Int
    public var usage: Int

    public init(item: String? = nil, session: String, spans: Int, usage: Int) {
        self.item = item
        self.session = session
        self.spans = spans
        self.usage = usage
    }
}

/// The untied time of one session.
public struct AgentUntiedSession: Codable, Hashable, Sendable {
    public var session: String
    public var harness: String
    public var machine: MachineName
    public var repo: String?
    public var agents: Int
    public var spans: Int
    public var first: Date
    public var last: Date
    public var activeMs: Int
    public var time: AgentTimeSplit

    public init(session: String, harness: String, machine: MachineName, repo: String? = nil, agents: Int, spans: Int, first: Date, last: Date,
                activeMs: Int, time: AgentTimeSplit) {
        self.session = session
        self.harness = harness
        self.machine = machine
        self.repo = repo
        self.agents = agents
        self.spans = spans
        self.first = first
        self.last = last
        self.activeMs = activeMs
        self.time = time
    }

    enum CodingKeys: String, CodingKey { case session, harness, machine, repo, agents, spans, first, last, activeMs, time }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        session = try c.decode(String.self, forKey: .session)
        harness = try c.decode(String.self, forKey: .harness)
        machine = try c.decode(MachineName.self, forKey: .machine)
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        agents = try c.decode(Int.self, forKey: .agents)
        spans = try c.decode(Int.self, forKey: .spans)
        first = try c.decodeISO(forKey: .first)
        last = try c.decodeISO(forKey: .last)
        activeMs = try c.decode(Int.self, forKey: .activeMs)
        time = try c.decode(AgentTimeSplit.self, forKey: .time)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(session, forKey: .session)
        try c.encode(harness, forKey: .harness)
        try c.encode(machine, forKey: .machine)
        try c.encodeIfPresent(repo, forKey: .repo)
        try c.encode(agents, forKey: .agents)
        try c.encode(spans, forKey: .spans)
        try c.encodeISO(first, forKey: .first)
        try c.encodeISO(last, forKey: .last)
        try c.encode(activeMs, forKey: .activeMs)
        try c.encode(time, forKey: .time)
    }
}

/// The answer of `GET /v1/spans/untied`: the largest first. `activeMs` counts all sessions that agree with the query.
public struct AgentUntiedPage: Codable, Hashable, Sendable {
    public static let maxSessions = 200
    public var sessions: [AgentUntiedSession]
    public var activeMs: Int

    public init(sessions: [AgentUntiedSession], activeMs: Int) {
        self.sessions = sessions
        self.activeMs = activeMs
    }
}

/// The waits of one kind and one sub-kind. With an even count, the median is the mean of the two middle values.
public struct AgentWaitStats: Codable, Hashable, Sendable {
    public var count: Int
    public var totalMs: Int
    public var medianMs: Int
    public var longestMs: Int
    public var longestName: String?

    public init(count: Int = 0, totalMs: Int = 0, medianMs: Int = 0, longestMs: Int = 0, longestName: String? = nil) {
        self.count = count
        self.totalMs = totalMs
        self.medianMs = medianMs
        self.longestMs = longestMs
        self.longestName = longestName
    }
}

/// The answer of `GET /v1/items/{key}/time`.
public struct AgentTimePage: Codable, Hashable, Sendable {
    public var key: String
    public var total: AgentTimeSplit
    public var activeMs: Int
    public var idleMs: Int
    public var openMs: Int
    public var first: Date?
    public var last: Date?
    /// The part of `total.you` from spans with `approx`.
    public var approxMs: Int?
    public var phases: [Phase]
    public var items: [ItemRow]
    public var agents: [AgentRow]
    public var machine: [SubMs]
    public var remote: [SubMs]
    /// At most 10.
    public var longest: [AgentSpan]
    public var waits: Waits
    /// Only with the wall time.
    public var wall: Wall?

    public init(key: String, total: AgentTimeSplit, activeMs: Int, idleMs: Int, openMs: Int, first: Date? = nil, last: Date? = nil,
                approxMs: Int? = nil, phases: [Phase] = [], items: [ItemRow] = [], agents: [AgentRow] = [], machine: [SubMs] = [],
                remote: [SubMs] = [], longest: [AgentSpan] = [], waits: Waits = Waits(), wall: Wall? = nil) {
        self.key = key
        self.total = total
        self.activeMs = activeMs
        self.idleMs = idleMs
        self.openMs = openMs
        self.first = first
        self.last = last
        self.approxMs = approxMs
        self.phases = phases
        self.items = items
        self.agents = agents
        self.machine = machine
        self.remote = remote
        self.longest = longest
        self.waits = waits
        self.wall = wall
    }

    enum CodingKeys: String, CodingKey {
        case key, total, activeMs, idleMs, openMs, first, last, approxMs, phases, items, agents, machine, remote, longest, waits, wall
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        total = try c.decode(AgentTimeSplit.self, forKey: .total)
        activeMs = try c.decode(Int.self, forKey: .activeMs)
        idleMs = try c.decode(Int.self, forKey: .idleMs)
        openMs = try c.decode(Int.self, forKey: .openMs)
        first = try c.decodeISOIfPresent(forKey: .first)
        last = try c.decodeISOIfPresent(forKey: .last)
        approxMs = try c.decodeIfPresent(Int.self, forKey: .approxMs)
        phases = try c.decode([Phase].self, forKey: .phases)
        items = try c.decode([ItemRow].self, forKey: .items)
        agents = try c.decode([AgentRow].self, forKey: .agents)
        machine = try c.decode([SubMs].self, forKey: .machine)
        remote = try c.decode([SubMs].self, forKey: .remote)
        longest = try c.decode([AgentSpan].self, forKey: .longest)
        waits = try c.decode(Waits.self, forKey: .waits)
        wall = try c.decodeIfPresent(Wall.self, forKey: .wall)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(total, forKey: .total)
        try c.encode(activeMs, forKey: .activeMs)
        try c.encode(idleMs, forKey: .idleMs)
        try c.encode(openMs, forKey: .openMs)
        try c.encodeISOIfPresent(first, forKey: .first)
        try c.encodeISOIfPresent(last, forKey: .last)
        try c.encodeIfPresent(approxMs, forKey: .approxMs)
        try c.encode(phases, forKey: .phases)
        try c.encode(items, forKey: .items)
        try c.encode(agents, forKey: .agents)
        try c.encode(machine, forKey: .machine)
        try c.encode(remote, forKey: .remote)
        try c.encode(longest, forKey: .longest)
        try c.encode(waits, forKey: .waits)
        try c.encodeIfPresent(wall, forKey: .wall)
    }

    /// `AgentTimePhase`: the time of one phase.
    public struct Phase: Codable, Hashable, Sendable {
        public var phase: UsagePhase
        public var time: AgentTimeSplit
        public init(phase: UsagePhase, time: AgentTimeSplit) {
            self.phase = phase
            self.time = time
        }
    }

    /// `AgentTimeItem`: the time of one item. `item` "" is not tied.
    public struct ItemRow: Codable, Hashable, Sendable {
        public var item: String
        public var time: AgentTimeSplit
        public var activeMs: Int
        public var openMs: Int
        public var first: Date?
        public var last: Date?
        /// The tie with the most time in the row.
        public var tie: String?
        public var wallMs: Int?
        public var aloneMs: Int?

        public init(item: String, time: AgentTimeSplit, activeMs: Int, openMs: Int, first: Date? = nil, last: Date? = nil, tie: String? = nil,
                    wallMs: Int? = nil, aloneMs: Int? = nil) {
            self.item = item
            self.time = time
            self.activeMs = activeMs
            self.openMs = openMs
            self.first = first
            self.last = last
            self.tie = tie
            self.wallMs = wallMs
            self.aloneMs = aloneMs
        }

        enum CodingKeys: String, CodingKey { case item, time, activeMs, openMs, first, last, tie, wallMs, aloneMs }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            item = try c.decode(String.self, forKey: .item)
            time = try c.decode(AgentTimeSplit.self, forKey: .time)
            activeMs = try c.decode(Int.self, forKey: .activeMs)
            openMs = try c.decode(Int.self, forKey: .openMs)
            first = try c.decodeISOIfPresent(forKey: .first)
            last = try c.decodeISOIfPresent(forKey: .last)
            tie = try c.decodeIfPresent(String.self, forKey: .tie)
            wallMs = try c.decodeIfPresent(Int.self, forKey: .wallMs)
            aloneMs = try c.decodeIfPresent(Int.self, forKey: .aloneMs)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(item, forKey: .item)
            try c.encode(time, forKey: .time)
            try c.encode(activeMs, forKey: .activeMs)
            try c.encode(openMs, forKey: .openMs)
            try c.encodeISOIfPresent(first, forKey: .first)
            try c.encodeISOIfPresent(last, forKey: .last)
            try c.encodeIfPresent(tie, forKey: .tie)
            try c.encodeIfPresent(wallMs, forKey: .wallMs)
            try c.encodeIfPresent(aloneMs, forKey: .aloneMs)
        }
    }

    /// `AgentTimeAgent`: one lane for each agent. No `subagent`: the main session.
    public struct AgentRow: Codable, Hashable, Sendable {
        public var session: String
        public var subagent: String?
        public var subagentType: String?
        public var model: String?
        public var item: String?
        public var phase: UsagePhase
        public var time: AgentTimeSplit
        public var first: Date
        public var last: Date
        public var spans: Int

        public init(session: String, subagent: String? = nil, subagentType: String? = nil, model: String? = nil, item: String? = nil,
                    phase: UsagePhase, time: AgentTimeSplit, first: Date, last: Date, spans: Int) {
            self.session = session
            self.subagent = subagent
            self.subagentType = subagentType
            self.model = model
            self.item = item
            self.phase = phase
            self.time = time
            self.first = first
            self.last = last
            self.spans = spans
        }

        enum CodingKeys: String, CodingKey { case session, subagent, subagentType, model, item, phase, time, first, last, spans }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            session = try c.decode(String.self, forKey: .session)
            subagent = try c.decodeIfPresent(String.self, forKey: .subagent)
            subagentType = try c.decodeIfPresent(String.self, forKey: .subagentType)
            model = try c.decodeIfPresent(String.self, forKey: .model)
            item = try c.decodeIfPresent(String.self, forKey: .item)
            phase = try c.decode(UsagePhase.self, forKey: .phase)
            time = try c.decode(AgentTimeSplit.self, forKey: .time)
            first = try c.decodeISO(forKey: .first)
            last = try c.decodeISO(forKey: .last)
            spans = try c.decode(Int.self, forKey: .spans)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(session, forKey: .session)
            try c.encodeIfPresent(subagent, forKey: .subagent)
            try c.encodeIfPresent(subagentType, forKey: .subagentType)
            try c.encodeIfPresent(model, forKey: .model)
            try c.encodeIfPresent(item, forKey: .item)
            try c.encode(phase, forKey: .phase)
            try c.encode(time, forKey: .time)
            try c.encodeISO(first, forKey: .first)
            try c.encodeISO(last, forKey: .last)
            try c.encode(spans, forKey: .spans)
        }
    }

    /// `AgentTimeSub`: one row of Machine by command or Remote by source.
    public struct SubMs: Codable, Hashable, Sendable {
        public var sub: String
        public var host: String?
        public var ms: Int
        public init(sub: String, host: String? = nil, ms: Int) {
            self.sub = sub
            self.host = host
            self.ms = ms
        }
    }

    /// `AgentTimeWaits`: the waits on you.
    public struct Waits: Codable, Hashable, Sendable {
        public var approvals: AgentWaitStats
        public var questions: AgentWaitStats
        public var reviews: AgentWaitStats?
        public init(approvals: AgentWaitStats = AgentWaitStats(), questions: AgentWaitStats = AgentWaitStats(), reviews: AgentWaitStats? = nil) {
            self.approvals = approvals
            self.questions = questions
            self.reviews = reviews
        }
    }

    /// `AgentTimeWall`: the wall clock. Each millisecond counts once.
    public struct Wall: Codable, Hashable, Sendable {
        public var wallMs: Int
        public var agentMs: Int
        /// agentMs / wallMs.
        public var parallel: Double
        public var blockedMs: Int
        public var idleMs: Int
        public var time: AgentTimeSplit
        public var atWork: [AtWork]
        public init(wallMs: Int, agentMs: Int, parallel: Double, blockedMs: Int, idleMs: Int, time: AgentTimeSplit, atWork: [AtWork]) {
            self.wallMs = wallMs
            self.agentMs = agentMs
            self.parallel = parallel
            self.blockedMs = blockedMs
            self.idleMs = idleMs
            self.time = time
            self.atWork = atWork
        }
    }

    /// `AgentAtWork`: a stretch with the same count of agents at work.
    public struct AtWork: Codable, Hashable, Sendable {
        public var start: Date
        public var end: Date
        public var agents: Int
        /// Each agent at work waits on you.
        public var blocked: Bool

        public init(start: Date, end: Date, agents: Int, blocked: Bool) {
            self.start = start
            self.end = end
            self.agents = agents
            self.blocked = blocked
        }

        enum CodingKeys: String, CodingKey { case start, end, agents, blocked }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            start = try c.decodeISO(forKey: .start)
            end = try c.decodeISO(forKey: .end)
            agents = try c.decode(Int.self, forKey: .agents)
            blocked = try c.decode(Bool.self, forKey: .blocked)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeISO(start, forKey: .start)
            try c.encodeISO(end, forKey: .end)
            try c.encode(agents, forKey: .agents)
            try c.encode(blocked, forKey: .blocked)
        }
    }
}

// Millisecond times. A rounded millisecond count gives the same text after each round trip.
nonisolated(unsafe) private let isoSeconds: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

func isoMillis(_ d: Date) -> String {
    let ms = (d.timeIntervalSince1970 * 1000).rounded()
    let sec = (ms / 1000).rounded(.down)
    let s = isoSeconds.string(from: Date(timeIntervalSince1970: sec))
    return String(s.dropLast()) + String(format: ".%03dZ", Int(ms - sec * 1000))
}

extension KeyedDecodingContainer {
    func decodeISO(forKey key: Key) throws -> Date {
        let s = try decode(String.self, forKey: key)
        guard let d = parseISO(s) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "not an ISO 8601 time: \(s)")
        }
        return d
    }

    func decodeISOIfPresent(forKey key: Key) throws -> Date? {
        try contains(key) && !decodeNil(forKey: key) ? decodeISO(forKey: key) : nil
    }
}

extension KeyedEncodingContainer {
    mutating func encodeISO(_ d: Date, forKey key: Key) throws { try encode(isoMillis(d), forKey: key) }

    mutating func encodeISOIfPresent(_ d: Date?, forKey key: Key) throws {
        if let d { try encodeISO(d, forKey: key) }
    }
}
