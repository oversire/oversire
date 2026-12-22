import Foundation
import OverSireCore

// ─── Queue pilot ─────────────────────────────────────────────────────────────
// The Autopilot engine of each project (OVERSIRE-1099). It reads the switch of each project and, on each data change,
// asks QueueAutopilotEngine what to do, then applies it. Only the app that holds the automations lease acts; each other
// app reads the state. Use it on the main thread.

/// The options of a turn on: the slots, the scope and what happens to a plan that passes its review.
struct QueueAutopilotOptions: Equatable {
    var slots: Int?
    var epic: EpicID?
    var keys: [String]?
    var plans: QueueAutopilot.Plans?

    init(slots: Int? = nil, epic: EpicID? = nil, keys: [String]? = nil, plans: QueueAutopilot.Plans? = nil) {
        self.slots = slots
        self.epic = epic
        self.keys = keys
        self.plans = plans
    }

    /// Nil: the whole project.
    var scope: QueueAutopilot.Scope? {
        if let keys, !keys.isEmpty { return QueueAutopilot.Scope(keys: keys.map { $0.uppercased() }) }
        if let epic { return QueueAutopilot.Scope(epic: epic.rawValue) }
        return nil
    }
}

/// Why autopilot does not apply. Each case carries the identifier of the project, or the key.
enum QueueAutopilotRefusal: Error, Equatable {
    case off(String)
    case noProject(String)
    case noRoot(String)
    case prMode(String)
    case noRunbook(String)
    case noDaemon
    case unknownKey(String)
    case badScope(String)

    var text: String {
        switch self {
        case .off(let p): return "Autopilot is off for \(p.lowercased())."
        case .noProject(let p): return "OverSire has no loaded project \(p)."
        case .noRoot(let p): return "\(p.lowercased()) has no Orca workspace. Set it in Settings › Projects."
        case .prMode(let p): return "\(p.lowercased()) reviews code in pull requests. Autopilot merges only on this Mac."
        case .noRunbook(let p): return "\(p.lowercased()) has no Ship runbook. Set it in Settings › Runbooks."
        case .noDaemon: return "No daemon answers on this Mac."
        case .unknownKey(let k): return "OverSire has no loaded item \(k)."
        case .badScope(let t): return t
        }
    }
}

final class QueuePilot {
    static let changed = Notification.Name("QueuePilotChanged")
    static let actor = EventActor(type: .system, name: "autopilot")
    /// The rows of the log: the kinds that start with `autopilot.`.
    static let kinds = ["autopilot.*"]
    static let pageSize = 500
    /// Merged and skipped item records stay this long.
    static let keep: TimeInterval = 7 * 86400
    /// The log reads again at most this often.
    static let logEvery: TimeInterval = 60
    /// The next rows that a preview and a status show.
    static let shown = 5
    /// The note of an item that the tracker shows as Done, with no merge of autopilot.
    static let doneNote = "Done in the tracker"

    private let writes: StoreWrites
    private let store: ProjectStore
    private let queue: WorkQueue
    private let reviews: ReviewBook
    private let agents: AgentIndex
    private let events: EventDesk
    /// The clock of the pilot. The tests set a fixed clock, as the actions do.
    var now: () -> Date
    private var observers: [NSObjectProtocol] = []

    /// The switch of each project, by store key.
    private var records: [String: QueueAutopilot] = [:]
    /// The items that autopilot took, by upper-case key.
    private var itemsByKey: [String: QueueAutopilotItem] = [:]
    private var globalRecord: QueueAutopilotGlobal?
    /// The local writes that the disk does not have yet, by collection and id → their time.
    private var pending: [String: Date] = [:]
    /// The keys with a start, an approve or a merge in flight.
    private var inFlight: Set<String> = []
    /// The fixed ids of the rows that the engine wrote.
    private var written: Set<String> = []
    /// The items whose plan autopilot ran, by key. In memory only.
    private var planned: Set<String> = []
    /// The steps that wait for the reset of an agent, by store key. The engine gives them on each tick.
    private(set) var held: [String: [QueueAutopilotStep: (agents: [String], until: Date?)]] = [:]
    /// The `autopilot.*` rows of the home daemon, by store key, newest first. Nil before the first read.
    private(set) var log: [String: [Event]] = [:]
    private var logRead: [String: Date] = [:]
    private var logBusy: Set<String> = []

