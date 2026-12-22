import Foundation

// ─── Queue autopilot engine ──────────────────────────────────────────────────
// The pure decisions of the Autopilot switch of each project (OVERSIRE-1099). The app (QueuePilot) maps its state to
// the input, calls `decide` and applies the actions. Nothing here reads a clock, a store or a daemon.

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

/// One row of the map order of a project (OVERSIRE-1090).
public struct QueueAutopilotCandidate: Equatable, Sendable {
    public var key: String
    /// The key of the open parent of the item, as the map gives it.
    public var parent: String?
    public var hasSpec: Bool
    /// Nil: the item is ready (no open blocker, no busy area). Else why it waits, for example "waits on OVERSIRE-2".
    public var hold: String?
    /// "critical", "slack" or "pinned".
    public var why: String
    /// The slack of the item in days, when `why` is "slack".
    public var slack: Int? = nil
    /// The open items that wait on this item.
    public var unblocks: Int? = nil

    public init(key: String, parent: String? = nil, hasSpec: Bool, hold: String? = nil, why: String, slack: Int? = nil, unblocks: Int? = nil) {
        self.key = key
        self.parent = parent
        self.hasSpec = hasSpec
        self.hold = hold
        self.why = why
        self.slack = slack
        self.unblocks = unblocks
    }
}

/// What the app sees now for one tracked item.
public enum QueueAutopilotSignal: Equatable, Sendable {
    case none, running, asks
    case gate(step: String)
    case gaps(step: String)
    case stepEnded(step: String, note: String?)
    case blocked(step: String, note: String?)
    case limited(agent: String?)
    case planReady, codeReady, conflict, merged, done
}

/// Why a new start waits for an agent. The account is at its limit (layer 4), or the pace holds it (OVERSIRE-1145).
public enum QueueAutopilotHoldWhy: String, Codable, Sendable {
    case limit, ahead, reserve, failed

    /// The state of the pace that gives the hold, as the `pace.held` row names it.
    public var paceState: String { self == .reserve ? "at_reserve" : rawValue }

    /// The sentence of a hold, as the status note and the queue page show it. `until` is the end of the hold, or nil.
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

/// One agent that holds the new starts. Its account is at its limit, or the pace holds it. `resetsAt` is the end of
/// the hold: the reset, or the time when the account is back on pace. Nil: the time is not known.
public struct QueueAutopilotLimit: Equatable, Sendable {
    public var agent: String
    public var resetsAt: Date?
    public var why: QueueAutopilotHoldWhy
    public var account: AgentAccountID?
    /// The harness and the window of the pace, for the `pace.held` row.
    public var harness: String?
    public var window: String?

    public init(agent: String, resetsAt: Date? = nil, why: QueueAutopilotHoldWhy = .limit, account: AgentAccountID? = nil,
                harness: String? = nil, window: String? = nil) {
        self.agent = agent
        self.resetsAt = resetsAt
        self.why = why
        self.account = account
        self.harness = harness
        self.window = window
    }
}

/// What happens to an item with no spec (the OVERSIRE-1078 setting): plan it first, or hold it.
public enum QueueAutopilotNoSpec: String, Sendable {
    case plan, hold
}

/// The state of one project, as the engine reads it.
public struct QueueAutopilotInput: Sendable {
    public var setting: QueueAutopilot?
    public var now: Date
    public var slots: Int
    /// The start rule of the project holds (OVERSIRE-1090).
    public var mayStartNow: Bool
    public var noSpec: QueueAutopilotNoSpec
    public var order: [QueueAutopilotCandidate]
    /// The tracked items of the project.
    public var items: [QueueAutopilotItem]
    /// By item key.
    public var signals: [String: QueueAutopilotSignal]
    /// The keys of the scope. Nil: the whole project, or the map is not read yet.
    public var scopeKeys: Set<String>?
    public var global: QueueAutopilotGlobal?
    public var limited: [QueueAutopilotLimit]
    /// The agents of the steps of the Plan and the Ship runbook.
    public var runbookAgents: [QueueAutopilotStep: Set<String>]

