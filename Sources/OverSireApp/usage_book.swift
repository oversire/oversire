import Foundation
import OverSireCore
import OverSireSync
import RuntimeDaemon

/// Reads the usage route. MachineRuntime is the real one.
protocol UsageReader: Sendable {
    var machine: String { get }
    func usage(_ q: UsageQuery) async throws -> TokenUsagePage
}

extension MachineRuntime: UsageReader {}

/// Why a query has no page.
enum UsageStatus: Equatable {
    case idle, loading, ok, noDaemon
    case oldDaemon(String)
    case homeOffline(String)
    case failed(String)

    /// The text for a state with no data, or nil.
    var text: String? {
        switch self {
        case .idle, .loading, .ok: return nil
        case .noDaemon: return "Usage needs the OverSire daemon. Set it up in Settings › Machines."
        case .oldDaemon(let m): return "The daemon on \(m) does not keep token usage yet. Update oversire on \(m)."
        case .homeOffline(let t), .failed(let t): return t
        }
    }
}

/// The pages of the usage route, one for each query (OVERSIRE-892). It reads the home daemon, else the local one.
/// A page is good for 60 s. A `turn.ended`, `subagent.ended` or `session.ended` frame with tokens makes the matching pages old.
/// Use it on the main thread.
@MainActor
final class UsageBook {
    static let keep = 64
    static let maxAge: TimeInterval = 60

    private final class Slot {
        var reader: PartReader<TokenUsagePage>!
        var status = UsageStatus.idle
        var stale = false
        var used = 0
    }

    private let reader: () async -> (any UsageReader)?
    private let bus: ChangeBus
    private let now: () -> Date
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let zone: TimeZone
    private var slots: [UsageQuery: Slot] = [:]
    private var tick = 0
    private var limitsWatch: ChangeBus.Observation?
    private var catalogWatch: NSObjectProtocol?
    private var accountSignature: [String] = []
    /// False for `--uishots` and tests that seed: the seeded pages stay.
    var reads = true

    init(reader: @escaping () async -> (any UsageReader)? = UsageBook.homeReader, bus: ChangeBus = .shared, now: @escaping () -> Date = Date.init,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = ChangeBus.mainAfter, zone: TimeZone = .current) {
        self.reader = reader
        self.bus = bus
        self.now = now
        self.schedule = schedule
        self.zone = zone
    }

    /// The home daemon when it is live, else the daemon of this Mac.
    nonisolated static func homeReader() async -> (any UsageReader)? {
        guard let (machines, live) = await MainActor.run(body: { () -> (Machines, [MachineLink])? in
            guard let hub = ENV.machines else { return nil }
            return (hub.machines, hub.links.filter { hub.isLive($0.machine) })
        }) else { return nil }
        let home = await machines.group?.home.rawValue
        let pick = live.first { $0.machine == home } ?? live.first(where: \.local)
        guard let m = pick?.machine else { return nil }
        return await MainActor.run { ENV.machines?.runtime(m) }
    }

    /// A query with no zone reads in the zone of this Mac.
    func normal(_ q: UsageQuery) -> UsageQuery {
        var q = q
        if q.tz?.isEmpty ?? true { q.tz = zone.identifier }
        return q
    }

    // MARK: Reads

    /// The last good page, or nil.
    func page(_ q: UsageQuery) -> TokenUsagePage? { slots[normal(q)]?.reader.value }

    func status(_ q: UsageQuery) -> UsageStatus {
        guard let s = slots[normal(q)] else { return .idle }
        if s.reader.value != nil { return .ok }
        if !reads, s.status != .idle { return s.status }
        switch s.reader.state {
        case .busy: return .loading
        case .failed, .stale: return s.status
        case .idle, .fresh: return s.status == .idle ? .idle : s.status
        }
    }

    func isStale(_ q: UsageQuery) -> Bool { slots[normal(q)]?.stale ?? false }

    /// The cached queries. For tests.
    var cached: Int { slots.count }
    func has(_ q: UsageQuery) -> Bool { slots[normal(q)] != nil }

    func part(_ q: UsageQuery, title: String) -> PagePart {
        let n = normal(q)
        return slot(n).reader.part(id: (["usage", n.by.map(\.rawValue).joined(separator: ",")] + [n.item, n.epic, n.account].compactMap { $0 })
                                .joined(separator: ":"), title: title)
    }

    /// Reads when the page is old: 60 s, or a frame made it old. A failed read waits for its retry plan.
    func load(_ q: UsageQuery, force: Bool = false) {
        guard reads else { return }
        let n = normal(q), s = slot(n)
        let again = force || s.stale
        s.stale = false
        s.reader.start(force: again)
    }

