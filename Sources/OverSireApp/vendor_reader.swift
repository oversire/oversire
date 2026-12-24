import Foundation
import OverSireCore
import OverSireSync

// ─── Vendor reader ───────────────────────────────────────────────────────────
// The daemon reads the services for the lists of the home app (OVERSIRE-1247).

@MainActor
final class VendorReader {
    private(set) var state: VendorDataState?
    var onState: ((VendorDataState) -> Void)?
    /// All waits of the reader. Tests replace it.
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private let client: () async -> DaemonClient?
    private let isHome: () -> Bool
    private let pull: () async -> Bool

    /// The reads that the daemon did not take yet, as one request.
    private struct Backlog {
        var request: VendorRefresh
        var waiters: [Waiter]
    }

    private struct Waiter {
        var once: FirstOf<VendorRefreshAnswer>
        var places: [String]
    }

    private var backlog: Backlog?
    private var retrying: Task<Void, Never>?
    /// The seconds of tries since the last new request.
    private var waited = 0
    /// The error text of the last try with no answer. Nil after a 409.
    private var noAnswer: String?
    private var open = 0
    private var settlers: [FirstOf<Void>] = []

    /// `isHome`: this Mac is the home.
    init(client: @escaping () async -> DaemonClient?, isHome: @escaping () -> Bool, pull: @escaping () async -> Bool) {
        self.client = client
        self.isHome = isHome
        self.pull = pull
    }

    /// The text for a home daemon that is too old for this app. Nil: the daemon is new enough, or it did not answer.
    nonisolated static func tooOld(_ features: [String]?, machine: String?) -> String? {
        guard let features, let machine, ![DaemonInfo.actions, DaemonInfo.vendorData].allSatisfy(features.contains) else { return nil }
        return "The OverSire daemon on \(machine) is too old for this app. Run oversire update there."
    }

    /// Reads the state of the daemon each minute.
    func start() {
        Task { [weak self, pause] in
            while self != nil {
                if let s = try? await self?.client()?.vendorData() {
                    self?.state = s
                    self?.onState?(s)
                }
                try? await pause(.seconds(60))
            }
        }
    }

    // MARK: Reads

    /// Asks the daemon to read, then pulls. A request that the daemon does not take goes again until it does.
    func read(_ r: VendorRefresh) async -> VendorRefreshAnswer {
        // Only the home reads for a request. An other Mac pulls the shared copy.
        guard isHome() else {
            _ = await pull()
            return VendorRefreshAnswer(done: true)
        }
        if r.hint == true {
            _ = try? await send(r)
            return VendorRefreshAnswer(done: true)
        }
        open += 1
        do {
            let answer = try await send(r)
            firstTryEnded()
            _ = await pull()
            return answer
        } catch {
            firstTryEnded()
            guard Self.again(error) else { return VendorRefreshAnswer(done: false, failed: Self.failures(Self.places(r), Self.text(error))) }
            return await keep(r, error)
        }
    }

    /// Waits until no first try of a `read` without `hint` is open, or until the limit.
    func settle(limit: Duration) async {
        // A read that started in this turn of the main thread runs first.
        await Task { @MainActor in }.value
        guard open > 0 else { return }
        await withCheckedContinuation { c in
            let once = FirstOf<Void>(c)
            settlers.append(once)
            Task { [pause] in
                try? await pause(limit)
                once.resume(())
            }
        }
    }

    private func firstTryEnded() {
        open -= 1
        guard open == 0 else { return }
        settlers.forEach { $0.resume(()) }
        settlers = []
    }

    private func send(_ r: VendorRefresh) async throws -> VendorRefreshAnswer {
        guard let c = await client() else { throw ProviderError.transport("The daemon does not answer.") }
        return try await c.refreshVendorData(r)
    }

    /// A 409: the daemon does not poll yet. No answer: it starts again.
    private static func again(_ error: Error) -> Bool {
        switch error as? ProviderError {
        case .vendor(code: "409", _), .transport: return true
        default: return false
        }
    }

    private static func isNoAnswer(_ error: Error) -> Bool {
        if case .transport = error as? ProviderError { return true }
        return false
    }

    private static func text(_ error: Error) -> String { (error as? ProviderError)?.message ?? error.localizedDescription }

    private static func places(_ r: VendorRefresh) -> [String] { (r.projects ?? []).map(\.storeKey) + (r.repos ?? []) }

    private static func failures(_ places: [String], _ error: String) -> [VendorFailure] { places.map { VendorFailure(place: $0, error: error) } }

