import Cocoa
import OverSireCore
import OverSireSync

// ─── Group sync ──────────────────────────────────────────────────────────────
// The roles of the machine group without the cloud: the runner path of the work orders (OVERSIRE-252)
// and the home store (OVERSIRE-253). Both follow the links and the health of MachineHub. Main thread only.

/// Sends the answer to a session of a runner that only the cloud reaches. The home holds the sign-in (`cloud.answer`).
struct CloudAnswers: RunnerAnswerSending {
    var forward: @Sendable (MemberCallRequest) async throws -> AppCallResult = { req in
        guard let send = await MainActor.run(body: { (NSApp.delegate as? AppData)?.actions.forward }) else {
            throw ProviderError.transport("No home daemon.")
        }
        return try await send(req)
    }

    func send(session: String, answer: RunnerAnswer) async throws -> AnswerResult {
        try await send(["session": .string(session), "answer": JSONValue(encoding: answer) ?? .null])
    }

    func send(session: String, permission: PermissionAnswer) async throws -> AnswerResult {
        try await send(["session": .string(session), "permission": .string(permission.id), "allow": .bool(permission.allow)])
    }

    private func send(_ args: [String: JSONValue]) async throws -> AnswerResult {
        let r = try await forward(MemberCallRequest(action: "cloud.answer", args: .object(args)))
        guard r.status == .ok else { throw ProviderError.transport(r.summary) }
        switch r.data?["result"]?.string {
        case "alreadyAnswered": return .alreadyAnswered
        case "gone": return .gone
        default: return .sent
        }
    }
}

/// The runner path of the orders and the answers. Its records go into the store files, as the hub records do.
let RUNNER_DESK: RunnerDesk = {
    let d = RunnerDesk(store: STORE_WRITES.files ?? STORE_WRITES.store, hub: CloudAnswers(), http: URLSessionTransport())
    d.onWrite = { c in DispatchQueue.main.async { STORE_WRITES.changed(c) } }
    return d
}()

