import Foundation

// ─── Automation owner ────────────────────────────────────────────────────────
// One app of the group runs the automatic actions: autopilot, Enhance, cleanup, Plane write-back and the AI jobs.
// The home daemon gives the automations lease (OVERSIRE-319). Only the app on the home Mac asks for it (OVERSIRE-1023).
// Each other app reads who has the lease. With no group, the app owns them.

public enum LeaseResult: Hashable, Sendable {
    case held(Lease)       // the caller holds the lease
    case other(Lease)      // another holder has it
}

/// The home daemon refuses the lease to an app that is not on the home Mac. `home`: the home that its answer names.
public struct LeaseRefused: Error { public let home: String? }

/// The lease calls of the home daemon. DaemonClient implements it.
public protocol LeaseClient: Sendable {
    /// Throws StoreNotHome when the daemon is not home, and LeaseRefused when the app is not on the home Mac.
    /// `reads` tells who reads the vendor data. Nil: the caller reads.
    func acquire(_ name: String, _ r: LeaseRequest, reads: String?) async throws -> LeaseResult
    func release(_ name: String, holder: String) async throws
    /// The lease now, or nil when nobody holds it. Throws StoreNotHome when the daemon is not home.
    func current(_ name: String) async throws -> Lease?
    /// Tells the daemon that the state of the app is there (OVERSIRE-1252). A second call changes nothing.
    func handOver() async throws
}

extension DaemonClient: LeaseClient {
    public func handOver() async throws {
        _ = try await send(json("POST", "/v1/state-owner", [String: String]()))
    }

    public func current(_ name: String) async throws -> Lease? {
        let (data, resp) = try await exchange(request("/v1/leases/\(Self.escape(name))"))
        if resp.statusCode == 404 { return nil }
        if resp.statusCode == 409 {
            struct Body: Decodable { let error: String?; let home: String? }
            let b = try? JSONDecoder().decode(Body.self, from: data)
            throw StoreNotHome(home: b?.home, message: b?.error ?? "This machine is not home")
        }
        return try Self.decode(try Self.check(data, resp))
    }
}

/// Where the lease is. The app gives it from the group and the machine links.
public enum LeaseHome: Sendable {
    case none                                   // no group: this app owns
    /// The home machine and its client. `here` is true when the link to the home is the local (loopback) link.
    case member(String, any LeaseClient, here: Bool)
    case unreachable(String)                    // the home machine has no live link
}

public enum AutomationRole: Hashable, Sendable {
    case solo                  // no group: this app owns
    case owner(Lease)
    /// This app is not on the home Mac, or it is a client. It never takes the lease.
    /// `holder` is nil when nobody holds the lease: the app on the home is closed, and the automations pause.
    case away(home: String, holder: String?)
    case paused(String)        // the home daemon cannot be reached; the machine name, "" before the first read of the group

    public var lease: Lease? {
        switch self {
        case .owner(let l): return l
        case .solo, .paused, .away: return nil
        }
    }
}

public final class AutomationOwner: @unchecked Sendable {
    public static let changed = Notification.Name("AutomationOwnerChanged")
    public static let leaseName = "automations"
    /// mayAct is false this long before the end of the lease, so a late renew does not overlap a new owner.
    public static let margin: TimeInterval = 10

    private let home: @Sendable (_ hint: String?) -> LeaseHome
    public let device: String
    private let name: @Sendable () -> String
    public let ttl: TimeInterval
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    // Until the first refresh, the app does not know the group.
    private var current: AutomationRole
    private let client: Bool
    private var tail: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    private var reads = false

    /// home: the home of the lease. hint: the home that a 409 named, else nil. name: the machine name that the other apps show.
    /// client: a client only reads the lease. It never acquires or releases it.
    public init(home: @escaping @Sendable (_ hint: String?) -> LeaseHome, device: String, name: @escaping @Sendable () -> String,
                ttl: TimeInterval = 90, clock: @escaping @Sendable () -> Date = Date.init, client: Bool = false) {
        self.client = client
        self.current = client ? .away(home: "", holder: nil) : .paused("")
        self.home = home
        self.device = device
        self.name = name
        self.ttl = ttl
        self.clock = clock
    }

    public var role: AutomationRole { lock.withLock { current } }

    /// True when the daemon reads the vendor data for this app. A change renews at once.
    public var daemonReads: Bool {
        get { lock.withLock { reads } }
        set {
            let renew = lock.withLock {
                guard reads != newValue else { return false }
                reads = newValue
                return loop != nil
            }
            if renew { Task { await refresh() } }
        }
    }

    /// True when this app may run an automatic action now.
    public var mayAct: Bool {
        switch role {
        case .solo: return true
        case .owner(let l): return l.until.timeIntervalSince(clock()) > Self.margin
        case .away, .paused: return false
        }
    }

