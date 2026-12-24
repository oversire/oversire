import Foundation

// ─── Queue autopilot ─────────────────────────────────────────────────────────
// The Autopilot switch of each project (OVERSIRE-1097). Three synced records (store.json): the switch of a project,
// one record for each item that autopilot took, and the global pause. The data of the autopilot.* app calls is at the end.

/// The Autopilot switch of one project (store.json QueueAutopilot). The id is the store key of the project.
/// The user and agents write it through the autopilot actions. The engine writes it only when a scope is done.
public struct QueueAutopilot: StoreRecord {
    public static let collection = "queue-autopilot"

    public enum Mode: String, Codable, Sendable { case on, off }
    public enum Plans: String, Codable, Sendable, CaseIterable { case auto, review }

    /// The items that autopilot takes: the ready items of one epic, or a list of keys. No value: the whole project, and it stays on.
    public struct Scope: Codable, Hashable, Sendable {
        public var epic: String?
        public var keys: [String]?

        public init(epic: String? = nil, keys: [String]? = nil) {
            self.epic = epic
            self.keys = keys
        }
    }

    public let project: String          // ProjectRef.storeKey
    public var identifier: String
    public var mode: Mode
    /// The end of the pause. Nil or in the past: no pause. The mode stays on during a pause.
    public var pausedUntil: Date?
    public var scope: Scope?
    /// Nil: auto.
    public var plans: Plans?
    /// Agents turn autopilot on with no question. Nil: false.
    public var agentsMay: Bool?
    /// The last turn on.
    public var since: Date?
    /// The question of an agent to turn autopilot on, and its answer. The daemon writes it.
    public var ask: Ask?
    /// `human`, or the name of the agent, of the last change.
    public var by: String?
    public var updatedAt: Date

    public var id: String { project }

    /// What an agent asks for. `at` is the time of the question, or of the answer.
    public struct Ask: Codable, Hashable, Sendable {
        public var agent: String
        public var at: Date
        public var state: QueueAutopilotStatus.Ask.State
        public var slots: Int?
        public var epic: String?
        public var keys: [String]?
        public var plans: Plans?

        public init(agent: String, at: Date, state: QueueAutopilotStatus.Ask.State, slots: Int? = nil, epic: String? = nil,
                    keys: [String]? = nil, plans: Plans? = nil) {
            self.agent = agent
            self.at = at
            self.state = state
            self.slots = slots
            self.epic = epic
            self.keys = keys
            self.plans = plans
        }
    }

    public init(project: String, identifier: String, mode: Mode = .off, pausedUntil: Date? = nil, scope: Scope? = nil, plans: Plans? = nil,
                agentsMay: Bool? = nil, since: Date? = nil, by: String? = nil, updatedAt: Date, ask: Ask? = nil) {
        self.ask = ask
        self.project = project
        self.identifier = identifier
        self.mode = mode
        self.pausedUntil = pausedUntil
        self.scope = scope
        self.plans = plans
        self.agentsMay = agentsMay
        self.since = since
        self.by = by
        self.updatedAt = updatedAt
    }
}

/// The step of an item in autopilot: the Plan runbook, the Ship runbook, or the local merge and the close.
public enum QueueAutopilotStep: String, Codable, Hashable, Sendable { case plan, ship, merge }

/// Why autopilot stopped an item (store.json QueueAutopilotItem.stop). An open set: a value that this app does not know keeps its raw value.
public struct QueueAutopilotStop: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// A gate waits for you.
    public static let decision: QueueAutopilotStop = "decision"
    /// A failed test.
    public static let blocked: QueueAutopilotStop = "blocked"
    public static let reviewGaps: QueueAutopilotStop = "review-gaps"
    /// A step ended with no verdict.
    public static let stepEnded: QueueAutopilotStop = "step-ended"
    public static let mergeConflict: QueueAutopilotStop = "merge-conflict"
    public static let accountLimit: QueueAutopilotStop = "account-limit"
    public static let startFailed: QueueAutopilotStop = "start-failed"
    /// The plan stops for you.
    public static let planReview: QueueAutopilotStop = "plan-review"

    /// The reason in a sentence, for example "a merge conflict".
    public var label: String {
        switch self {
        case .decision: return "a decision"
        case .blocked: return "a failed test"
        case .reviewGaps: return "review gaps"
        case .stepEnded: return "a step with no verdict"
        case .mergeConflict: return "a merge conflict"
        case .accountLimit: return "an account limit"
        case .startFailed: return "a failed start"
        case .planReview: return "a plan review"
        default: return rawValue
        }
    }
}

