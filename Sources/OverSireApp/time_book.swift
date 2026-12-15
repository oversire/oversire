import Foundation
import OverSireCore
import OverSireSync
import RuntimeDaemon

/// Reads the time routes. MachineRuntime is the real one.
protocol TimeReader: Sendable {
    var machine: String { get }
    func agentTime(_ q: AgentTimeQuery) async throws -> AgentTimePage
    func agentSpans(_ q: AgentSpanQuery, after: Int?) async throws -> AgentSpanPage
    func tieTime(_ r: AgentSpanTieRequest) async throws -> AgentSpanTieResult
    /// True when the daemon has the feature `agent-time-tie`.
    func timeTieReady() async throws -> Bool
}

extension MachineRuntime: TimeReader {}

/// Why a query has no page.
enum TimeStatus: Equatable {
    case idle, loading, ok, noDaemon
    case oldDaemon(String)
    case homeOffline(String)
    case failed(String)

    /// The text for a state with no data, or nil.
    var text: String? {
        switch self {
        case .idle, .loading, .ok: return nil
        case .noDaemon: return "Agent time needs the OverSire daemon. Set it up in Settings › Machines."
        case .oldDaemon(let m): return "The daemon on \(m) does not keep agent time yet. Update oversire on \(m)."
        case .homeOffline(let t), .failed(let t): return t
        }
    }

    static func status(of e: Error, machine: String) -> TimeStatus {
        if case ProviderError.notFound = e { return .oldDaemon(machine) }
        if case ProviderError.vendor(let code, let text) = e, code == "503" { return .homeOffline(text) }
        return .failed(DaemonClient.reason(e))
    }
}

/// The time pages and the spans of the items (OVERSIRE-920), one for each query. It reads the home daemon, else the local one.
/// A page is good for 60 s. A `turn.ended`, `subagent.ended` or `session.ended` frame with a time block makes the matching pages old.
/// An `item.time_tied` or `item.time_untied` frame, and a tie of the app, make all pages old.
/// Use it on the main thread.
@MainActor
final class TimeBook {
    static let keep = 32
    static let maxAge: TimeInterval = 60
    /// The most span pages of one read.
    static let maxPages = 10

    private final class Slot<T> {
        var reader: PartReader<T>!
        var status = TimeStatus.idle
        var stale = false
        var used = 0
    }

    private let reader: () async -> (any TimeReader)?
    private let bus: ChangeBus
    private let now: () -> Date
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private var pages: [AgentTimeQuery: Slot<AgentTimePage>] = [:]
    private var spanSlots: [AgentSpanQuery: Slot<[AgentSpan]>] = [:]
    private var tick = 0
    /// False for `--uishots` and tests that seed: the seeded pages stay.
    var reads = true
    /// True when the reader of the last good page has `agent-time-tie`. The app offers "Tie to item…" only then.
    var canTie = false

    init(reader: @escaping () async -> (any TimeReader)? = TimeBook.homeReader, bus: ChangeBus = .shared, now: @escaping () -> Date = Date.init,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = ChangeBus.mainAfter) {
        self.reader = reader
        self.bus = bus
        self.now = now
        self.schedule = schedule
    }

    /// The reader of the usage book: the home daemon when it is live, else the daemon of this Mac.
    nonisolated static func homeReader() async -> (any TimeReader)? {
        await UsageBook.homeReader() as? MachineRuntime
    }

    // MARK: Pages

    /// The last good page, or nil.
    func page(_ q: AgentTimeQuery) -> AgentTimePage? { pages[q]?.reader.value }

    func status(_ q: AgentTimeQuery) -> TimeStatus { Self.status(pages[q], reads: reads) }

    func isStale(_ q: AgentTimeQuery) -> Bool { pages[q]?.stale ?? false }

    func part(_ q: AgentTimeQuery, title: String) -> PagePart {
        slot(q).reader.part(id: ["time", q.key, q.tree ? "tree" : "", q.agent].joined(separator: ":"), title: title)
    }

    /// Reads when the page is old: 60 s, or a frame made it old. A failed read waits for its retry plan.
    func load(_ q: AgentTimeQuery, force: Bool = false) {
        guard reads else { return }
        let s = slot(q)
        let again = force || s.stale
        s.stale = false
        s.reader.start(force: again)
    }

    /// Waits for the read that began. For tests.
    func settled(_ q: AgentTimeQuery) async { await pages[q]?.reader.settled() }

    /// For tests and `--uishots`. A status other than `ok` seeds a failed read.
    func seed(_ q: AgentTimeQuery, _ page: AgentTimePage?, status: TimeStatus = .ok) {
        Self.seed(slot(q), page, status: status)
    }

    // MARK: Spans

    /// All spans of the query, sorted by start, or nil before the first read.
    func spans(_ q: AgentSpanQuery) -> [AgentSpan]? { spanSlots[q]?.reader.value }

    func spanStatus(_ q: AgentSpanQuery) -> TimeStatus { Self.status(spanSlots[q], reads: reads) }

    func spansPart(_ q: AgentSpanQuery, title: String) -> PagePart {
        spanSlot(q).reader.part(id: ["spans", q.key, q.tree ? "tree" : "", q.agent].joined(separator: ":"), title: title)
    }

    /// Reads the pages until `more` is false, at most `maxPages`.
    func loadSpans(_ q: AgentSpanQuery, force: Bool = false) {
        guard reads else { return }
        let s = spanSlot(q)
        let again = force || s.stale
        s.stale = false
        s.reader.start(force: again)
    }

    func settledSpans(_ q: AgentSpanQuery) async { await spanSlots[q]?.reader.settled() }

    func seedSpans(_ q: AgentSpanQuery, _ spans: [AgentSpan]?, status: TimeStatus = .ok) {
        Self.seed(spanSlot(q), spans, status: status)
    }

