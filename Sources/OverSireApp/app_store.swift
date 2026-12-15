import Foundation
import OverSireCore
import OverSireSync

// OverSire state lives in the store, one JSON file for each collection.
// The selftest writes to a temp folder.
let STORE_DIR = CommandLine.arguments.contains("--selftest")
    ? NSTemporaryDirectory() + "oversire-selftest-\(ProcessInfo.processInfo.processIdentifier)/store"
    : (CONFIG_DIR as NSString).appendingPathComponent("store")
let STORE_WRITES = StoreWrites(store: LocalStore(dir: URL(fileURLWithPath: STORE_DIR)))

/// A store that can read its records without waiting, at start.
protocol StartReading { func stored<R: StoreRecord>(_ type: R.Type) -> [R] }

extension LocalStore: StartReading {}

extension SyncedStore: StartReading {
    nonisolated func stored<R: StoreRecord>(_ type: R.Type) -> [R] { local.stored(type) }
}

/// The UI path to the store. Writes run in call order and the caller does not wait.
final class StoreWrites: @unchecked Sendable {
    /// Posted on the main thread for a record that came from the cloud. userInfo["collection"] is its collection.
    static let remoteChanged = Notification.Name("StoreRemoteChanged")

    private let lock = NSLock()
    private var current: any Store
    private let local: LocalStore?
    private var home: StoreHome?           // main thread only
    private var watch: Task<Void, Never>?   // main thread only
    private var health: Task<Void, Never>?  // main thread only
    private let syncReport = StoreSyncReport()
    private var last: Task<Void, Never>?   // main thread only
    /// The replica after a 409 of the old home. nil: none now. GroupSync sets it.
    var rehome: @Sendable (StoreNotHome) async -> StoreReplica? = { _ in nil }
    /// The id of the group, for the replica id of its home.
    var group: () -> String? = { nil }

    var store: any Store { lock.withLock { current } }

    /// The files on disk under each store. Records of the hub-only collections go here.
    var files: (any Store)? { local }

    init(store: any Store) {
        current = store
        local = store as? LocalStore
    }

    /// Free mode (`.local` with no SyncedStore yet) keeps the LocalStore. A replica of the same identity changes in place,
    /// and the SyncedStore keeps its outbox. A new identity (another cloud device) gets a new SyncedStore. Main thread only.
    func use(_ next: StoreHome) {
        guard let local, next != home else { return }
        home = next
        let replica = next.replica(http: URLSessionTransport(), group: group())
        let synced = store as? SyncedStore
        if let synced, next.identity == nil || next.identity == synced.device {
            Task { await synced.use(replica) }
            changed(AIOutput.collection)
            return
        }
        guard let identity = next.identity else { return }
        watch?.cancel()
        health?.cancel()
        if let synced { Task { await synced.stop() } }
        let rehome = self.rehome
        let made = ENV.store(local: local, identity: identity, replica: replica, rehome: { await rehome($0) })
        lock.withLock { current = made }
        changed(AIOutput.collection)
        health = Task { [syncReport] in
            for await h in await made.healthChanges() {
                await MainActor.run { if let e = syncReport.entry(h) { APP_LOG.write(e) } }
            }
        }
        watch = Task {
            for await c in await made.remoteChanges() {
                await MainActor.run {
                    NotificationCenter.default.post(name: Self.remoteChanged, object: self, userInfo: ["collection": c.collection])
                }
            }
        }
        syncNow()
    }

    /// Tells the pages that a record of the collection changed outside the UI, for example by a runner frame.
    func changed(_ collection: String) {
        NotificationCenter.default.post(name: Self.remoteChanged, object: self, userInfo: ["collection": collection])
    }

    /// Sends the outbox and reads the cloud ops now. Free mode does nothing.
    func syncNow() {
        if let synced = store as? SyncedStore { Task { await synced.sync() } }
    }

    func put<R: StoreRecord>(_ r: R) { run(R.collection) { try await $0.put(r) } }

    func delete<R: StoreRecord>(_ type: R.Type, id: String) { run(R.collection) { try await $0.delete(type, id: id) } }