    /// Waits for the read that began. For tests.
    func settled(_ q: UsageQuery) async { await slots[normal(q)]?.reader.settled() }

    private func slot(_ q: UsageQuery) -> Slot {
        tick += 1
        if let s = slots[q] {
            s.used = tick
            return s
        }
        if slots.count >= Self.keep, let old = slots.min(by: { $0.value.used < $1.value.used })?.key { slots[old] = nil }
        let s = Slot()
        s.used = tick
        s.reader = PartReader<TokenUsagePage>(
            fetch: { [weak self, weak s] in
                guard let self, let s else { throw ProviderError.transport("The usage book is gone.") }
                return try await self.read(q, s)
            },
            final: { if case ProviderError.notFound = $0 { return true } else { return false } },
            maxAge: Self.maxAge, now: now, schedule: schedule,
            changed: { [weak self] in self?.post(Set([q.item, q.epic].compactMap { $0 })) })
        slots[q] = s
        return s
    }

    private nonisolated func read(_ q: UsageQuery, _ s: Slot) async throws -> TokenUsagePage {
        // A seeded book (`--uishots`) keeps its pages and statuses.
        if await !MainActor.run(body: { self.reads }) { throw ProviderError.transport(await MainActor.run { s.status.text ?? "" }) }
        guard let r = await reader() else {
            await MainActor.run { s.status = .noDaemon }
            throw ProviderError.transport(UsageStatus.noDaemon.text ?? "")
        }
        do {
            let p = try await r.usage(q)
            await MainActor.run { s.status = .ok }
            return p
        } catch {
            let st = Self.status(of: error, machine: r.machine)
            await MainActor.run { s.status = st }
            throw error
        }
    }

    nonisolated static func status(of e: Error, machine: String) -> UsageStatus {
        if case ProviderError.notFound = e { return .oldDaemon(machine) }
        if case ProviderError.vendor(let code, let text) = e, code == "503" { return .homeOffline(text) }
        return .failed(DaemonClient.reason(e))
    }

    // MARK: Frames

    /// A row with tokens makes old each query of its item and parent item, each query with an epic filter, and each query with
    /// no item and no epic (Insights). It posts the item keys and the epic keys, so the pages build again.
    func received(_ e: Event) {
        guard [Event.Kind.turnEnded, .subagentEnded, .sessionEnded].contains(e.kind), e.payload?["tokens"] != nil else { return }
        let rows = Set([e.item, e.parentItem].compactMap { $0?.uppercased() })
        var keys = rows
        var hit = false
        for (q, s) in slots {
            let item = q.item?.uppercased()
            let match = item.map(rows.contains) == true || q.epic != nil || (q.item == nil && q.epic == nil)
            guard match else { continue }
            s.stale = true
            hit = true
            if let ep = q.epic { keys.insert(ep.uppercased()) }
        }
        if hit { post(keys) }
    }

    // MARK: Accounts

    /// A change of the accounts (the Limits read or the store collection agent-accounts) makes the views build again, so a new label shows
    /// with no read. `signature` tells what the labels depend on: the views build again only when it changes.
    func watchAccounts(signature: @escaping () -> [String], center: NotificationCenter = .default) {
        accountSignature = signature()
        let check: () -> Void = { [weak self] in
            MainActor.assumeIsolated { self?.accountsChanged(signature()) }
        }
        limitsWatch = bus.observe { c in if c.domains.contains(.limits) { check() } }
        catalogWatch = center.addObserver(forName: AgentCatalog.changed, object: nil, queue: .main) { _ in check() }
    }

    func accountsChanged(_ signature: [String]) {
        guard signature != accountSignature else { return }
        accountSignature = signature
        bus.post(DataChange(.usage, origin: .event))
    }

    /// For tests and `--uishots`. A status other than `ok` seeds a failed read.
    func seed(_ q: UsageQuery, _ page: TokenUsagePage?, status: UsageStatus = .ok) {
        let n = normal(q), s = slot(n)
        s.status = status
        s.stale = false
        if let page { s.reader.seed(Read(value: page)) }
        else if status != .ok { s.reader.seed(Read(error: status.text ?? "failed", tries: 1)) }
    }

    /// Drops all pages. For `--uishots`.
    func clear() { slots = [:] }

    private func post(_ keys: Set<String>) { bus.post(DataChange(.usage, items: Set(keys.map { $0.uppercased() }), origin: .event)) }
}

@MainActor let USAGE = UsageBook()
