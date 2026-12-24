import Foundation
import OverSireCore

// ─── Queue pilot ─────────────────────────────────────────────────────────────
// What the pages show of the Autopilot switch of each project (OVERSIRE-1099). The home daemon runs autopilot
// (OVERSIRE-1295): this book reads the records of the store and the status of the home. Use it on the main thread.

/// One row of the map order of a project (OVERSIRE-1090).
struct QueueAutopilotCandidate: Equatable {
    var key: String
    /// The key of the open parent of the item, as the map gives it.
    var parent: String?
    var hasSpec: Bool
    /// Nil: the item is ready (no open blocker, no busy area). Else why it waits, for example "waits on OVERSIRE-2".
    var hold: String?
    /// "critical", "slack" or "pinned".
    var why: String
    /// The slack of the item in days, when `why` is "slack".
    var slack: Int? = nil
    /// The open items that wait on this item.
    var unblocks: Int? = nil
}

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

/// Why autopilot does not turn on. Each case carries the identifier of the project.
enum QueueAutopilotRefusal: Error, Equatable {
    case noProject(String)
    case noRoot(String)
    case prMode(String)
    case noRunbook(String)
    case noDaemon

    var text: String {
        switch self {
        case .noProject(let p): return "OverSire has no loaded project \(p)."
        case .noRoot(let p): return "\(p.lowercased()) has no Orca workspace. Set it in Settings › Projects."
        case .prMode(let p): return "\(p.lowercased()) reviews code in pull requests. Autopilot merges only on the home."
        case .noRunbook(let p): return "\(p.lowercased()) has no Ship runbook. Set it in Settings › Runbooks."
        case .noDaemon: return "No daemon answers on this Mac."
        }
    }
}

final class QueuePilot {
    static let changed = Notification.Name("QueuePilotChanged")
    /// The status of the home reads again at most this often.
    static let readEvery: TimeInterval = 60
    /// The next rows that a preview shows.
    static let shown = 5
    /// The note of an item that the tracker shows as Done, with no merge of autopilot.
    static let doneNote = "Done in the tracker"

    private let writes: StoreWrites
    private let store: ProjectStore
    private let agents: AgentIndex
    /// The clock of the book. The tests set a fixed clock, as the actions do.
    var now: () -> Date
    private var observers: [NSObjectProtocol] = []

    /// The switch of each project, by store key.
    private var records: [String: QueueAutopilot] = [:]
    /// The items that autopilot took, by upper-case key.
    private var itemsByKey: [String: QueueAutopilotItem] = [:]
    private var globalRecord: QueueAutopilotGlobal?
    /// The last status of each project from the home daemon, by store key, and the time of the last read.
    private var answers: [String: QueueAutopilotStatus] = [:]
    private var readAt: [String: Date] = [:]

    /// The map order of a project (OVERSIRE-1090), by store key. Nil while the map is not read.
    var order: (String) -> [QueueAutopilotCandidate]? = { _ in nil }
    /// The app shows a sheet for each new ask of an agent (OVERSIRE-1100).
    var asked: () -> Void = {}
    /// The calendar of the texts and of "today". Tests use a fixed time zone.
    var calendar: Calendar = .current
    /// The last day of the plan of a project, in days from today. Nil: no plan.
    var planEnd: (String) -> Int? = { _ in nil }
    /// `autopilot.get` of a project on the home daemon. It gives the agents that hold the new starts.
    var read: (_ project: String) async throws -> QueueAutopilotStatus = { _ in throw ProviderError.transport("No daemon is live.") }