    /// The records on disk. Use it only at start: it does not see writes that did not end.
    func load<R: StoreRecord>(_ type: R.Type) -> [R] { (store as? any StartReading)?.stored(type) ?? [] }

    private func run(_ what: String, _ op: @escaping @Sendable (any Store) async throws -> Void) {
        let (store, prev) = (self.store, last)
        last = Task {
            await prev?.value
            do { try await op(store) } catch {
                log.error("Store write \(what, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// Turns the sync health of the store into log lines. An error line opens the problem "Store sync". The next ok line clears it.
/// Main thread only.
final class StoreSyncReport: @unchecked Sendable {
    static let job = "Store sync"
    /// A failure shows after this time. A short outage shows nothing.
    static let failAfter: TimeInterval = 300
    /// The same line again after this time keeps the problem open: ProblemTracker closes a problem after 24 h with no error.
    static let refresh: TimeInterval = 3600

    private var last: (message: String, at: Date)?
    /// Nil until the first health after the launch.
    private var clear: Bool?

    /// The line for a new health, or nil when nothing changed.
    func entry(_ h: StoreSyncHealth) -> LogEntry? {
        if let m = Self.message(h) {
            if let last, last.message == m, h.at.timeIntervalSince(last.at) < Self.refresh { return nil }
            last = (m, h.at)
            clear = false
            let names = h.held.map(\.collection).joined(separator: ", ")
            return LogEntry(at: h.at, level: .error, area: .sync, job: Self.job, subject: names.isEmpty ? nil : names, message: m)
        }
        // A short failure keeps the last state.
        guard h.error == nil, clear != true else { return nil }
        // The first good health after a launch clears a problem of the last run, with a quiet line.
        let launch = clear == nil
        clear = true
        last = nil
        var e = LogEntry(at: h.at, level: .ok, area: .sync, job: Self.job, message: launch ? "The store syncs." : "The store syncs again.")
        if launch { e.verbose = true }
        return e
    }

    /// The problem text, or nil when the store syncs.
    static func message(_ h: StoreSyncHealth) -> String? {
        var parts: [String] = []
        if !h.held.isEmpty {
            var seen = Set<String>()
            let why = h.held.map(\.message).filter { seen.insert($0).inserted }.map(trim).joined(separator: "; ")
            let names = h.held.map(\.collection).joined(separator: ", ")
            let wait = h.heldOps == 1 ? "1 change waits" : "\(h.heldOps) changes wait"
            parts.append("The store does not sync \(names): \(owner(h.replica)) refuses \(h.held.count == 1 ? "it" : "them") (\(why)). \(wait).")
        }
        if let error = h.error, let since = h.failingSince, h.at.timeIntervalSince(since) >= failAfter {
            parts.append("The store does not sync: \(trim(error)).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// "the cloud", or "the home Mac mini" for "member:<group>/mini".
    static func owner(_ replica: String?) -> String {
        guard let replica else { return "the store home" }
        if replica == SyncedStore.cloudReplica { return "the cloud" }
        guard replica.hasPrefix("member:"), let slash = replica.lastIndex(of: "/") else { return "the store home" }
        return "the home Mac \(replica[replica.index(after: slash)...])"
    }

    private static func trim(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    }
}

extension StoreMigration {
    /// Moves the state of older versions into the store once. The old copies go after a success.
    static func runForApp(_ writes: StoreWrites) async {
        let queueFile = FileManager.default.contents(atPath: QUEUE_PATH)
        let m = StoreMigration(defaults: UserDefaults.standard.dictionaryRepresentation(), queueFile: queueFile)
        let store = writes.store
        switch await Result(awaiting: { try await m.run(into: store) }) {
        case .success:
            guard m.hasWork else { return }
            UserDefaults.standard.removeObject(forKey: StoreMigration.ignoredKey)
            if queueFile != nil { try? FileManager.default.moveItem(atPath: QUEUE_PATH, toPath: QUEUE_PATH + ".migrated") }
            log.info("Moved the old queue and ignored failures into the store")
        case .failure(let e):
            log.error("Store migration failed: \(e.message, privacy: .public)")
        }
    }
}
