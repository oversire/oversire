import Cocoa
import OverSireCore

// ─── Work queue ──────────────────────────────────────────────────────────────
// Items wait in one lane per project. Start now, or autopilot (QueuePilot, OVERSIRE-1099), starts the first item with
// no open blocker when a slot is free and its start condition holds.

extension QueueEntry.Condition {
    var label: String {
        switch self {
        case .slot: return "When a slot frees"
        case .ciPassed: return "After the one above passes CI"
        case .done: return "After the one above is done"
        case .tonight: return "Tonight from 22:00"
        }
    }
}

// What the queue needs to know about the world. A struct of closures, so the selftest can fake it.
struct QueueWorld {
    var busy: (QueueLane) -> Int
    var slots: (QueueLane) -> Int
    var ciPassed: (String) -> Bool
    var done: (String) -> Bool
    var now: Date
    var blockers: (String) -> [String]? = { _ in [] }   // open blockers of a key; nil while the relations load
    var areas: (String) -> [String] = { _ in [] }       // code areas of a key (cloud)
    var busyAreas: (QueueLane) -> [String: String] = { _ in [:] }   // area → the key that runs in it (cloud)
    var sharable: (QueueLane, String) -> Bool = { _, _ in false }   // a feature area that two items can hold (cloud)
    var unplanned: (String) -> String? = { _ in nil }   // the state name of a key in Backlog or Triage, else nil (OVERSIRE-373)
    /// The start rule of the project of the lane. It wins over the condition of the entry. Nil: the entry sets it.
    var startWhen: (QueueLane) -> QueueEntry.Condition? = { _ in nil }
}

// Why the queue skips an entry.
enum QueueHold: Equatable {
    case waits(on: [String])
    case area(String, runs: String)
    case planFirst(state: String)
    case unknown

    var isArea: Bool { if case .area = self { return true } else { return false } }

    var reason: String {
        switch self {
        case .waits(let keys): return "⏸ Waits on " + keys.joined(separator: ", ")
        case .area(let a, let k): return "⊘ Area busy: \(a) · \(k) runs"
        case .planFirst(let st): return "◇ Plan first: the item is in \(st), not planned"
        case .unknown: return "Reads the relations…"
        }
    }
}

// One lane on the Queue board: Running, Up next, Waits and Held. Pure.
struct QueueBoard: Equatable {
    struct Card: Equatable {
        var key: String
        var areas: [String] = []
        var note: String? = nil
        var clash: String? = nil   // the other card and the area that they share
    }

    var running: [Card] = []
    var free = 0                   // free slots
    var next: [Card] = []          // in start order
    var waits: [Card] = []
    var held: [Card] = []

    /// `held`: the keys and holds of the cloud work orders of this lane. A draft orders the lane and changes the areas.
    init(lane: QueueLane, running: [String], slots: Int, holds: [String: QueueHold], held: [(key: String, hold: WorkOrderHold?)] = [],
         areas: (String) -> [String], kind: (String) -> AreaKind, draft: PlanDraft? = nil) {
        func a(_ k: String) -> [String] { draft.map { $0.areas(of: k, base: areas(k)) } ?? areas(k) }
        let keys = draft.map { $0.order(lane.entries.map(\.key)) } ?? lane.entries.map(\.key)
        self.running = running.sorted().map { Card(key: $0, areas: a($0)) }
        free = max(0, slots - running.count)
        for k in keys {
            guard let h = holds[k] else { next.append(Card(key: k, areas: a(k))); continue }
            waits.append(Card(key: k, areas: a(k), note: Self.note(h)))
        }
        self.held = held.map { Card(key: $0.key, areas: $0.hold?.areas ?? [], note: $0.hold.flatMap(Self.note)) }
        // Cards that run at the same time and share an area.
        let plan = PlanBoard(cards: self.running.map { .init(key: $0.key, areas: $0.areas, running: true) } + next.map { .init(key: $0.key, areas: $0.areas) },
                             slots: slots)
        let clashes = plan.clashes(kind: kind)
        for i in self.running.indices { self.running[i].clash = clashes[self.running[i].key].map { "\($0.other) (\($0.area))" } }
        for i in next.indices { next[i].clash = clashes[next[i].key].map { "\($0.other) (\($0.area))" } }
    }

    var isEmpty: Bool { running.isEmpty && next.isEmpty && waits.isEmpty && held.isEmpty }

    static func note(_ h: QueueHold) -> String {
        switch h {
        case .waits(let keys): return "⏸ Waits for " + keys.joined(separator: ", ")
        case .area(_, let k): return "⊘ Area used by \(k)"
        case .planFirst(let st): return "◇ Plan first · \(st)"
        case .unknown: return "Reads the relations…"
        }
    }

    static func note(_ h: WorkOrderHold) -> String? {
        if !h.blockers.isEmpty { return "⏸ Waits for " + h.blockers.map(\.key).joined(separator: ", ") }
        if !h.areas.isEmpty { return "⊘ Area busy: " + h.areas.joined(separator: ", ") }
        return nil
    }

