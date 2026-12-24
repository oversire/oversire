import Cocoa
import OverSireCore
import OverSireSync

// ─── Live sync ───────────────────────────────────────────────────────────────
// The cloud and the daemons give one event stream. The events are hints: they name the repos
// and projects to refresh. The daemon reads the data.

let CURSORS_PATH = (CONFIG_DIR as NSString).appendingPathComponent("cursors.json")

// The consumer of the events. GHActionsBar implements it.
protocol RelaySink: AnyObject {
    func relayRefresh(repos: [String], done: @escaping (Bool) -> Void)
    func relayProjectRefresh(_ events: [(workspace: String, project: String?)], done: @escaping (Bool) -> Void)
    func relayFullRefresh(done: @escaping (Bool) -> Void)
    /// A live feed of a tracker account went up or down. It does no refresh.
    func relayFeedChanged(_ account: AccountID, live: Bool)
}

// Splits a batch of events into a repo refresh and a project refresh.
struct RefreshPlan {
    var repos: [String] = []
    var projects: [(workspace: String, project: String?)] = []   // nil project: all projects of the tracker account
    /// The machines whose sessions changed. AgentIndex polls them.
    var sessionMachines: [String] = []
    /// The machines whose daemon has a new question or a new waiting session.
    var questionMachines: [String] = []

    /// resyncs: tracker accounts that must refresh all their projects.
    /// machines: the machines of the group. A session event of a daemon names its machine in account.id.
    init(_ events: [ProviderEvent], resyncs: [AccountID] = [], knownRepos: [String], machines: Set<String> = []) {
        let byLower = Dictionary(knownRepos.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        for a in resyncs { project(a.id, nil) }
        for e in events {
            switch e.subject {
            case .run(let r): repo(r.repo?.path, byLower)
            case .job(let j): repo(j.run.repo?.path, byLower)
            case .change(let c): repo(c.repo.path, byLower)
            case .repo(let r): repo(r.path, byLower)
            case .project(let p): project(p.account.id, p.id)
            case .item(let i): project(i.project.account.id, i.project.id)
            case .session:
                let machine = e.account.id
                guard machines.contains(machine) else { break }
                if !sessionMachines.contains(machine) { sessionMachines.append(machine) }
                if ["question", "waiting"].contains(e.action), !questionMachines.contains(machine) { questionMachines.append(machine) }
            default: break
            }
        }
    }

    var wantsRepoRefresh: Bool { !repos.isEmpty }
    var wantsProjectRefresh: Bool { !projects.isEmpty }

    private mutating func repo(_ path: String?, _ byLower: [String: String]) {
        guard let r = path.flatMap({ byLower[$0.lowercased()] }), !repos.contains(r) else { return }
        repos.append(r)
    }

    private mutating func project(_ account: String, _ id: String?) {
        if projects.contains(where: { $0.workspace == account && ($0.project == nil || $0.project == id) }) { return }
        if id == nil { projects.removeAll { $0.workspace == account } }
        projects.append((account, id))
    }
}

/// Runs the event sources and turns their events into refreshes. Main thread only.
/// The daemons and the cloud push. This app polls no vendor.
final class LiveSync {
    enum State: Equatable { case off, connecting, live, error(String) }

    weak var sink: RelaySink?
    /// The daemons. Each active link gets a source.
    var machines: MachineHub? {
        didSet { group = machines.map { GroupSync(hub: $0) } }
    }
    /// The runner path and the store home of the group.
    private(set) var group: GroupSync?
    let secrets: SecretStore
    let cursors: CursorStore

    /// The last `cloud.status` of a home with the feature actions. The home then holds the cloud link.
    var daemonCloud: CloudStatus? {
        didSet {
            guard daemonCloud != oldValue else { return }
            update()
            if cloud == nil { state = daemonCloud.map(State.init) ?? .off }
            bus.post(DataChange(.connection, origin: .event))
        }
    }

    /// The last rows of `cloud.hooks`. Nil with an old daemon.
    var daemonHooks: [HookStatus]? {
        didSet {
            guard daemonHooks != oldValue else { return }
            onHooks?()
            bus.post(DataChange(.connection, origin: .event))
        }
    }
    var onHooks: (() -> Void)?