final class GroupSync {
    let hub: MachineHub
    let writes: StoreWrites
    let desk: RunnerDesk
    /// The app that runs the automatic actions (OVERSIRE-319).
    let owner: AutomationOwner
    private let leases: LeaseDirectory
    private let http: any HTTPTransport
    private var group: Group?
    /// `isHome` of the local link changed.
    var onHomeChanged: (() -> Void)?
    private var localHome = true
    // True when the group came after the first read of the daemons. Before it, nil does not mean solo.
    private var loaded = false
    private(set) var runtimes: [String: [ProviderID]] = [:]
    /// The features of each live daemon.
    private var features: [String: [String]] = [:]
    /// The longest wait of one hand-over for the store, and the wait before the next try.
    var stateLimit: Duration = .seconds(60)
    var statePause: @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(60)) }
    private var handOver: Task<Void, Never>?
    /// The device token of this app. The home takes it one time (OVERSIRE-1279).
    var cloudToken: () -> String? = { SecretStore().get(SecretStore.deviceToken) }
    /// The home with the feature actions, while its link is live. It holds the sign-in to the cloud.
    private(set) var actingHome: String?
    var onActingHome: (() -> Void)?
    /// The base of the /go/ links of each daemon with the feature links.
    private var webs: [String: URL] = [:]
    private var reading: Set<String> = []
    private var observer: NSObjectProtocol?

    /// The paired cloud. LiveSync sets it. nil: free mode, or the old relay with no store.
    var cloud: CloudLink? {
        didSet { if cloud != oldValue { apply() } }
    }

    init(hub: MachineHub, writes: StoreWrites = STORE_WRITES, desk: RunnerDesk = RUNNER_DESK, http: any HTTPTransport = DaemonTransport.shared) {
        self.hub = hub
        self.writes = writes
        self.desk = desk
        self.http = http
        let leases = LeaseDirectory(http: http)
        self.leases = leases
        owner = AutomationOwner(home: { leases.home($0) }, device: AppEnvironment.appDevice, name: { leases.selfName },
                                // The daemon holds the lease (OVERSIRE-1252). The app only reads the holder.
                                client: true)
        writes.group = { [weak self] in self?.group?.id }
        writes.rehome = { [weak self] e in await MainActor.run { self?.rehome(e) } }
        observer = NotificationCenter.default.addObserver(forName: MachineHub.changed, object: hub, queue: .main) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    /// Reads the group that Machines knows, then applies it.
    func refresh() { load(again: false) }

    /// The machine name of this Mac.
    var selfName: String { leases.selfName }

    /// The daemon that keeps the agent secrets: the home of the group, else the daemon of this Mac (OVERSIRE-399).
    func secretsHome() -> Result<(machine: String, client: DaemonClient), AgentSecrets.Failure> {
        switch leases.home(nil) {
        case .member(let m, let c as DaemonClient, _): return .success((m, c))
        case .member(let m, _, _), .unreachable(let m): return .failure(.homeOffline(m.isEmpty ? "home" : m))
        case .none:
            guard let l = hub.links.first(where: \.local) else { return .failure(.noHome) }
            return .success((l.machine, l.client(http: http)))
        }
    }

    /// The daemon of the group home for the mirror, with the app credential. nil: no group, or the home is offline.
    func mirrorHome() async -> DaemonClient? { leases.homeClient() }

    /// True when `machine` is the home of the group. With no group, the local daemon is the home.
    func isHome(machine: String, local: Bool) -> Bool { leases.isHome(machine: machine, local: local) }

    /// The members of the group, with the home and the Run sessions on machine. No group: this Mac and its daemon.
    func places(sessions: String?) -> AgentPlaces {
        let me = selfName
        let on = sessions ?? me
        guard let group else {
            let local = hub.links.first(where: \.local)
            return AgentPlaces(this: me, home: local?.machine, homeOnline: local.map { hub.isLive($0.machine) } ?? false,
                               machines: [AgentPlace(name: me, home: local != nil, sessions: true, online: true)])
        }
        let home = group.home.rawValue
        return AgentPlaces(this: me, home: home, homeOnline: hub.isLive(home), machines: group.members.map(\.machine.rawValue).map {
            AgentPlace(name: $0, home: $0 == home, sessions: $0 == on, online: $0 == me || hub.isLive($0))
        })
    }

    /// A {"type":"group"} frame: Machines reads the group from the daemons, then it applies.
    func reread() { load(again: true) }

    /// Like `reread()`. It returns when the group is applied.
    func rereadAndWait() async {
        let machines = await MainActor.run { hub.machines }
        await read(machines, again: true)
    }

    private func load(again: Bool) {
        let machines = hub.machines
        Task { [weak self] in await self?.read(machines, again: again) }
    }

    private func read(_ machines: Machines, again: Bool) async {
        if again { await machines.refresh() }
        // refreshed first: a group read after it is the group of the daemons.
        let read = await machines.refreshed
        let g = await machines.group
        await MainActor.run {
            self.group = g
            self.loaded = read
            self.apply()
        }
    }

    /// The base of the web links: the daemon of the group home, else the daemon of this Mac. nil: an old daemon.
    var webBase: URL? {
        if let group { return webs[group.home.rawValue] }
        return hub.links.first(where: \.local).flatMap { webs[$0.machine] }
    }

    /// The links whose daemon source is live.
    var live: [MachineLink] { hub.links.filter { hub.isLive($0.machine) } }

    func apply() {
        if leases.update(read: loaded, group: group, links: hub.links, live: live.map(\.machine)) {
            Task { [owner] in await owner.refresh() }
        }
        if let l = hub.links.first(where: \.local), isHome(machine: l.machine, local: true) != localHome {
            localHome.toggle()
            onHomeChanged?()
        }
        let up = live
        // A daemon that comes back can be a new version: read it again.
        features = features.filter { f in up.contains { $0.machine == f.key } }
        let home = storeHome(group: group, cloud: cloud, links: up, features: group.flatMap { features[$0.home.rawValue] },
                             device: writes.device)
        writes.use(home)
        let acting: String? = if case .member(let l, _) = home, features[l.machine]?.contains(DaemonInfo.actions) == true { l.machine } else { nil }
        if acting != actingHome {
            actingHome = acting
            if acting != nil { onActingHome?() }
        }
        handOverState(home)
        desk.update(choice)
        readDaemons()
    }

    // The daemon starts its automations with the mark of the hand-over. Thus the records of this app go there first,
    // then its sign-in to the cloud. Only the app on the home Mac does this, one time for each link.
    private func handOverState(_ home: StoreHome) {
        guard case .member(let l, _) = home, l.local, features[l.machine]?.contains(DaemonInfo.actions) == true else {
            handOver?.cancel()
            handOver = nil
            return
        }
        guard handOver == nil else { return }
        handOver = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self {
                if await self.writes.settled(within: self.stateLimit) {
                    await self.handOverCloud(l)
                    do {
                        try await self.owner.handOver()
                        return
                    } catch {
                        log.info("State hand-over: \(error.localizedDescription, privacy: .public)")
                    }
                } else {
                    log.info("State hand-over: the records are not on the home yet")
                }
                await self.statePause()
            }
        }
    }

    // The home takes a full sign-in when it has none. A failure waits for the next link.
    @MainActor
    private func handOverCloud(_ home: MachineLink) async {
        guard RELAY.hookRoute != nil, !RELAY.deviceID.isEmpty, let token = cloudToken() else { return }
        do {
            let sign = CloudHandover(hub: RELAY.workerURL, device: RELAY.deviceID, token: token, on: RELAY.enabled)
            // The user signed out on the home. The token stays: the sync folder has the name of the device.
            guard try await home.client(http: http).handOver(sign).signedOut, RELAY.enabled else { return }
            RELAY.enabled = false
            saveConfig()
        } catch {
            log.info("Cloud hand-over: \(error.localizedDescription, privacy: .public)")
        }
    }

    var choice: RunnerChoice {
        RunnerChoice(targets: hub.links.map { l in
            RunnerTarget(link: l, live: hub.isLive(l.machine), runtimes: runtimes[l.machine])
        }, cloud: cloud != nil)
    }

    /// A text frame of the WebSocket of a machine: the ack, result and session frames of the direct orders.
    func frame(_ text: String, from machine: String) {
        if case .lease? = DaemonFrame.parse(text) {
            Task { [owner] in await owner.refresh() }
            return
        }
        desk.received(text, from: machine)
    }

    /// The old home answered 409. The store home of the named home. The group is read again in all cases.
    func rehome(_ e: StoreNotHome) -> StoreReplica? {
        log.info("Store: \(e.message, privacy: .public)")
        reread()
        guard let home = e.home, var group else { return nil }
        group.home = MachineName(rawValue: home)
        return storeHome(group: group, cloud: cloud, links: live, features: features[home], device: writes.device)
            .replica(http: http, group: group.id)
    }

    // The runtimes and the features of a live daemon come from its whoami, once for each link.
    private func readDaemons() {
        for l in live where features[l.machine] == nil && !reading.contains(l.machine) {
            reading.insert(l.machine)
            let client = l.client(http: http)
            Task { [weak self] in
                let info = try? await client.whoami()
                await MainActor.run {
                    guard let self else { return }
                    self.reading.remove(l.machine)
                    guard let info else { return }
                    self.runtimes[l.machine] = info.runtimes
                    self.features[l.machine] = info.features ?? []
                    self.webs[l.machine] = info.has(DaemonInfo.links) ? info.listen.web.flatMap(URL.init(string:)) : nil
                    self.apply()
                }
            }
        }
    }
}

