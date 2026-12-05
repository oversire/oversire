import Foundation
import OverSireCore

// ─── Machines ────────────────────────────────────────────────────────────────
// The daemons of the group of this user. The app finds them from the local daemon (or from the last group that it
// knows), and makes one MachineLink for each member. The daemon is a sync source like the cloud, not a provider.

/// One daemon that the app reads. The local daemon has no token: it trusts loopback.
public struct MachineLink: Hashable, Sendable {
    public var machine: String
    public var base: URL
    public var token: String?
    public var local: Bool

    public init(machine: String, base: URL, token: String?, local: Bool) {
        self.machine = machine
        self.base = base
        self.token = token
        self.local = local
    }

    public func client(http: any HTTPTransport) -> DaemonClient { DaemonClient(base: base, token: token, http: http) }

    /// The cursor of the event log of this daemon.
    public var cursorKey: String { "daemon:\(machine)" }
}

/// The Keychain items of the app. The app's SecretStore conforms.
public protocol CredentialKeeping: Sendable {
    func get(_ key: String) -> String?
    func set(_ key: String, _ value: String)
}

/// The choices of the user about the machines. config.json keeps them.
public struct MachinesConfig: Codable, Equatable, Sendable {
    public var enabled = true
    /// The machine that runs the agent sessions of Work, Intake and cleanup. nil: this Mac.
    public var sessions: String?
    /// The machines whose sessions the user hides.
    public var muted: Set<String> = []
    /// The answer to "Install agent hooks for live status?". nil: the app did not ask yet.
    public var hooksConsent: Bool?
    /// machine → Orca account id of an old config. Only the migration reads it. It is not encoded.
    public private(set) var legacyAccounts: [String: String] = [:]

    public init(enabled: Bool = true, sessions: String? = nil, muted: Set<String> = [], hooksConsent: Bool? = nil) {
        self.enabled = enabled
        self.sessions = sessions
        self.muted = muted
        self.hooksConsent = hooksConsent
    }

    private enum CodingKeys: String, CodingKey { case enabled, sessions, muted, hooksConsent, runtimeAccounts }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        sessions = try c.decodeIfPresent(String.self, forKey: .sessions)
        muted = try c.decodeIfPresent(Set<String>.self, forKey: .muted) ?? []
        hooksConsent = try c.decodeIfPresent(Bool.self, forKey: .hooksConsent)
        legacyAccounts = try c.decodeIfPresent([String: String].self, forKey: .runtimeAccounts) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encodeIfPresent(sessions, forKey: .sessions)
        try c.encode(muted, forKey: .muted)
        try c.encodeIfPresent(hooksConsent, forKey: .hooksConsent)
    }

    /// The old "Run sessions on" Orca environment as the sessions machine: the machine with that Orca account, else the machine
    /// with its name. nil: this Mac.
    public static func sessions(orcaEnvironment env: String?, legacy: [String: String]) -> String? {
        guard let env, !env.isEmpty, env != "local" else { return nil }
        return legacy.first { $0.value == env }?.key ?? env
    }

    /// The link of the sessions machine. nil: the machine has no link.
    public func sessionsLink(_ links: [MachineLink]) -> MachineLink? {
        guard let sessions else { return links.first { $0.local } }
        return links.first { $0.machine == sessions }
    }

    /// A new sessions machine when the pick names no member of the group. A stale name (an old config, a machine
    /// that left) gets the member with the same short name, else the home. With `adopt`, an empty pick also gets
    /// the home: this Mac joined without a daemon. nil: keep the pick.
    public func repaired(in group: Group, adopt: Bool) -> String? {
        let names = group.members.map(\.machine.rawValue)
        guard let first = names.first else { return nil }
        let home = names.contains(group.home.rawValue) ? group.home.rawValue : first
        guard let sessions else { return adopt ? home : nil }
        guard !names.contains(sessions) else { return nil }
        let short = { (n: String) in n.split(separator: ".").first.map(String.init) ?? n }
        return names.first { short($0) == short(sessions) } ?? home
    }
}

