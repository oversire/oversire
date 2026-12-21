import Foundation
import OverSireCore
import OverSireSync
import RuntimeDaemon

/// Reads the rows of the events table of one project. MachineRuntime is the real one.
protocol QueueEventReader {
    func eventRows(kinds: [String], project: String?, since: Date?, after: Int64, limit: Int?) async throws -> Event.Page
}

extension MachineRuntime: QueueEventReader {}

/// The rows of today of each project for the Queue page (OVERSIRE-1090): what the queue picked and held, what merged,
/// and a short log. It reads the home daemon, else the local one. An event frame adds its row to the project of the row,
/// with no new read. Use it on the main thread.
final class QueueLogBook {
    /// `queue.pinned` comes with OVERSIRE-1091. The `autopilot.*` rows come with OVERSIRE-1101.
    static let kinds = ["queue.picked", "queue.held", "queue.pinned", "item.shipped", "pr.merged", "autopilot.*"]
    static let pageSize = 1000
    static let maxPages = 5

    private let reader: () async -> (any QueueEventReader)?
    private let bus: ChangeBus
    private let now: () -> Date
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    /// Upper-case project → the read of its rows.
    private var projects: [String: PartReader<[Event]>] = [:]
    private var deskObserver: Any?
    /// False for `--uishots` and tests: the seeded rows stay.
    var reads = true

    init(reader: @escaping () async -> (any QueueEventReader)? = QueueLogBook.homeReader, bus: ChangeBus = .shared,
         now: @escaping () -> Date = Date.init,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = ChangeBus.mainAfter) {
        self.reader = reader
        self.bus = bus
        self.now = now
        self.schedule = schedule
        // Each event frame of the daemons reaches the desk. A row goes into the book of its project.
        deskObserver = NotificationCenter.default.addObserver(forName: EventDesk.received, object: nil, queue: .main) { [weak self] n in
            (n.object as? Event).map { self?.received($0) }
        }
    }

    deinit { deskObserver.map(NotificationCenter.default.removeObserver) }

    /// The home daemon when it is live, else the daemon of this Mac.
    static func homeReader() async -> (any QueueEventReader)? {
        guard let (machines, live) = await MainActor.run(body: { () -> (Machines, [MachineLink])? in
            guard let hub = ENV.machines else { return nil }
            return (hub.machines, hub.links.filter { hub.isLive($0.machine) })
        }) else { return nil }
        let home = await machines.group?.home.rawValue
        let pick = live.first { $0.machine == home } ?? live.first(where: \.local)
        guard let m = pick?.machine else { return nil }
        return await MainActor.run { ENV.machines?.runtime(m) }
    }

    // MARK: Rows

    /// The rows of today of the project, newest first. Nil before the first good read.
    func rows(_ project: String) -> [Event]? { projects[project.uppercased()]?.value }

    /// Reads the rows of today of the project. A read in the last 30 s is enough, unless force.
    func load(_ project: String, force: Bool = false) {
        guard reads else { return }
        read(project.uppercased()).start(force: force)
    }

    /// Waits for the read that began. For tests.
    func settled(_ project: String) async { await projects[project.uppercased()]?.settled() }

    /// For tests and `--uishots`.
    func seed(_ project: String, _ rows: [Event]) { read(project.uppercased()).seed(Read(value: Self.newest(rows))) }

    /// A row of an event frame. It goes into the book of its project when that book has its rows.
    /// An `autopilot.*_all` row has no project: it goes into each book (OVERSIRE-1101).
    func received(_ e: Event) {
        let all = e.project == nil && e.kind.rawValue.hasPrefix("autopilot.")
        for (p, r) in projects where r.value != nil && (all || e.project?.uppercased() == p) {
            r.update { $0 = Self.keep(ItemJournal.merge($0, [e]), project: p, since: Self.day(now())) }
        }
    }

    private func read(_ p: String) -> PartReader<[Event]> {
        if let r = projects[p] { return r }
        let r = PartReader<[Event]>(
            fetch: { [weak self] in
                guard let self else { throw ProviderError.transport("The queue log is gone.") }
                return try await self.fetch(p)
            },
            merge: { [now] in Self.keep(ItemJournal.merge($0 ?? [], $1), project: p, since: Self.day(now())) },
            maxAge: 30, now: now, schedule: schedule,
            changed: { [weak self] in self?.post(p) })
        projects[p] = r
        return r
    }

    /// Pages go oldest first, as the daemon sends them.
    private func fetch(_ p: String) async throws -> [Event] {
        guard let r = await reader() else { throw ProviderError.transport("No daemon is live.") }
        let day = await MainActor.run { Self.day(now()) }
        var out: [Event] = []
        var after: Int64 = 0
        for _ in 0..<Self.maxPages {
            let page = try await r.eventRows(kinds: Self.kinds, project: p, since: day, after: after, limit: Self.pageSize)
            out += page.events
            after = page.next
            if !page.more { break }
        }
        return Self.keep(out, project: p, since: day)
    }

    /// The rows of the kinds from `since` that have the project, newest first. The daemon filters too, but an old daemon
    /// ignores `project` and `since`. An `autopilot.*` row with no project is about all projects: each project keeps it.
    static func keep(_ rows: [Event], project: String, since: Date) -> [Event] {
        let p = project.uppercased()
        func mine(_ e: Event) -> Bool {
            guard reads(e.kind.rawValue) else { return false }
            return e.project?.uppercased() == p || (e.project == nil && e.kind.rawValue.hasPrefix("autopilot."))
        }
        return newest(rows.filter { $0.at >= since && mine($0) })
    }

    /// True for a kind of the list. A kind that ends with `*` reads each kind with that start.
    static func reads(_ kind: String) -> Bool {
        kinds.contains { $0 == kind || $0.hasSuffix("*") && kind.hasPrefix(String($0.dropLast())) }
    }

    private static func newest(_ rows: [Event]) -> [Event] { rows.sorted { ($0.at, $0.id) > ($1.at, $1.id) } }

    private static func day(_ now: Date) -> Date { Calendar.current.startOfDay(for: now) }

    private func post(_ p: String) {
        bus.post(DataChange(.events, items: Set((projects[p]?.value ?? []).compactMap(\.item)), origin: .event))
    }
}