    init(writes: StoreWrites, store: ProjectStore, agents: AgentIndex, now: @escaping () -> Date = Date.init) {
        self.writes = writes
        self.store = store
        self.agents = agents
        self.now = now
        load()
        let names = Set([QueueAutopilot.collection, QueueAutopilotItem.collection, QueueAutopilotGlobal.collection])
        observers.append(NotificationCenter.default.addObserver(forName: StoreWrites.remoteChanged, object: writes, queue: .main) { [weak self] n in
            guard let c = n.userInfo?["collection"] as? String, names.contains(c) else { return }
            self?.load()
            self?.publish()
            self?.asked()
        })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Reads

    func setting(_ project: String) -> QueueAutopilot? { records[project] }

    /// Puts records in memory only, for the tests and `--uishots` (OVERSIRE-1101). Nothing goes to the store.
    func seed(records: [QueueAutopilot], items: [QueueAutopilotItem] = [], global: QueueAutopilotGlobal? = nil) {
        self.records = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        itemsByKey = Dictionary(items.map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        globalRecord = global
    }

    /// `.off` with no record. The global record applies.
    func phase(_ project: String) -> QueueAutopilotPhase { records[project]?.phase(at: now(), global: globalRecord) ?? .off }

    func global() -> QueueAutopilotGlobal? { globalRecord }

    func items(_ project: String) -> [QueueAutopilotItem] { itemsByKey.values.filter { $0.project == project }.sorted { $0.key < $1.key } }

    /// The autopilot parts of the Queue page: the switch and the items from the store, the agents that hold from the home.
    func status(_ p: ProjectSummary) -> QueueAutopilotStatus {
        let key = p.ref.storeKey, tracked = items(key), answer = answer(key)
        var st = QueueAutopilotStatus(project: p.identifier, state: .off, slots: AGENTS.slots(key))
        switch phase(key) {
        case .on: st.state = .on
        case .paused(let until, let all):
            st.state = .paused
            st.pausedBy = all ? .all : .project
            st.until = until
        case .off: break
        }
        st.running = tracked.filter { $0.state == .running }.map { QueueAutopilotStatus.Running(key: $0.key, step: $0.step) }
        st.needsYou = tracked.filter { $0.state == .stopped || $0.state == .waits }.map {
            QueueAutopilotStatus.NeedsYou(key: $0.key, step: $0.step, reason: $0.stop, note: $0.note)
        }
        st.limited = answer?.limited
        // Only the home knows that autopilot made the plan of a merged item.
        st.mergedToday = mergedToday(key, now: now()).map { m in
            var m = m
            m.what = answer?.mergedToday?.first { $0.key.caseInsensitiveCompare(m.key) == .orderedSame }?.what ?? m.what
            return m
        }
        return st
    }

    /// The steps that wait for an agent, of each project with autopilot on.
    func holds() -> [QueueAutopilotStatus.Hold] {
        records.values.filter { $0.mode == .on }.flatMap { answer($0.project)?.holds ?? [] }
    }

    /// The global pause, and one line for each project with a record.
    func overview() -> QueueAutopilotOverview {
        let t = now(), all = globalRecord?.pausedUntil(at: t)
        let lines = records.values.sorted { $0.identifier < $1.identifier }.map { rec -> QueueAutopilotOverview.ProjectLine in
            let tracked = items(rec.project)
            var line = QueueAutopilotOverview.ProjectLine(project: rec.identifier, name: store.snapshots[rec.project]?.summary.title, state: .off, slots: AGENTS.slots(rec.project),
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
        return QueueAutopilotOverview(allPausedUntil: all, projects: lines)
    }

    /// The dry run for the sheet of an ask. It writes nothing.
    func preview(_ p: ProjectSummary, options: QueueAutopilotOptions) -> QueueAutopilotPreview {
        let key = p.ref.storeKey, rec = records[key], t = now()
        let taken = Set(items(key).map { $0.key.uppercased() })
        let keys = scopeKeys(options.scope ?? rec?.scope, p)
        let scoped = (order(key) ?? []).filter { keys?.contains($0.key.uppercased()) ?? true }
        let ready = scoped.filter { $0.hold == nil && !taken.contains($0.key.uppercased()) }
        let shown = Array(ready.prefix(Self.shown))
        let plans = options.plans ?? self.plans(rec, p) ?? .auto
        var books: QueueAutopilotPreview.Runbooks?
        if let plan = Self.runbook(.plan, of: p), let ship = Self.runbook(.ship, of: p) {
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
        guard Self.runbook(.ship, of: p) != nil else { return .noRunbook(id) }
        guard agents.ready != nil else { return .noDaemon }
        return nil
    }

    // MARK: The home

    /// The last answer of the home for a project. An old answer reads again, and a new one publishes.
    private func answer(_ key: String) -> QueueAutopilotStatus? {
        if let id = store.snapshots[key]?.summary.identifier, readAt[key].map({ now().timeIntervalSince($0) > Self.readEvery }) ?? true {
            readAt[key] = now()
            let read = self.read
            Task { [weak self] in
                guard let st = try? await read(id), let self else { return }
                await MainActor.run {
                    guard self.answers[key] != st else { return }
                    self.answers[key] = st
                    self.publish()
                }
            }
        }
        return answers[key]
    }

    private func mergedToday(_ key: String, now t: Date) -> [QueueAutopilotStatus.Merged] {
        let day = calendar.startOfDay(for: t)
        return items(key).filter { $0.state == .merged && $0.updatedAt >= day && $0.note != Self.doneNote }.map {
            QueueAutopilotStatus.Merged(key: $0.key, what: .code, at: $0.updatedAt, took: Int($0.updatedAt.timeIntervalSince($0.startedAt)))
        }
    }

    // MARK: Store

    private func load() {
        records = Dictionary(writes.load(QueueAutopilot.self).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        itemsByKey = Dictionary(writes.load(QueueAutopilotItem.self).map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        globalRecord = writes.load(QueueAutopilotGlobal.self).first { $0.id == QueueAutopilotGlobal.id }
    }

    private func publish() { NotificationCenter.default.post(name: Self.changed, object: self) }

    // MARK: Helpers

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

    /// Where the session of an item opens: the title of its Orca tab, else its worktree group.
    private func place(_ key: String, _ p: ProjectSummary) -> String? {
        guard let f = store.item(key: key) else { return nil }
        if PROJECTS_CFG.sessionPlace(p.identifier) == .tab { return SessionTab.of(f.item, in: f.snap).title }
        return WorktreeBinding.defaultGroup(key)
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

    /// The agents that use an account: the agents of its defined account, else the agents with no account on its harness (the login of the Mac).
    static func agents(of a: AgentAccount, page: AgentAccountsPage, runtime: RuntimeConfig) -> [String] {
        if let id = a.defined, let v = page.defined?.first(where: { $0.def.id == id }) { return v.agents }
        if let v = page.defined?.first(where: { $0.observed.contains(a.id) }) { return v.agents }
        return runtime.agents.filter { runtime.sharedDef($0)?.account == nil && runtime.profile($0).cli == a.harness }
    }

    /// The map order of a project (OVERSIRE-1090): the open items of the map in queue order. An item with a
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
}