/// One item that autopilot took (store.json QueueAutopilotItem). The id is the item key. The automation owner writes it.
public struct QueueAutopilotItem: StoreRecord {
    public static let collection = "queue-autopilot-items"

    public enum State: String, Codable, Sendable { case running, waits, stopped, merged, skipped }

    public let key: String
    public var project: String          // the store key of the project
    public var step: QueueAutopilotStep
    public var state: State
    /// Set when the state is stopped.
    public var stop: QueueAutopilotStop?
    /// A short note on the stop or the wait. No agent text.
    public var note: String?
    /// The RunbookRun id of the step.
    public var run: String?
    public var startedAt: Date
    public var updatedAt: Date

    public var id: String { key }

    public init(key: String, project: String, step: QueueAutopilotStep, state: State, stop: QueueAutopilotStop? = nil, note: String? = nil,
                run: String? = nil, startedAt: Date, updatedAt: Date) {
        self.key = key
        self.project = project
        self.step = step
        self.state = state
        self.stop = stop
        self.note = note
        self.run = run
        self.startedAt = startedAt
        self.updatedAt = updatedAt
    }
}

/// The global pause of autopilot in all projects (store.json QueueAutopilotGlobal). One record, with the id `all`.
/// The user and agents write it through autopilot.pauseAll and autopilot.resumeAll. The engine does not write it.
public struct QueueAutopilotGlobal: StoreRecord {
    public static let collection = "queue-autopilot-global"
    /// The only id of the collection.
    public static let id = "all"

    /// The end of the global pause. Nil or in the past: no global pause.
    /// The global pause wins over the state of each project, and the switches stay.
    public var pausedUntil: Date?
    /// The pause spec that the user chose, for example `until mon`.
    public var spec: String?
    /// `human`, or the name of the agent, of the last change.
    public var by: String?
    public var updatedAt: Date

    public var id: String { Self.id }

    public init(pausedUntil: Date? = nil, spec: String? = nil, by: String? = nil, updatedAt: Date) {
        self.pausedUntil = pausedUntil
        self.spec = spec
        self.by = by
        self.updatedAt = updatedAt
    }

    /// The end of the global pause when it is after `now`. Nil: no global pause.
    public func pausedUntil(at now: Date) -> Date? {
        guard let pausedUntil, pausedUntil > now else { return nil }
        return pausedUntil
    }

    private enum CodingKeys: String, CodingKey { case id, pausedUntil, spec, by, updatedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decodeIfPresent(String.self, forKey: .id) == Self.id else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "The global record has the id \(Self.id)")
        }
        pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        spec = try c.decodeIfPresent(String.self, forKey: .spec)
        by = try c.decodeIfPresent(String.self, forKey: .by)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.id, forKey: .id)
        try c.encodeIfPresent(pausedUntil, forKey: .pausedUntil)
        try c.encodeIfPresent(spec, forKey: .spec)
        try c.encodeIfPresent(by, forKey: .by)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// The state of the switch of a project now.
public enum QueueAutopilotPhase: Equatable, Sendable {
    case on
    /// `all`: the global pause holds, not the pause of the project.
    case paused(until: Date, all: Bool)
    case off
}

extension QueueAutopilot {
    /// The phase at `now`. The mode stays on during a global pause, so autopilot comes back by itself at the time.
    /// When the project pause ends later than the global pause, the project pause holds (`all` is false).
    public func phase(at now: Date, global: QueueAutopilotGlobal? = nil) -> QueueAutopilotPhase {
        guard mode == .on else { return .off }
        let all = global?.pausedUntil(at: now)
        let mine = pausedUntil.flatMap { $0 > now ? $0 : nil }
        switch (all, mine) {
        case (nil, nil): return .on
        case (let a?, let m?): return m > a ? .paused(until: m, all: false) : .paused(until: a, all: true)
        case (let a?, nil): return .paused(until: a, all: true)
        case (nil, let m?): return .paused(until: m, all: false)
        }
    }
}

