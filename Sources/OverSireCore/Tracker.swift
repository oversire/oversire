import Foundation

// ─── Tracker model ───────────────────────────────────────────────────────────
// Account → project → item. Snapshots are local. The store diffs two snapshots
// to build the activity feed.

public struct ProjectSummary: Codable, Hashable, Sendable {
    public let ref: ProjectRef
    public let identifier: String    // "ENG"
    public let title: String
    public let url: String
    public let closed: Bool          // archived
    public var logo: ProjectLogo? = nil

    public init(ref: ProjectRef, identifier: String, title: String, url: String, closed: Bool, logo: ProjectLogo? = nil) {
        self.ref = ref
        self.identifier = identifier
        self.title = title
        self.url = url
        self.closed = closed
        self.logo = logo
    }
}

public enum StatusCategory: String, Codable, CaseIterable, Sendable {
    case todo, progress, review, blocked, done

    public var label: String {
        switch self {
        case .todo: return "Todo"
        case .progress: return "In progress"
        case .review: return "In review"
        case .blocked: return "Blocked"
        case .done: return "Done"
        }
    }

    // Page order: the most active work first, done last.
    public var rank: Int {
        switch self {
        case .blocked: return 0
        case .review: return 1
        case .progress: return 2
        case .todo: return 3
        case .done: return 4
        }
    }
}

// A status, or an option of another single-select field (Priority).
public struct StatusOption: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let color: String         // "#F59E0B" or a GitHub-style name
    public var group: String? = nil  // Plane state group: backlog, unstarted, started, completed, cancelled
    /// A category that the user set for this status. It is not part of the wire format.
    public var localCategory: StatusCategory? = nil

    private enum CodingKeys: String, CodingKey { case id, name, color, group }

    public init(id: String, name: String, color: String, group: String? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.group = group
    }

    // Urgent first, None last.
    public static let priorities: [StatusOption] = [
        StatusOption(id: "urgent", name: "Urgent", color: "#EF4444"),
        StatusOption(id: "high", name: "High", color: "#F97316"),
        StatusOption(id: "medium", name: "Medium", color: "#EAB308"),
        StatusOption(id: "low", name: "Low", color: "#3B82F6"),
        StatusOption(id: "none", name: "None", color: "#9CA3AF"),
    ]

    public var category: StatusCategory { localCategory ?? autoCategory }

    /// The page order: the category rank, and in Todo the Backlog group last.
    public var rank: Int { category.rank * 2 + (category == .todo && group == "backlog" ? 1 : 0) }

    // The group decides first. The name splits "started" into review and blocked.
    public var autoCategory: StatusCategory {
        let n = name.lowercased()
        switch group {
        case "completed", "cancelled": return .done
        case "backlog", "unstarted": return .todo
        case "started":
            if n.contains("block") { return .blocked }
            if n.contains("review") { return .review }
            return .progress
        default:
            if n.contains("done") || n.contains("closed") || n.contains("shipped") { return .done }
            if n.contains("block") { return .blocked }
            if n.contains("review") { return .review }
            if n.contains("progress") || n.contains("doing") { return .progress }
            return .todo
        }
    }
}

public struct Comment: Codable, Hashable, Sendable {
    public let id: String
    public let author: String?
    public let createdAt: Date
    public let url: String
    public var body: String? = nil

    public init(id: String, author: String?, createdAt: Date, url: String, body: String? = nil) {
        self.id = id
        self.author = author
        self.createdAt = createdAt
        self.url = url
        self.body = body
    }
}

public struct Item: Codable, Hashable, Sendable {
    public let id: String
    public let key: String           // "ENG-123"
    public let title: String
    public let url: String
    public let statusOptionId: String?
    public let fields: [String: String]
    public let assignees: [String]
    public let labels: [String]
    public let author: String?
    public let updatedBy: String?
    public let updatedAt: Date
    public let activityAt: Date      // A comment changes it, updatedAt stays.
    public var commentCount: Int
    public var lastComment: Comment?
    public var mentionsMe: Bool
    /// The `activityAt` that the comment fields belong to. A comment made after it is news. Nil: read at `activityAt`.
    public var commentsAt: Date? = nil
    public var body: String? = nil   // Markdown
    public var parentId: String? = nil
    public var epicId: EpicID? = nil
    /// The other epics of an item that sits in more than one. `epicId` is the first.
    public var otherEpicIds: [EpicID]? = nil
    /// When the tracker made the item. Nil when the tracker does not say.
    public var createdAt: Date? = nil
    /// True on a stub that a write of this app made and that no read holds yet. Nil on each item from a tracker read.
    public var pending: Bool? = nil

