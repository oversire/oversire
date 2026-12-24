import Foundation
import OverSireCore

// ─── Cleanup ─────────────────────────────────────────────────────────────────
// What a finished item leaves behind. The daemon lists it (`worktree.lines`) and removes it (`worktree.remove`).

struct CleanupConfig: Codable, Equatable {
    static let waits = [15, 60, 1440, 10080]   // minutes
    var auto = false            // remove the safe lines of finished items without a click
    var waitMinutes = 60        // after the item is finished
    var onlyOurs = true         // only worktrees that OverSire started
    var runHooks = false        // orca worktree rm --run-hooks

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        auto = try c.decodeIfPresent(Bool.self, forKey: .auto) ?? false
        waitMinutes = try c.decodeIfPresent(Int.self, forKey: .waitMinutes) ?? 60
        onlyOurs = try c.decodeIfPresent(Bool.self, forKey: .onlyOurs) ?? true
        runHooks = try c.decodeIfPresent(Bool.self, forKey: .runHooks) ?? false
    }

    static func waitText(_ m: Int) -> String {
        m < 60 ? "\(m) minutes" : m < 1440 ? "\(m / 60) hour\(m == 60 ? "" : "s")" : m < 10080 ? "\(m / 1440) day\(m == 1440 ? "" : "s")" : "\(m / 10080) week\(m == 10080 ? "" : "s")"
    }
}

/// One thing left over. A safe line is checked by default. A Look line is never checked.
struct CleanupLine: Decodable, Equatable {
    enum Kind: String, Decodable {
        case worktree, card, group, localBranch, remoteBranch, pr, session, pane

        var noun: String {
            switch self {
            case .worktree: return "worktree"
            case .card: return "Orca card"
            case .group: return "worktree group"
            case .localBranch: return "local branch"
            case .remoteBranch: return "remote branch"
            case .pr: return "open PR"
            case .session: return "live session"
            case .pane: return "Orca pane"
            }
        }
    }

    let id: String
    let kind: Kind
    let title: String
    let detail: String
    let safe: Bool
    let removable: Bool
    var workspace: String? = nil
    var url: String? = nil

    /// A worktree line: the Worktrees page counts it.
    var isWorktree: Bool { kind == .worktree || kind == .card || kind == .group }
}

final class Cleaner {
    static let changed = Notification.Name("CleanerChanged")
    /// The item key of a change, when the change is for one item.
    static let keyInfo = "key"

    /// The last answer of `worktree.lines`, by item key.
    private(set) var found: [String: [CleanupLine]] = [:]
    private(set) var running: Set<String> = []       // item keys
    /// The last 50 removed worktrees, newest first: the rows `worktree.removed` of the daemon, for Activity.
    private(set) var removed: [Event] = []
    var events: () async -> (any QueueEventReader)? = QueueLogBook.homeReader
    private var reads = 0

    /// Sets the lines and the rows. For tests and --uishots.
    func load(_ lines: [String: [CleanupLine]], removed: [Event] = []) { found = lines; self.removed = removed }

    /// The leftovers of an item. Empty when the item is not finished.
    func lines(_ key: String) -> [CleanupLine] { found[key.uppercased()] ?? [] }

    /// The line of one Orca card of a finished item: a worktree, a folder card or a live session. Else nil.
    func line(card c: Workspace, key: String) -> CleanupLine? {
        lines(key).first { [.worktree, .card, .session].contains($0.kind) && $0.workspace == c.id }
    }

    /// Reads the lines of each finished item, and the rows of the removed worktrees. A failed read keeps the last answer.
    func refresh(_ actions: AppActionCatalog, done: (() -> Void)? = nil) {
        guard let forward = actions.forward else { done?(); return }
        reads += 1
        let n = reads
        Task {
            struct Answer: Decodable { let items: [String: [CleanupLine]] }
            var items: [String: [CleanupLine]]?
            if let r = try? await forward(MemberCallRequest(action: "worktree.lines", args: .object([:]))), r.status == .ok, let data = r.data {
                items = (try? MirrorCodec.value(Answer.self, from: data))?.items
            }
            let month = Date().addingTimeInterval(-30 * 86400)
            let page = try? await events()?.eventRows(kinds: [Event.Kind.worktreeRemoved.rawValue], project: nil, since: month, after: 0, limit: 1000)
            await MainActor.run { [items] in
                // A newer read wins.
                if n == self.reads, items != nil || page != nil {
                    self.found = items ?? self.found
                    self.removed = page.map { $0.events.suffix(50).reversed() } ?? self.removed
                    NotificationCenter.default.post(name: Self.changed, object: self)
                }
                done?()
            }
        }
    }

    /// Runs `worktree.remove` for one item, then reads again. The Plane item does not change.
    func remove(_ key: String, _ values: [String: JSONValue] = [:], data: AppData, done: ((ActionResult) -> Void)? = nil) {
        let k = key.uppercased()
        guard !running.contains(k) else { done?(.notAllowed("A cleanup of \(k) is running.")); return }
        running.insert(k)
        let post = { NotificationCenter.default.post(name: Self.changed, object: self, userInfo: [Self.keyInfo: k]) }
        post()
        data.actions.run("worktree.remove", values.merging(["key": .string(k)]) { $1 }) { r in
            data.agentIndex.poll()
            // One change for the item, after the new scan and lines.
            let end = {
                self.running.remove(k)
                post()
                done?(r)
            }
            if let app = data as? GHActionsBar { app.scanCheckouts(force: true, done: end) } else { end() }
        }
    }
}