/// The pause specs of the header menu, the "Pause all" menu and the CLI.
public enum QueueAutopilotPause {
    public struct BadSpec: LocalizedError, Equatable {
        public init() {}
        public var errorDescription: String? { "Give 1h to 72h, 1d to 7d, until HH:MM, until tomorrow, or until mon to sun." }
    }

    /// The same specs as the check of the CLI: 1h to 72h, 1d to 7d, until H:MM, until tomorrow, until mon to sun.
    public static let menu: [(spec: String, title: String)] = [
        ("1h", "1 hour"), ("4h", "4 hours"), ("until tomorrow", "Until tomorrow 09:00"), ("1d", "1 day"), ("until mon", "Until Monday 09:00"),
    ]

    /// The end of a pause spec, from `now`. The forms are the same as the check of the CLI.
    public static func until(_ spec: String, now: Date, calendar: Calendar) throws -> Date {
        let s = spec.trimmingCharacters(in: .whitespaces).lowercased()
        if let m = s.wholeMatch(of: /([1-9]|[1-6][0-9]|7[0-2])h/) { return now.addingTimeInterval(TimeInterval(Int(m.1) ?? 0) * 3600) }
        if let m = s.wholeMatch(of: /([1-7])d/) { return now.addingTimeInterval(TimeInterval(Int(m.1) ?? 0) * 86400) }
        let day = calendar.startOfDay(for: now)
        func at(_ d: Date, _ hour: Int, _ minute: Int) -> Date? { calendar.date(byAdding: .minute, value: hour * 60 + minute, to: d) }
        if let m = s.wholeMatch(of: /until ([01]?[0-9]|2[0-3]):([0-5][0-9])/) {
            guard let h = Int(m.1), let min = Int(m.2), let today = at(day, h, min) else { throw BadSpec() }
            return today > now ? today : calendar.date(byAdding: .day, value: 1, to: today) ?? today
        }
        if s == "until tomorrow" { return at(calendar.date(byAdding: .day, value: 1, to: day) ?? day, 9, 0) ?? now }
        if let m = s.wholeMatch(of: /until (mon|tue|wed|thu|fri|sat|sun)/) {
            let want = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"].firstIndex(of: String(m.1)).map { $0 + 1 }
            for d in 0...7 {
                guard let date = calendar.date(byAdding: .day, value: d, to: day), calendar.component(.weekday, from: date) == want,
                      let nine = at(date, 9, 0), nine > now else { continue }
                return nine
            }
        }
        throw BadSpec()
    }
}

/// Why a new start waits for an agent. The account is at its limit (layer 4), or the pace holds it (OVERSIRE-1145).
public enum QueueAutopilotHoldWhy: String, Codable, Sendable {
    case limit, ahead, reserve, failed

    /// The sentence of a hold, as the queue page shows it. `until` is the end of the hold, or nil.
    public func text(_ agents: String, until: String?) -> String {
        let t = until.map { " until \($0)" } ?? ""
        let reset = until.map { " until the reset at \($0)" } ?? ""
        switch self {
        case .limit: return "\(agents) is at its account limit\(t). A new start that uses it waits for the reset."
        case .ahead: return "\(agents) is ahead of the pace\(t). A new start that uses it waits."
        case .reserve: return "\(agents) is at your reserve\(reset). A new start that uses it waits."
        case .failed: return "OverSire cannot read the pace of \(agents). A new start that uses it waits."
        }
    }
}

/// The steps that autopilot runs for an item: plan then ship (an item with no spec), or ship only.
public enum QueueAutopilotRun: String, Codable, Hashable, Sendable { case planShip = "plan-ship", ship }