/// The daemon on this Mac at the last probe of loopback (OVERSIRE-431).
public enum LocalDaemon: Equatable, Sendable {
    case unknown, present
    case absent(since: Date)
}

public actor Machines {
    /// An app-only Mac probes loopback only this often, when no daemon answered.
    public static let absentProbe: TimeInterval = 1800
    /// The timeout of one candidate address of a member.
    public static let probeTimeout: TimeInterval = 3

    public static let defaultName = "OverSire on " + (ProcessInfo.processInfo.hostName.components(separatedBy: ".").first ?? "Mac")

    public static func credentialKey(_ group: String) -> String { "daemon.group.\(group)" }

    private let local: DaemonClient
    private let keychain: any CredentialKeeping
    private let http: any HTTPTransport
    private let deviceName: String
    private let cache: URL?
    private var current: [MachineLink] = []
    private var watchers: [UUID: AsyncStream<[MachineLink]>.Continuation] = [:]
    private var loop: Task<Void, Never>?

    /// The local daemon at the last read. nil: no daemon answers on loopback.
    public private(set) var info: DaemonInfo?
    /// The last group that a member gave.
    public private(set) var group: Group?
    /// The time of the last read that got a group or a local daemon.
    public private(set) var checkedAt: Date?
    /// True after the first read. The first read gives the links also when they did not change.
    public private(set) var refreshed = false
    public private(set) var localState: LocalDaemon = .unknown
    private var probedAt: Date?
    /// True on a Mac with no daemon installed. Its probe of loopback then repeats each `absentProbe`, not at each read.
    public nonisolated let appOnly: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private let onLocal: @Sendable (LocalDaemon) -> Void

    /// cache: a file that keeps the last group, so an app without a local daemon finds the members after a restart.
    /// onLocal gets each new localState.
    public init(local: DaemonClient, keychain: any CredentialKeeping, http: any HTTPTransport, deviceName: String = Machines.defaultName,
                cache: URL? = nil, appOnly: @escaping @Sendable () -> Bool = { false }, now: @escaping @Sendable () -> Date = Date.init,
                onLocal: @escaping @Sendable (LocalDaemon) -> Void = { _ in }) {
        self.appOnly = appOnly
        self.now = now
        self.onLocal = onLocal
        self.local = local
        self.keychain = keychain
        self.http = http
        self.deviceName = deviceName
        self.cache = cache
        group = cache.flatMap { try? Data(contentsOf: $0) }.flatMap { try? DaemonClient.decode($0) as Group }
    }

    public func links() -> [MachineLink] { current }

    /// The links now, then each change.
    public func changes() -> AsyncStream<[MachineLink]> {
        let (stream, cont) = AsyncStream.makeStream(of: [MachineLink].self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        watchers[id] = cont
        cont.yield(current)
        cont.onTermination = { _ in Task { await self.unwatch(id) } }
        return stream
    }

    private func unwatch(_ id: UUID) { watchers[id] = nil }

    /// Reads the group now and each `every`.
    public func start(every: Duration = .seconds(300), clock: any Clock<Duration> = ContinuousClock()) {
        loop?.cancel()
        loop = Task {
            while !Task.isCancelled {
                await self.refresh()
                try? await clock.sleep(for: every)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Keeps the credential and the group of a join of this app (kind app). Then reads the group.
    public func joined(_ r: JoinResult) async {
        keychain.set(Self.credentialKey(r.group.id), r.credential.token)
        keep(r.group)
        await refresh()
    }

    /// Reads the local daemon and the group, and makes the links again. `probe` asks loopback also on an app-only Mac
    /// that probed less than `absentProbe` ago: at a wake, on Settings › Machines, after an install.
    public func refresh(probe: Bool = false) async {
        if probe || shouldProbe(), let me = await probeLocal() {
            info = me
            checkedAt = Date()
            guard let gid = me.group else { publish([localLink(me.machine.rawValue)]); return }
            let token = await credential(gid)
            if let g = try? await local.group() { keep(g) }
            guard let g = group, g.id == gid else { publish([localLink(me.machine.rawValue)]); return }
            publish(g.members.map { m in
                m.machine == me.machine ? localLink(m.machine.rawValue) : remoteLink(m, token: token)
            }.compactMap { $0 })
            return
        }
        info = nil
        // No local daemon: all members answer in parallel. The highest group version wins.
        guard let known = group, let token = keychain.get(Self.credentialKey(known.id)) else { publish([]); return }
        let reached = await walk(known, token: token)
        var best: Group?
        for m in known.members {
            guard let g = reached[m.machine]?.group, g.version >= (best?.version ?? known.version) else { continue }
            if best == nil || g.version > best!.version { best = g }
        }
        best.map(keep)
        if !reached.isEmpty { checkedAt = Date() }
        publish(group?.members.compactMap { remoteLink($0, token: token, base: reached[$0.machine]?.base) } ?? [])
    }

    private func walk(_ known: Group, token: String) async -> [MachineName: (base: URL, group: Group)] {
        let http = http
        return await withTaskGroup(of: (MachineName, (base: URL, group: Group)?).self) { tasks in
            for m in known.members {
                tasks.addTask { (m.machine, await Self.reach(m, token: token, group: known.id, http: http)) }
            }
            var out: [MachineName: (base: URL, group: Group)] = [:]
            for await (machine, r) in tasks { out[machine] = r }
            return out
        }
    }

    /// The first address of the member that answers as this member of this group, with the group that it holds.
    private static func reach(_ m: GroupMember, token: String, group id: String, http: any HTTPTransport) async -> (base: URL, group: Group)? {
        for url in m.dialURLs {
            let c = DaemonClient(base: url, token: token, http: http, timeout: probeTimeout)
            guard let me = try? await c.whoami(), me.machine == m.machine, me.group == id, let g = try? await c.group() else { continue }
            return (url, g)
        }
        return nil
    }

    private func shouldProbe() -> Bool {
        guard case .absent = localState, appOnly(), let probedAt else { return true }
        return now().timeIntervalSince(probedAt) >= Self.absentProbe
    }

    private func probeLocal() async -> DaemonInfo? {
        probedAt = now()
        let me = try? await local.whoami()
        switch (me, localState) {
        case (nil, .absent): break
        case (nil, _): setLocal(.absent(since: now()))
        case (_?, .present): break
        case (_?, _): setLocal(.present)
        }
        return me
    }

    private func setLocal(_ s: LocalDaemon) {
        localState = s
        onLocal(s)
    }

    /// The credential of the group in the Keychain. The local daemon issues one at the first need.
    private func credential(_ group: String) async -> String? {
        let key = Self.credentialKey(group)
        if let t = keychain.get(key) { return t }
        guard let c = try? await local.issueApp(name: deviceName) else { return nil }
        keychain.set(key, c.token)
        return c.token
    }

    private func localLink(_ machine: String) -> MachineLink {
        MachineLink(machine: machine, base: local.base, token: nil, local: true)
    }

    private func remoteLink(_ m: GroupMember, token: String?, base: URL? = nil) -> MachineLink? {
        guard let token, let url = base ?? m.dialURL else { return nil }
        return MachineLink(machine: m.machine.rawValue, base: url, token: token, local: false)
    }

    private func keep(_ g: Group) {
        guard g != group else { return }
        group = g
        guard let cache else { return }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? enc.encode(g).write(to: cache, options: .atomic)
    }

    private func publish(_ links: [MachineLink]) {
        let first = !refreshed
        refreshed = true
        guard links != current || first else { return }
        current = links
        for w in watchers.values { w.yield(links) }
    }
}