    public init(id: String, key: String, title: String, url: String, statusOptionId: String?, fields: [String: String],
                assignees: [String], labels: [String], author: String?, updatedBy: String?, updatedAt: Date, activityAt: Date,
                commentCount: Int, lastComment: Comment?, mentionsMe: Bool, body: String? = nil, parentId: String? = nil,
                epicId: EpicID? = nil, otherEpicIds: [EpicID]? = nil, createdAt: Date? = nil, pending: Bool? = nil) {
        self.id = id
        self.key = key
        self.title = title
        self.url = url
        self.statusOptionId = statusOptionId
        self.fields = fields
        self.assignees = assignees
        self.labels = labels
        self.author = author
        self.updatedBy = updatedBy
        self.updatedAt = updatedAt
        self.activityAt = activityAt
        self.commentCount = commentCount
        self.lastComment = lastComment
        self.mentionsMe = mentionsMe
        self.body = body
        self.parentId = parentId
        self.epicId = epicId
        self.otherEpicIds = otherEpicIds
        self.createdAt = createdAt
        self.pending = pending
    }

    /// True when the item has activity that its comment fields do not cover yet.
    public var commentsDue: Bool { (commentsAt ?? activityAt) < activityAt }

    public func isMine(_ me: String?) -> Bool {
        guard let me = me?.lowercased(), !me.isEmpty else { return false }
        if author?.lowercased() == me { return true }
        return assignees.contains { $0.lowercased() == me }
    }

    // Markdown for a coding agent: title, facts, link, description, comments (oldest first).
    public func agentMarkdown(snap: ProjectSnapshot, comments: [Comment]) -> String {
        var facts = ["Project: \(snap.summary.ref.account.id)/\(snap.summary.title)", "Work item: \(key)"]
        facts.append("Status: \(snap.statusName(statusOptionId) ?? "None")")
        for (k, v) in fields.sorted(by: { $0.key < $1.key }) where k != "Status" && k != "Title" { facts.append("\(k): \(v)") }
        if !labels.isEmpty { facts.append("Labels: " + labels.joined(separator: ", ")) }
        if !assignees.isEmpty { facts.append("Assignees: " + assignees.map { "@" + $0 }.joined(separator: ", ")) }
        var out = "# \(title)\n\n" + facts.joined(separator: " · ") + "\n" + url + "\n"
        let text = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        out += "\n" + (text.isEmpty ? "_No description_" : text) + "\n\n## Comments\n"
        if comments.isEmpty { return out + "_None_\n" }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "UTC")
        df.dateFormat = "yyyy-MM-dd"
        for c in comments.sorted(by: { $0.createdAt < $1.createdAt }) {
            let lines = (c.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            out += "- @\(c.author ?? "someone") (\(df.string(from: c.createdAt))): " + lines.joined(separator: "\n  ") + "\n"
        }
        return out
    }

    // Case-insensitive match on the key, the title and the body. An empty query matches all.
    public func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        return key.localizedCaseInsensitiveContains(q) || title.localizedCaseInsensitiveContains(q)
            || (body ?? "").localizedCaseInsensitiveContains(q)
    }
}

extension Item {
    public static let startField = "Start"
    public static let dueField = "Due"
    public static let estimateField = "Estimate"

    /// "YYYY-MM-DD"
    public var startDate: String? { fields[Self.startField] }
    /// "YYYY-MM-DD"
    public var dueDate: String? { fields[Self.dueField] }
    /// The label of the tracker, for example M or 5.
    public var estimate: String? { fields[Self.estimateField] }
}

// One entry for each item of the project, also for the items that the snapshot does not load.
public struct ItemStub: Codable, Hashable, Sendable {
    public let id: String
    public let parentId: String?
    public let stateId: String?
    public let activityAt: Date?
    public let epicId: EpicID?
    public let key: String?

    public init(id: String, parentId: String?, stateId: String?, activityAt: Date?, epicId: EpicID? = nil, key: String? = nil) {
        self.id = id
        self.parentId = parentId
        self.stateId = stateId
        self.activityAt = activityAt
        self.epicId = epicId
        self.key = key
    }
}

// A single-select field of a project: Status or Priority.
public struct ProjectField: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let options: [StatusOption]

    public init(id: String, name: String, options: [StatusOption]) {
        self.id = id
        self.name = name
        self.options = options
    }
}

public struct ProjectSnapshot: Codable, Sendable {
    public static let statusFieldId = "state"
    public static let priorityFieldId = "priority"

    /// The tracker of the project has a priority field.
    public var hasPriority: Bool { fields.contains { $0.id == Self.priorityFieldId } }

    public let summary: ProjectSummary
    public var statusOptions: [StatusOption] { didSet { openBelow = countOpenBelow() } }
    public let items: [Item]
    public let fetchedAt: Date
    public var fields: [ProjectField] = []
    public var me: String? = nil     // display name of the token owner
    public var meId: String? = nil
    public var index: [ItemStub]? = nil { didSet { openBelow = countOpenBelow() } }
    /// Item id → number of sub-items at all levels that are not closed.
    private var openBelow: [String: Int] = [:]
    public var intake: [IntakeItem]? = nil   // pending intake items; nil when the project has no intake
    /// All epics of the project. Nil: the provider has no epics or did not load them. Empty: none.
    public var epics: [Epic]? = nil