    /// True when this app owns the automations or has no group. A paused app does not lead.
    public var leads: Bool {
        switch role {
        case .solo, .owner: return true
        case .away, .paused: return false
        }
    }

    /// Gets or renews the lease. Only the app on the home Mac asks for it. A client and an app on another Mac read who has it.
    /// When an answer names another home, the same refresh follows it once.
    public func refresh() async {
        await serial {
            var target = self.home(nil)
            for _ in 0..<2 {
                switch target {
                case .none:
                    // A client never owns the automations.
                    if !self.client { self.set(.solo) }
                    return
                case .unreachable(let m):
                    self.unknown(m)
                    return
                case .member(_, _, let here):
                    // The app on the home Mac asks for the lease. Each other app reads the holder.
                    let next = self.client || !here ? await self.observe(target) : await self.acquire(target)
                    guard let next else { return }
                    target = next
                }
            }
            if case .member(let m, _, _) = target { self.unknown(m) }
        }
    }

    /// Tells the home daemon that the state is there. It then takes the lease and starts the automations.
    /// Only the app on the home Mac does this.
    public func handOver() async throws {
        guard case .member(_, let c, here: true) = home(nil) else { return }
        try await c.handOver()
    }

    /// Gives the lease back, on sleep and on quit. The automations pause until the app on the home asks again.
    public func release() async {
        if client { return }
        await serial {
            guard case .owner = self.role, case .member(let m, let c, _) = self.home(nil) else { return }
            try? await c.release(Self.leaseName, holder: self.device)
            self.set(.away(home: m, holder: nil))
        }
    }

    /// Refreshes now and each ttl / 3 until stop.
    public func start() {
        let every = ttl / 3
        let t = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
            }
        }
        lock.withLock {
            loop?.cancel()
            loop = t
        }
    }

    public func stop() { lock.withLock { loop?.cancel(); loop = nil } }

    // One call at a time, in order.
    private func serial(_ body: @escaping @Sendable () async -> Void) async {
        let t: Task<Void, Never> = lock.withLock {
            let prev = tail
            let t = Task { await prev?.value; await body() }
            tail = t
            return t
        }
        await t.value
    }

    // The app on the home Mac asks for the lease in `target`. A refusal, or the lease of another holder, makes it read
    // the holder. Gives the home to follow when the daemon names another one, else nil.
    private func acquire(_ target: LeaseHome) async -> LeaseHome? {
        guard case .member(let m, let c, _) = target else { return nil }
        let r = LeaseRequest(holder: device, holderName: name(), ttlSeconds: Int(ttl))
        do {
            switch try await c.acquire(Self.leaseName, r, reads: daemonReads ? "daemon" : nil) {
            case .held(let l) where l.holder == device: set(.owner(l))
            case .held, .other: return await observe(target)
            }
        } catch is LeaseRefused {
            return await observe(target)
        } catch let e as StoreNotHome {
            // The home moved. The next step asks there, or reads the holder when this app is away from it.
            guard let h = e.home, h != m else { failed(m); return nil }
            return home(h)
        } catch {
            failed(m)
        }
        return nil
    }

    // A client, or an app on another Mac, reads the holder in `target`. Gives the home to follow when the daemon names
    // another one, else nil.
    private func observe(_ target: LeaseHome) async -> LeaseHome? {
        guard case .member(let m, let c, _) = target else { return nil }
        do {
            let l = try await c.current(Self.leaseName)
            set(.away(home: m, holder: l.flatMap { $0.until > self.clock() ? $0.holderName : nil }))
        } catch let e as StoreNotHome {
            guard let h = e.home, h != m else { unknown(m); return nil }
            return home(h)
        } catch {
            unknown(m)
        }
        return nil
    }

    // The holder is unknown. A client keeps its role. An app in Full mode pauses.
    private func unknown(_ machine: String) {
        if !client { failed(machine) }
    }

    // A failed call keeps a lease that has not ended. Past its end, the automations pause.
    private func failed(_ machine: String) {
        if let l = role.lease, l.until > clock() { return }
        set(.paused(machine))
    }

    private func set(_ r: AutomationRole) {
        let old: AutomationRole = lock.withLock {
            let o = current
            current = r
            return o
        }
        if !Self.same(old, r) { NotificationCenter.default.post(name: Self.changed, object: self) }
    }

    // A renew changes only the end of the lease. It does not post.
    static func same(_ a: AutomationRole, _ b: AutomationRole) -> Bool {
        switch (a, b) {
        case (.owner(let x), .owner(let y)): return x.holder == y.holder && x.epoch == y.epoch && x.holderName == y.holderName
        default: return a == b
        }
    }
}