    /// The state of the cloud.
    private(set) var state: State = .off {
        didSet {
            guard state != oldValue else { return }
            log.info("Cloud: \(String(describing: self.state), privacy: .public)")
            bus.post(DataChange(.connection, origin: .event))
        }
    }
    private(set) var lastEventAt: Date?
    /// The last burst of events. The window footer shows one ring for it.
    private(set) var lastBurstAt: Date?
    var bus: ChangeBus = .shared
    /// Runs the CLI calls of the local daemon. Nil: the calls time out.
    var appCalls: ((MachineLink) -> AppCalls?)?
    /// The link to the local daemon connected. Runs after each connect.
    var onLocalLive: ((MachineLink) -> Void)?
    /// A mirror frame of the group home. A client pulls then.
    var onMirror: (() -> Void)?
    /// A test map changed on the group home.
    var onTestMap: ((TestMapFrame) -> Void)?
    /// A click of a client for this app. It comes only from the group home, and only the app that leads runs it.
    var onMemberCall: ((MemberCall, MachineLink) -> Void)?
    /// A link click for this app, from any linked daemon. The owner lease does not apply.
    var onOpenRoute: ((OpenRoute, MachineLink) -> Void)?

    private var merger: EventMerger?
    private var cloud: CloudSource?
    private var daemons: [CloudSource] = []
    /// The live feeds of the daemon.
    private var feeds: [AccountID: LiveFeedState] = [:]
    private var healthTasks: [Task<Void, Never>] = []
    private var consumer: Task<Void, Never>?
    private var watching = false
    private var buffer: [ProviderEvent] = []
    private var burstStart: Date?
    private var resyncs: [AccountID] = []
    private var fullResync = false
    private var flushWork: DispatchWorkItem?
    private var pathWatch: UUID?
    private var plan: Plan?
    // Callbacks of stopped sources can still come. They carry an old generation.
    private var generation = 0

    /// What the sources read. A change starts them again.
    private struct Plan: Equatable {
        var cloud: Bool
        var links: [MachineLink]
    }

    init(secrets: SecretStore, cursors: CursorStore = CursorStore(url: URL(fileURLWithPath: CURSORS_PATH))) {
        self.secrets = secrets
        self.cursors = cursors
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
    }

    /// The cloud cursor was a user default before the sync sources.
    static func migrateCursor(into cursors: CursorStore, defaults: UserDefaults = .standard) {
        let old = defaults.integer(forKey: "relayCursor")
        defaults.removeObject(forKey: "relayCursor")
        if old > 0, cursors[CloudSource.cursorKey] == nil { cursors[CloudSource.cursorKey] = Cursor(rawValue: String(old)) }
    }

    var isHealthy: Bool { state == .live }

    // MARK: Lifecycle

    enum SourceKind { case cloud, daemons }

    /// The sources that run. A client uses no cloud. It reads only the daemons.
    static func sourceKinds(mode: AppMode, cloud: Bool) -> Set<SourceKind> {
        mode == .full && cloud ? [.daemons, .cloud] : [.daemons]
    }

    /// Makes the sources again from the machines and the cloud settings.
    func start() {
        stopSources()
        generation += 1
        let gen = generation
        let p = currentPlan()
        plan = p
        var cloud: CloudSource?
        if Self.sourceKinds(mode: MODE, cloud: p.cloud).contains(.cloud) { cloud = makeCloud(generation: gen) } else { useCloud(nil) }
        let daemons = makeDaemons(p.links, generation: gen)
        let onCloudHealth: @Sendable (SourceHealth) -> Void = { h in
            DispatchQueue.main.async { [weak self] in if self?.generation == gen { self?.cloudHealth(h) } }
        }
        let merger = EventMerger(cloud: cloud, others: daemons as [any EventSource], onCloudHealth: onCloudHealth)
        self.cloud = cloud
        self.daemons = daemons
        self.merger = merger
        if cloud == nil { state = daemonCloud.map(State.init) ?? .off }
        watchNetwork()
        let stream = merger.events()
        consumer = Task { @MainActor [weak self] in
            for await e in stream { self?.received(e) }
        }
    }

    /// Starts the sources again when the machines or the cloud settings changed.
    func update() {
        guard plan != nil, currentPlan() != plan else { return }
        start()
    }

    private func currentPlan() -> Plan { Plan(cloud: canRun && daemonCloud == nil, links: machines?.active ?? []) }

    func stop() {
        plan = nil
        generation += 1
        stopSources()
        pathWatch.map(NetworkPath.shared.remove)
        pathWatch = nil
        state = .off
    }

    private func stopSources() {
        consumer?.cancel()
        consumer = nil
        if let merger { Task { await merger.stop() } }
        merger = nil
        cloud = nil
        daemons = []
        healthTasks.forEach { $0.cancel() }
        healthTasks = []
    }