    public init(summary: ProjectSummary, statusOptions: [StatusOption], items: [Item], fetchedAt: Date,
                fields: [ProjectField] = [], me: String? = nil, meId: String? = nil,
                index: [ItemStub]? = nil, intake: [IntakeItem]? = nil, epics: [Epic]? = nil) {
        self.summary = summary
        self.statusOptions = statusOptions
        self.items = ProjectSnapshot.unique(items)
        self.fetchedAt = fetchedAt
        self.fields = fields
        self.me = me
        self.meId = meId
        self.index = index
        self.intake = intake
        self.epics = epics
        openBelow = countOpenBelow()
    }

    private enum CodingKeys: String, CodingKey { case summary, statusOptions, items, fetchedAt, fields, me, meId, index, intake, epics }

    // A saved snapshot from an older version can hold one id two times.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(summary: try c.decode(ProjectSummary.self, forKey: .summary),
                  statusOptions: try c.decode([StatusOption].self, forKey: .statusOptions),
                  items: try c.decode([Item].self, forKey: .items),
                  fetchedAt: try c.decode(Date.self, forKey: .fetchedAt),
                  fields: try c.decodeIfPresent([ProjectField].self, forKey: .fields) ?? [],
                  me: try c.decodeIfPresent(String.self, forKey: .me),
                  meId: try c.decodeIfPresent(String.self, forKey: .meId),
                  index: try c.decodeIfPresent([ItemStub].self, forKey: .index),
                  intake: try c.decodeIfPresent([IntakeItem].self, forKey: .intake),
                  epics: try c.decodeIfPresent([Epic].self, forKey: .epics))
    }

    public var statusFieldId: String? { statusOptions.isEmpty ? nil : ProjectSnapshot.statusFieldId }

    // The number on a folded header.
    public func notDoneCount(_ list: [Item]) -> Int { list.filter { !isFinished($0) }.count }

    /// The state is in the completed or cancelled group (or a status that the user set to Done).
    public func isClosed(_ stateId: String?) -> Bool { option(stateId)?.category == .done }

    /// The state name when the item is not planned, else nil. Not planned is the Plane group backlog or triage.
    /// A tracker with no groups matches the state name. An unknown state is not held.
    public func unplanned(_ item: Item) -> String? {
        guard let o = option(item.statusOptionId) else { return nil }
        let unplanned = ["backlog", "triage"]
        if let g = o.group { return unplanned.contains(g) ? o.name : nil }
        let n = o.name.lowercased()
        return unplanned.contains { n.contains($0) } ? o.name : nil
    }

    /// Sub-items at all levels that are not closed. Counts also the sub-items that are not loaded.
    public func openSubItems(of id: String) -> Int { openBelow[id] ?? 0 }

    /// The item is closed, and all its sub-items at all levels are closed.
    public func isFinished(_ item: Item) -> Bool { isClosed(item.statusOptionId) && openSubItems(of: item.id) == 0 }

    /// Closed in the tracker, but some sub-items are open. OverSire counts it as not finished.
    public func isDoneWithOpenSubItems(_ item: Item) -> Bool { isClosed(item.statusOptionId) && openSubItems(of: item.id) > 0 }

    /// No sub-item at any level is open. A parent must not close before this is true.
    public func canClose(_ item: Item) -> Bool { openSubItems(of: item.id) == 0 }

    /// The open sub-items that block a change of the item to the state. 0 when the state is open.
    public func blockingSubItems(_ item: Item, to stateId: String?) -> Int { isClosed(stateId) ? openSubItems(of: item.id) : 0 }

    /// The state of the list group that shows the item. A Done item with open sub-items shows with the first started state.
    public func listStateId(_ item: Item) -> String? {
        guard isDoneWithOpenSubItems(item), let s = firstState(group: "started", else: .progress) else { return item.statusOptionId }
        return s.id
    }

    /// The parent is open and has sub-items, and all of them are finished.
    public func canCloseParent(_ item: Item) -> Bool {
        guard !isClosed(item.statusOptionId), openSubItems(of: item.id) == 0 else { return false }
        return progress(of: item.id).total > 0
    }

    /// The ids of the open sub-items at all levels, loaded or not. Parents come before their children.
    public func openDescendants(of id: String) -> [String] {
        var kids: [String: [(id: String, state: String?)]] = [:]
        var seen = Set<String>()
        for i in items where seen.insert(i.id).inserted { if let p = i.parentId { kids[p, default: []].append((i.id, i.statusOptionId)) } }
        for s in index ?? [] where seen.insert(s.id).inserted { if let p = s.parentId { kids[p, default: []].append((s.id, s.stateId)) } }
        var out: [String] = []
        var visited: Set<String> = [id]
        func walk(_ p: String) {
            for k in kids[p] ?? [] where visited.insert(k.id).inserted {
                if !isClosed(k.state) { out.append(k.id) }
                walk(k.id)
            }
        }
        walk(id)
        return out
    }

    /// The first state of a Plane group ("completed", "started"), else the first state of the category.
    public func firstState(group: String, else category: StatusCategory) -> StatusOption? {
        statusOptions.first { $0.group == group } ?? statusOptions.first { $0.category == category }
    }

    private func countOpenBelow() -> [String: Int] {
        var state: [String: String?] = [:]
        var kids: [String: [String]] = [:]
        func add(_ id: String, _ parent: String?, _ st: String?) {
            guard state[id] == nil else { return }
            state[id] = st
            if let parent { kids[parent, default: []].append(id) }
        }
        items.forEach { add($0.id, $0.parentId, $0.statusOptionId) }
        index?.forEach { add($0.id, $0.parentId, $0.stateId) }
        var out: [String: Int] = [:]
        var path: Set<String> = []
        func count(_ id: String) -> Int {
            if let n = out[id] { return n }
            guard path.insert(id).inserted else { return 0 }   // a cycle in bad data
            let n = (kids[id] ?? []).reduce(0) { $0 + count($1) + (isClosed(state[$1] ?? nil) ? 0 : 1) }
            path.remove(id)
            out[id] = n
            return n
        }
        kids.keys.forEach { _ = count($0) }
        return out.filter { $0.value > 0 }
    }

    public func counts(_ list: [Item]) -> [StatusCategory: Int] {
        var c: [StatusCategory: Int] = [:]
        for item in list {
            let cat = option(item.statusOptionId)?.category ?? .todo
            c[cat, default: 0] += 1
        }
        return c
    }

    public func option(_ id: String?) -> StatusOption? { statusOptions.first { $0.id == id } }
    public func statusName(_ id: String?) -> String? { option(id)?.name }

    // Items without a parent, and sub-items whose parent is not loaded.
    public var rootItems: [Item] {
        let ids = Set(items.map(\.id))
        return items.filter { $0.parentId.map { !ids.contains($0) } ?? true }
    }

    public func listed(subItems: Bool) -> [Item] { subItems ? items : rootItems }

    public func children(of id: String) -> [Item] { sorted(items.filter { $0.parentId == id }) }

    // Direct sub-items. The index counts also the sub-items that are not loaded.
    public func progress(of id: String) -> (done: Int, total: Int) {
        let kids = subStates(of: id)
        return (kids.filter { isClosed($0.state) && openSubItems(of: $0.id) == 0 }.count, kids.count)
    }

    /// Direct sub-items in progress or in review.
    public func started(of id: String) -> Int {
        subStates(of: id).filter { [.progress, .review].contains(option($0.state)?.category) }.count
    }

    private func subStates(of id: String) -> [(id: String, state: String?)] {
        index.map { $0.filter { $0.parentId == id }.map { ($0.id, $0.stateId) } }
            ?? items.filter { $0.parentId == id }.map { ($0.id, $0.statusOptionId) }
    }

    public var sortedItems: [Item] { sorted(items) }

    /// One item for each id, the one with the newest activity. On a tie the later copy wins. The first position stays.
    public static func unique(_ list: [Item]) -> [Item] {
        var at: [String: Int] = [:]
        var out: [Item] = []
        for i in list {
            if let n = at[i.id] {
                if i.activityAt >= out[n].activityAt { out[n] = i }
            } else {
                at[i.id] = out.count
                out.append(i)
            }
        }
        return out
    }

    /// The order in a status group: finished items by the last change, newest first. Other items as `sorted`.
    public func groupSorted(_ list: [Item]) -> [Item] {
        let done = list.filter(isFinished).sorted { $0.updatedAt > $1.updatedAt }
        return sorted(list.filter { !isFinished($0) }) + done
    }

    /// A finished item hides when it did not change for `afterDays` days. 0 never hides, -1 always hides.
    /// A Done item with open sub-items never hides.
    public func isHiddenDone(_ item: Item, afterDays days: Int, now: Date = Date()) -> Bool {
        guard days != 0, isFinished(item) else { return false }
        return days < 0 || now.timeIntervalSince(item.updatedAt) > Double(days) * 86400
    }

    // Status rank, then priority (Urgent first, none last), then title A to Z.
    public func sorted(_ list: [Item]) -> [Item] {
        func rank(_ i: Item) -> Int { option(i.statusOptionId)?.rank ?? StatusCategory.todo.rank * 2 }
        func priority(_ i: Item) -> Int {
            StatusOption.priorities.firstIndex { $0.name == i.fields["Priority"] } ?? StatusOption.priorities.count
        }
        return list.sorted { a, b in
            let (ra, rb) = (rank(a), rank(b))
            if ra != rb { return ra < rb }
            let (pa, pb) = (priority(a), priority(b))
            if pa != pb { return pa < pb }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }
}