/// The data of the app calls autopilot.get, autopilot.set, autopilot.pause and autopilot.resume (app-call.json AutopilotStatus):
/// the Autopilot switch of one project and what runs. `project` is the identifier of the project, for example OVERSIRE.
public struct QueueAutopilotStatus: Codable, Hashable, Sendable {
    /// on: autopilot takes the ready items. paused: a pause holds, no new item starts. off: the switch is off.
    public enum State: String, Codable, Hashable, Sendable { case on, paused, off }
    /// Which pause holds when the state is paused: the pause of the project, or the global pause.
    public enum PausedBy: String, Codable, Hashable, Sendable { case project, all }

    /// The ask of an agent to turn autopilot on, while it waits or just after you answered.
    public struct Ask: Codable, Hashable, Sendable {
        public enum State: String, Codable, Hashable, Sendable { case waits, confirmed, declined }

        public var state: State
        /// The agent that asked.
        public var agent: String
        public var at: Date?

        public init(state: State, agent: String, at: Date? = nil) {
            self.state = state
            self.agent = agent
            self.at = at
        }
    }

    /// One item in a slot.
    public struct Running: Codable, Hashable, Sendable {
        public var key: String
        public var step: QueueAutopilotStep?
        /// The Runbook id of the step.
        public var runbook: String?
        /// The number of the step in the runbook, from 1.
        public var position: Int?
        /// The number of steps in the runbook.
        public var steps: Int?
        public var stepName: String?
        public var agent: String?
        /// The worktree group of the item.
        public var group: String?
        public var since: Date?

        public init(key: String, step: QueueAutopilotStep? = nil, runbook: String? = nil, position: Int? = nil, steps: Int? = nil,
                    stepName: String? = nil, agent: String? = nil, group: String? = nil, since: Date? = nil) {
            self.key = key
            self.step = step
            self.runbook = runbook
            self.position = position
            self.steps = steps
            self.stepName = stepName
            self.agent = agent
            self.group = group
            self.since = since
        }
    }

    /// One item that waits for you.
    public struct NeedsYou: Codable, Hashable, Sendable {
        public var key: String
        public var step: QueueAutopilotStep?
        public var reason: QueueAutopilotStop?
        public var note: String?

        public init(key: String, step: QueueAutopilotStep? = nil, reason: QueueAutopilotStop? = nil, note: String? = nil) {
            self.key = key
            self.step = step
            self.reason = reason
            self.note = note
        }
    }

    /// An agent that holds the new starts: its account is at its limit, or the pace holds it (OVERSIRE-1145). Autopilot
    /// starts no run that uses it until the end of the hold.
    public struct Limited: Codable, Hashable, Sendable {
        public var agent: String
        /// The end of the hold: the reset, or the time when the account is back on pace.
        public var resetsAt: Date?
        /// Nil: the account is at its limit.
        public var why: QueueAutopilotHoldWhy?

        public init(agent: String, resetsAt: Date? = nil, why: QueueAutopilotHoldWhy? = nil) {
            self.agent = agent
            self.resetsAt = resetsAt
            self.why = why
        }
    }

    /// One step that waits for the end of a hold on one of its agents.
    public struct Hold: Codable, Hashable, Sendable {
        public var step: QueueAutopilotStep
        public var agents: [String]
        public var until: Date?

        public init(step: QueueAutopilotStep, agents: [String], until: Date? = nil) {
            self.step = step
            self.agents = agents
            self.until = until
        }
    }

    /// One item that autopilot merged today.
    public struct Merged: Codable, Hashable, Sendable {
        /// code: the item had a spec. plan+code: autopilot made the plan too.
        public enum What: String, Codable, Hashable, Sendable { case code, planCode = "plan+code" }

        public var key: String
        public var what: What?
        public var at: Date?
        /// Seconds from the start to the merge.
        public var took: Int?

        public init(key: String, what: What? = nil, at: Date? = nil, took: Int? = nil) {
            self.key = key
            self.what = what
            self.at = at
            self.took = took
        }
    }

    /// One item that starts when a slot is free.
    public struct Next: Codable, Hashable, Sendable {
        /// Why the item is at this place of the order.
        public enum Why: String, Codable, Hashable, Sendable { case critical, slack, pinned }

        public var key: String
        public var why: Why?
        /// The slack of the item in days, when `why` is slack.
        public var slack: Int?
        public var run: QueueAutopilotRun?