    /// One source for each daemon. Its health goes to the machine hub. A gap in its log refreshes its sessions.
    private func makeDaemons(_ links: [MachineLink], generation gen: Int) -> [CloudSource] {
        guard let hub = machines else { return [] }
        return links.map { l in
            let machine = l.machine
            let s = CloudSource(base: l.base, token: l.token, name: machine, cursorKey: l.cursorKey, http: DaemonTransport.shared,
                                socket: URLSessionWebSockets.daemon, cursors: cursors, onResync: { _ in
                DispatchQueue.main.async { [weak self] in
                    if self?.generation == gen { hub.logGap(machine) }
                }
                Task { await RUNBOOKS.refresh() }
                Task { await REVIEWS.refresh(machine: machine) }
                Task { await ARTIFACTS.refresh(machine: machine) }
                Task { @MainActor in LIMITS.refreshSoon() }
            }, onStore: { DispatchQueue.main.async { STORE_WRITES.syncNow() } },
            onGroup: { DispatchQueue.main.async { [weak self] in self?.group?.reread() ?? hub.refresh() } }, onFrame: { text in
                DispatchQueue.main.async { [weak self] in self?.group?.frame(text, from: machine) }
                switch DaemonFrame.parse(text) {
                case .runbookRun(let r)?: DispatchQueue.main.async { RUNBOOKS.apply(r) }
                case .conductRun(let r)?: DispatchQueue.main.async { MainActor.assumeIsolated { CONDUCT.apply(r) } }
                case .review(let e)?: Task { await REVIEWS.apply(e, from: machine) }
                case .event(let e)?:
                    DispatchQueue.main.async {
                        EVENTS.received(e); JOURNAL.received(e); EPIC_BURNUPS.received(e)
                        MainActor.assumeIsolated {
                            LIMITS.received(e); PRICES.received(e); USAGE.received(e); TIME.received(e); CONDUCT.received(e); RunStartDialog.open?.received(e)
                        }
                    }
                case .mirror?:
                    // hub.frame runs only for the local link, so a frame of a remote home needs this branch.
                    DispatchQueue.main.async { [weak self] in
                        if self?.group?.isHome(machine: machine, local: l.local) == true { self?.onMirror?() }
                    }
                case .testMap(let f)?:
                    DispatchQueue.main.async { [weak self] in
                        if self?.group?.isHome(machine: machine, local: l.local) == true { self?.onTestMap?(f) }
                    }
                case .memberCall(let c)?:
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.group?.isHome(machine: machine, local: l.local) == true else {
                            log.info("member call refused id=\(c.id, privacy: .public) from=\(c.from.machine, privacy: .public)")
                            return
                        }
                        self.onMemberCall?(c, l)
                    }
                case .openRoute(let o)?:
                    DispatchQueue.main.async { [weak self] in self?.onOpenRoute?(o, l) }
                case .verifyFinding(let f)?:
                    DispatchQueue.main.async { [weak self] in
                        if self?.group?.isHome(machine: machine, local: l.local) == true { VERIFY.apply(f) }
                    }
                case .verifyRun(let r)?: DispatchQueue.main.async { VERIFY.apply(r) }
                case .artifact(let f)?: Task { await ARTIFACTS.changed(f, from: machine) }
                case .verifyPlacement(let p)?:
                    DispatchQueue.main.async { [weak self] in
                        if self?.group?.isHome(machine: machine, local: l.local) == true { MachinesController.shared.placementChanged(p) }
                    }
                default: break
                }
                guard l.local else { return }
                if case .appCall(let c)? = DaemonFrame.parse(text) {
                    DispatchQueue.main.async { [weak self] in
                        guard let calls = self?.appCalls?(l) ?? nil else { return }
                        Task { await calls.handle(c) }
                    }
                    return
                }
                DispatchQueue.main.async { hub.frame(text) }
            })
            healthTasks.append(Task { [weak self] in
                for await h in await s.healthUpdates() {
                    await MainActor.run {
                        guard let self, self.generation == gen else { return }
                        hub.setHealth(machine, h)
                        if h == .live, l.local { self.onLocalLive?(l) }
                    }
                }
            })
            return s
        }
    }

    private func makeCloud(generation gen: Int) -> CloudSource? {
        guard canRun, let base = URL(string: RELAY.workerURL) else { useCloud(nil); return nil }
        guard let token = secrets.get(SecretStore.deviceToken) else {
            useCloud(nil)
            state = .error("This Mac has not joined the cloud")
            return nil
        }
        // The old single-tenant relay has no store.
        useCloud(RELAY.hookRoute == nil ? nil : CloudLink(base: base, token: token, device: RELAY.deviceID))
        return CloudSource(base: base, token: token, http: URLSessionTransport(), socket: URLSessionWebSockets(), cursors: cursors,
                           onResync: { a in
            DispatchQueue.main.async { [weak self] in if self?.generation == gen { self?.resync(a) } }
        }, onStore: { DispatchQueue.main.async { STORE_WRITES.syncNow() } })
    }

    private func useCloud(_ link: CloudLink?) {
        if let group { group.cloud = link } else { STORE_WRITES.use(link.map { .cloud($0) } ?? .local(device: STORE_WRITES.device)) }
    }