public enum ItemChange: Codable, Hashable, Sendable {
    case added, removed, closed, reopened, mention
    case status(from: String?, to: String?)
    case field(name: String, from: String?, to: String?)
    case assigned(String), unassigned(String)
    case comments(new: Int, last: Comment)
    /// One line for the items that changed during a long break.
    case away(items: Int)

    public var text: String {
        switch self {
        case .added: return "Added"
        case .removed: return "Removed"
        case .closed: return "Closed"
        case .reopened: return "Reopened"
        case .mention: return "Mentioned you"
        case .status(let from, let to):
            if let to, from == to { return "Status: \(to) (set again)" }
            return "Status: \(from ?? "none") → \(to ?? "none")"
        case .field(let name, let from, let to): return "\(name): \(from ?? "none") → \(to ?? "none")"
        case .assigned(let u): return "Assigned \(u)"
        case .unassigned(let u): return "Unassigned \(u)"
        case .comments(let n, let last):
            let who = last.author ?? "someone"
            return n == 1 ? "New comment by \(who)" : "\(n) new comments"
        case .away(let n): return n == 1 ? "1 item changed while you were away" : "\(n) items changed while you were away"
        }
    }

    // Comment author, when the change itself names one. Used to skip the user's own comments.
    public var commentAuthor: String? {
        if case .comments(_, let last) = self { return last.author }
        return nil
    }
}