        public init(key: String, why: Why? = nil, slack: Int? = nil, run: QueueAutopilotRun? = nil) {
            self.key = key
            self.why = why
            self.slack = slack
            self.run = run
        }
    }

    public var project: String
    public var name: String?
    public var state: State
    public var pausedBy: PausedBy?
    /// The end of the pause that holds.
    public var until: Date?
    /// The end of the global pause, also when the project is off.
    public var allPausedUntil: Date?
    /// The last turn on.
    public var since: Date?
    public var slots: Int
    public var busy: Int?
    public var plans: QueueAutopilot.Plans?
    public var scope: QueueAutopilot.Scope?
    public var agentsMay: Bool?
    /// The machine of the home daemon, where autopilot runs.
    public var runsOn: String?
    /// Why autopilot waits.
    public var note: String?
    public var ask: Ask?
    public var running: [Running]?
    public var needsYou: [NeedsYou]?
    public var limited: [Limited]?
    public var holds: [Hold]?
    public var mergedToday: [Merged]?
    public var next: [Next]?
    public var ready: Int?
    public var waiting: Int?
    /// A day, YYYY-MM-DD. A Date does not decode this form with the `.iso8601` strategy.
    public var forecastEnd: String?
    /// Why on does not apply.
    public var refusal: String?

    public init(project: String, name: String? = nil, state: State, pausedBy: PausedBy? = nil, until: Date? = nil, allPausedUntil: Date? = nil,
                since: Date? = nil, slots: Int, busy: Int? = nil, plans: QueueAutopilot.Plans? = nil, scope: QueueAutopilot.Scope? = nil,
                agentsMay: Bool? = nil, runsOn: String? = nil, note: String? = nil, ask: Ask? = nil, running: [Running]? = nil,
                needsYou: [NeedsYou]? = nil, limited: [Limited]? = nil, holds: [Hold]? = nil, mergedToday: [Merged]? = nil, next: [Next]? = nil,
                ready: Int? = nil, waiting: Int? = nil, forecastEnd: String? = nil, refusal: String? = nil) {
        self.project = project
        self.name = name
        self.state = state
        self.pausedBy = pausedBy
        self.until = until
        self.allPausedUntil = allPausedUntil
        self.since = since
        self.slots = slots
        self.busy = busy
        self.plans = plans
        self.scope = scope
        self.agentsMay = agentsMay
        self.runsOn = runsOn
        self.note = note
        self.ask = ask
        self.running = running
        self.needsYou = needsYou
        self.limited = limited
        self.holds = holds
        self.mergedToday = mergedToday
        self.next = next
        self.ready = ready
        self.waiting = waiting
        self.forecastEnd = forecastEnd
        self.refusal = refusal
    }
}

/// The data of the app call autopilot.preview (app-call.json AutopilotPreview): the order, the runbooks, the merge rule,
/// the stop rules and the forecast of a project. The call changes nothing. A refusal says why on does not apply.
public struct QueueAutopilotPreview: Codable, Hashable, Sendable {
    /// One item of the order.
    public struct Row: Codable, Hashable, Sendable {
        public var key: String
        /// The item is on the critical path.
        public var critical: Bool?
        /// The slack of the item in days.
        public var slack: Int?
        /// The number of items that wait on this item.
        public var unblocks: Int?
        public var run: QueueAutopilotRun?
        /// Where the session opens: the title of the Orca tab, or the worktree group.
        public var place: String?

        public init(key: String, critical: Bool? = nil, slack: Int? = nil, unblocks: Int? = nil, run: QueueAutopilotRun? = nil, place: String? = nil) {
            self.key = key
            self.critical = critical
            self.slack = slack
            self.unblocks = unblocks
            self.run = run
            self.place = place
        }
    }

    /// One runbook of the project.
    public struct Runbook: Codable, Hashable, Sendable {
        public var id: String
        public var name: String?
        /// The number of steps in the runbook.
        public var steps: Int?

        public init(id: String, name: String? = nil, steps: Int? = nil) {
            self.id = id
            self.name = name
            self.steps = steps
        }
    }

