import Foundation
import OverSireCore
import OverSireSync

// ─── Worktree bindings ───────────────────────────────────────────────────────
// Each item has a fixed worktree folder (OVERSIRE-584). The daemon writes it to the home store, and the app reads it.

final class WorktreeBindingBook {
    static let changed = Notification.Name("WorktreeBindingBookChanged")

    private let writes: StoreWrites
    private(set) var records: [String: WorktreeBinding] = [:]   // by key
    private var observer: NSObjectProtocol?

    init(writes: StoreWrites) {
        self.writes = writes
        load()
        observer = NotificationCenter.default.addObserver(forName: StoreWrites.remoteChanged, object: writes, queue: .main) { [weak self] n in
            guard let self, n.userInfo?["collection"] as? String == WorktreeBinding.collection else { return }
            self.load()
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    func binding(_ key: String) -> WorktreeBinding? { records[key.uppercased()] }

    /// The bindings of the sub-items of `parent`, sorted by key.
    func children(of parent: String) -> [WorktreeBinding] {
        let p = parent.uppercased()
        return records.values.filter { $0.parent?.uppercased() == p }.sorted { $0.key < $1.key }
    }

    /// The own-mode binding on `machine` whose folder is `dir` or holds it.
    func owner(of dir: String, machine: String) -> WorktreeBinding? {
        let d = (dir as NSString).standardizingPath
        return records.values.filter { $0.mode == .own && $0.machine == machine }
            .filter { let b = ($0.dir as NSString).standardizingPath; return d == b || d.hasPrefix(b + "/") }
            .max { $0.dir.count < $1.dir.count }
    }

    /// For `--uishots`: a binding without a write.
    func seed(_ b: WorktreeBinding) { records[b.key] = b }

    private func load() {
        records = Dictionary(writes.load(WorktreeBinding.self).map { ($0.key, $0) }, uniquingKeysWith: { _, b in b })
    }
}