/// The changes of one item in one notification window, folded to the net change.
public struct ItemNet: Hashable, Sendable {
    public struct Step: Hashable, Sendable {
        public let change: ItemChange
        public let at: Date

        public init(change: ItemChange, at: Date) {
            self.change = change
            self.at = at
        }
    }

    /// The net close or reopen. `closedAgain`: reopened, then closed. `reopenedAgain`: closed, then reopened.
    public enum Move: Hashable, Sendable { case none, closed, reopened, closedAgain, reopenedAgain }

    public private(set) var steps: [Step]

    public init(_ steps: [Step] = []) { self.steps = steps }

    public mutating func add(_ changes: [ItemChange], at: Date) {
        steps += changes.map { Step(change: $0, at: at) }
    }

    /// The first `from` and the last `to`. Nil when no status step is in the window.
    public var status: (from: String?, to: String?, steps: Int)? {
        let all = steps.compactMap { s -> (String?, String?)? in
            if case .status(let from, let to) = s.change { return (from, to) }
            return nil
        }
        guard let first = all.first, let last = all.last else { return nil }
        return (first.0, last.1, all.count)
    }

    public var move: Move {
        let closes = steps.compactMap { s -> Bool? in
            switch s.change {
            case .closed: return true
            case .reopened: return false
            default: return nil
            }
        }
        guard let first = closes.first, let last = closes.last else { return .none }
        switch (first, last) {
        case (true, true): return .closed
        case (false, false): return .reopened
        case (false, true): return .closedAgain
        case (true, false): return .reopenedAgain
        }
    }

    public var closedAt: Date? { steps.last { $0.change == .closed }?.at }
    public var reopenedAt: Date? { steps.last { $0.change == .reopened }?.at }
    public var mention: Bool { steps.contains { $0.change == .mention } }
    public var added: Bool { steps.contains { $0.change == .added } }
    public var removed: Bool { steps.contains { $0.change == .removed } }

    /// The sum of the new comments, and the newest comment.
    public var comments: (count: Int, last: Comment)? {
        var out: (count: Int, last: Comment)?
        for s in steps {
            guard case .comments(let n, let c) = s.change else { continue }
            let newest = out.map { $0.last.createdAt > c.createdAt ? $0.last : c } ?? c
            out = ((out?.count ?? 0) + n, newest)
        }
        return out
    }

    /// An add and a remove of the same name cancel.
    public var assigned: [String] { assignees.added }
    public var unassigned: [String] { assignees.removed }

    private var assignees: (added: [String], removed: [String]) {
        var added: [String] = [], removed: [String] = []
        for s in steps {
            switch s.change {
            case .assigned(let u):
                if let i = removed.firstIndex(of: u) { removed.remove(at: i) } else if !added.contains(u) { added.append(u) }
            case .unassigned(let u):
                if let i = added.firstIndex(of: u) { added.remove(at: i) } else if !removed.contains(u) { removed.append(u) }
            default: break
            }
        }
        return (added, removed)
    }

    /// One entry for each field, in first change order: the first `from` and the last `to`. A field that is back at its value goes.
    public var fields: [(name: String, from: String?, to: String?)] {
        var out: [(name: String, from: String?, to: String?)] = []
        for s in steps {
            guard case .field(let name, let from, let to) = s.change else { continue }
            if let i = out.firstIndex(where: { $0.name == name }) { out[i].to = to } else { out.append((name, from, to)) }
        }
        return out.filter { $0.from != $0.to }
    }

    /// Nothing to show: all the changes cancel.
    public var isEmpty: Bool {
        status == nil && move == .none && !mention && comments == nil && !added && !removed
            && assigned.isEmpty && unassigned.isEmpty && fields.isEmpty
    }