    public init(setting: QueueAutopilot? = nil, now: Date, slots: Int = 1, mayStartNow: Bool = true, noSpec: QueueAutopilotNoSpec = .plan,
                order: [QueueAutopilotCandidate] = [], items: [QueueAutopilotItem] = [], signals: [String: QueueAutopilotSignal] = [:],
                scopeKeys: Set<String>? = nil, global: QueueAutopilotGlobal? = nil, limited: [QueueAutopilotLimit] = [],
                runbookAgents: [QueueAutopilotStep: Set<String>] = [:]) {
        self.setting = setting
        self.now = now
        self.slots = slots
        self.mayStartNow = mayStartNow
        self.noSpec = noSpec
        self.order = order
        self.items = items
        self.signals = signals
        self.scopeKeys = scopeKeys
        self.global = global
        self.limited = limited
        self.runbookAgents = runbookAgents
    }
}

/// What autopilot does for one project on one tick.
public enum QueueAutopilotAction: Equatable, Sendable {
    case start(key: String, step: QueueAutopilotStep, why: String)
    case approvePlan(key: String)
    case merge(key: String)
    case stop(key: String, step: QueueAutopilotStep, reason: QueueAutopilotStop, note: String?)
    /// A stopped or waiting item runs again.
    case back(key: String)
    /// The item asks a question. It frees its slot.
    case waits(key: String)
    /// The item is merged or Done.
    case finish(key: String)
    /// A runbook waits for the end of a hold on one of its agents. No write: the status shows it. `key` is the first
    /// item in the map order that the hold stops, or the item of a held plan approval, for the `pace.held` row.
    case holds(step: QueueAutopilotStep, agents: [String], until: Date?, key: String?)
    case turnOff(reason: String)
}

public enum QueueAutopilotEngine {
    public static let scopeDone = "scope-done"

