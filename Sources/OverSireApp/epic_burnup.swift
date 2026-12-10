import Foundation
import OverSireCore

/// The activity rows of the members of each epic, for the burn-up chart and the Timeline. The epic rows come from `JOURNAL`.
/// Use it on the main thread.
final class EpicBurnUps {
    static let maxMembers = 80
    static let batch = 8
    static let pageSize = 500
    static let maxPages = 2
    static let memberKinds = ["item.*", "session.*", "git.*", "pr.*", "ci.*", "review.*", "comment.*", "worktree.*", "epic.*"]

    private let reader: () async -> (any ItemEventReader)?
    private let bus: ChangeBus
    private let now: () -> Date
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    /// Epic event key → the read of the member rows.
    private var reads: [String: PartReader<[Event]>] = [:]
    private var members: [String: [String]] = [:]
    /// False for `--uishots` and tests: the seeded rows stay.
    var enabled = true

    init(reader: @escaping () async -> (any ItemEventReader)? = ItemJournal.homeReader, bus: ChangeBus = .shared,
         now: @escaping () -> Date = Date.init, schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = ChangeBus.mainAfter) {
        self.reader = reader
        self.bus = bus
        self.now = now
        self.schedule = schedule
    }

    /// The rows of the members and their sub-items. Nil before the first good read.
    func rows(_ epicKey: String) -> [Event]? { reads[epicKey.uppercased()]?.value }

    /// Reads the rows of the member keys. A read in the last minute is enough, unless force.
    func load(_ epicKey: String, members keys: [String], force: Bool = false) {
        guard enabled else { return }
        let k = epicKey.uppercased()
        members[k] = keys
        read(k).start(force: force)
    }

    func part(_ epicKey: String) -> PagePart { read(epicKey.uppercased()).part(id: "burnup", title: "Item activity") }

    /// A row of an event frame: it goes into each epic read that holds its item or its parent.
    func received(_ e: Event) {
        guard Self.memberKinds.contains(where: { Self.matches($0, e.kind) }) else { return }
        let keys = Set([e.item, e.parentItem].compactMap { $0?.uppercased() })
        for (k, keyList) in members where reads[k]?.value != nil && keyList.contains(where: { keys.contains($0.uppercased()) }) {
            reads[k]?.update { $0 = ItemJournal.merge($0, [e]) }
        }
    }

    private static func matches(_ pattern: String, _ kind: Event.Kind) -> Bool {
        pattern.hasSuffix(".*") ? kind.domain == pattern.dropLast(2) : kind.rawValue == pattern
    }

    /// Waits for the read that began. For tests.
    func settled(_ epicKey: String) async { await reads[epicKey.uppercased()]?.settled() }

    /// For tests and `--uishots`.
    func seed(_ epicKey: String, _ rows: [Event]) { read(epicKey.uppercased()).seed(Read(value: ItemJournal.merge([], rows))) }

    /// The chart data. Nil until the member rows are read.
    func burnUp(_ rollup: EpicRollup, epicRows: [Event]?, now: Date) -> EpicBurnUp? {
        guard let members = rows(rollup.epic.eventKey) else { return nil }
        return EpicBurnUp.build(epicKey: rollup.epic.eventKey, rows: (epicRows ?? []) + members, now: now, current: rollup)
    }

    private func read(_ k: String) -> PartReader<[Event]> {
        if let r = reads[k] { return r }
        let r = PartReader<[Event]>(
            fetch: { [weak self] in
                guard let self else { throw ProviderError.transport("The history is gone.") }
                return try await self.fetch(k)
            },
            merge: { ItemJournal.merge($0 ?? [], $1) },
            maxAge: 60, now: now, schedule: schedule,
            changed: { [weak self] in self?.bus.post(DataChange(.events, items: [k], origin: .event)) })
        reads[k] = r
        return r
    }

    private func fetch(_ k: String) async throws -> [Event] {
        guard let r = await reader() else { throw ProviderError.transport("No daemon is live.") }
        let keys = await MainActor.run { Array((members[k] ?? []).prefix(Self.maxMembers)) }
        var out: [Event] = []
        for start in stride(from: 0, to: keys.count, by: Self.batch) {
            let slice = keys[start..<min(start + Self.batch, keys.count)]
            try await withThrowingTaskGroup(of: [Event].self) { g in
                for m in slice { g.addTask { try await Self.read(r, m) } }
                for try await rows in g { out += rows }
            }
        }
        return out
    }

    /// The rows of one member and its sub-items. Pages go oldest first, as the daemon sends them.
    private static func read(_ r: any ItemEventReader, _ key: String) async throws -> [Event] {
        var out: [Event] = []
        var after: Int64 = 0
        for _ in 0..<maxPages {
            let p = try await r.events(Event.Query(item: key, tree: true, after: after, kinds: memberKinds, limit: pageSize))
            out += p.events
            after = p.next
            if !p.more { break }
        }
        return out
    }
}

let EPIC_BURNUPS = EpicBurnUps()