    /// Something changed, but the item is as it was at the start of the window.
    public var noNetChange: Bool {
        guard !isEmpty, [.none, .closedAgain, .reopenedAgain].contains(move) else { return false }
        return (status.map { $0.from == $0.to } ?? true) && !mention && comments == nil && !added && !removed
            && assigned.isEmpty && unassigned.isEmpty && fields.isEmpty
    }
}

public struct ActivityEntry: Codable, Hashable, Sendable {
    public let id: String
    public var projectKey: String
    public var itemId: String
    public let change: ItemChange
    public let actor: String?
    public let text: String
    public let url: String
    public let at: Date
    public var unread: Bool
    // Kept at write time, so a removed item keeps its name.
    public var itemKey: String?
    public var title: String?

    public init(id: String, projectKey: String, itemId: String, change: ItemChange, actor: String?,
                text: String, url: String, at: Date, unread: Bool, itemKey: String? = nil, title: String? = nil) {
        self.itemKey = itemKey
        self.title = title
        self.id = id
        self.projectKey = projectKey
        self.itemId = itemId
        self.change = change
        self.actor = actor
        self.text = text
        self.url = url
        self.at = at
        self.unread = unread
    }

    public static func make(projectKey: String, itemId: String, change: ItemChange, actor: String?, url: String, at: Date,
                            itemKey: String? = nil, title: String? = nil) -> ActivityEntry {
        let id = "\(projectKey)|\(itemId)|\(change.text)|\(Int(at.timeIntervalSince1970))"
        return ActivityEntry(id: id, projectKey: projectKey, itemId: itemId, change: change,
                             actor: actor, text: change.text, url: url, at: at, unread: true, itemKey: itemKey, title: title)
    }

    /// The item key from a tracker link such as `…/browse/SLING-7/` or `bigtimer://issue/ACME-7`, for entries saved without a key.
    public static func key(inURL url: String) -> String? {
        guard let r = url.range(of: "(?:/browse/|bigtimer://issue/)[A-Za-z][A-Za-z0-9]*-[0-9]+", options: .regularExpression) else { return nil }
        let hit = url[r]
        return String(hit[hit.index(after: hit.lastIndex { $0 == "/" }!)...]).uppercased()
    }
}

// Choices for the label and assignee menus of an item.
public struct ItemOptions: Codable, Sendable {
    public let labels: [StatusOption]
    public let members: [StatusOption]

    public init(labels: [StatusOption], members: [StatusOption]) {
        self.labels = labels
        self.members = members
    }
}

/// The state of an intake item in the tracker. Open set, like `RelationKind`.
public struct IntakeStatus: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let pending: IntakeStatus = "pending"
    public static let snoozed: IntakeStatus = "snoozed"
    public static let accepted: IntakeStatus = "accepted"
    public static let declined: IntakeStatus = "declined"
    public static let duplicate: IntakeStatus = "duplicate"
}

// An item in the intake (triage) queue of a project. `status` and `snoozedUntil` are nil on a pending item that a plain read gives.
public struct IntakeItem: Codable, Hashable, Sendable {
    public let id: String
    public let workItemId: String
    public let name: String
    public let priority: String?
    public let createdAt: Date
    public let author: String?
    public let source: String?
    public let status: IntakeStatus?
    public let snoozedUntil: Date?

    public init(id: String, workItemId: String, name: String, priority: String?, createdAt: Date, author: String?, source: String?,
                status: IntakeStatus? = nil, snoozedUntil: Date? = nil) {
        self.id = id
        self.workItemId = workItemId
        self.name = name
        self.priority = priority
        self.createdAt = createdAt
        self.author = author
        self.source = source
        self.status = status
        self.snoozedUntil = snoozedUntil
    }
}

// What the user can do with a pending intake item. `update` writes the checked properties of a review and keeps the item in the intake.
// `pending` puts a triaged item back in the intake (Undo of Groom).
public enum IntakeAction: Hashable, Sendable {
    case accept, decline, snooze(until: Date), duplicate(of: String), delete, pending
    case update(IntakeEdit)
}

/// The new description, properties and relations of an intake item. An empty edit writes nothing.
public struct IntakeEdit: Hashable, Sendable {
    public var patch: ItemPatch
    public var relations: [ItemRelation]

    public init(patch: ItemPatch = ItemPatch(), relations: [ItemRelation] = []) {
        self.patch = patch
        self.relations = relations
    }

    public var isEmpty: Bool { patch == ItemPatch() && relations.isEmpty }
}

public struct IntakeDetail: Codable, Sendable {
    public let sequence: Int?
    public let body: String        // Markdown
    public let labels: [String]

    public init(sequence: Int?, body: String, labels: [String]) {
        self.sequence = sequence
        self.body = body
        self.labels = labels
    }
}

