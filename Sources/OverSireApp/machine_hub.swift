import Foundation
import OverSireCore
import OverSireSync
import RuntimeDaemon

// ─── Machine hub ─────────────────────────────────────────────────────────────
// The daemons of the group in the app. It keeps the links from Machines, the health of the source of each machine,
// and the runtime of each machine (its sessions and its questions). LiveSync runs the sources. Main thread only.

extension SecretStore: CredentialKeeping, @unchecked Sendable {}

final class MachineHub {
    static let changed = Notification.Name("MachineHubChanged")

    let machines: Machines
    let http: any HTTPTransport
    /// The daemon on this Mac. It trusts loopback.
    let local: DaemonClient
    /// All links of the group. `active` leaves out the muted machines.
    private(set) var links: [MachineLink] = []
    /// The source health of each machine. A machine with no entry has no source yet.
    private(set) var health: [String: SourceHealth] = [:]
    private var runtimes: [String: (link: MachineLink, runtime: MachineRuntime)] = [:]
    private var pushes: [String: MachineRuntime.Pushes] = [:]
    private var watcher: Task<Void, Never>?
    /// True after the first read of the group. Before it, the app does not know if this Mac has a daemon.
    var read = false
    /// No daemon answered on loopback at the last probe.
    private(set) var localAbsent = false
    private var pathWatch: UUID?

    var config: () -> MachinesConfig = { MACHINES }
    /// Keeps a new sessions machine in config.json.
    var keepSessions: (String) -> Void = { MACHINES.sessions = $0; saveConfig() }
    /// The links changed: the sources and the question channels start again.
    var onLinks: () -> Void = {}
    /// The wait of a direct work order between two reads. Tests replace it.
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// The sessions of the account changed, or its daemon came or went.
    var onSessions: (AccountID) -> Void = { _ in }

    init(local: DaemonClient = DaemonClient(base: DaemonClient.loopback, token: nil, http: DaemonTransport.shared),
         keychain: any CredentialKeeping = SecretStore(), http: any HTTPTransport = DaemonTransport.shared,
         cache: URL? = URL(fileURLWithPath: (CONFIG_DIR as NSString).appendingPathComponent("machines-group.json"))) {
        self.http = http
        self.local = local
        weak var me: MachineHub?
        machines = Machines(local: local, keychain: keychain, http: http, cache: cache, appOnly: { !DaemonSetup.shared.installer.isInstalled }) { state in
            DispatchQueue.main.async { me?.local(state) }
        }
        me = self
    }

    private func local(_ state: LocalDaemon) {
        if case .absent = state { localAbsent = true } else { localAbsent = false }
        NetworkPath.shared.localAbsent = localAbsent && machines.appOnly()
    }

    // MARK: Joins

    @MainActor lazy var joins: JoinFlow = {
        let f = JoinFlow(local: local, machines: machines, http: http)
        f.onJoined = { [weak self] app in
            if app { self?.repairSessions(adopt: true) }
            self?.refresh()
        }
        return f
    }()

    @MainActor lazy var approvals: ApproveCenter = {
        let a = ApproveCenter(local: local, notifier: UserJoinNotifier())
        a.groupName = { [weak self] in self?.groupName ?? "My machines" }
        return a
    }()

    /// The name of the group at the last read.
    private(set) var groupName: String?

    /// A frame of the local daemon that is not a poke.
    @MainActor func frame(_ text: String) {
        switch DaemonFrame.parse(text) {
        case .joinRequest(let r)?: approvals.handle(r)
        case .joinResult(let r)?: joins.received(r)
        case .lease?, .runbookRun?, .conductRun?, .review?, .event?, .appCall?, .mirror?, .memberCall?, .ci?, .openRoute?, .testMap?, .verifyFinding?, .verifyRun?, .verifyPlacement?, .artifact?, nil: break
        }
    }

    /// Reads the group now and each 5 minutes, and follows the changes of the links.
    func start() {
        watcher?.cancel()
        let m = machines
        watcher = Task { [weak self] in
            for await links in await m.changes() {
                await MainActor.run { self?.use(links) }
            }
        }
        Task { await m.start() }
        // A wake or a new network: probe loopback at once, also on an app-only Mac.
        if pathWatch == nil { pathWatch = NetworkPath.shared.watch { [weak self] in self?.refresh(probe: true) } }
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        pathWatch.map(NetworkPath.shared.remove)
        pathWatch = nil
        Task { [machines] in await machines.stop() }
    }

