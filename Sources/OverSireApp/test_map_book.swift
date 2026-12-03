import Foundation
import OverSireCore
import OverSireAI

/// The test maps and the Verify settings of the repos, from the home daemon. The checkout routes go to the local daemon.
/// All calls start and end on the main queue.
final class TestMapBook {
    static let changed = Notification.Name("TestMapBook.changed")

    enum Failure: Error, LocalizedError, Equatable {
        case noHome
        case offline(String)
        /// The map changed on home after the edit started.
        case stale(String)
        case noCheckout(String)
        case ai(AIError)
        case daemon(String)

        var errorDescription: String? {
            switch self {
            case .noHome: return "Test maps live on the home daemon. Install the daemon in Settings › Machines."
            case .offline(let m): return "The daemon on \(m) does not answer. Try again when \(m) is online."
            case .stale(let m): return "The map changed on \(m). Reload to see it."
            case .noCheckout(let text), .daemon(let text): return text
            case .ai(let e): return e.message
            }
        }
    }

    enum Home: Equatable {
        case unknown
        case none
        case offline
        /// The home has no test maps: it needs an update.
        case old(String)
        case ready(String)
    }

    private let home: () async -> DaemonClient?
    private let local: () -> DaemonClient?
    private let ai: () -> AIClient?
    private let now: () -> Date

    private(set) var state: Home = .unknown
    /// The features of the home daemon.
    private(set) var homeFeatures: Set<String> = []
    private(set) var views: [String: TestMapView] = [:]
    private(set) var settings: [String: VerifyRepoSettings] = [:]
    private(set) var workflows: [String: [CIWorkflow]] = [:]
    private(set) var history: [String: [TestMapRevision]] = [:]
    /// The repos and orgs that a load read. A repo with no map has no view.
    private var loaded: Set<String> = []
    private var running = false
    private var failedAt: Date?
    /// A page build does not ask a home that failed again before this time.
    static let retryAfter: TimeInterval = 30

    init(home: @escaping () async -> DaemonClient?, local: @escaping () -> DaemonClient?, ai: @escaping () -> AIClient?,
         now: @escaping () -> Date = Date.init) {
        self.home = home
        self.local = local
        self.ai = ai
        self.now = now
    }

    var homeMachine: String? {
        switch state {
        case .old(let m), .ready(let m): return m
        case .unknown, .none, .offline: return nil
        }
    }

    func view(_ repo: String) -> TestMapView? { views[repo] }

    /// The repos with a map.
    var known: [String] { views.keys.sorted() }

    /// "owner/name" entries stay. An org entry gives the known maps of that org.
    static func repos(of s: ProjectLocalSettings, known: [String]) -> [String] {
        var out: [String] = []
        for g in s.github {
            let e = g.trimmingCharacters(in: .whitespaces)
            if e.isEmpty { continue }
            let add = e.contains("/") ? [e] : known.filter { $0.hasPrefix(e + "/") }.sorted()
            out += add.filter { !out.contains($0) }
        }
        return out
    }