    /// The Now, Next and Later board of the Planner, with the draft applied.
    static func plan(lane: QueueLane, running: [String], areas: (String) -> [String], slots: Int, draft: PlanDraft?) -> PlanBoard {
        let keys = draft.map { $0.order(lane.entries.map(\.key)) } ?? lane.entries.map(\.key)
        func a(_ k: String) -> [String] { draft.map { $0.areas(of: k, base: areas(k)) } ?? areas(k) }
        let cards = running.sorted().map { PlanBoard.Card(key: $0, areas: a($0), running: true) } + keys.map { PlanBoard.Card(key: $0, areas: a($0)) }
        return PlanBoard(cards: cards, slots: slots)
    }
}

extension QueueLane {
    struct Pick {
        var entry: QueueEntry?            // the entry to start now
        var next: String?                 // the first entry with no hold
        var holds: [String: QueueHold]    // key → hold
    }

    /// An item in Backlog or Triage does not ship. A Plan entry starts in each state.
    /// The first entry with no open blocker and no busy area starts when a slot is free and its condition holds.
    /// The start rule of the project wins over the condition of the entry.
    /// The condition keeps the lane order: a later entry does not pass the next entry because of it. Pure.
    func pick(state: QueueLaneState?, world: QueueWorld) -> Pick {
        var p = Pick(holds: [:])
        let busyAreas = world.busyAreas(self)
        for e in entries {
            if e.runbook != Runbook.planID, let st = world.unplanned(e.key) { p.holds[e.key] = .planFirst(state: st); continue }
            if let hold = Self.hold(e.key, world: world, busyAreas: busyAreas.filter { !world.sharable(self, $0.key) }) { p.holds[e.key] = hold; continue }
            if p.next == nil { p.next = e.key }
        }
        guard let first = entries.first(where: { $0.key == p.next }), world.busy(self) < world.slots(self) else { return p }
        if Self.holds(world.startWhen(self) ?? first.condition, above: state?.lastStarted, world: world) { p.entry = first }
        return p
    }

    /// Whether a start condition holds now. `above`: the last item that started in the lane; nil: nothing started.
    /// Autopilot reads the same rule for a project with no lane (OVERSIRE-1099).
    static func holds(_ c: QueueEntry.Condition, above: String?, world: QueueWorld) -> Bool {
        switch c {
        case .slot: return true
        case .ciPassed: return above.map(world.ciPassed) ?? true
        case .done: return above.map(world.done) ?? true
        case .tonight:
            let h = Calendar.current.component(.hour, from: world.now)
            return h >= 22 || h < 6
        }
    }

    private static func hold(_ key: String, world: QueueWorld, busyAreas: [String: String]) -> QueueHold? {
        guard let open = world.blockers(key) else { return .unknown }
        if !open.isEmpty { return .waits(on: open) }
        for a in world.areas(key) { if let k = busyAreas[a], k != key { return .area(a, runs: k) } }
        return nil
    }
}

// The lanes of the queue. The daemon writes them (OVERSIRE-1273). Only the pins of an accepted plan and a freed slot are written here.
final class WorkQueue {
    static let changed = Notification.Name("WorkQueueChanged")

    private(set) var lanes: [QueueLane] = []
    private(set) var states: [String: QueueLaneState] = [:]   // by project
    private var released: Set<String> = []   // agents that hold no slot, for example after an approved "looks done"
    private let writes: StoreWrites
    private let store: ProjectStore
    private let agents: AgentIndex
    private var observer: NSObjectProtocol?
    /// The area book with a cloud account, else nil.
    var areaBook: () -> ItemAreaBook? = { nil }
    var planner: () -> PlannerBook? = { nil }
    var runs: () -> [RunbookRun] = { RUNBOOKS.open }

    init(writes: StoreWrites, store: ProjectStore, agents: AgentIndex) {
        self.writes = writes
        self.store = store
        self.agents = agents
        load()
        observer = NotificationCenter.default.addObserver(forName: StoreWrites.remoteChanged, object: writes, queue: .main) { [weak self] n in
            guard let self, let c = n.userInfo?["collection"] as? String, [QueueLane.collection, QueueLaneState.collection].contains(c) else { return }
            self.load()
            self.publish()
        }
    }

    var count: Int { lanes.reduce(0) { $0 + $1.entries.count } }
    func contains(_ key: String) -> Bool { lanes.contains { $0.entries.contains { $0.key == key.uppercased() } } }
    func lane(_ project: String) -> QueueLane? { lanes.first { $0.project == project } }
    func state(_ project: String) -> QueueLaneState? { states[project] }
    /// The pinned keys of the project, the first first.
    func pins(_ project: String) -> [String] { lane(project)?.pins ?? [] }