    /// A {"type":"group"} frame: the roster changed.
    /// `probe`: ask loopback also on an app-only Mac that probed a short time ago.
    func refresh(probe: Bool = false) {
        onRefresh()
        Task { [machines] in await machines.refresh(probe: probe) }
    }

    /// Each call of `refresh`. Tests count the calls.
    var onRefresh: () -> Void = {}

    /// For tests and `--uishots`: links without a daemon.
    func use(_ links: [MachineLink]) {
        Task { [weak self, machines] in
            let name = await machines.group?.name
            let read = await machines.refreshed
            await MainActor.run {
                guard let self else { return }
                self.groupName = name
                if read { self.repairSessions(adopt: false) }
                guard read, !self.read else { return }
                self.read = true
                NotificationCenter.default.post(name: Self.changed, object: self)
            }
        }
        guard links != self.links else { return }
        self.links = links
        health = health.filter { h in links.contains { $0.machine == h.key } }
        runtimes = Dictionary(uniqueKeysWithValues: links.map { l in (l.machine, runtimes[l.machine].flatMap { $0.link == l ? $0 : nil } ?? (l, make(l))) })
        onLinks()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// The links that the app reads: none when the user turned the machines off.
    var active: [MachineLink] {
        let c = config()
        return c.enabled ? links.filter { !c.muted.contains($0.machine) } : []
    }

    // MARK: Runtimes

    private func make(_ l: MachineLink) -> MachineRuntime {
        let p = pushes[l.machine] ?? MachineRuntime.Pushes()
        pushes[l.machine] = p
        let c = l.client(http: http)
        let rt = l.local ? LocalMachineRuntime(machine: l.machine, client: c, pushes: p, pause: pause)
            : MachineRuntime(machine: l.machine, client: c, pushes: p, pause: pause)
        Task { try? await rt.refresh() }
        return rt
    }

    /// The runtime of the machine, while it has a link.
    func runtime(_ machine: String) -> MachineRuntime? { runtimes[machine]?.runtime }

    /// The runtime of the sessions machine (Settings › Machines). nil: the machine has no link.
    var sessions: MachineRuntime? { config().sessionsLink(links).flatMap { runtime($0.machine) } }

    /// The name of the sessions machine, while it has a link.
    var sessionsMachine: String? { config().sessionsLink(links)?.machine }

    /// Sets the sessions machine when the pick names no member: a stale name, or an empty pick after this app
    /// joined without a daemon.
    func repairSessions(adopt: Bool) {
        Task { [weak self, machines] in
            guard let g = await machines.group else { return }
            await MainActor.run {
                guard let self, let to = self.config().repaired(in: g, adopt: adopt) else { return }
                let from = self.config().sessions ?? "this Mac"
                self.keepSessions(to)
                APP_LOG.write(LogEntry(level: .ok, area: .sessions, job: "Run sessions on", subject: to,
                                       message: "Run sessions on \(to). It was \(from), which has no daemon in the group."))
                self.onLinks()
                NotificationCenter.default.post(name: Self.changed, object: self)
            }
        }
    }

    /// The first read found no daemon on this Mac.
    var noLocalDaemon: Bool { read && !links.contains { $0.local } }

    /// This Mac has no daemon and runs the sessions itself. A Mac that shows the sessions of another machine needs no daemon.
    var needsDaemon: Bool { noLocalDaemon && config().sessions == nil }

    func isLive(_ machine: String) -> Bool { health[machine] == .live }

    // MARK: Sources

    /// LiveSync reports the health of the source of each machine.
    func setHealth(_ machine: String, _ h: SourceHealth) {
        let was = health[machine] == .live
        health[machine] = h
        guard was != (h == .live) else { return }
        if h == .live, let rt = runtime(machine) { Task { try? await rt.refresh() } }
        // A remote member that went dark can have a new address: read the group again.
        if h != .live, links.first(where: { $0.machine == machine })?.local == false { refresh() }
        if let rt = runtime(machine) { onSessions(rt.account) }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    // MARK: Questions

    /// One channel for each active link.
    func questionChannels() -> [any QuestionChannel] { active.compactMap { runtime($0.machine) } }

    /// The question board reads the daemon of the machine at once.
    func pushQuestions(_ machine: String) { pushes[machine]?.push() }

    /// An event of a daemon named a session of the machine.
    func sessionsChanged(_ machine: String) { onSessions(AccountID(provider: .daemon, id: machine)) }

    /// The event log of the machine has a gap: read its sessions and questions again.
    func logGap(_ machine: String) {
        pushQuestions(machine)
        sessionsChanged(machine)
    }
}