    private func keep(_ r: VendorRefresh, _ error: Error) async -> VendorRefreshAnswer {
        noAnswer = Self.isNoAnswer(error) ? Self.text(error) : nil
        return await withCheckedContinuation { c in
            let waiter = Waiter(once: FirstOf(c), places: Self.places(r))
            backlog = Backlog(request: backlog?.request.joined(r) ?? r, waiters: (backlog?.waiters ?? []) + [waiter])
            waited = 0
            if retrying == nil { retry() }
            let wait = r.wait ?? 0
            Task { [weak self, pause] in
                if wait > 0 { try? await pause(.seconds(wait)) }
                let failed = self?.noAnswer.map { Self.failures(waiter.places, $0) } ?? []
                waiter.once.resume(VendorRefreshAnswer(done: false, failed: failed))
            }
        }
    }

    private func retry() {
        retrying = Task { [weak self, pause] in
            while !Task.isCancelled {
                guard let wait = self.map({ $0.waited < 60 ? 2 : 30 }) else { return }
                try? await pause(.seconds(wait))
                self?.waited += wait
                if await self?.tryAgain() != false { return }
            }
        }
    }

    /// True when no read waits.
    private func tryAgain() async -> Bool {
        guard let batch = backlog else { return true }
        backlog = nil
        do {
            let answer = try await send(batch.request)
            _ = await pull()
            for w in batch.waiters {
                w.once.resume(VendorRefreshAnswer(done: answer.done, failed: answer.failed.filter { w.places.contains($0.place) }))
            }
        } catch {
            if Self.again(error) {
                noAnswer = Self.isNoAnswer(error) ? Self.text(error) : nil
                backlog = Backlog(request: backlog.map { batch.request.joined($0.request) } ?? batch.request,
                                  waiters: batch.waiters + (backlog?.waiters ?? []))
            } else {
                for w in batch.waiters { w.once.resume(VendorRefreshAnswer(done: false, failed: Self.failures(w.places, Self.text(error)))) }
            }
        }
        if backlog != nil { return false }
        retrying = nil
        return true
    }

    // MARK: Logs

    /// The log line of one account. Area, job and host are those of the poll lines of the app, so a problem continues.
    static func pollLine(_ s: VendorAccountState, name: String) -> LogEntry {
        let github = s.account.provider == .github
        var e = LogEntry(level: s.error == nil ? .ok : .error, area: .sync, job: github ? "GitHub poll" : "\(name) poll",
                         host: github ? "gh" : s.account.id, message: s.error ?? "The daemon reads \(s.account.id).")
        e.verbose = s.error == nil ? true : nil
        return e
    }
}

private extension VendorRefresh {
    /// Both requests as one. The marks of both stay.
    func joined(_ o: VendorRefresh) -> VendorRefresh {
        func union<T: Hashable>(_ a: [T]?, _ b: [T]?) -> [T]? {
            var seen = Set<T>()
            let all = ((a ?? []) + (b ?? [])).filter { seen.insert($0).inserted }
            return all.isEmpty ? nil : all
        }
        return VendorRefresh(projects: union(projects, o.projects), repos: union(repos, o.repos),
                             wait: max(wait ?? 0, o.wait ?? 0), marks: union(marks, o.marks))
    }
}

/// The run and pull request lists of the home app after one delta.
struct HomeLists {
    let runs: [(String, [Run])]
    let prs: [(String, [ChangeRequest])]
    /// The pull requests that left the list as merged.
    let merged: [(repo: String, changes: [ChangeRequest])]

    /// `runs` and `prs` are the lists before the delta. `repos` is the selection of the local catalog.
    init(_ d: MirrorDelta, repos: [String], runs: [(String, [Run])], prs: [(String, [ChangeRequest])], login: String?) {
        self.runs = d.runs.map { docs in repos.map { ($0, docs[$0] ?? []) } } ?? runs
        let new = d.prs.map { docs in repos.map { ($0, (docs[$0] ?? []).map { $0.marked(login: login) }) } } ?? prs
        self.prs = new
        let listed = Dictionary(new.map { ($0.0, Set($0.1.map(\.number))) }, uniquingKeysWith: { a, _ in a })
        merged = d.prs == nil ? [] : prs.compactMap { repo, old in
            let left = Set(old.map(\.number)).subtracting(listed[repo] ?? [])
            let changes = (d.ended[repo] ?? []).filter { left.contains($0.number) && $0.state.uppercased() == "MERGED" }
            return changes.isEmpty ? nil : (repo, changes)
        }
    }
}

extension ChangeRequest {
    /// The mirror has no `mine`: it comes from the login of the user.
    func marked(login: String?) -> ChangeRequest {
        var c = self
        c.mine = login.map { author.login.caseInsensitiveCompare($0) == .orderedSame } ?? false
        return c
    }
}

/// Resumes once: with the first value of the job or of the timer.
final class FirstOf<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?

    init(_ c: CheckedContinuation<T, Never>) { cont = c }

    func resume(_ v: T) {
        let c: CheckedContinuation<T, Never>? = lock.withLock {
            defer { cont = nil }
            return cont
        }
        c?.resume(returning: v)
    }
}