    /// The runbooks of the project. A nil field: the project has no such runbook.
    public struct Runbooks: Codable, Hashable, Sendable {
        public var plan: Runbook?
        public var ship: Runbook?

        public init(plan: Runbook? = nil, ship: Runbook? = nil) {
            self.plan = plan
            self.ship = ship
        }
    }

    /// The merge rule of the project.
    public struct Merge: Codable, Hashable, Sendable {
        /// local: autopilot merges on this Mac and never pushes.
        public enum Mode: String, Codable, Hashable, Sendable { case local }

        public var mode: Mode
        /// The local merge method of the project, for example fast-forward or rebase.
        public var method: String?
        /// The base branch of the merge, for example main.
        public var base: String?

        public init(mode: Mode, method: String? = nil, base: String? = nil) {
            self.mode = mode
            self.method = method
            self.base = base
        }
    }

    public var project: String
    public var name: String?
    public var slots: Int
    public var plans: QueueAutopilot.Plans?
    /// The items that start first, in the map order.
    public var order: [Row]
    public var moreReady: Int?
    /// The number of items that join the order when their blockers merge.
    public var later: Int?
    public var runbooks: Runbooks?
    public var merge: Merge?
    /// The stop rules, one line each.
    public var stops: [String]?
    /// The end of the global pause. A global pause holds the first start.
    public var allPausedUntil: Date?
    /// A day, YYYY-MM-DD.
    public var forecastEnd: String?
    /// Why on does not apply.
    public var refusal: String?

    public init(project: String, name: String? = nil, slots: Int, plans: QueueAutopilot.Plans? = nil, order: [Row], moreReady: Int? = nil,
                later: Int? = nil, runbooks: Runbooks? = nil, merge: Merge? = nil, stops: [String]? = nil, allPausedUntil: Date? = nil,
                forecastEnd: String? = nil, refusal: String? = nil) {
        self.project = project
        self.name = name
        self.slots = slots
        self.plans = plans
        self.order = order
        self.moreReady = moreReady
        self.later = later
        self.runbooks = runbooks
        self.merge = merge
        self.stops = stops
        self.allPausedUntil = allPausedUntil
        self.forecastEnd = forecastEnd
        self.refusal = refusal
    }
}

/// The data of the app calls autopilot.list, autopilot.pauseAll and autopilot.resumeAll (app-call.json AutopilotOverview):
/// the global pause and one line for each project that has a switch.
public struct QueueAutopilotOverview: Codable, Hashable, Sendable {
    public struct ProjectLine: Codable, Hashable, Sendable {
        public var project: String
        public var name: String?
        public var state: QueueAutopilotStatus.State
        public var pausedBy: QueueAutopilotStatus.PausedBy?
        /// The end of the pause that holds.
        public var until: Date?
        public var slots: Int?
        public var busy: Int?
        /// The number of items that wait for you.
        public var needsYou: Int?
        /// The number of items that autopilot merged today.
        public var mergedToday: Int?

        public init(project: String, name: String? = nil, state: QueueAutopilotStatus.State, pausedBy: QueueAutopilotStatus.PausedBy? = nil,
                    until: Date? = nil, slots: Int? = nil, busy: Int? = nil, needsYou: Int? = nil, mergedToday: Int? = nil) {
            self.project = project
            self.name = name
            self.state = state
            self.pausedBy = pausedBy
            self.until = until
            self.slots = slots
            self.busy = busy
            self.needsYou = needsYou
            self.mergedToday = mergedToday
        }
    }

    /// The end of the global pause. Nil or in the past: no global pause.
    public var allPausedUntil: Date?
    public var allPauseSpec: String?
    public var allPausedBy: String?
    /// The status of the project of the folders of the call, when one matches.
    public var here: QueueAutopilotStatus?
    public var projects: [ProjectLine]

    public init(allPausedUntil: Date? = nil, allPauseSpec: String? = nil, allPausedBy: String? = nil, here: QueueAutopilotStatus? = nil,
                projects: [ProjectLine]) {
        self.allPausedUntil = allPausedUntil
        self.allPauseSpec = allPauseSpec
        self.allPausedBy = allPausedBy
        self.here = here
        self.projects = projects
    }
}
