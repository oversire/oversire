import Foundation
import OverSireCore

// ┊ OVERSIRE-702 The artifacts of the loaded items, on each machine of the group ┊

/// The artifacts of the items that a page loaded, on each machine of the group (OVERSIRE-702). Each daemon keeps the
/// artifacts of its own machine, so each row keeps its machine and each call goes to the daemon of that machine, as
/// ReviewBook does for the reviews. An artifact frame of a daemon reads the key of the frame on that machine again; a log
/// gap reads each loaded key of that machine. A failed read keeps the rows of the machine and sets its error. An old
/// daemon (`notFound`) gives no rows and no error. Use it on the main thread.
final class ArtifactBook {
    static let changed = Notification.Name("ArtifactBook.changed")
    /// The minimum time between two reads of a key that nobody forced.
    static let gate: TimeInterval = 30

    typealias Source = (machine: String, client: DaemonClient)
    typealias Read = (machine: String, result: Result<[ArtifactRow], ProviderError>)

    private let clients: () -> [Source]
    let now: () -> Date
    /// False for `--uishots`: the seeded rows stay.
    var reads = true
    private(set) var pages: [String: [String: [ArtifactRow]]] = [:]       // key → machine → rows
    private(set) var errors: [String: [(machine: String, text: String)]] = [:]   // key → each failed read, the last last
    private var readAt: [String: Date] = [:]                               // key → the last read that started
    /// The Recent rows of the Artifacts page (OVERSIRE-977), on each machine: machine → rows, and machine → the text
    /// of the last failed read. An old daemon (`notFound`) gives no rows and no error.
    private(set) var recent: [String: [ArtifactRow]] = [:]
    private(set) var recentErrors: [String: String] = [:]
    private var recentAt: Date?
    /// True when a read of the Recent rows ran, so the page can tell a first read from an empty daemon.
    var recentRead: Bool { recentAt != nil }

    init(clients: @escaping () -> [Source] = ArtifactBook.groupClients, now: @escaping () -> Date = Date.init) {
        self.clients = clients
        self.now = now
    }

    /// The daemons of the active machines.
    static func groupClients() -> [Source] {
        MainActor.assumeIsolated {
            guard let hub = ENV.machines else { return [] }
            return hub.active.map { (machine: $0.machine, client: $0.local ? hub.local : $0.client(http: hub.http)) }
        }
    }

    // MARK: What the page shows

    /// The rows of the key on all machines, by name, then machine.
    func rows(_ key: String) -> [ArtifactRow] {
        (pages[key] ?? [:]).values.flatMap { $0 }.sorted { a, b in a.name == b.name ? a.machine < b.machine : a.name < b.name }
    }

    /// The error of the last failed read of the key, for a note under the rows. Nil when each read worked or the daemon is old.
    func error(_ key: String) -> String? { errors[key]?.last.map { "\($0.machine): \($0.text)" } }

    // MARK: Reads