/// The home of the automations lease: the home member of the group, also when the group has a cloud. Any thread.
final class LeaseDirectory: @unchecked Sendable {
    private let lock = NSLock()
    private let http: any HTTPTransport
    private var read = false
    private var group: Group?
    private var links: [MachineLink] = []
    private var live: Set<String> = []

    init(http: any HTTPTransport) { self.http = http }

    /// True when the home or its link changed, or it went live.
    func update(read: Bool, group: Group?, links: [MachineLink], live: [String]) -> Bool {
        lock.withLock {
            let before = (self.read, self.group?.home, self.homeLink, self.live.contains(self.group?.home.rawValue ?? ""))
            self.read = read
            self.group = group
            self.links = links
            self.live = Set(live)
            return before != (read, group?.home, homeLink, self.live.contains(group?.home.rawValue ?? ""))
        }
    }

    private var homeLink: MachineLink? { links.first { $0.machine == group?.home.rawValue } }

    /// The machine name of this Mac: its daemon, else the host name, as a join of the app sends it.
    var selfName: String {
        lock.withLock { links.first(where: \.local)?.machine } ?? ProcessInfo.processInfo.hostName.components(separatedBy: ".").first ?? "Mac"
    }

    func isHome(machine: String, local: Bool) -> Bool {
        lock.withLock { group.map { $0.home.rawValue == machine } ?? local }
    }

    /// The client of the home daemon: loopback on the home Mac, else its link with the app credential.
    func homeClient() -> DaemonClient? {
        if case .member(_, let c as DaemonClient, _) = home(nil) { return c }
        return nil
    }

    /// Before the first read of the group, the automations wait. hint: the home that a 409 named.
    /// `here` is true when the link to the home is the local link: only that app asks for the lease.
    func home(_ hint: String?) -> LeaseHome {
        lock.withLock {
            guard read else { return .unreachable("") }
            guard let group else { return .none }
            let m = hint ?? group.home.rawValue
            guard let l = links.first(where: { $0.machine == m }) else { return .unreachable(m) }
            return .member(m, l.client(http: http), here: l.local)
        }
    }
}

extension SuggestionBook {
    /// A workOrder proposal goes straight to a live member daemon. Else the hub makes the order, or the suggestion fails at once.
    /// The direct path writes only the end state, so the hub never sees it as accepted.
    func acceptOrder(_ s: Suggestion, draft: WorkOrderDraft, by device: String?, now: Date, desk: RunnerDesk) -> Bool {
        let route: RunnerRoute
        do { route = try desk.route(draft) } catch {
            var failed = s
            failed.state = .failed
            failed.decidedAt = now
            failed.decidedBy = device
            failed.error = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            replace(failed, write: true)
            return true
        }
        guard case .daemon(let link) = route else { return false }
        var accepted = s
        accepted.state = .accepted
        accepted.decidedAt = now
        accepted.decidedBy = device
        replace(accepted, write: false)
        Task { [weak self] in
            let end = await desk.run(accepted, draft: draft, on: link)
            await MainActor.run { self?.replace(end, write: true) }
        }
        return true
    }
}