/// A typed write to an item. Nil fields stay as they are.
public struct ItemPatch: Hashable, Sendable, Codable {
    public var title: String?
    public var status: String?        // status option id
    public var priority: String?      // priority option id
    public var assignees: [String]?   // person ids
    public var labels: [String]?      // label ids
    public var parent: String?        // item id. An empty string removes the parent.
    public var bodyMarkdown: String?
    /// "YYYY-MM-DD". An empty string removes the date.
    public var startDate: String?
    public var dueDate: String?
    /// The label of the tracker. An empty string removes it.
    public var estimate: String?

    public init(title: String? = nil, status: String? = nil, priority: String? = nil, assignees: [String]? = nil,
                labels: [String]? = nil, parent: String? = nil, bodyMarkdown: String? = nil,
                startDate: String? = nil, dueDate: String? = nil, estimate: String? = nil) {
        self.title = title
        self.status = status
        self.priority = priority
        self.assignees = assignees
        self.labels = labels
        self.parent = parent
        self.bodyMarkdown = bodyMarkdown
        self.startDate = startDate
        self.dueDate = dueDate
        self.estimate = estimate
    }

    public var isEmpty: Bool { self == ItemPatch() }
}

/// A new item.
/// Open set, seen from the item that holds the relation: A blocks B is B blockedBy A.
public struct RelationKind: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let blockedBy: RelationKind = "blockedBy"
    public static let blocks: RelationKind = "blocks"
    public static let relatesTo: RelationKind = "relatesTo"
    /// A duplicate B: A tells the same problem as B, and B stays.
    public static let duplicate: RelationKind = "duplicate"

    /// The same relation, seen from the other item.
    public var inverse: RelationKind {
        switch self {
        case .blockedBy: return .blocks
        case .blocks: return .blockedBy
        default: return self
        }
    }
}

public struct ItemRelation: Hashable, Sendable, Codable {
    public var kind: RelationKind
    public var item: ItemRef             // the other item

    public init(kind: RelationKind, item: ItemRef) {
        self.kind = kind
        self.item = item
    }
}

/// A write to the relations of one item. The adapter adds before it removes.
public struct RelationPatch: Hashable, Sendable, Codable {
    public var add: [ItemRelation]
    public var remove: [ItemRelation]

    public init(add: [ItemRelation] = [], remove: [ItemRelation] = []) {
        self.add = add
        self.remove = remove
    }

    public var isEmpty: Bool { add.isEmpty && remove.isEmpty }
}

extension RelationPatch {
    /// Nil when every added item is in the account of `item`. Else a refusal for the user.
    public func refusal(for item: ItemRef) -> String? {
        let a = item.project.account
        guard let other = add.first(where: { $0.item.project.account != a }) else { return nil }
        let b = other.item.project.account
        return "Relations work only inside one tracker workspace. \(item.key) is in \(a.provider.rawValue):\(a.id), \(other.item.key) is in \(b.provider.rawValue):\(b.id)."
    }
}

public struct ItemDraft: Hashable, Sendable {
    public var title: String
    public var bodyMarkdown: String?
    public var status: String?
    public var priority: String?
    public var labels: [String]
    public var parent: String?
    /// "YYYY-MM-DD"
    public var startDate: String?
    public var dueDate: String?
    public var estimate: String?

    public init(title: String, bodyMarkdown: String? = nil, status: String? = nil, priority: String? = nil,
                labels: [String] = [], parent: String? = nil, startDate: String? = nil, dueDate: String? = nil, estimate: String? = nil) {
        self.title = title
        self.bodyMarkdown = bodyMarkdown
        self.status = status
        self.priority = priority
        self.labels = labels
        self.parent = parent
        self.startDate = startDate
        self.dueDate = dueDate
        self.estimate = estimate
    }
}

// ─── Tracker protocols ───────────────────────────────────────────────────────

/// One item with the data that the list does not carry.
public struct ItemDetail: Hashable, Sendable {
    public var item: Item
    public var comments: [Comment]   // oldest first
    public var links: [URL]

    public init(item: Item, comments: [Comment], links: [URL] = []) {
        self.item = item
        self.comments = comments
        self.links = links
    }
}

/// Finds item keys such as OVERSIRE-12 in text and branch names.
public struct KeyFormat: Hashable, Sendable {
    public static let projectDash = KeyFormat(pattern: "\\b([A-Za-z][A-Za-z0-9]*-[0-9]+)\\b")

    public let pattern: String   // capture group 1 is the key
    private let regex: NSRegularExpression?

    public init(pattern: String) {
        self.pattern = pattern
        regex = try? NSRegularExpression(pattern: pattern)
    }

    public static func == (a: KeyFormat, b: KeyFormat) -> Bool { a.pattern == b.pattern }
    public func hash(into hasher: inout Hasher) { hasher.combine(pattern) }