    /// Reads the key on each machine, at most once in `gate` unless `force`.
    func load(_ key: String, force: Bool = false) {
        guard reads, force || now().timeIntervalSince(readAt[key] ?? .distantPast) >= Self.gate else { return }
        readAt[key] = now()
        let list = clients()
        guard !list.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            let got = await withTaskGroup(of: Read.self) { g in
                for s in list { g.addTask { await self.read(key, s) } }
                var out: [Read] = []
                for await r in g { out.append(r) }
                return out
            }
            await MainActor.run { self.apply(key, got) }
        }
    }

    /// An artifact frame: each ticket of the frame reads again on that machine only. A frame with no ticket reads no
    /// key here, but a page that loaded the Recent rows (OVERSIRE-977) reads them again on that machine.
    func changed(_ f: ArtifactFrame, from machine: String) async {
        guard reads else { return }
        guard let s = await MainActor.run(body: { clients().first { $0.machine == machine } }) else { return }
        if await MainActor.run(body: { recentAt != nil }) {
            let r = await readRecent(s)
            await MainActor.run { applyRecent([r]) }
        }
        for key in f.tickets {
            let r = await read(key, s)
            await MainActor.run { apply(key, [r]) }
        }
    }

    /// A log gap of a machine: each loaded key reads again on that machine, and the Recent rows when a page loaded them.
    func refresh(machine: String) async {
        guard reads, let s = await MainActor.run(body: { clients().first { $0.machine == machine } }) else { return }
        if await MainActor.run(body: { recentAt != nil }) {
            let r = await readRecent(s)
            await MainActor.run { applyRecent([r]) }
        }
        let keys = await MainActor.run { readAt.keys.sorted() }
        for k in keys {
            let r = await read(k, s)
            await MainActor.run { apply(k, [r]) }
        }
    }

    /// The Recent rows of the Artifacts page (OVERSIRE-977), on each machine, at most once in `gate` unless `force`.
    /// A failed read keeps the rows of that machine and sets its error.
    func loadRecent(force: Bool = false) {
        guard reads, force || now().timeIntervalSince(recentAt ?? .distantPast) >= Self.gate else { return }
        recentAt = now()
        let list = clients()
        guard !list.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            let got = await withTaskGroup(of: Read.self) { g in
                for s in list { g.addTask { await self.readRecent(s) } }
                var out: [Read] = []
                for await r in g { out.append(r) }
                return out
            }
            await MainActor.run { self.applyRecent(got) }
        }
    }

    /// The Recent rows of all machines, newest first by `max(draft.at, updatedAt)`, then by id, with the filters of the page.
    func recentRows(_ f: ArtifactsFilter?) -> [ArtifactRow] {
        var rows = recent.values.flatMap { $0 }
        if let f {
            if let p = f.project { rows = rows.filter { $0.project == p || $0.tickets.contains { keyProject($0) == p } } }
            if let t = f.ticket { rows = rows.filter { $0.tickets.contains(t) } }
            if let state = f.state { rows = rows.filter { state.matches($0) } }
        }
        return rows.sorted { a, b in
            let x = max(a.draft?.at ?? a.updatedAt, a.updatedAt), y = max(b.draft?.at ?? b.updatedAt, b.updatedAt)
            return x == y ? a.id < b.id : x > y
        }
    }

    private func keyProject(_ key: String) -> String { key.split(separator: "-").first.map(String.init) ?? key }

    private func readRecent(_ s: Source) async -> Read {
        do { return (s.machine, .success(try await s.client.artifacts(limit: 100).artifacts)) }
        catch { return (s.machine, .failure((error as? ProviderError) ?? .transport(String(describing: error)))) }
    }

    /// Keeps the rows of a machine that failed, and drops its error when the read worked.
    private func applyRecent(_ got: [Read]) {
        for (m, r) in got {
            switch r {
            case .success(let rows): recent[m] = rows; recentErrors[m] = nil
            case .failure(let e):
                if e == .notFound { recent[m] = nil } else { recentErrors[m] = e.message }
            }
        }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    private func read(_ key: String, _ s: Source) async -> Read {
        do { return (s.machine, .success(try await s.client.artifacts(item: key).artifacts)) }
        catch { return (s.machine, .failure((error as? ProviderError) ?? .transport(String(describing: error)))) }
    }

    /// Keeps the rows of a machine that failed, drops the error of a machine that worked, and posts one change.
    private func apply(_ key: String, _ got: [Read]) {
        var page = pages[key] ?? [:]
        var errs = errors[key] ?? []
        for (m, r) in got {
            errs.removeAll { $0.machine == m }
            switch r {
            case .success(let rows): page[m] = rows
            case .failure(let e):
                // An old daemon has no route: no rows and no error.
                if e == .notFound { page[m] = nil } else { errs.append((m, e.message)) }
            }
        }
        pages[key] = page.isEmpty ? nil : page
        errors[key] = errs.isEmpty ? nil : errs
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    // MARK: Tests and `--uishots`

    /// The rows of each machine of one key, and its error, with no read.
    func set(_ key: String, _ page: [String: [ArtifactRow]], error: String? = nil) {
        pages[key] = page
        errors[key] = error.map { [("mba", $0)] }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// The Recent rows of each machine, with their errors, with no read, for tests and `--uishots`. It counts as a read,
    /// so the page shows the rows or the empty note, not the loading note.
    func setRecent(_ rows: [String: [ArtifactRow]], errors: [String: String] = [:]) {
        recent = rows
        recentErrors = errors
        recentAt = now()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// For tests: drops each row and each error.
    func clear() {
        pages = [:]
        errors = [:]
        readAt = [:]
        recent = [:]
        recentErrors = [:]
        recentAt = nil
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

let ARTIFACTS = ArtifactBook()