    /// Reads the maps and the settings of the repos. An entry with no "/" is an org: it reads all maps of the org.
    func load(_ repos: [String], force: Bool, done: (() -> Void)? = nil) {
        let want = repos.filter { force || !loaded.contains($0) }
        let quiet = failedAt.map { now().timeIntervalSince($0) < Self.retryAfter } ?? false
        guard force || (!running && !quiet && (!want.isEmpty || state == .unknown)) else { done?(); return }
        running = true
        Task { [weak self] in
            guard let self else { return }
            let client = await self.home()
            guard let client, let info = try? await client.whoami() else {
                await self.apply { $0.failed(client == nil ? .none : .offline) }
                done.map { d in DispatchQueue.main.async { d() } }
                return
            }
            let machine = info.machine.rawValue
            let features = Set(info.features ?? [])
            guard info.has(DaemonInfo.testMaps) else {
                await self.apply { $0.failed(.old(machine)); $0.homeFeatures = features }
                done.map { d in DispatchQueue.main.async { d() } }
                return
            }
            var views: [TestMapView] = [], settings: [VerifyRepoSettings] = [], flows: [String: [CIWorkflow]] = [:]
            for r in want {
                let org = !r.contains("/")
                if let page = try? await client.testMaps(repo: org ? nil : r, prefix: org ? r + "/" : nil) { views += page.maps }
                guard !org else { continue }
                settings.append((try? await client.verifySettings(repo: r)) ?? VerifyRepoSettings(repo: r, pushCheck: .warn, jobs: []))
                if let wf = try? await client.ciWorkflows(repo: r) { flows[r] = wf.workflows }
            }
            await self.apply { b in
                b.state = .ready(machine)
                b.homeFeatures = features
                b.running = false
                b.failedAt = nil
                b.loaded.formUnion(want)
                for v in views { b.views[v.map.repo] = v }
                for s in settings { b.settings[s.repo] = s }
                b.workflows.merge(flows) { $1 }
                for org in want where !org.contains("/") {
                    for r in views.map(\.map.repo) where r.hasPrefix(org + "/") { b.loaded.insert(r) }
                }
            }
            done.map { d in DispatchQueue.main.async { d() } }
        }
    }

    private func failed(_ s: Home) {
        state = s
        running = false
        failedAt = now()
    }

    func loadHistory(_ repo: String, limit: Int = 20, done: @escaping (Result<[TestMapRevision], Failure>) -> Void) {
        onHome(done) { c in try await c.testMapHistory(repo: repo, limit: limit) } apply: { b, revs in b.history[repo] = revs }
    }

    func save(_ repo: String, base: Int, state: TestMapState, suites: [TestMapSuite], project: String,
              done: @escaping (Result<TestMap, Failure>) -> Void) {
        onHome(done) { c in try await c.saveTestMap(repo: repo, base: base, state: state, suites: suites, project: project) } apply: { $0.keep($1) }
    }

    func restore(_ repo: String, revision: Int, base: Int, project: String, done: @escaping (Result<TestMap, Failure>) -> Void) {
        onHome(done) { c in try await c.restoreTestMap(repo: repo, revision: revision, base: base, project: project) } apply: { $0.keep($1) }
    }

    /// `suites`: an edit of the proposal before the approval.
    func decide(_ repo: String, base: Int, approve: Bool, suites: [TestMapSuite]? = nil, project: String,
                done: @escaping (Result<TestMap, Failure>) -> Void) {
        onHome(done) { c in try await c.decideTestMap(repo: repo, base: base, approve: approve, suites: suites, project: project) } apply: { $0.keep($1) }
    }

    /// Reads the graphs again from the checkout of this Mac.
    func refresh(_ repo: String, done: @escaping (Result<TestMap, Failure>) -> Void) {
        guard let c = local() else { done(.failure(.noHome)); return }
        Task { [weak self] in
            do {
                let v = try await c.refreshTestMap(repo: repo)
                await self?.apply { $0.views[repo] = v }
                DispatchQueue.main.async { done(.success(v.map)) }
            } catch {
                let f = Self.failure(error, machine: "this Mac")
                DispatchQueue.main.async { done(.failure(f)) }
            }
        }
    }

    /// Writes the settings of each repo. It stops at the first failure.
    func setSettings(_ list: [VerifyRepoSettings], project: String, done: @escaping (Result<[VerifyRepoSettings], Failure>) -> Void) {
        onHome(done) { c in
            var out: [VerifyRepoSettings] = []
            for s in list { out.append(try await c.setVerifySettings(s, project: project)) }
            return out
        } apply: { b, out in for s in out { b.settings[s.repo] = s } }
    }

