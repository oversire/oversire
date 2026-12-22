import Foundation
import OverSireCore

/// The conductor runs of the home daemon (OVERSIRE-1149). The run page, the epic page and the `conduct.*` actions
/// read it. It reads the open runs on start and each 60 s, soon after a `conduct.*` or `pace.*` event, and each 10 s
/// for a run that a page shows.
@MainActor
final class ConductBook {
    nonisolated static let changed = Notification.Name("ConductBook.changed")

    enum Status: Equatable {
        case idle, loading, ok, noDaemon, homeOffline(String), oldHome(String), failed(String)

        /// The text for a state with no data, or nil.
        var text: String? {
            switch self {
            case .idle, .loading, .ok: return nil
            case .noDaemon: return "Runs need the OverSire daemon. Set it up in Settings › Machines."
            case .homeOffline(let m): return m.isEmpty ? "The home daemon does not answer." : "The home daemon on \(m) does not answer."
            case .oldHome(let m): return "The home daemon on \(m) has no runs yet. Update oversire on \(m)."
            case .failed(let t): return t
            }
        }
    }

    /// The home daemon, where the runs live. Nil: no daemon.
    var home: () async -> DaemonClient? = { nil }
    /// The daemon of a machine of the group. The launch of a conductor goes to the daemon of its machine.
    var machine: (MachineName) async -> DaemonClient? = { _ in nil }

    private(set) var status: Status = .idle
    private var runs: [ConductRunID: ConductRun] = [:]
    private var watching: Set<ConductRunID> = []
    /// The name of the home machine, read once for each daemon (by its base URL).
    private var homeMachine: (base: URL, name: String)?
    private var started = false
    private var poll: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    private var soon: Task<Void, Never>?
    private var again = false
    private let after: (TimeInterval, Bool, @escaping () -> Void) -> Void
    private let bus: ChangeBus

    init(home: @escaping () async -> DaemonClient? = { nil },
         after: @escaping (TimeInterval, Bool, @escaping () -> Void) -> Void = { seconds, wall, block in
             DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: block)
         }, bus: ChangeBus = .shared) {
        self.home = home
        self.after = after
        self.bus = bus
    }

    // MARK: Reads

    /// Reads the open runs now and each 60 s.
    func start() {
        guard !started else { return }
        started = true
        refreshSoon()
        schedulePoll()
    }

    /// Reads the open runs, then each run that a page shows or that closed on home.
    func refresh() async {
        guard let c = await home() else { return end(.noDaemon, changed: false) }
        if status == .idle || status == .noDaemon { status = .loading }
        if homeMachine?.base != c.base, let m = try? await c.whoami().machine.rawValue { homeMachine = (c.base, m) }
        do {
            let list = try await c.conductRuns(open: true)
            let open = Set(list.map(\.id))
            let gone = runs.values.filter { $0.state.isOpen && !open.contains($0.id) }.map(\.id)
            var changed = false
            for r in list { changed = keep(r) || changed }
            for id in watching.union(gone) where !open.contains(id) { changed = await read(id, from: c) || changed }
            end(.ok, changed: changed)
        } catch ProviderError.notFound {
            end(.oldHome(homeMachine?.name ?? ""), changed: false)
        } catch ProviderError.transport {
            end(.homeOffline(homeMachine?.name ?? ""), changed: false)
        } catch {
            end(.failed(DaemonClient.reason(error)), changed: false)
        }
    }

    /// Reads one run now. A 404 removes it: the home has no such run.
    func refresh(_ id: ConductRunID) async {
        guard let c = await home(), await read(id, from: c) else { return }
        post()
    }

    /// A run from an action reply or from a conductRun frame of home.
    func apply(_ r: ConductRun) {
        guard keep(r) else { return }
        post()
    }

    /// A `conduct.*` or `pace.*` event is a hint: the book reads again soon.
    func received(_ e: Event) {
        if ["conduct", "pace"].contains(e.kind.domain) { refreshSoon() }
    }

    /// A page shows the run: the book reads it now and each 10 s.
    func watch(_ id: ConductRunID) {
        watching.insert(id)
        if watch == nil { watchDue() }
    }

    /// The page that showed the run is gone.
    func unwatch(_ id: ConductRunID) { watching.remove(id) }

    /// Waits for the reads that run now. For tests.
    func settled() async {
        while let t = poll ?? watch ?? soon { await t.value }
    }

    func run(_ id: ConductRunID) -> ConductRun? { runs[id] }

    /// The runs that can go on, oldest first.
    var open: [ConductRun] { runs.values.filter(\.state.isOpen).sorted { $0.started < $1.started } }

    /// The open run of a scope, by its key, its short id, its epic id or its item.
    func open(scope key: String) -> ConductRun? {
        open.first { r in
            [r.scope.item, r.scope.key, r.scope.shortID, r.scope.epic].compactMap { $0 }.contains { $0.caseInsensitiveCompare(key) == .orderedSame }
        }
    }

    // MARK: Private

    /// Ends a read: sets the status, and posts when the status or a run changed.
    private func end(_ s: Status, changed: Bool) {
        if changed || status != s { status = s; post() }
    }

    /// Keeps a newer copy of the run. True when the book changed.
    private func keep(_ r: ConductRun) -> Bool {
        if let old = runs[r.id], old.updated > r.updated { return false }
        if runs[r.id] == r { return false }
        runs[r.id] = r
        return true
    }

    /// Reads one run from `c`. True when the book changed.
    private func read(_ id: ConductRunID, from c: DaemonClient) async -> Bool {
        do {
            return keep(try await c.conductRun(id))
        } catch ProviderError.notFound {
            guard runs[id] != nil else { return false }
            runs[id] = nil
            return true
        } catch {
            return false
        }
    }

    /// A read soon. A call that comes while the read runs asks for one more read after it.
    func refreshSoon() {
        guard soon == nil else { again = true; return }
        soon = Task { [weak self] in
            guard let self else { return }
            defer { self.soon = nil }
            repeat { self.again = false; await self.refresh() } while self.again
        }
    }

    private func watchDue() {
        watch = Task { [weak self] in
            guard let self else { return }
            defer { self.watch = nil }
            for id in self.watching { await self.refresh(id) }
            if !self.watching.isEmpty { self.scheduleWatch() }
        }
    }

    private func pollDue() {
        poll = Task { [weak self] in
            guard let self else { return }
            defer { self.poll = nil }
            await self.refresh()
            self.schedulePoll()
        }
    }

    private func scheduleWatch() {
        after(10, false) { [weak self] in MainActor.assumeIsolated { self?.watchDue() } }
    }

    private func schedulePoll() {
        after(60, true) { [weak self] in MainActor.assumeIsolated { self?.pollDue() } }
    }

    private func post() {
        bus.post(DataChange(.conduct, origin: .event))
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

@MainActor let CONDUCT = ConductBook()
