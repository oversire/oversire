import Foundation
import OverSireCore

/// The store of a Mac that syncs with the cloud hub or with the home daemon of its machine group. It wraps LocalStore and works offline.
/// A write goes to disk at once, and its op waits in the outbox until the server accepts it.
/// Remote ops apply when their hlc is newer (last write wins for each record). Other collections stay local.
/// The replica can change: a home move (409) or a group change. Each replica has its own cursor. The outbox keeps the ops
/// while there is no replica.
/// A replica that refuses an op (400) holds the collection of that op: its ops stay in the outbox, the other ops go,
/// and the held ops go again after `holdRetry` or with a new app version.
public actor SyncedStore: Store {
    public static let cursorKey = "store"
    /// A new home learns the deletes only from this list, so keep them much longer than the 30 days of a hub.
    public static let tombstoneDays = 365
    /// The time until a held collection goes again.
    public static let holdRetry: TimeInterval = 3600
    /// The collections that sync. Derived state and caches do not. The agents and the agent accounts live on the home
    /// daemon, and the app reads them through its API (OVERSIRE-937). The autopilot records go up and come down,
    /// so that the switch and the global pause reach the home app from each Mac (OVERSIRE-1098).
    public static let collections: [any StoreRecord.Type] = [
        QueueLane.self, QueueTrigger.self, IgnoredFailure.self, Pin.self, Snooze.self, Note.self, AgentLink.self,
        MemoryEntry.self, AIJob.self, Suggestion.self, ItemAreas.self, PlannerSettings.self, AreaCatalog.self, AreaCandidates.self,
        ChangedPaths.self, AIOutput.self, WorktreeBinding.self,
        QueueAutopilot.self, QueueAutopilotItem.self, QueueAutopilotGlobal.self, QueueLaneState.self, ReadMark.self,
    ]
    /// The collections that only the hub writes. They come down and never go up.
    public static let hubOnly: [any StoreRecord.Type] = [BillingState.self, WorkOrder.self, RunnerState.self, RunnerSession.self, AreaClaim.self]
    private static let byName = Dictionary(uniqueKeysWithValues: collections.map { ($0.collection, $0) })
    private static let pulled = Dictionary(uniqueKeysWithValues: (collections + hubOnly).map { ($0.collection, $0) })
    private static let names = pulled.keys.sorted()

    public nonisolated let local: LocalStore
    /// The device id in the hlc of each local write.
    public nonisolated let device: String
    private var replica: StoreReplica?
    private let rehome: @Sendable (StoreNotHome) async -> StoreReplica?
    private let clock: HybridClock
    private let outbox: Outbox
    private let cursors: CursorStore
    private let stateURL: URL?
    private let now: @Sendable () -> Date
    private let sleeper: any Clock<Duration>
    private let autoSync: Bool
    /// The app version. A new version sends the held collections again at once.
    private let version: String
    private var state: SyncState
    private var syncing = false
    private var syncAgain = false
    private var retry: Task<Void, Never>?
    private var holdTimer: Task<Void, Never>?
    private var backoff = Backoff()
    private var remote: [UUID: AsyncStream<StoreChange>.Continuation] = [:]
    private var watchers: [UUID: AsyncStream<StoreSyncHealth>.Continuation] = [:]
    public private(set) var lastSync: Date?
    public private(set) var lastError: String?
    /// The first failed sync after the last good one.
    public private(set) var failingSince: Date?

    /// The cloud hub as the replica, with the id "cloud".
    public init(local: LocalStore, replication: any StoreReplication, device: String, dir: URL?, cursors: CursorStore,
                now: @escaping @Sendable () -> Date = Date.init, sleeper: any Clock<Duration> = ContinuousClock(),
                autoSync: Bool = true, version: String = "") {
        self.init(local: local, replica: StoreReplica(id: Self.cloudReplica, replication: replication), device: device, dir: dir,
                  cursors: cursors, now: now, sleeper: sleeper, autoSync: autoSync, version: version)
    }

    /// dir holds the outbox and the record clocks. A nil dir keeps them in memory. autoSync off: only sync() sends.
    /// A nil replica keeps all ops in the outbox. rehome gives the replica after a 409 (nil: none now).
    public init(local: LocalStore, replica: StoreReplica?, device: String, dir: URL?, cursors: CursorStore,
                now: @escaping @Sendable () -> Date = Date.init, sleeper: any Clock<Duration> = ContinuousClock(),
                autoSync: Bool = true, version: String = "",
                rehome: @escaping @Sendable (StoreNotHome) async -> StoreReplica? = { _ in nil }) {
        self.local = local
        self.replica = replica
        self.rehome = rehome
        self.cursors = cursors
        self.now = now
        self.sleeper = sleeper
        self.autoSync = autoSync
        self.version = version
        self.device = device
        clock = HybridClock(device: device, now: now)
        outbox = Outbox(url: dir?.appendingPathComponent("outbox.json"))
        stateURL = dir?.appendingPathComponent("clocks.json")
        state = stateURL.flatMap { try? JSONDecoder().decode(SyncState.self, from: Data(contentsOf: $0)) } ?? SyncState()
        // A clock that went back after a restart still makes larger stamps.
        for hlc in state.clocks.values.map(\.hlc) + outbox.pending.map(\.hlc) { clock.observe(hlc) }
        if let replica, state.home == nil { state.home = replica.id }
        if state.home != replica?.id { state.held = nil }
    }

    /// The id of the cloud replica. Its cursor keeps the old key.
    public static let cloudReplica = "cloud"

    /// The id of the replica now. nil: local only.
    public var replicaID: String? { replica?.id }

    /// Changes the replica. A new home gets the full local store once, with the hlc of each record: the newest write wins there.
    /// nil keeps the ops in the outbox until a replica comes back.
    public func use(_ next: StoreReplica?) {
        switchTo(next)
        if next != nil, autoSync { Task { await self.sync() } }
    }

    private func switchTo(_ next: StoreReplica?) {
        guard next?.id != replica?.id else { replica = next; return }
        replica = next
        // The holds and the failures belong to the old replica.
        state.held = nil
        failingSince = nil
        holdTimer?.cancel()
        holdTimer = nil
        emitHealth()
        guard let next else { return saveState() }
        if let home = state.home, home != next.id { pushAll() }
        state.home = next.id
        saveState()
    }

    /// Queues each record and tombstone with its own hlc.
    private func pushAll() {
        let waiting = Set(outbox.pending.map { Self.key($0.collection, $0.id) })
        var values: [String: [String: JSONValue]] = [:]
        var ops: [StoreOp] = []
        for (key, c) in state.clocks where !waiting.contains(key) {
            guard let slash = key.firstIndex(of: "/") else { continue }
            let collection = String(key[..<slash]), id = String(key[key.index(after: slash)...])
            guard let type = Self.byName[collection] else { continue }
            if c.deleted {
                ops.append(StoreOp(collection: collection, id: id, op: .delete, hlc: c.hlc, device: clock.device))
            } else {
                let stored = values[collection] ?? Self.storedValues(type, in: local)
                values[collection] = stored
                if let value = stored[id] {
                    ops.append(StoreOp(collection: collection, id: id, op: .put, record: value, hlc: c.hlc, device: clock.device))
                }
            }
        }
        outbox.add(contentsOf: ops)
    }

    private static func storedValues<R: StoreRecord>(_ type: R.Type, in local: LocalStore) -> [String: JSONValue] {
        Dictionary(local.stored(type).compactMap { r in (try? JSONValue(r)).map { (r.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    private var cursorKey: String {
        guard let id = replica?.id, id != Self.cloudReplica else { return Self.cursorKey }
        return "\(Self.cursorKey)@\(id)"
    }

    public var pending: Int { outbox.pending.count }

    /// The sync state for the app: the held collections and the failures.
    public var health: StoreSyncHealth {
        let held = (state.held ?? [:]).values.sorted { $0.collection < $1.collection }
        let names = Set(held.map(\.collection))
        return StoreSyncHealth(at: now(), replica: replica?.id, held: held,
                               heldOps: names.isEmpty ? 0 : outbox.pending.filter { names.contains($0.collection) }.count,
                               lastSync: lastSync, failingSince: failingSince, error: lastError)
    }

    /// The health after each sync and each replica change.
    public func healthChanges() -> AsyncStream<StoreSyncHealth> {
        let id = UUID()
        let (stream, cont) = AsyncStream.makeStream(of: StoreSyncHealth.self)
        watchers[id] = cont
        cont.onTermination = { [weak self] _ in Task { await self?.dropWatcher(id) } }
        return stream
    }

    private func dropWatcher(_ id: UUID) { watchers[id] = nil }

    private func emitHealth() {
        guard !watchers.isEmpty else { return }
        let h = health
        for w in watchers.values { w.yield(h) }
    }

    // MARK: Store

    public func all<R: StoreRecord>(_ type: R.Type) async throws -> [R] { try await local.all(type) }

    public func get<R: StoreRecord>(_ type: R.Type, id: String) async throws -> R? { try await local.get(type, id: id) }

    public func put<R: StoreRecord>(_ record: R) async throws {
        guard Self.byName[R.collection] != nil else { return try await local.put(record) }
        if try await local.get(R.self, id: record.id) == record { return }
        let value = try JSONValue(record)
        let hlc = clock.next()
        state.clocks[Self.key(R.collection, record.id)] = RecordClock(hlc: hlc, deleted: false)
        try await local.put(record)
        queue(StoreOp(collection: R.collection, id: record.id, op: .put, record: value, hlc: hlc, device: clock.device))
    }

    public func delete<R: StoreRecord>(_ type: R.Type, id: String) async throws {
        guard Self.byName[R.collection] != nil else { return try await local.delete(type, id: id) }
        guard try await local.get(R.self, id: id) != nil else { return }
        let hlc = clock.next()
        state.clocks[Self.key(R.collection, id)] = RecordClock(hlc: hlc, deleted: true)
        try await local.delete(type, id: id)
        queue(StoreOp(collection: R.collection, id: id, op: .delete, hlc: hlc, device: clock.device))
    }

    /// Local and remote writes.
    public func changes() async -> AsyncStream<StoreChange> { await local.changes() }

    /// Only the writes that came from the server. A model that keeps records in memory reads them again.
    public func remoteChanges() -> AsyncStream<StoreChange> {
        let id = UUID()
        let (stream, cont) = AsyncStream.makeStream(of: StoreChange.self)
        remote[id] = cont
        cont.onTermination = { [weak self] _ in Task { await self?.dropStream(id) } }
        return stream
    }

    private func dropStream(_ id: UUID) { remote[id] = nil }

    private func emitRemote(_ c: StoreChange) {
        for s in remote.values { s.yield(c) }
    }

    private func queue(_ op: StoreOp) {
        outbox.add(op)
        saveState()
        if autoSync { Task { await self.sync() } }
    }

    // MARK: Sync

    /// Sends the outbox, then reads the remote ops. Calls during a sync run once more after it.
    /// A failed push does not stop the pull. A failure tries again later with a backoff.
    public func sync() async {
        guard replica != nil else { return }
        guard !syncing else { syncAgain = true; return }
        syncing = true
        defer {
            syncing = false
            emitHealth()
        }
        repeat {
            syncAgain = false
            do {
                // A new app version can sync more collections. It reads all ops again and sends the local records once.
                let grew = state.known != Self.names
                var pushError: (any Error)?
                do { try await push() } catch let e as StoreNotHome { throw e } catch { pushError = error }
                try await pull(all: grew)
                if !state.seeded || grew { try await seed() }
                if let pushError { throw pushError }
                lastSync = now()
                lastError = nil
                failingSince = nil
                backoff.reset()
                retry?.cancel()
                retry = nil
                scheduleHoldRetry()
            } catch let e as StoreNotHome {
                lastError = e.message
                let next = await rehome(e)
                // The store of another replica is not here yet: the next sync reads it.
                guard next != nil, next?.id != replica?.id else { switchTo(nil); return }
                switchTo(next)
                syncAgain = true
                continue
            } catch {
                lastError = Self.text(error)
                failingSince = failingSince ?? now()
                if error as? ProviderError != .unauthorized { scheduleRetry() }
                return
            }
        } while syncAgain
    }

    public func stop() {
        retry?.cancel()
        retry = nil
        holdTimer?.cancel()
        holdTimer = nil
    }

    static func text(_ error: any Error) -> String {
        switch error {
        case let e as ProviderError: return e.message
        case let e as StoreRefused: return e.message
        case let e as StoreNotHome: return e.message
        default: return error.localizedDescription
        }
    }

    // The held collections go again at the first retry time.
    private func scheduleHoldRetry() {
        holdTimer?.cancel()
        holdTimer = nil
        guard autoSync, let next = state.held?.values.map(\.retryAt).min() else { return }
        let wait = max(1, next.timeIntervalSince(now()))
        holdTimer = Task { [sleeper] in
            try? await sleeper.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            await self.sync()
        }
    }

    private func scheduleRetry() {
        guard retry == nil, autoSync else { return }
        let wait = backoff.next()
        retry = Task { [sleeper] in
            try? await sleeper.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await self.retried()
        }
    }

    private func retried() async {
        retry = nil
        await sync()
    }

    private func push() async throws {
        guard let replication = replica?.replication else { throw ProviderError.transport("The store has no home now") }
        let start = now()
        // An op of a collection that stopped to sync (an older version wrote it) does not go.
        let dropped = outbox.pending.filter { Self.byName[$0.collection] == nil }
        if !dropped.isEmpty { outbox.remove(dropped) }
        while true {
            let batch = Array(outbox.pending.filter { !isHeld($0.collection, at: start) }.prefix(100))
            if batch.isEmpty { break }
            try await send(batch, via: replication)
        }
        // A due hold that the replica did not refuse again ends.
        guard let held = state.held, held.values.contains(where: { due($0, at: start) }) else { return }
        state.held = held.filter { !due($0.value, at: start) }
        saveState()
    }

    /// Sends one batch. A refusal that names an op holds its collection. A refusal that names no op splits the batch.
    private func send(_ batch: [StoreOp], via replication: any StoreReplication) async throws {
        guard !batch.isEmpty else { return }
        do {
            _ = try await replication.push(batch)
            // A rejected op lost to a newer write. The pull brings that write.
            outbox.remove(batch)
        } catch let e as StoreRefused {
            if let i = e.op, batch.indices.contains(i) {
                let collection = batch[i].collection
                hold(collection, e.message)
                try await send(batch.filter { $0.collection != collection }, via: replication)
            } else if batch.count == 1 {
                hold(batch[0].collection, e.message)
            } else {
                let half = batch.count / 2
                try await send(Array(batch[..<half]), via: replication)
                let t = now()
                try await send(batch[half...].filter { !isHeld($0.collection, at: t) }, via: replication)
            }
        }
    }

    private func hold(_ collection: String, _ message: String) {
        var held = state.held ?? [:]
        held[collection] = StoreHold(collection: collection, message: message, since: held[collection]?.since ?? now(),
                                     retryAt: now().addingTimeInterval(Self.holdRetry), version: version)
        state.held = held
        saveState()
    }

    private func due(_ h: StoreHold, at t: Date) -> Bool { t >= h.retryAt || h.version != version }

    private func isHeld(_ collection: String, at t: Date) -> Bool {
        guard let h = state.held?[collection] else { return false }
        return !due(h, at: t)
    }

    private func pull(all: Bool) async throws {
        guard let replication = replica?.replication else { return }
        let key = cursorKey
        var cursor = all ? nil : cursors[key]
        var reset = false
        var seen = Set<String>()
        while true {
            let page = try await replication.pull(after: cursor)
            reset = reset || page.reset
            for op in page.ops {
                seen.insert(Self.key(op.collection, op.id))
                try await apply(op)
            }
            cursor = page.cursor
            if !page.more { break }
        }
        // Before the seed, the local records did not go to the server yet: keep them.
        if reset && state.seeded && !all { try await drop(keeping: seen) }
        pruneTombstones()
        saveState()
        cursors[key] = cursor
    }

    private func apply(_ op: StoreOp) async throws {
        clock.observe(op.hlc)
        let key = Self.key(op.collection, op.id)
        if let c = state.clocks[key], c.hlc >= op.hlc { return }
        // A collection of a newer app version stays on the server.
        guard let type = Self.pulled[op.collection] else { return }
        try await write(type, op, key: key)
    }

    private func write<R: StoreRecord>(_ type: R.Type, _ op: StoreOp, key: String) async throws {
        switch op.op {
        case .put:
            guard let value = op.record,
                  let record = try? LocalStore.decoder.decode(R.self, from: JSONEncoder().encode(value)) else { return }
            state.clocks[key] = RecordClock(hlc: op.hlc, deleted: false)
            try await local.put(record)
        case .delete:
            state.clocks[key] = RecordClock(hlc: op.hlc, deleted: true)
            try await local.delete(type, id: op.id)
        }
        emitRemote(StoreChange(collection: R.collection, id: op.id, deleted: op.op == .delete))
    }

    // After a reset, a record that the server does not have is gone, unless its op still waits.
    private func drop(keeping seen: Set<String>) async throws {
        let waiting = Set(outbox.pending.map { Self.key($0.collection, $0.id) })
        for type in Self.collections + Self.hubOnly { try await drop(type, keeping: seen.union(waiting)) }
    }

    private func drop<R: StoreRecord>(_ type: R.Type, keeping: Set<String>) async throws {
        for r in try await local.all(type) where !keeping.contains(Self.key(R.collection, r.id)) {
            state.clocks[Self.key(R.collection, r.id)] = nil
            try await local.delete(type, id: r.id)
            emitRemote(StoreChange(collection: R.collection, id: r.id, deleted: true))
        }
    }

    // The records from before the pairing go to the server once, after the first pull.
    // A record that the server has already keeps the server copy.
    private func seed() async throws {
        for type in Self.collections { try await seed(type) }
        state.seeded = true
        state.known = Self.names
        saveState()
        if !outbox.pending.isEmpty { syncAgain = true }
    }

    private func seed<R: StoreRecord>(_ type: R.Type) async throws {
        var ops: [StoreOp] = []
        defer { outbox.add(contentsOf: ops) }
        for r in try await local.all(type) where state.clocks[Self.key(R.collection, r.id)] == nil {
            let hlc = clock.next()
            state.clocks[Self.key(R.collection, r.id)] = RecordClock(hlc: hlc, deleted: false)
            ops.append(StoreOp(collection: R.collection, id: r.id, op: .put, record: try JSONValue(r), hlc: hlc, device: clock.device))
        }
    }

    private func pruneTombstones() {
        let cutoff = HybridClock.millis(now()) - Int64(Self.tombstoneDays) * 86_400_000
        state.clocks = state.clocks.filter { _, c in !c.deleted || (HybridClock.parse(c.hlc)?.ms ?? 0) >= cutoff }
    }

    private func saveState() {
        guard let stateURL, let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: stateURL, options: .atomic)
    }

    static func key(_ collection: String, _ id: String) -> String { "\(collection)/\(id)" }
}

/// The hlc of the last write of one record. A delete keeps its hlc as a tombstone.
struct RecordClock: Codable, Hashable, Sendable {
    var hlc: String
    var deleted: Bool
}

struct SyncState: Codable, Sendable {
    var seeded = false
    var clocks: [String: RecordClock] = [:]
    /// The pulled collections at the last seed. Nil before this field.
    var known: [String]?
    /// The id of the last replica. Nil before this field.
    var home: String?
    /// The collections that the replica refused, by name. Nil before this field.
    var held: [String: StoreHold]?
}

/// A collection that the replica refused. Its ops wait in the outbox until `retryAt`, or until a new app version.
public struct StoreHold: Codable, Hashable, Sendable {
    public var collection: String
    /// The error of the replica, with no `ops[i]` start.
    public var message: String
    /// The first refusal.
    public var since: Date
    public var retryAt: Date
    /// The app version at the last refusal.
    public var version: String

    public init(collection: String, message: String, since: Date, retryAt: Date, version: String) {
        self.collection = collection
        self.message = message
        self.since = since
        self.retryAt = retryAt
        self.version = version
    }
}

/// The sync state of a SyncedStore at one time, for the problem list of the app.
public struct StoreSyncHealth: Equatable, Sendable {
    public var at: Date
    /// The replica id: "cloud", or "member:<group>/<machine>". Nil: local only.
    public var replica: String?
    public var held: [StoreHold]
    /// The ops of the held collections in the outbox.
    public var heldOps: Int
    public var lastSync: Date?
    /// The first failed sync after the last good one.
    public var failingSince: Date?
    public var error: String?

    public init(at: Date, replica: String?, held: [StoreHold] = [], heldOps: Int = 0, lastSync: Date? = nil,
                failingSince: Date? = nil, error: String? = nil) {
        self.at = at
        self.replica = replica
        self.held = held
        self.heldOps = heldOps
        self.lastSync = lastSync
        self.failingSince = failingSince
        self.error = error
    }
}

extension JSONValue {
    /// The JSON form of a record, as LocalStore writes it.
    public init<T: Encodable>(_ value: T) throws {
        self = try JSONDecoder().decode(JSONValue.self, from: LocalStore.encoder.encode(value))
    }
}