    /// The actions of one tick, in the order of the rules of OVERSIRE-1097.
    public static func decide(_ input: QueueAutopilotInput) -> [QueueAutopilotAction] {
        var out: [QueueAutopilotAction] = []
        let phase = input.setting?.phase(at: input.now, global: input.global) ?? .off
        let live = phase == .on
        let plans = input.setting?.plans ?? .auto
        let tracked = Dictionary(input.items.map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let limited = Set(input.limited.map(\.agent))
        var held: [QueueAutopilotStep: Set<String>] = [:]
        // The first item that each hold stops, for the pace.held row.
        var heldKey: [QueueAutopilotStep: String] = [:]
        func hold(_ step: QueueAutopilotStep, _ key: String) -> Bool {
            let agents = input.runbookAgents[step, default: []].intersection(limited)
            guard !agents.isEmpty else { return false }
            held[step, default: []].formUnion(agents)
            heldKey[step] = heldKey[step] ?? key
            return true
        }

        // 2. The items that run or wait. Stops and finish apply in each phase.
        for item in input.items where item.state == .running || item.state == .waits {
            let k = item.key
            switch input.signals[k.uppercased()] ?? .none {
            case .running:
                if item.state == .waits { out.append(.back(key: k)) }
            case .asks:
                if item.state == .running { out.append(.waits(key: k)) }
            case .gate(let s):
                out.append(.stop(key: k, step: item.step, reason: .decision, note: "\(s) waits for your decision"))
            case .gaps(let s):
                out.append(.stop(key: k, step: item.step, reason: .reviewGaps, note: "\(s) still finds gaps after its rounds"))
            case .stepEnded(let s, let note):
                out.append(.stop(key: k, step: item.step, reason: .stepEnded, note: note ?? "\(s) ended with no verdict"))
            case .blocked(let s, let note):
                out.append(.stop(key: k, step: item.step, reason: .blocked, note: note ?? "\(s) is blocked"))
            case .limited(let agent):
                out.append(.stop(key: k, step: item.step, reason: .accountLimit, note: agent.map { "\($0) is at its account limit" } ?? "An agent is at its account limit"))
            case .planReady:
                if plans == .review {
                    out.append(.stop(key: k, step: item.step, reason: .planReview, note: "The plan waits for your review"))
                } else if live {
                    if !hold(.ship, k) { out.append(.approvePlan(key: k)) }
                }
            case .codeReady:
                if live { out.append(.merge(key: k)) }
            case .conflict:
                out.append(.stop(key: k, step: .merge, reason: .mergeConflict, note: "The code conflicts with the base branch"))
            case .merged, .done:
                out.append(.finish(key: k))
            case .none:
                if item.state == .running { out.append(.stop(key: k, step: item.step, reason: .stepEnded, note: "The step ended with no verdict")) }
            }
        }

        // 3. The items that stop. They wait for you, unless they run again or are finished.
        for item in input.items where item.state == .stopped {
            switch input.signals[item.key.uppercased()] ?? .none {
            case .running: out.append(.back(key: item.key))
            case .merged, .done: out.append(.finish(key: item.key))
            default: break
            }
        }

        // 4. The free slots. Your own sessions do not count. An item that this tick stops, waits or finishes frees its slot at once.
        var gone: Set<String> = []
        for a in out {
            switch a {
            case .stop(let k, _, _, _), .waits(let k), .finish(let k): gone.insert(k.uppercased())
            default: break
            }
        }
        var free = max(0, input.slots - input.items.filter { $0.state == .running && !gone.contains($0.key.uppercased()) }.count)

        // 5. The new starts, in the map order.
        let inScope = input.order.filter { c in input.scopeKeys.map { $0.contains(c.key.uppercased()) } ?? true }
        if input.mayStartNow {
            for c in inScope {
                let k = c.key.uppercased()
                guard c.hold == nil, !tracked.keys.contains(k) else { continue }
                if let p = c.parent?.uppercased(), let rec = tracked[p], rec.state != .merged { continue }
                guard c.hasSpec || input.noSpec == .plan else { continue }
                let step: QueueAutopilotStep = c.hasSpec ? .ship : .plan
                if hold(step, c.key) { continue }
                guard live, free > 0 else { continue }
                out.append(.start(key: c.key, step: step, why: c.why))
                free -= 1
            }
        }
        for (step, agents) in held.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let limits = input.limited.filter { agents.contains($0.agent) }
            out.append(.holds(step: step, agents: agents.sorted(), until: limits.compactMap(\.resetsAt).max(), key: heldKey[step]))
        }

        // 6. A scope that is done turns autopilot off. A global pause keeps the switches as they are.
        let open = input.items.contains { $0.state == .running || $0.state == .waits || $0.state == .stopped }
        if live, input.scopeKeys != nil, inScope.isEmpty, !open { out.append(.turnOff(reason: scopeDone)) }
        return out
    }

    /// What the app sees for one item. `run`: its open run. `plan` and `code`: its reviews. `limited`: its agent session is
    /// at a usage limit. `done`: the tracker shows Done. The last round of the current step comes first for a pause.
    public static func signal(run: RunbookRun?, plan: ReviewSummary?, code: ReviewSummary?, limited: Bool, done: Bool) -> QueueAutopilotSignal {
        if done { return .done }
        let step = run?.current
        if limited { return .limited(agent: step.flatMap { run?.runbook.step($0)?.agent }) }
        if let run {
            switch run.state {
            case .running:
                if let s = step, run.last(s)?.state == .asks { return .asks }
                return .running
            case .gate:
                return .gate(step: step ?? run.runbook.steps.first?.id ?? "")
            case .paused:
                guard let s = step, let last = run.last(s) else { return .running }
                switch last.state {
                case .gaps: return .gaps(step: s)
                case .blocked: return .blocked(step: s, note: last.note ?? run.reason)
                case .ended, .failed: return .stepEnded(step: s, note: last.note ?? run.reason)
                default: return .running
                }
            case .done, .failed, .stopped:
                break
            }
        }
        for r in [plan, code].compactMap({ $0 }) {
            switch r.state {
            case .ready: return r.kind == .plan ? .planReady : .codeReady
            case .conflict: return .conflict
            case .merged: return .merged
            case .waiting: continue
            }
        }
        return .none
    }
}