    /// False when another app owns the automations (AutomationOwner).
    var mayAct: () -> Bool = { true }
    var runs: () -> [RunbookRun] = { RUNBOOKS.open }
    /// The map order of a project (OVERSIRE-1090), by store key. Nil while the map is not read.
    var order: (String) -> [QueueAutopilotCandidate]? = { _ in nil }
    /// The start rule of a project (OVERSIRE-1090) holds now.
    var mayStartNow: (String) -> Bool = { _ in true }
    var startRun: (Runbook, Item, ProjectSummary) async throws -> RunbookRun = { try await RunbookStarter().start($0, item: $1, in: $2, origin: "autopilot") }
    /// The agents that hold the new starts: the agents at their account limit, and those that the pace holds (OVERSIRE-1145).
    var limits: () -> [QueueAutopilotLimit] = { MainActor.assumeIsolated { QueuePilot.holds(page: LIMITS.page, pace: LIMITS.pace, now: Date()) } }
    /// Reads the limits and the pace again. The timer of a hold calls it first: the end of a pace hold is an estimate.
    var refreshLimits: () async -> Void = { await LIMITS.refresh() }
    /// The agents of the steps of the runbook of a step (OVERSIRE-1078).
    var runbookAgents: (QueueAutopilotStep, ProjectSummary) -> Set<String> = { QueuePilot.agents(of: $0, in: $1) }
    var runbook: (QueueAutopilotStep, ProjectSummary) -> Runbook? = { QueuePilot.runbook($0, of: $1) }
    /// Merges the code review of the item with the review settings of the project, and sets Done.
    var merge: (ReviewDesk, ProjectSummary) async throws -> MergeResult = { d, p in
        try await d.merge(items: nil, removeGroup: PROJECTS_CFG.local(p.identifier).review.cleanup, setDone: true)
    }
    /// Saves the slots of a project, as `queue.setSlots` does.
    var applySlots: (ProjectSummary, Int) -> Void = { p, n in AGENTS.slots[p.ref.storeKey] = n; saveConfig() }
    /// The timers of the project pause, the global pause and the limit reset. Tests pass `ManualTimers.after`.
    var after: (TimeInterval, Bool, @escaping () -> Void) -> Void = { seconds, wall, block in
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: block)
    }
    /// The ask of an agent to turn autopilot on (OVERSIRE-1100), by identifier. Nil: no ask.
    var ask: (String) -> QueueAutopilotStatus.Ask? = { _ in nil }
    /// The machine of the home daemon, where autopilot runs.
    var runsOn: () -> String? = { nil }
    /// The calendar of the texts and of "today". Tests use a fixed time zone.
    var calendar: Calendar = .current
    /// The last day of the plan of a project, in days from today. Nil: no plan.
    var planEnd: (String) -> Int? = { _ in nil }
    /// The `autopilot.*` rows of a project from the home daemon. `project` nil: all projects.
    var rows: (_ project: String?) async throws -> [Event] = { project in
        guard let r = await QueueLogBook.homeReader() else { throw ProviderError.transport("No daemon is live.") }
        return try await r.eventRows(kinds: QueuePilot.kinds, project: project, since: nil, after: 0, limit: QueuePilot.pageSize).events
    }

    /// A timer for the limit reset. The earliest reset of the limits makes it.
    private var limitTimer: Date?

    init(writes: StoreWrites, store: ProjectStore, queue: WorkQueue, reviews: ReviewBook, agents: AgentIndex, events: EventDesk,
         now: @escaping () -> Date = Date.init) {
        self.writes = writes
        self.store = store
        self.queue = queue
        self.reviews = reviews
        self.agents = agents
        self.events = events
        self.now = now
        load()
        let names = Set([QueueAutopilot.collection, QueueAutopilotItem.collection, QueueAutopilotGlobal.collection])
        observers.append(NotificationCenter.default.addObserver(forName: StoreWrites.remoteChanged, object: writes, queue: .main) { [weak self] n in
            guard let c = n.userInfo?["collection"] as? String, names.contains(c) else { return }
            self?.load()
            self?.publish()
            self?.tick(workstreams: WorkstreamIndex())
        })
        observers.append(NotificationCenter.default.addObserver(forName: LimitsBook.changed, object: nil, queue: .main) { [weak self] _ in
            self?.tick(workstreams: WorkstreamIndex())
        })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Reads

    func setting(_ project: String) -> QueueAutopilot? { records[project] }

    /// Puts records in memory only, for `--uishots` (OVERSIRE-1101). Nothing goes to the store, and no row is written.
    func seed(records: [QueueAutopilot], items: [QueueAutopilotItem] = [], global: QueueAutopilotGlobal? = nil) {
        self.records = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        itemsByKey = Dictionary(items.map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        globalRecord = global
    }

    /// `.off` with no record. The global record applies.
    func phase(_ project: String) -> QueueAutopilotPhase { records[project]?.phase(at: now(), global: globalRecord) ?? .off }

    func global() -> QueueAutopilotGlobal? { globalRecord }

    func items(_ project: String) -> [QueueAutopilotItem] { itemsByKey.values.filter { $0.project == project }.sorted { $0.key < $1.key } }

    /// The data of `autopilot.get` and of the UI.
    func status(_ p: ProjectSummary) -> QueueAutopilotStatus {
        let key = p.ref.storeKey, rec = records[key], t = now()
        let tracked = items(key), taken = Set(tracked.map { $0.key.uppercased() })
        let open = runs()
        let scoped = (order(key) ?? []).filter { inScope($0, rec?.scope, p) }
        let next = scoped.filter { $0.hold == nil && !taken.contains($0.key.uppercased()) }
        let running = tracked.filter { $0.state == .running }
        let started = Dictionary((log[key] ?? []).compactMap { e -> (String, String)? in
            guard e.kind == .autopilotItemStarted, let k = e.item, let b = e.payload?["runbook"]?.string else { return nil }
            return (k.uppercased(), b)
        }, uniquingKeysWith: { a, _ in a })
        var st = QueueAutopilotStatus(project: p.identifier, name: p.title, state: .off, slots: AGENTS.slots(key))
        let lim = limits()
        switch phase(key) {
        case .on: st.state = .on
        case .paused(let until, let all):
            st.state = .paused
            st.pausedBy = all ? .all : .project
            st.until = until
            st.note = all ? "All projects are paused until \(when(until, now: t)). The switch stays on."
                : "Paused until \(when(until, now: t)). The running step finishes. No new item starts."
        case .off: break
        }
        st.allPausedUntil = globalRecord?.pausedUntil(at: t)
        st.since = rec?.since
        st.busy = running.count
        st.plans = plans(rec, p)
        st.scope = rec?.scope
        st.agentsMay = rec?.agentsMay
        st.runsOn = runsOn()
        st.ask = ask(p.identifier)
        if st.state == .on { st.note = heldNote(key, limits: lim) }
        st.running = running.map { r in
            let run = open.first { $0.item.key.caseInsensitiveCompare(r.key) == .orderedSame }
            let step = run?.current.flatMap { run?.runbook.step($0) }
            return QueueAutopilotStatus.Running(key: r.key, step: r.step, runbook: run?.runbook.id ?? started[r.key.uppercased()],
                                                position: run?.position, steps: run?.runbook.steps.count, stepName: step?.name,
                                                agent: step?.agent, group: run?.workDir, since: r.startedAt)
        }
        st.needsYou = tracked.filter { $0.state == .stopped || $0.state == .waits }.map {
            QueueAutopilotStatus.NeedsYou(key: $0.key, step: $0.step, reason: $0.stop, note: $0.note)
        }
        st.limited = lim.map { QueueAutopilotStatus.Limited(agent: $0.agent, resetsAt: $0.resetsAt, why: $0.why) }
        st.mergedToday = mergedToday(key, now: t)
        st.next = next.prefix(Self.shown).map {
            QueueAutopilotStatus.Next(key: $0.key, why: QueueAutopilotStatus.Next.Why(rawValue: $0.why), slack: $0.slack, run: $0.hasSpec ? .ship : .planShip)
        }
        st.ready = next.count
        st.waiting = scoped.filter { $0.hold != nil }.count
        st.forecastEnd = planEnd(key).map { Self.day(calendar.date(byAdding: .day, value: $0, to: t) ?? t) }
        if rec?.mode != .on { st.refusal = refusal(p)?.text }
        refreshLog(key)
        return st
    }

    /// The data of `autopilot.list`: the global pause, one line for each project with a record, and the status of `here`.
    func overview(here: ProjectSummary?) -> QueueAutopilotOverview {
        let t = now(), all = globalRecord?.pausedUntil(at: t)
        let lines = records.values.sorted { $0.identifier < $1.identifier }.map { rec -> QueueAutopilotOverview.ProjectLine in
            let tracked = items(rec.project)
            var line = QueueAutopilotOverview.ProjectLine(project: rec.identifier, name: project(rec.project)?.title, state: .off, slots: AGENTS.slots(rec.project),
                                                          busy: tracked.filter { $0.state == .running }.count,
                                                          needsYou: tracked.filter { $0.state == .stopped || $0.state == .waits }.count,
                                                          mergedToday: mergedToday(rec.project, now: t).count)
            switch rec.phase(at: t, global: globalRecord) {
            case .on: line.state = .on
            case .paused(let until, let all):
                line.state = .paused
                line.pausedBy = all ? .all : .project
                line.until = until
            case .off: break
            }
            return line
        }
        return QueueAutopilotOverview(allPausedUntil: all, allPauseSpec: all == nil ? nil : globalRecord?.spec,
                                      allPausedBy: all == nil ? nil : globalRecord?.by, here: here.map(status), projects: lines)
    }

    /// The data of `--dry-run`. It writes nothing.
    func preview(_ p: ProjectSummary, options: QueueAutopilotOptions) -> QueueAutopilotPreview {
        let key = p.ref.storeKey, rec = records[key], t = now()
        let taken = Set(items(key).map { $0.key.uppercased() })
        let scope = options.scope ?? rec?.scope
        let scoped = (order(key) ?? []).filter { scopeKeys(scope, p) == nil || inScope($0, scope, p) }
        let ready = scoped.filter { $0.hold == nil && !taken.contains($0.key.uppercased()) }
        let shown = Array(ready.prefix(Self.shown))
        let plans = options.plans ?? self.plans(rec, p) ?? .auto
        var books: QueueAutopilotPreview.Runbooks?
        if let plan = runbook(.plan, p), let ship = runbook(.ship, p) {
            books = QueueAutopilotPreview.Runbooks(plan: .init(id: plan.id, name: plan.name, steps: plan.steps.count),
                                                   ship: .init(id: ship.id, name: ship.name, steps: ship.steps.count))
        }
        let review = PROJECTS_CFG.local(p.identifier).review
        var stops = ["A decision at a gate", "A failed test", "Review gaps after the rounds", "A step that ends with no verdict", "A merge conflict", "An account limit"]
        if plans == .review { stops.append("A plan that passes its review: it stops for you") }
        return QueueAutopilotPreview(project: p.identifier, name: p.title, slots: min(4, max(1, options.slots ?? AGENTS.slots(key))), plans: plans,
                                     order: shown.map {
                                         QueueAutopilotPreview.Row(key: $0.key, critical: $0.why == "critical" ? true : nil, slack: $0.slack, unblocks: $0.unblocks,
                                                                   run: $0.hasSpec ? .ship : .planShip, place: place($0.key, p))
                                     },
                                     moreReady: ready.count - shown.count, later: scoped.count - ready.count, runbooks: books,
                                     merge: .init(mode: .local, method: review.merge.rawValue, base: review.bases.values.sorted().first ?? "main"), stops: stops,
                                     allPausedUntil: globalRecord?.pausedUntil(at: t),
                                     forecastEnd: planEnd(key).map { Self.day(calendar.date(byAdding: .day, value: $0, to: t) ?? t) },
                                     refusal: refusal(p)?.text)
    }

    /// Why on does not apply now. Nil: autopilot can turn on.
    func refusal(_ p: ProjectSummary) -> QueueAutopilotRefusal? {
        let id = p.identifier
        guard store.snapshots[p.ref.storeKey] != nil else { return .noProject(id) }
        if PROJECTS_CFG.orcaRoot(p).flatMap({ $0.isEmpty ? nil : $0 }) == nil { return .noRoot(id) }
        if PROJECTS_CFG.effectiveReview(p) == .pr { return .prMode(id) }
        guard runbook(.ship, p) != nil else { return .noRunbook(id) }
        guard agents.ready != nil else { return .noDaemon }
        return nil
    }

    // MARK: Your changes

    /// Turns autopilot on. A global pause stays: the status tells it. A second on with the same values writes no row.
    func turnOn(_ p: ProjectSummary, options: QueueAutopilotOptions, by actor: EventActor, asked: Bool, confirmed: Bool = false) -> Result<QueueAutopilot, QueueAutopilotRefusal> {
        if options.epic != nil, options.keys != nil { return .failure(.badScope("Give an epic or keys, not both.")) }
        if let r = refusal(p) { return .failure(r) }
        let key = p.ref.storeKey, t = now()
        var rec = records[key] ?? QueueAutopilot(project: key, identifier: p.identifier, updatedAt: t)
        let wasOn = rec.mode == .on
        rec.mode = .on
        rec.pausedUntil = nil
        if !wasOn {
            rec.scope = options.scope
            rec.plans = options.plans
            rec.since = t
        } else {
            if let s = options.scope { rec.scope = s }
            if let pl = options.plans { rec.plans = pl }
        }
        rec.by = by(actor)
        if !wasOn {
            for i in self.items(key) where i.state == .skipped {
                self.itemsByKey[i.key.uppercased()] = nil
                writes.delete(QueueAutopilotItem.self, id: i.id)
            }
        }
        if let n = options.slots { applySlots(p, min(4, max(1, n))) }
        let slots = AGENTS.slots(key)
        if let old = records[key], Self.same(old, rec) { return .success(rec) }
        rec.updatedAt = t
        put(rec)
        var payload: [String: JSONValue] = ["project": .string(p.identifier), "slots": .int(slots)]
        var summary = "Autopilot of \(p.identifier) on, \(slots) slot\(slots == 1 ? "" : "s")"
        if let pl = rec.plans { payload["plans"] = .string(pl.rawValue) }
        if let s = rec.scope {
            if let e = s.epic { payload["scope"] = .object(["epic": .string(e)]); summary += ", epic \(e)" }
            else if let ks = s.keys { payload["scope"] = .object(["keys": .array(ks.map(JSONValue.string))]); summary += ", \(ks.count) item\(ks.count == 1 ? "" : "s")" }
        }
        if asked {
            payload["asked"] = .bool(true)
            payload["confirmed"] = .bool(confirmed)
            summary += confirmed ? " (the agent asked, you confirmed)" : " (the agent asked)"
        }
        events.action(.autopilotTurnedOn, item: nil, project: p.identifier, verb: "on", summary, payload: payload,
                      actorType: actor.type, actor: actor.name, via: actor.via)
        tick(workstreams: WorkstreamIndex())
        return .success(rec)
    }

    /// Turns autopilot off. The running steps finish. False when it was off. `reason`: a row of the engine.
    @discardableResult
    func turnOff(_ p: ProjectSummary, by actor: EventActor, reason: String? = nil) -> Bool {
        let key = p.ref.storeKey
        guard var rec = records[key], rec.mode == .on else { return false }
        let since = rec.since
        rec.mode = .off
        rec.pausedUntil = nil
        rec.by = reason == nil ? by(actor) : rec.by
        rec.updatedAt = now()
        put(rec)
        let id = p.identifier
        if let reason {
            row(.autopilotTurnedOff, id: "autopilot:\(id.lowercased()):off:scope:\(Int(since?.timeIntervalSince1970 ?? 0))", item: nil, project: id,
                "Autopilot of \(id) off: the scope is done", payload: ["project": .string(id), "reason": .string(reason)])
        } else {
            events.action(.autopilotTurnedOff, item: nil, project: id, verb: "off", "Autopilot of \(id) off", payload: ["project": .string(id)],
                          actorType: actor.type, actor: actor.name, via: actor.via)
        }
        held[key] = nil
        return true
    }

    /// Pauses the new starts of the project until a time. The running steps finish.
    func pause(_ p: ProjectSummary, until: Date, spec: String, by actor: EventActor) -> Result<Date, QueueAutopilotRefusal> {
        let key = p.ref.storeKey, t = now()
        guard var rec = records[key], rec.mode == .on else { return .failure(.off(p.identifier)) }
        rec.pausedUntil = until
        rec.by = by(actor)
        rec.updatedAt = t
        put(rec)
        schedulePause(key, until: until)
        events.action(.autopilotPaused, item: nil, project: p.identifier, verb: "pause", "Autopilot of \(p.identifier) paused until \(when(until, now: t))",
                      payload: ["project": .string(p.identifier), "until": JSONValue(encoding: until) ?? .null, "spec": .string(spec)],
                      actorType: actor.type, actor: actor.name, via: actor.via)
        return .success(until)
    }

    /// Ends the pause of the project now. False when no pause of the project holds.
    @discardableResult
    func resume(_ p: ProjectSummary, by actor: EventActor) -> Bool {
        let key = p.ref.storeKey, t = now()
        guard var rec = records[key], rec.pausedUntil.flatMap({ $0 > t }) != nil else { return false }
        rec.pausedUntil = nil
        rec.by = by(actor)
        rec.updatedAt = t
        put(rec)
        events.action(.autopilotResumed, item: nil, project: p.identifier, verb: "resume", "Autopilot of \(p.identifier) resumed",
                      payload: ["project": .string(p.identifier)], actorType: actor.type, actor: actor.name, via: actor.via)
        tick(workstreams: WorkstreamIndex())
        return true
    }

    /// Pauses the new starts of all projects until a time. The switches stay. A second call with a new time replaces the time.
    @discardableResult
    func pauseAll(until: Date, spec: String, by actor: EventActor) -> Date {
        var g = globalRecord ?? QueueAutopilotGlobal(updatedAt: now())
        g.pausedUntil = until
        g.spec = spec
        g.by = by(actor)
        g.updatedAt = now()
        put(g)
        after(until.timeIntervalSince(now()), true) { [weak self] in self?.allPausedEnded(until: until) }
        events.action(.autopilotPausedAll, item: nil, project: nil, verb: "pause-all", "All projects paused until \(when(until, now: now()))",
                      payload: ["until": JSONValue(encoding: until) ?? .null, "spec": .string(spec)], actorType: actor.type, actor: actor.name, via: actor.via)
        return until
    }

    /// Ends the global pause now. A project with its own pause stays paused. False when no global pause holds.
    @discardableResult
    func resumeAll(by actor: EventActor) -> Bool {
        guard let g = globalRecord, g.pausedUntil.flatMap({ $0 > now() }) != nil else { return false }
        put(QueueAutopilotGlobal(pausedUntil: nil, spec: nil, by: by(actor), updatedAt: now()))
        events.action(.autopilotResumedAll, item: nil, project: nil, verb: "resume-all", "All projects resumed", payload: nil,
                      actorType: actor.type, actor: actor.name, via: actor.via)
        tick(workstreams: WorkstreamIndex())
        return true
    }

    /// Autopilot no longer follows the item, until the next turn on. A running run goes on.
    func skip(_ key: String, by actor: EventActor) -> Result<Void, QueueAutopilotRefusal> {
        let k = key.uppercased()
        guard let f = store.item(key: k) else { return .failure(.unknownKey(key)) }
        let t = now()
        var r = itemsByKey[k] ?? QueueAutopilotItem(key: k, project: f.snap.summary.ref.storeKey, step: f.snap.unplanned(f.item) == nil ? .ship : .plan,
                                                   state: .skipped, startedAt: t, updatedAt: t)
        if r.state != .skipped {
            r.state = .skipped
            r.stop = nil
            r.note = nil
            r.updatedAt = t
        }
        if itemsByKey[k] == nil || r != itemsByKey[k] { put(r) }
        let id = f.snap.summary.identifier
        events.action(.autopilotItemSkipped, item: k, project: id, verb: "skip", "\(k) skipped until the next turn on",
                      payload: ["project": .string(id)], actorType: actor.type, actor: actor.name, via: actor.via)
        return .success(())
    }

    /// Agents turn autopilot on with no question. False when the value stays.
    @discardableResult
    func setAgentsMay(_ on: Bool, project p: ProjectSummary, by actor: EventActor) -> Bool {
        var rec = records[p.ref.storeKey] ?? QueueAutopilot(project: p.ref.storeKey, identifier: p.identifier, updatedAt: now())
        guard (rec.agentsMay ?? false) != on else { return false }
        rec.agentsMay = on
        rec.updatedAt = now()
        put(rec)
        settings(p, field: "autopilotAgents", by: actor)
        return true
    }

    /// A plan that passes its review goes on to Ship (`auto`), or stops for you (`review`). False when the value stays.
    @discardableResult
    func setPlans(_ plans: QueueAutopilot.Plans, project p: ProjectSummary, by actor: EventActor) -> Bool {
        var rec = records[p.ref.storeKey] ?? QueueAutopilot(project: p.ref.storeKey, identifier: p.identifier, updatedAt: now())
        guard (rec.plans ?? .auto) != plans else { return false }
        rec.plans = plans
        rec.updatedAt = now()
        put(rec)
        settings(p, field: "autopilotPlans", by: actor)
        return true
    }

    // MARK: Ticks

    /// Runs after each data change: decides for each project and applies the actions. With no lease it only refreshes the status.
    func tick(workstreams: WorkstreamIndex) {
        let t = now()
        let limits = self.limits()
        let act = mayAct()
        for (key, rec) in records.sorted(by: { $0.key < $1.key }) {
            let tracked = items(key)
            guard rec.mode == .on || tracked.contains(where: { $0.state == .running || $0.state == .waits }) else { continue }
            guard let p = project(key), scopeKnown(rec.scope, p) else { continue }
            var input = self.input(p, rec, tracked, limits: limits)
            let map = order(key)
            input.order = map ?? []
            input.scopeKeys = map == nil ? nil : scopeKeys(rec.scope, p)
            let actions = QueueAutopilotEngine.decide(input)
            var waits: [QueueAutopilotStep: (agents: [String], until: Date?)] = [:]
            for a in actions { if case .holds(let s, let agents, let until, _) = a { waits[s] = (agents, until) } }
            held[key] = waits
            guard act else { continue }
            apply(actions, p, rec: rec)
            paceRows(actions, p, limits: limits)
        }
        scheduleLimitReset(limits, now: t)
        guard act else { return }
        for (k, r) in itemsByKey where (r.state == .merged || r.state == .skipped) && t.timeIntervalSince(r.updatedAt) > Self.keep {
            itemsByKey[k] = nil
            writes.delete(QueueAutopilotItem.self, id: r.id)
        }
    }

    private func input(_ p: ProjectSummary, _ rec: QueueAutopilot, _ tracked: [QueueAutopilotItem], limits: [QueueAutopilotLimit]) -> QueueAutopilotInput {
        var setting = rec
        if setting.plans == nil, PROJECTS_CFG.local(p.identifier).queue?.afterPlan == .stop { setting.plans = .review }
        let open = runs()
        var signals: [String: QueueAutopilotSignal] = [:]
        for i in tracked where i.state == .running || i.state == .waits || i.state == .stopped {
            let run = open.first { $0.item.key.caseInsensitiveCompare(i.key) == .orderedSame }
            signals[i.key.uppercased()] = QueueAutopilotEngine.signal(run: run, plan: i.step == .plan ? reviews.review(i.key, kind: .plan) : nil,
                                                                      code: i.step == .plan ? nil : reviews.review(i.key, kind: .code),
                                                                      limited: agents.state(i.key) == .limited, done: store.isDone(key: i.key))
        }
        return QueueAutopilotInput(setting: setting, now: now(), slots: AGENTS.slots(p.ref.storeKey), mayStartNow: mayStartNow(p.ref.storeKey),
                                   noSpec: PROJECTS_CFG.noSpec(for: p.identifier) == .hold ? .hold : .plan, items: tracked, signals: signals,
                                   global: globalRecord, limited: limits,
                                   runbookAgents: [.plan: runbookAgents(.plan, p), .ship: runbookAgents(.ship, p)])
    }

    private func apply(_ actions: [QueueAutopilotAction], _ p: ProjectSummary, rec: QueueAutopilot) {
        let key = p.ref.storeKey
        for a in actions {
            switch a {
            case .start(let k, let step, let why): start(k, step: step, why: why, p)
            case .approvePlan(let k): approve(k, p)
            case .merge(let k): merge(k, p)
            case .stop(let k, let step, let reason, let note): stop(k, step: step, reason: reason, note: note, p)
            case .back(let k):
                if var r = itemsByKey[k.uppercased()] { r.state = .running; r.stop = nil; r.note = nil; r.updatedAt = now(); put(r) }
            case .waits(let k):
                if var r = itemsByKey[k.uppercased()] { r.state = .waits; r.note = "Asks a question"; r.updatedAt = now(); put(r) }
            case .finish(let k): finish(k, p)
            case .holds: break
            case .turnOff(let reason): turnOff(p, by: Self.actor, reason: reason)
            }
        }
    }

    /// One `pace.held` row for each account of the pace that stops a start of the project (OVERSIRE-1145). The engine
    /// writes each id once.
    private func paceRows(_ actions: [QueueAutopilotAction], _ p: ProjectSummary, limits: [QueueAutopilotLimit]) {
        for a in actions {
            guard case .holds(let step, let agents, _, let key) = a, let key else { continue }
            for l in limits where l.why != .limit && agents.contains(l.agent) {
                let account = l.account?.rawValue ?? "-"
                var payload: [String: JSONValue] = ["account": .string(account), "work": .string(PaceWork.autopilot.rawValue), "state": .string(l.why.paceState),
                                                    "project": .string(p.identifier)]
                if let until = l.resetsAt { payload["until"] = JSONValue(encoding: until) ?? .null }
                if let h = l.harness { payload["harness"] = .string(h) }
                if let w = l.window { payload["window"] = .string(w) }
                let stamp = l.resetsAt.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
                let text = l.resetsAt.map { when($0, now: now()) }
                row(.paceHeld, id: "pace:held:\(key):\(account):\(stamp)", item: key, project: p.identifier,
                    "Autopilot held the start of \(key) at \(Self.stepName(step)): \(l.why.text(l.agent, until: text))", payload: payload)
            }
        }
    }

    /// Starts the runbook of the step. The item record comes first, so a second tick sees the item as taken.
    private func start(_ k: String, step: QueueAutopilotStep, why: String?, _ p: ProjectSummary) {
        let key = k.uppercased(), pk = p.ref.storeKey, t = now()
        guard !inFlight.contains(key) else { return }
        guard let book = runbook(step, p), let f = store.item(key: key) else {
            stop(k, step: step, reason: .startFailed, note: "\(p.identifier) has no \(step.rawValue) runbook, or no loaded item \(key).", p)
            return
        }
        inFlight.insert(key)
        // The item keeps its first start: the time to the merge counts from the Plan.
        put(QueueAutopilotItem(key: key, project: pk, step: step, state: .running, startedAt: itemsByKey[key]?.startedAt ?? t, updatedAt: t))
        if step == .plan { planned.insert(key) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.inFlight.remove(key); self.tick(workstreams: WorkstreamIndex()) }
            do {
                let run = try await self.startRun(book, f.item, p)
                if var r = self.itemsByKey[key] { r.run = run.id.rawValue; r.updatedAt = self.now(); self.put(r) }
                var payload: [String: JSONValue] = ["project": .string(p.identifier), "step": .string(step.rawValue), "runbook": .string(book.id),
                                                    "run": .string(run.id.rawValue), "slots": .int(AGENTS.slots(pk))]
                if let why { payload["why"] = .string(why) }
                self.row(.autopilotItemStarted, id: "autopilot:\(key):started:\(step.rawValue):\(run.id.rawValue)", item: key, project: p.identifier,
                         "Autopilot started \(key) at \(Self.stepName(step))\(why.map { " (\($0))" } ?? "")", payload: payload)
            } catch {
                self.stop(k, step: step, reason: .startFailed, note: (error as? ProviderError)?.message ?? error.localizedDescription, p)
            }
        }
    }

    /// Approves the plan that passed its review, then starts Ship.
    private func approve(_ k: String, _ p: ProjectSummary) {
        let key = k.uppercased()
        guard !inFlight.contains(key) else { return }
        guard let s = reviews.review(key, kind: .plan), let desk = reviews.desk(s) else {
            stop(k, step: .plan, reason: .planReview, note: "No daemon has the plan review.", p)
            return
        }
        inFlight.insert(key)
        let why = (order(p.ref.storeKey) ?? []).first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.why
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await desk.submit(.approve, summary: nil, post: true)
            } catch {
                self.inFlight.remove(key)
                self.stop(k, step: .plan, reason: .planReview, note: (error as? ProviderError)?.message ?? error.localizedDescription, p)
                self.tick(workstreams: WorkstreamIndex())
                return
            }
            // The start marks the item in flight again, and its own end ticks.
            self.inFlight.remove(key)
            self.start(k, step: .ship, why: why, p)
        }
    }

    /// Merges the code that passed its review, sets Done and closes the item. A conflict stops the item.
    private func merge(_ k: String, _ p: ProjectSummary) {
        let key = k.uppercased()
        guard !inFlight.contains(key) else { return }
        guard let s = reviews.review(key, kind: .code), let desk = reviews.desk(s) else {
            stop(k, step: .merge, reason: .mergeConflict, note: "No daemon has the code review.", p)
            return
        }
        if var r = itemsByKey[key] { r.step = .merge; r.updatedAt = now(); put(r) }
        inFlight.insert(key)
        let commits = s.repos.reduce(0) { $0 + $1.ahead }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.inFlight.remove(key); self.tick(workstreams: WorkstreamIndex()) }
            do {
                let r = try await self.merge(desk, p)
                if let bad = r.repos.first(where: { $0.result == .conflict }) {
                    let files = (bad.conflictFiles ?? []).joined(separator: ", ")
                    self.stop(k, step: .merge, reason: .mergeConflict, note: files.isEmpty ? r.error : files, p)
                } else if !r.merged {
                    self.stop(k, step: .merge, reason: .mergeConflict, note: r.error ?? "The merge did not apply.", p)
                } else {
                    self.finish(k, p, repos: r.repos.map(\.name), commits: commits)
                }
            } catch {
                self.stop(k, step: .merge, reason: .mergeConflict, note: (error as? ProviderError)?.message ?? error.localizedDescription, p)
            }
        }
    }

    /// Stops the item for you. The slot goes on. One row for each id.
    private func stop(_ k: String, step: QueueAutopilotStep, reason: QueueAutopilotStop, note: String?, _ p: ProjectSummary) {
        let key = k.uppercased(), t = now()
        var r = itemsByKey[key] ?? QueueAutopilotItem(key: key, project: p.ref.storeKey, step: step, state: .stopped, startedAt: t, updatedAt: t)
        let stamp = r.run ?? String(Int(r.startedAt.timeIntervalSince1970))
        r.step = step
        r.state = .stopped
        r.stop = reason
        r.note = note.map(EventDraft.clip)
        r.updatedAt = t
        put(r)
        var payload: [String: JSONValue] = ["project": .string(p.identifier), "step": .string(step.rawValue), "reason": .string(reason.rawValue)]
        if let note { payload["note"] = .string(String(note.prefix(200))) }
        row(.autopilotItemStopped, id: "autopilot:\(key):stopped:\(reason.rawValue):\(stamp)", item: key, project: p.identifier,
            "Autopilot stopped \(key) at \(Self.stepName(step)): \(reason.label)", payload: payload)
    }

    /// Closes the item. `repos`: autopilot merged it. Nil: the tracker shows it Done.
    private func finish(_ k: String, _ p: ProjectSummary, repos: [String]? = nil, commits: Int = 0) {
        let key = k.uppercased(), t = now()
        var r = itemsByKey[key] ?? QueueAutopilotItem(key: key, project: p.ref.storeKey, step: .merge, state: .merged, startedAt: t, updatedAt: t)
        guard r.state != .merged else { return }
        r.state = .merged
        r.stop = nil
        r.note = repos == nil ? Self.doneNote : nil
        r.updatedAt = t
        if repos != nil { r.step = .merge }
        put(r)
        guard let repos else { return }
        row(.autopilotItemMerged, id: "autopilot:\(key):merged:\(Int(t.timeIntervalSince1970))", item: key, project: p.identifier,
            "Autopilot merged \(key): \(repos.joined(separator: ", "))",
            payload: ["project": .string(p.identifier), "repos": .array(repos.map(JSONValue.string)), "commits": .int(commits)])
    }

    // MARK: Timers

    private func schedulePause(_ key: String, until: Date) {
        after(until.timeIntervalSince(now()), true) { [weak self] in self?.pauseEnded(key, until: until) }
    }

    /// The pause of a project ended. The record keeps its time: the engine reads it as on.
    private func pauseEnded(_ key: String, until: Date) {
        guard let rec = records[key], rec.mode == .on, rec.pausedUntil == until else { return }
        if mayAct(), let p = project(key) {
            row(.autopilotResumed, id: "autopilot:\(p.identifier.lowercased()):resumed:\(Int(until.timeIntervalSince1970))", item: nil, project: p.identifier,
                "Autopilot of \(p.identifier) resumed: the pause ended", payload: ["project": .string(p.identifier), "reason": .string("pause-ended")])
        }
        tick(workstreams: WorkstreamIndex())
    }

    /// The global pause ended. The global record keeps its time.
    private func allPausedEnded(until: Date) {
        guard let g = globalRecord, g.pausedUntil == until else { return }
        if mayAct() {
            row(.autopilotResumedAll, id: "autopilot:all:resumed:\(Int(until.timeIntervalSince1970))", item: nil, project: nil,
                "All projects resumed: the pause ended", payload: ["reason": .string("pause-ended")])
        }
        tick(workstreams: WorkstreamIndex())
    }

    /// One timer at the earliest end of the holds. A new earliest time makes a new timer. The timer reads the limits
    /// and the pace again first: the end of a pace hold is an estimate.
    private func scheduleLimitReset(_ limits: [QueueAutopilotLimit], now t: Date) {
        guard let at = limits.compactMap(\.resetsAt).min(), at > t, limitTimer != at else { return }
        limitTimer = at
        after(at.timeIntervalSince(t), true) { [weak self] in
            guard let self else { return }
            if self.limitTimer == at { self.limitTimer = nil }
            Task { @MainActor in
                await self.refreshLimits()
                self.tick(workstreams: WorkstreamIndex())
            }
        }
    }

    // MARK: Log

    /// A status reads the `autopilot.*` rows again when the last read is old.
    private func refreshLog(_ key: String) {
        guard logRead[key].map({ now().timeIntervalSince($0) > Self.logEvery }) ?? true, !logBusy.contains(key) else { return }
        logBusy.insert(key)
        let id = project(key)?.identifier.lowercased()
        Task { [weak self] in
            guard let self else { return }
            let r = await Result(awaiting: { try await self.rows(id) })
            await MainActor.run {
                self.logBusy.remove(key)
                self.logRead[key] = self.now()
                if case .success(let list) = r { self.log[key] = list.sorted { ($0.at, $0.id) > ($1.at, $1.id) } }
            }
        }
    }

    private func mergedToday(_ key: String, now t: Date) -> [QueueAutopilotStatus.Merged] {
        let day = calendar.startOfDay(for: t)
        return items(key).filter { $0.state == .merged && $0.updatedAt >= day && $0.note != Self.doneNote }.map {
            QueueAutopilotStatus.Merged(key: $0.key, what: planned.contains($0.key.uppercased()) ? .planCode : .code, at: $0.updatedAt,
                                        took: Int($0.updatedAt.timeIntervalSince($0.startedAt)))
        }
    }

    /// The note of the holds of a project: one sentence for each why and end time of the agents that hold.
    private func heldNote(_ key: String, limits: [QueueAutopilotLimit]) -> String? {
        let waits = (held[key] ?? [:]).sorted { $0.key.rawValue < $1.key.rawValue }
        guard !waits.isEmpty else { return nil }
        var groups: [(why: QueueAutopilotHoldWhy, until: Date?, agents: [String])] = []
        for w in waits {
            for a in w.value.agents {
                let l = limits.first { $0.agent == a } ?? QueueAutopilotLimit(agent: a, resetsAt: w.value.until)
                if let i = groups.firstIndex(where: { $0.why == l.why && $0.until == l.resetsAt }) { groups[i].agents.append(a) }
                else { groups.append((l.why, l.resetsAt, [a])) }
            }
        }
        return groups.map { g in g.why.text(g.agents.joined(separator: ", "), until: g.until.map { when($0, now: now()) }) }.joined(separator: " ")
    }

    // MARK: Store

    /// The disk records, plus the local writes that the disk does not have yet. A disk copy wins when it is newer.
    private func load() {
        records = mergeDisk(Dictionary(writes.load(QueueAutopilot.self).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), records, "p") { $0.updatedAt }
        itemsByKey = mergeDisk(Dictionary(writes.load(QueueAutopilotItem.self).map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { a, _ in a }), itemsByKey, "i") { $0.updatedAt }
        let disk = writes.load(QueueAutopilotGlobal.self).first { $0.id == QueueAutopilotGlobal.id }
        if let disk, let g = globalRecord, pending["g"] != nil, disk.updatedAt >= g.updatedAt { pending["g"] = nil }
        globalRecord = pending["g"] == nil ? disk ?? globalRecord : globalRecord ?? disk
    }

    private func mergeDisk<R>(_ disk: [String: R], _ memory: [String: R], _ prefix: String, updatedAt: (R) -> Date) -> [String: R] {
        var out = disk
        for (k, old) in memory where pending[prefix + k] != nil {
            if let d = disk[k], updatedAt(d) >= updatedAt(old) { pending[prefix + k] = nil } else { out[k] = old }
        }
        return out
    }

    private func put(_ r: QueueAutopilot) { records[r.id] = r; pending["p" + r.id] = r.updatedAt; writes.put(r); publish() }
    private func put(_ r: QueueAutopilotItem) { itemsByKey[r.key.uppercased()] = r; pending["i" + r.key.uppercased()] = r.updatedAt; writes.put(r); publish() }
    private func put(_ g: QueueAutopilotGlobal) { globalRecord = g; pending["g"] = g.updatedAt; writes.put(g); publish() }

    private func publish() { NotificationCenter.default.post(name: Self.changed, object: self) }

    /// A system row with a fixed id. The engine writes each id once.
    private func row(_ kind: Event.Kind, id: String, item: String?, project: String?, _ summary: String, payload: [String: JSONValue]) {
        guard written.insert(id).inserted else { return }
        events.pilot(kind, id: id, item: item, project: project, summary, payload: payload)
    }

    private func settings(_ p: ProjectSummary, field: String, by actor: EventActor) {
        events.action(.projectSettingsChanged, item: nil, project: p.identifier, verb: "settings", "Settings of \(p.identifier) changed: \(field)",
                      payload: ["project": .string(p.identifier), "fields": .array([.string(field)])], actorType: actor.type, actor: actor.name, via: actor.via)
    }

    // MARK: Helpers

    private func project(_ key: String) -> ProjectSummary? { store.snapshots[key]?.summary }

    private func by(_ actor: EventActor) -> String { actor.type == .human ? "human" : actor.name ?? "agent" }

    /// What happens to a plan that passes its review. With no value in the record, the queue rule of the project applies (OVERSIRE-1092).
    private func plans(_ rec: QueueAutopilot?, _ p: ProjectSummary) -> QueueAutopilot.Plans? {
        rec?.plans ?? (PROJECTS_CFG.local(p.identifier).queue?.afterPlan == .stop ? .review : nil)
    }

    /// The keys of the scope, upper case. Nil: the whole project. A scope that names an epic the project does not have gives an empty set.
    private func scopeKeys(_ scope: QueueAutopilot.Scope?, _ p: ProjectSummary) -> Set<String>? {
        guard let scope else { return nil }
        if let keys = scope.keys { return Set(keys.map { $0.uppercased() }) }
        guard let epic = scope.epic, let snap = store.snapshots[p.ref.storeKey] else { return [] }
        let ids = Set((snap.epics ?? []).filter { $0.id.rawValue.caseInsensitiveCompare(epic) == .orderedSame || ($0.key ?? "").caseInsensitiveCompare(epic) == .orderedSame }.map(\.id))
        return Set(snap.items.filter { i in i.epicId.map(ids.contains) ?? false || (i.otherEpicIds ?? []).contains { ids.contains($0) } }.map { $0.key.uppercased() })
    }

    /// False while the snapshot of the project does not show the epic of the scope.
    private func scopeKnown(_ scope: QueueAutopilot.Scope?, _ p: ProjectSummary) -> Bool {
        guard let epic = scope?.epic else { return true }
        return (store.snapshots[p.ref.storeKey]?.epics ?? []).contains { $0.id.rawValue.caseInsensitiveCompare(epic) == .orderedSame || ($0.key ?? "").caseInsensitiveCompare(epic) == .orderedSame }
    }

    private func inScope(_ c: QueueAutopilotCandidate, _ scope: QueueAutopilot.Scope?, _ p: ProjectSummary) -> Bool {
        scopeKeys(scope, p)?.contains(c.key.uppercased()) ?? true
    }

    /// Where the session of an item opens: the title of its Orca tab, else its worktree group.
    private func place(_ key: String, _ p: ProjectSummary) -> String? {
        guard let f = store.item(key: key) else { return nil }
        if PROJECTS_CFG.sessionPlace(p.identifier) == .tab { return SessionTab.of(f.item, in: f.snap).title }
        return WorktreeBinding.defaultGroup(key)
    }

    private static func same(_ a: QueueAutopilot, _ b: QueueAutopilot) -> Bool {
        a.mode == b.mode && a.pausedUntil == b.pausedUntil && a.scope == b.scope && a.plans == b.plans && a.since == b.since && a.by == b.by
    }

    private static func stepName(_ s: QueueAutopilotStep) -> String {
        switch s {
        case .plan: "Plan"
        case .ship: "Ship"
        case .merge: "Merge"
        }
    }

    /// "14:12" on the day of `now`, else "Tue 09:00". The autopilot actions use it for their summaries.
    func when(_ d: Date, now: Date) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.setLocalizedDateFormatFromTemplate(calendar.isDate(d, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm")
        return f.string(from: d)
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.setLocalizedDateFormatFromTemplate("yyyy-MM-dd")
        return f.string(from: d)
    }

    // MARK: The app wiring

    /// The runbook of a step for a project (OVERSIRE-1078). Nil for the merge, or when the project has none.
    static func runbook(_ step: QueueAutopilotStep, of p: ProjectSummary) -> Runbook? {
        switch step {
        case .plan: PROJECTS_CFG.runbook(for: p.identifier, use: .plan)
        case .ship: PROJECTS_CFG.runbook(for: p.identifier, use: .ship)
        case .merge: nil
        }
    }

    /// The agents that the steps of the runbook of a step run. An unknown name runs the default agent (OVERSIRE-1080).
    static func agents(of step: QueueAutopilotStep, in p: ProjectSummary) -> Set<String> {
        guard let book = runbook(step, of: p) else { return [] }
        return Set(book.steps.map { PROJECTS_CFG.runtime.runbookAgent($0.agent).name })
    }

    /// The agents at their account limit: each account at `reached` gives its agents and the earliest reset of its reached windows.
    @MainActor
    static func limits(page: AgentAccountsPage?, runtime: RuntimeConfig = PROJECTS_CFG.runtime) -> [QueueAutopilotLimit] {
        guard let page else { return [] }
        var out: [QueueAutopilotLimit] = []
        for a in page.accounts where a.level == .reached {
            let resets = a.limits?.windows.filter { $0.level == .reached }.compactMap(\.resetsAt).min()
            for agent in agents(of: a, page: page, runtime: runtime) { out.append(QueueAutopilotLimit(agent: agent, resetsAt: resets)) }
        }
        return out
    }

    /// The age of a pace page after which each account of it holds as failed.
    static let paceStale: TimeInterval = 30 * 60

    /// The agents that the pace holds (OVERSIRE-1145): with pacing on for autopilot, each account that is ahead, at the
    /// reserve or failed gives its agents, until the time when the account is back on pace. A page that is older than
    /// 30 min holds each account as failed. An account that the limits page does not list gives nothing.
    @MainActor
    static func paceHolds(pace: PacePage?, page: AgentAccountsPage?, runtime: RuntimeConfig = PROJECTS_CFG.runtime, now: Date) -> [QueueAutopilotLimit] {
        guard let pace, let page, pace.settings.on, pace.settings.applies.autopilot else { return [] }
        let stale = now.timeIntervalSince(pace.at) > paceStale
        var out: [QueueAutopilotLimit] = []
        for st in pace.accounts where stale || st.state.holdsStarts {
            guard let a = page.accounts.first(where: { $0.id == st.account }) else { continue }
            let why: QueueAutopilotHoldWhy
            switch st.state {
            case .ahead: why = .ahead
            case .atReserve: why = .reserve
            default: why = .failed
            }
            for agent in agents(of: a, page: page, runtime: runtime) {
                out.append(QueueAutopilotLimit(agent: agent, resetsAt: stale ? nil : st.until, why: stale ? .failed : why, account: st.account,
                                               harness: st.harness, window: stale ? nil : st.worst))
            }
        }
        return out
    }

    /// The agents that hold the new starts: the limits of the accounts and the holds of the pace, one entry for each agent.
    /// A limit wins, else the latest end.
    @MainActor
    static func holds(page: AgentAccountsPage?, pace: PacePage?, runtime: RuntimeConfig = PROJECTS_CFG.runtime, now: Date) -> [QueueAutopilotLimit] {
        var out: [String: QueueAutopilotLimit] = [:]
        var order: [String] = []
        for l in limits(page: page, runtime: runtime) + paceHolds(pace: pace, page: page, runtime: runtime, now: now) {
            guard let cur = out[l.agent] else {
                out[l.agent] = l
                order.append(l.agent)
                continue
            }
            let wins = l.why == .limit ? cur.why != .limit : cur.why != .limit && (l.resetsAt ?? .distantPast) > (cur.resetsAt ?? .distantPast)
            if wins { out[l.agent] = l }
        }
        return order.map { out[$0]! }
    }

    /// The agents that use an account: the agents of its defined account, else the agents with no account on its harness (the login of the Mac).
    static func agents(of a: AgentAccount, page: AgentAccountsPage, runtime: RuntimeConfig) -> [String] {
        if let id = a.defined, let v = page.defined?.first(where: { $0.def.id == id }) { return v.agents }
        if let v = page.defined?.first(where: { $0.observed.contains(a.id) }) { return v.agents }
        return runtime.agents.filter { runtime.sharedDef($0)?.account == nil && runtime.profile($0).cli == a.harness }
    }

    /// The map order of a project for the engine (OVERSIRE-1090): the open items of the map in queue order. An item with a
    /// blocker, a live session or a busy area has a hold. Nil while the map is not read.
    static func candidates(project: String, queue: WorkQueue, store: ProjectStore, workstreams: WorkstreamIndex) -> [QueueAutopilotCandidate]? {
        let snap = store.snapshots[project]
        let lane = queue.lane(project) ?? QueueLane(project: project, identifier: snap?.summary.identifier ?? project)
        guard let snap, let p = WorkQueue.plan(of: lane, store: store) else { return nil }
        let live = Set(queue.running(lane)), busy = queue.world(workstreams: workstreams).busyAreas(lane)
        let byKey = Dictionary(snap.items.map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let keys = p.graph.order.filter { p.graph.nodes[$0]?.isOpen == true }
        return QueueOrder.sorted(keys, graph: p.graph, schedule: p.schedule, pins: queue.pins(project)).compactMap { k in
            guard let n = p.graph.nodes[k], let item = byKey[k] else { return nil }
            let w = QueueOrder.why(k, graph: p.graph, schedule: p.schedule, pins: queue.pins(project))
            let why: String, slack: Int?
            switch w {
            case .pinned: (why, slack) = ("pinned", nil)
            case .critical: (why, slack) = ("critical", nil)
            case .slack(let d): (why, slack) = ("slack", d)
            case .notPlanned: return nil
            }
            let area = queue.world(workstreams: workstreams).areas(k).first { busy[$0] != nil && busy[$0] != k }
            let hold: String?
            if n.hasOpenBlocker { hold = "waits on " + (n.blockers + n.external).joined(separator: ", ") }
            else if n.state == .working || n.state == .input || live.contains(k) { hold = "session runs" }
            else { hold = area.map { "area busy: \($0)" } }
            return QueueAutopilotCandidate(key: k, parent: n.parent, hasSpec: n.state != .nospec, hold: hold, why: why, slack: slack,
                                           unblocks: p.graph.downstream(of: k).count)
        }
    }

    /// The last day of the plan of a project, in days from today. Nil while the map is not read.
    static func forecastEnd(project: String, queue: WorkQueue, store: ProjectStore) -> Int? {
        let lane = queue.lane(project) ?? QueueLane(project: project, identifier: store.snapshots[project]?.summary.identifier ?? project)
        return WorkQueue.plan(of: lane, store: store)?.schedule.end
    }

    /// The start rule of the project (OVERSIRE-1090) holds now: the rule of the project over the last item that started.
    static func mayStart(project: String, queue: WorkQueue, store: ProjectStore, workstreams: WorkstreamIndex) -> Bool {
        let rule = store.snapshots[project].map { PROJECTS_CFG.local($0.summary.identifier).queue?.startWhen } ?? nil
        return QueueLane.holds(rule ?? .slot, above: queue.state(project)?.lastStarted, world: queue.world(workstreams: workstreams))
    }
}