    /// Drops all pages. For `--uishots`.
    func clear() {
        pages = [:]
        spanSlots = [:]
    }

    // MARK: Ties

    /// Sends each request in order to the reader, then makes all queries old. It stops at the first error.
    func tie(_ requests: [AgentSpanTieRequest]) async throws -> [AgentSpanTieResult] {
        guard let r = await reader() else { throw ProviderError.transport(TimeStatus.noDaemon.text ?? "") }
        var out: [AgentSpanTieResult] = []
        defer { if !out.isEmpty { markAllOld() } }
        for q in requests { out.append(try await r.tieTime(q)) }
        return out
    }

    /// A tie can move the time of any item, so each query becomes old. It posts the keys of the queries.
    private func markAllOld() {
        var keys = Set<String>()
        for (q, s) in pages { s.stale = true; keys.insert(q.key) }
        for (q, s) in spanSlots { s.stale = true; keys.insert(q.key) }
        if !keys.isEmpty { post(keys) }
    }

    // MARK: Frames

    /// An ended row with a time block makes old each query of its item and parent item, and each query with `tree`
    /// (a row carries no epic, so an epic query cannot match by key). It posts the item keys, so the pages build again.
    /// A tie row makes each query old.
    func received(_ e: Event) {
        if [Event.Kind.itemTimeTied, .itemTimeUntied].contains(e.kind) { return markAllOld() }
        guard [Event.Kind.turnEnded, .subagentEnded, .sessionEnded].contains(e.kind), e.payload?["time"] != nil else { return }
        let rows = Set([e.item, e.parentItem].compactMap { $0?.uppercased() })
        var keys = rows
        func hit(_ key: String, tree: Bool) -> Bool {
            guard tree || rows.contains(key.uppercased()) else { return false }
            keys.insert(key.uppercased())
            return true
        }
        var any = false
        for (q, s) in pages where hit(q.key, tree: q.tree) { s.stale = true; any = true }
        for (q, s) in spanSlots where hit(q.key, tree: q.tree) { s.stale = true; any = true }
        if any { post(keys) }
    }

    // MARK: Slots

    private static func status<T>(_ s: Slot<T>?, reads: Bool) -> TimeStatus {
        guard let s else { return .idle }
        if s.reader.value != nil { return .ok }
        if !reads, s.status != .idle { return s.status }
        switch s.reader.state {
        case .busy: return .loading
        case .failed, .stale: return s.status
        case .idle, .fresh: return s.status == .idle ? .idle : s.status
        }
    }

    private static func seed<T>(_ s: Slot<T>, _ v: T?, status: TimeStatus) {
        s.status = status
        s.stale = false
        if let v { s.reader.seed(Read(value: v)) }
        else if status != .ok { s.reader.seed(Read(error: status.text ?? "failed", tries: 1)) }
    }

    private func touch<K: Hashable, T>(_ dict: inout [K: Slot<T>], _ q: K, key: String, fetch: @escaping (Slot<T>) async throws -> T) -> Slot<T> {
        tick += 1
        if let s = dict[q] {
            s.used = tick
            return s
        }
        if dict.count >= Self.keep, let old = dict.min(by: { $0.value.used < $1.value.used })?.key { dict[old] = nil }
        let s = Slot<T>()
        s.used = tick
        s.reader = PartReader<T>(
            fetch: { [weak s] in
                guard let s else { throw ProviderError.transport("The time book is gone.") }
                return try await fetch(s)
            },
            final: { if case ProviderError.notFound = $0 { return true } else { return false } },
            maxAge: Self.maxAge, now: now, schedule: schedule,
            changed: { [weak self] in self?.post([key]) })
        dict[q] = s
        return s
    }

    private func slot(_ q: AgentTimeQuery) -> Slot<AgentTimePage> {
        touch(&pages, q, key: q.key) { [weak self] s in
            guard let self else { throw ProviderError.transport("The time book is gone.") }
            return try await self.read(s) { r in
                let page = try await r.agentTime(q)
                let tie = (try? await r.timeTieReady()) ?? false
                await MainActor.run { if self.canTie != tie { self.canTie = tie; self.post([q.key]) } }
                return page
            }
        }
    }

    private func spanSlot(_ q: AgentSpanQuery) -> Slot<[AgentSpan]> {
        touch(&spanSlots, q, key: q.key) { [weak self] s in
            guard let self else { throw ProviderError.transport("The time book is gone.") }
            return try await self.read(s) { r in
                var out: [AgentSpan] = []
                var after: Int?
                for _ in 0..<Self.maxPages {
                    let p = try await r.agentSpans(q, after: after)
                    out += p.spans
                    guard p.more, p.next != after else { break }
                    after = p.next
                }
                // Two pages are not one start order.
                return out.sorted { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }
            }
        }
    }

    private nonisolated func read<T>(_ s: Slot<T>, _ body: @escaping (any TimeReader) async throws -> T) async throws -> T {
        // A seeded book (`--uishots`) keeps its pages and statuses.
        if await !MainActor.run(body: { self.reads }) { throw ProviderError.transport(await MainActor.run { s.status.text ?? "" }) }
        guard let r = await reader() else {
            await MainActor.run { s.status = .noDaemon }
            throw ProviderError.transport(TimeStatus.noDaemon.text ?? "")
        }
        do {
            let v = try await body(r)
            await MainActor.run { s.status = .ok }
            return v
        } catch {
            let st = TimeStatus.status(of: error, machine: r.machine)
            await MainActor.run { s.status = st }
            throw error
        }
    }

    private func post(_ keys: Set<String>) { bus.post(DataChange(.usage, items: Set(keys.map { $0.uppercased() }), origin: .event)) }
}

@MainActor let TIME = TimeBook()