    /// Gets the outline from the local checkout, asks the AI and sends the proposal to home.
    func askAI(_ repo: String, mode: TestMapPrompts.Mode, project: String, done: @escaping (Result<TestMap, Failure>) -> Void) {
        guard let ai = ai() else { done(.failure(.ai(.notConfigured))); return }
        guard let c = local() else { done(.failure(.noHome)); return }
        Task { [weak self] in
            do {
                let outline = try await c.testMapOutline(repo: repo)
                await self?.ask(ai, repo, outline: outline, mode: mode, done: done)
            } catch {
                let f = Self.failure(error, machine: "this Mac")
                DispatchQueue.main.async { done(.failure(f)) }
            }
        }
    }

    @MainActor private func ask(_ ai: AIClient, _ repo: String, outline: TestMapOutline, mode: TestMapPrompts.Mode,
                                done: @escaping (Result<TestMap, Failure>) -> Void) {
        let v = views[repo]
        let input = TestMapPrompts.input(outline: outline, current: v?.map, graphs: v?.graphs ?? [], suspects: v?.suspects ?? [], mode: mode)
        ai.run(.testMap, input, id: "testMap:\(repo)") { [weak self] r in
            guard let self else { return }
            let p: TestMapProposal
            do {
                p = try TestMapPrompts.parse(try r.get(), base: v?.map.revision ?? 0, mode: mode, engine: ai.router.engines.first?.id ?? .apiKey, at: self.now())
            } catch {
                done(.failure(.ai(error as? AIError ?? .badReply(error.localizedDescription))))
                return
            }
            self.onHome(done) { c in try await c.proposeTestMap(repo: repo, p) } apply: { $0.keep($1) }
        }
    }

    /// A {"type":"testMap"} frame of home: read the map again when it is newer.
    func received(_ f: TestMapFrame) {
        guard loaded.contains(f.repo) || views[f.repo] != nil, (views[f.repo]?.map.revision ?? -1) < f.revision else { return }
        load([f.repo], force: true)
    }

    /// Uishots: a fixed home and its maps.
    func seed(home: String, views: [TestMapView], settings: [VerifyRepoSettings], workflows: [String: [CIWorkflow]] = [:],
              history: [String: [TestMapRevision]] = [:], features: Set<String> = []) {
        state = .ready(home)
        homeFeatures = features
        failedAt = .distantFuture
        for v in views { self.views[v.map.repo] = v; loaded.insert(v.map.repo) }
        for s in settings { self.settings[s.repo] = s; loaded.insert(s.repo) }
        self.workflows.merge(workflows) { $1 }
        self.history.merge(history) { $1 }
    }

    private func keep(_ map: TestMap) {
        var v = views[map.repo] ?? TestMapView(map: map)
        v.map = map
        views[map.repo] = v
        if history[map.repo] != nil { loadHistory(map.repo) { _ in } }
    }

    private func onHome<T>(_ done: @escaping (Result<T, Failure>) -> Void, _ call: @escaping (DaemonClient) async throws -> T,
                           apply then: @escaping (TestMapBook, T) -> Void) {
        let machine = homeMachine ?? "home"
        Task { [weak self] in
            guard let self, let c = await self.home() else { DispatchQueue.main.async { done(.failure(.noHome)) }; return }
            do {
                let v = try await call(c)
                await self.apply { then($0, v) }
                DispatchQueue.main.async { done(.success(v)) }
            } catch {
                let f = Self.failure(error, machine: machine)
                DispatchQueue.main.async { done(.failure(f)) }
            }
        }
    }

    @MainActor private func apply(_ change: (TestMapBook) -> Void) {
        change(self)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    static func failure(_ e: Error, machine: String) -> Failure {
        switch e as? ProviderError {
        case .vendor(code: "409", _)?: return .stale(machine)
        case .vendor(code: "404", let text)?: return .noCheckout(text)
        case .transport?: return .offline(machine)
        case let p?: return .daemon(p.message)
        case nil: return .daemon(e.localizedDescription)
        }
    }
}