    /// The network path came back: the store syncs now, and a source that is down starts again.
    private func watchNetwork() {
        guard pathWatch == nil else { return }
        pathWatch = NetworkPath.shared.watch { [weak self] in
            STORE_WRITES.syncNow()
            guard let self else { return }
            let daemonDown = self.machines.map { hub in self.daemons.contains { !hub.isLive($0.name) } } ?? false
            if (self.cloud != nil && self.state != .live) || daemonDown { self.start() }
        }
    }

    // MARK: Live feeds

    func feedState(_ a: AccountID) -> LiveFeedState { feeds[a] ?? .off }

    /// The `live` values of the daemon.
    func daemonStates(_ accounts: [VendorAccountState]) {
        let new = Dictionary(accounts.compactMap { a -> (AccountID, LiveFeedState)? in
            switch a.live {
            case "off": return (a.account, .off)
            case "connecting": return (a.account, .connecting)
            case "live": return (a.account, .live)
            case "retrying": return (a.account, .retrying(.transport(a.error ?? "The daemon connects again.")))
            case "stopped": return (a.account, .stopped(.transport(a.error ?? "The daemon stopped the live feed.")))
            default: return nil
            }
        }, uniquingKeysWith: { x, _ in x })
        let old = feeds
        guard new != old else { return }
        feeds = new
        bus.post(DataChange(.connection, origin: .event))
        for a in Set(old.keys).union(new.keys) where (old[a] == .live) != isFeedLive(a) { sink?.relayFeedChanged(a, live: isFeedLive(a)) }
    }

    /// For shots only.
    func seedFeed(_ a: AccountID, _ s: LiveFeedState) { feeds[a] = s }

    func isFeedLive(_ a: AccountID) -> Bool { feeds[a] == .live }

    var liveFeedCount: Int { feeds.values.filter { $0 == .live }.count }

    @objc private func didWake() { if merger != nil { start() } }

    private func cloudHealth(_ h: SourceHealth) {
        guard cloud != nil else { return }
        switch h {
        case .off: state = .off
        case .connecting: state = .connecting
        case .live: state = .live
        case .failed(let m): state = .error(m)
        }
    }

    /// Reads the cloud log now.
    func sync() {
        if let cloud { Task { await cloud.sync() } }
    }

    // MARK: Events

    private func received(_ e: ProviderEvent) {
        lastEventAt = Date()
        buffer.append(e)
        scheduleFlush()
    }

    /// nil: the cloud log has a gap, so all repos and projects refresh.
    private func resync(_ a: AccountID?) {
        if let a { resyncs.append(a) } else { fullResync = true }
        scheduleFlush()
    }

    // A burst of events gives one refresh. Plane sends a burst over some seconds, so Plane events wait longer.
    // A burst waits at most 10 s after its first event.
    private func scheduleFlush() {
        flushWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flush() }
        flushWork = w
        let start = burstStart ?? Date()
        burstStart = start
        let plane = !buffer.isEmpty && buffer.allSatisfy { $0.provider == .plane }
        let wait = min(plane ? 3 : 0.5, max(0, 10 - Date().timeIntervalSince(start)))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    private func flush() {
        burstStart = nil
        guard let sink else { return }
        let events = buffer, accounts = resyncs, full = fullResync
        buffer = []
        resyncs = []
        fullResync = false
        if full || !events.isEmpty {
            lastBurstAt = Date()
            bus.post(DataChange(.connection, origin: .event))
        }
        if full {
            log.info("Cloud log gap, full refresh")
            sink.relayFullRefresh { _ in }
            return
        }
        let trackers = Set(ENV.trackerIds)
        let plan = RefreshPlan(events, resyncs: accounts.filter { trackers.contains($0.id) }, knownRepos: REPOS,
                               machines: Set(machines?.active.map(\.machine) ?? []))
        if let hub = machines {
            plan.questionMachines.forEach(hub.pushQuestions)
            plan.sessionMachines.forEach(hub.sessionsChanged)
        }
        if plan.wantsRepoRefresh {
            log.info("Sync: \(events.count) event(s) for \(plan.repos.count) repo(s)")
            sink.relayRefresh(repos: plan.repos) { _ in }
        }
        if plan.wantsProjectRefresh {
            log.info("Sync: refresh \(plan.projects.count) project(s)")
            sink.relayProjectRefresh(plan.projects) { _ in }
        }
    }

    // Footer dot: colour, tooltip.
    var statusDot: (NSColor, String)? {
        switch state {
        case .off: return nil
        case .live: return (C_SUCCESS, "Live updates connected")
        case .connecting: return (.systemGray, "Live updates: connecting, polling meanwhile")
        case .error(let m): return (C_QUEUED, "Cloud error: \(m). Polling meanwhile.")
        }
    }
}