    /// The plan of a lane from the project store: the graph of the project scope and its schedule, with no signals.
    /// It loads the relations of the plan keys. Nil when the project is not tracked or no relation is read: the lane keeps its order.
    static func plan(of lane: QueueLane, store: ProjectStore) -> (graph: PlanGraph, schedule: PlanSchedule)? {
        guard let snap = store.snapshots[lane.project] else { return nil }
        store.ensurePlan(lane.project)
        // With no relation read, the order of the map is not known: the lane keeps the priority order.
        guard store.relations.progress(store.planKeys(lane.project)).loaded > 0 else { return nil }
        let graph = PlanGraph.build(snap, epics: snap.epics ?? [], relations: store.relations.byKey, signals: PlanSignals(), today: Date(),
                                    outside: { store.doneState(key: $0) }, scope: .project)
        return (graph, PlanSchedule.build(graph))
    }

    // The first item of each lane.
    func upNext(store: ProjectStore) -> [QueueEntry] { lanes.compactMap(\.entries.first) }

    // MARK: Writes

    /// Sets the pins of the project in this order: an accepted Planner order becomes pins.
    func reorder(_ project: String, keys: [String]) {
        guard var lane = lane(project) else { return }
        let pins = keys.map { $0.uppercased() }
        lane.pins = pins.isEmpty ? nil : pins
        writes.put(lane)
        seed(lane)
    }

    // The agent of the key holds no slot now.
    func release(_ key: String) {
        released.insert(key.uppercased())
        publish()
    }

    /// The lane in memory, with no write. `--uishots` and the tests also use it.
    func seed(_ lane: QueueLane) {
        if let i = lanes.firstIndex(where: { $0.project == lane.project }) { lanes[i] = lane } else { lanes.append(lane) }
        publish()
    }

    // MARK: Slots

    // Agents of the lane that hold a slot and are not released, and the runs of the lane with a step that runs.
    // A background command holds its slot, "Blocked on you" and "Session done" free it. A run at a gate or paused holds none.
    func busy(_ lane: QueueLane) -> Int { running(lane).count }

    func running(_ lane: QueueLane) -> [String] {
        let prefix = lane.identifier.uppercased() + "-"
        let live = agents.agents.filter { k, a in
            k.hasPrefix(prefix) && !released.contains(k) && (a.phase == .starting || agents.state(k)?.holdsSlot == true)
        }.map(\.key)
        let runs = runs().filter { $0.state == .running && $0.item.key.uppercased().hasPrefix(prefix) }.map { $0.item.key.uppercased() }
        return Array(Set(live + runs))
    }

    /// The agents of the lane that left their slot, the newest first. A free slot names them.
    func left(_ lane: QueueLane) -> [(key: String, state: SessionState, at: Date)] {
        let prefix = lane.identifier.uppercased() + "-"
        let run = Set(running(lane))
        return agents.agents.compactMap { k, a -> (key: String, state: SessionState, at: Date)? in
            guard k.hasPrefix(prefix), !run.contains(k), let st = agents.state(k) else { return nil }
            return (k, st, a.since)
        }.sorted { $0.at > $1.at }
    }

    func world(workstreams: WorkstreamIndex?) -> QueueWorld {
        QueueWorld(
            busy: { [unowned self] in self.busy($0) },
            slots: { AGENTS.slots($0.project) },
            ciPassed: { k in workstreams?.stream(k)?.ci?.word == Tone.ok.word },
            done: { [unowned self] k in self.store.isDone(key: k) },
            now: Date(),
            blockers: { [unowned self] k in
                let rel = self.store.relations
                // A failed load does not hold the item for ever. The item page shows the error.
                guard rel.supports(k), rel.relations(k) != nil || rel.errors[k.uppercased()] == nil else { return [] }
                return rel.relations(k) == nil ? nil : self.store.blockers(of: k)
            },
            areas: { [unowned self] k in self.areaBook()?.areas(key: k) ?? [] },
            busyAreas: { [unowned self] lane in self.areaBook()?.busy(running: self.running(lane)) ?? [:] },
            sharable: { [unowned self] lane, a in self.planner()?.sharable(a, project: lane.project) ?? false },
            unplanned: { [unowned self] k in self.store.item(key: k).flatMap { $0.snap.unplanned($0.item) } },
            startWhen: { lane in PROJECTS_CFG.local(lane.identifier).queue?.startWhen })
    }

    // MARK: Store

    /// Reads the relations of the entries: a lane shows why each entry waits. Call it after each data change.
    func loadRelations() { store.relations.load(lanes.flatMap { $0.entries.map(\.key) }) }

    private func load() {
        lanes = writes.load(QueueLane.self).sorted { $0.identifier < $1.identifier }
        states = Dictionary(writes.load(QueueLaneState.self).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        loadRelations()
    }

    private func publish() { NotificationCenter.default.post(name: WorkQueue.changed, object: self) }
}
