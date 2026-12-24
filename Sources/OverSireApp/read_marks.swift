import Foundation
import OverSireCore

/// When the user read each item and last looked at its page, by item key. A ReadMark record of the store holds both,
/// so they are the same on each Mac (OVERSIRE-1256). With no store, they stay in memory. Use it on the main thread.
final class ReadMarks {
    private let writes: StoreWrites?
    private let looksPath: String?      // looks.json of an older app
    private var marks: [String: ReadMark] = [:]
    private var observer: NSObjectProtocol?
    /// The marks of another Mac came.
    var onRemote: (() -> Void)?

    init(writes: StoreWrites?, looksPath: String? = nil) {
        self.writes = writes
        self.looksPath = looksPath
        guard let writes else { return }
        load(writes)
        observer = NotificationCenter.default.addObserver(forName: StoreWrites.remoteChanged, object: writes, queue: .main) { [weak self] n in
            guard let self, n.userInfo?["collection"] as? String == ReadMark.collection else { return }
            self.load(writes)
            self.onRemote?()
        }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    private func load(_ writes: StoreWrites) {
        marks = Dictionary(writes.load(ReadMark.self).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The one-time move: with no mark in the store, the looks and the read items of this Mac go there.
    func move(read keys: [String], at: Date) {
        guard marks.isEmpty else { return }
        let looks = looksPath.flatMap { [String: Date].read(atPath: $0) } ?? [:]
        for (key, looked) in looks { look(key, at: looked) }
        for key in keys { read(key, at: at) }
    }

    func isRead(_ key: String) -> Bool { marks[key.uppercased()]?.readAt != nil }

    func lastLook(_ key: String) -> Date? { marks[key.uppercased()]?.lookedAt }

    /// False when the item was read before.
    @discardableResult
    func read(_ key: String, at: Date) -> Bool {
        guard !isRead(key) else { return false }
        change(key) { $0.readAt = at }
        return true
    }

    func look(_ key: String, at: Date) { change(key) { $0.lookedAt = at } }

    private func change(_ key: String, _ edit: (inout ReadMark) -> Void) {
        let id = key.uppercased()
        var mark = marks[id] ?? ReadMark(id: id)
        edit(&mark)
        marks[id] = mark
        writes?.put(mark)
    }
}
