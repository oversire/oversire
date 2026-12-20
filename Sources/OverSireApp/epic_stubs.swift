import Foundation
import OverSireCore

/// The epic members that the project read left out: closed items past the item limit.
/// The epic page reads them one item at a time and keeps them for the session. Use it on the main thread.
final class EpicStubs {
    /// Reads one item by key.
    typealias Read = (String) async -> Result<Item, ProviderError>

    struct Stub: Hashable {
        let id: String
        let key: String
        let stateId: String?
    }

    /// The most items that one epic reads. The page shows only the first done items.
    static let maxItems = 40

    private let bus: ChangeBus
    private let now: () -> Date
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    /// Epic event key → the read items, by item id.
    private var reads: [String: PartReader<[String: Item]>] = [:]
    /// Epic event key → the stubs of the next read.
    private var todo: [String: (read: Read, epic: EpicID, stubs: [Stub])] = [:]
    /// Epic event key → the stubs that a read asked for. A failed stub is not asked again without force.
    private var asked: [String: Set<Stub>] = [:]
    /// False for `--uishots` and tests: no read starts.
    var enabled = true

    init(bus: ChangeBus = .shared, now: @escaping () -> Date = Date.init,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = ChangeBus.mainAfter) {
        self.bus = bus
        self.now = now
        self.schedule = schedule
    }

    /// The read item of a stub. Nil when the stub state is not the state of the read item.
    func item(_ epicKey: String, _ s: Stub) -> Item? {
        guard let i = reads[epicKey.uppercased()]?.value?[s.id], s.stateId == nil || i.statusOptionId == s.stateId else { return nil }
        return i
    }

    /// Reads the stubs that have no item, or a read item in an other state. `force` reads the failed stubs again.
    /// `project`: the store key of the project, for the change notice.
    func load(_ epicKey: String, epic: EpicID, project: String, stubs: [Stub], force: Bool = false, read: @escaping Read) {
        guard enabled else { return }
        let k = epicKey.uppercased()
        let need = Array(stubs.filter { item(k, $0) == nil }.prefix(Self.maxItems))
        let new = force ? need : need.filter { !(asked[k]?.contains($0) ?? false) }
        guard !new.isEmpty else { return }
        asked[k, default: []].formUnion(new)
        todo[k] = (read, epic, new)
        reader(k, project: project).start(force: true)
    }

    /// Nil when the epic has no read.
    func part(_ epicKey: String) -> PagePart? { reads[epicKey.uppercased()]?.part(id: "epic-stubs", title: "Closed items") }

    /// Waits for the read that began. For tests.
    func settled(_ epicKey: String) async { await reads[epicKey.uppercased()]?.settled() }

    private func reader(_ k: String, project: String) -> PartReader<[String: Item]> {
        if let r = reads[k] { return r }
        let r = PartReader<[String: Item]>(
            fetch: { [weak self] in
                guard let self else { throw ProviderError.transport("The epic reader is gone.") }
                return try await self.fetch(k)
            },
            merge: { ($0 ?? [:]).merging($1) { $1 } },
            now: now, schedule: schedule,
            changed: { [weak self] in self?.bus.post(DataChange(.projects, projects: [project], origin: .poll)) })
        reads[k] = r
        return r
    }

    /// One call for each stub. A stub that fails is left out. When all fail, the read fails.
    private func fetch(_ k: String) async throws -> [String: Item] {
        guard let (read, epic, stubs) = await MainActor.run(body: { todo[k] }) else { throw ProviderError.notFound }
        var out: [String: Item] = [:]
        var first: Error?
        for s in stubs {
            switch await read(s.key) {
            case .success(var i):
                i.epicId = epic
                out[s.id] = i
            case .failure(let e):
                first = first ?? e
            }
        }
        if out.isEmpty, let first { throw first }
        return out
    }
}

let EPIC_STUBS = EpicStubs()