    /// Keys in text order, uppercased, without repeats. A non-empty known set keeps only keys of those project keys.
    public func keys(in text: String, known: Set<String> = []) -> [String] {
        guard let re = regex else { return [] }
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range(at: m.numberOfRanges > 1 ? 1 : 0), in: text) else { continue }
            let key = text[r].uppercased()
            guard !out.contains(key), known.isEmpty || known.contains(Self.project(of: key)) else { continue }
            out.append(key)
        }
        return out
    }

    /// The first key in a branch name: "FRITZ-28/desktop-app", "feature/oversire-12-fix".
    public func key(inBranch b: String, known: Set<String> = []) -> String? {
        keys(in: b.replacingOccurrences(of: "_", with: "/"), known: known).first
    }

    static func project(of key: String) -> String {
        String(key[..<(key.lastIndex(of: "-") ?? key.endIndex)])
    }
}

public protocol Tracker: Provider {
    var keyFormat: KeyFormat { get }
    func projects() async throws -> [ProjectSummary]
    func statuses(_ p: ProjectRef) async throws -> [StatusOption]
    /// The items with the newest activity first, up to limit. A since date stops at older activity.
    /// An adapter that knows the state groups also gives each open item, over the limit.
    func items(_ p: ProjectRef, since: Date?, limit: Int) async throws -> [Item]
    func detail(_ i: ItemRef) async throws -> ItemDetail
    func comments(_ i: ItemRef) async throws -> [Comment]
    func create(_ d: ItemDraft, in p: ProjectRef) async throws -> ItemRef
    func update(_ i: ItemRef, _ patch: ItemPatch) async throws
    func comment(_ i: ItemRef, markdown: String) async throws
}

public protocol IntakeTriaging: Tracker {
    func intake(_ p: ProjectRef) async throws -> [IntakeItem]
    func intakeDetail(_ i: IntakeItem, in p: ProjectRef) async throws -> IntakeDetail
    func triage(_ i: IntakeItem, in p: ProjectRef, _ a: IntakeAction) async throws
}

/// Makes items in the intake of a project.
public protocol IntakeCreating: IntakeTriaging {
    /// The item ref has the work item key. The intake item is for triage, for example a delete.
    func createIntake(_ d: ItemDraft, in p: ProjectRef) async throws -> (item: ItemRef, intake: IntakeItem)
}

public struct AttachmentUpload: Hashable, Sendable {
    public var name: String        // "snap-1.png"
    public var mimeType: String    // "image/png"
    public var data: Data

    public init(name: String, mimeType: String, data: Data) {
        self.name = name
        self.mimeType = mimeType
        self.data = data
    }
}

public protocol AttachmentUploading: Tracker {
    /// Uploads the file and links it to the item. Returns the attachment id.
    func attach(_ f: AttachmentUpload, to i: ItemRef) async throws -> String
}

/// A file that is uploaded to an item.
public struct ItemAttachment: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var size: Int           // bytes
    public var mimeType: String
    public var createdAt: Date

    public init(id: String, name: String, size: Int, mimeType: String, createdAt: Date) {
        self.id = id
        self.name = name
        self.size = size
        self.mimeType = mimeType
        self.createdAt = createdAt
    }

    public var isImage: Bool { mimeType.hasPrefix("image/") }
}

public protocol AttachmentReading: Tracker {
    /// The uploaded files of the item, oldest first.
    func attachments(of i: ItemRef) async throws -> [ItemAttachment]
    /// A signed download link. It expires.
    func attachmentURL(_ a: ItemAttachment, of i: ItemRef) async throws -> URL
}

public protocol TimelineReading: Tracker {
    func timeline(_ i: ItemRef) async throws -> [ActivityEntry]
}

public protocol LabelManaging: Tracker {
    func labels(_ p: ProjectRef) async throws -> [StatusOption]
    /// Returns the id of the new label.
    func createLabel(_ name: String, color: String, in p: ProjectRef) async throws -> String
}

public protocol LinkManaging: Tracker {
    func links(_ i: ItemRef) async throws -> [URL]
    func addLink(_ i: ItemRef, url: URL, title: String) async throws
}

/// The tracker keeps the relations between items. OverSire keeps no second graph.
public protocol RelationManaging: Tracker {
    func relations(of item: ItemRef) async throws -> [ItemRelation]
    func apply(_ patch: RelationPatch, to item: ItemRef) async throws
}

/// A fast list of all items for trees and key links.
public protocol ItemIndexing: Tracker {
    func index(_ p: ProjectRef) async throws -> [ItemStub]
}

/// Finds items by text. The vendor decides which fields match.
public protocol ItemSearching: Tracker {
    /// Best match first, up to limit. Nil projects searches all projects of the account. An empty query gives no items.
    func search(_ query: String, in projects: [ProjectRef]?, limit: Int) async throws -> [Item]
}

/// Finds one item of the workspace by its key, in any project.
public protocol ItemKeyResolving: Tracker {
    func ref(forKey key: String) async throws -> ItemRef?
}

public protocol AssetResolving: Tracker {
    /// A signed download link for an uploaded file.
    func assetURL(_ id: String) async throws -> URL
}

extension Item {
    public func ref(in project: ProjectRef) -> ItemRef? {
        URL(string: url).map { ItemRef(project: project, id: id, key: key, url: $0) }
    }
}
