import Foundation

/// Calendar days from today. 0 is today.
public typealias PlanDay = Int

public enum PlanState: String, Sendable, Equatable, CaseIterable {
    case done, working, input, waits, nospec, ready

    public var glyph: String {
        switch self {
        case .done: return "✓"
        case .working: return "●"
        case .input: return "▲"
        case .waits: return "⏸"
        case .nospec: return "◌"
        case .ready: return "○"
        }
    }

    /// The order of the steps that start on the same day.
    public var rank: Int {
        switch self {
        case .input: return 0
        case .working: return 1
        case .ready, .waits: return 2
        case .nospec: return 3
        case .done: return 4
        }
    }
}

/// The live state that the tracker does not hold. Keys are item keys.
public struct PlanSignals: Sendable {
    /// Key → who works on it, for example "Claude on mba".
    public var working: [String: String]
    /// Key → the question text.
    public var input: [String: String]
    /// Keys with an open run of the Plan runbook.
    public var planning: Set<String>

    public init(working: [String: String] = [:], input: [String: String] = [:], planning: Set<String> = []) {
        self.working = working
        self.input = input
        self.planning = planning
    }
}

/// The items that a plan graph holds.
public enum PlanScope: String, Sendable {
    /// The items of the open epics.
    case openEpics
    /// The leaf items of the open epics, and the leaves with no epic that are not in Backlog or Triage.
    /// A sub-item takes the epic of its nearest ancestor with one. A parent with open sub-items is not a node:
    /// each of its links applies to its open leaves.
    case project
    /// The open leaves at any depth under the item `root`, in any open state (Backlog too) and in any epic.
    /// As `project`, a parent with open leaves under it is not a node: each of its links applies to its open leaves.
    case under
}

public struct PlanNode: Equatable, Sendable {
    public let key: String
    /// The epic of the item: its own, else the epic of its nearest ancestor with one.
    public let epic: EpicID?
    /// The key of the open parent of the item.
    public let parent: String?
    public let title: String
    public let state: PlanState
    public let started: Bool
    /// The "Start" field, only when the item is started.
    public let startDay: PlanDay?
    /// The "Due" field.
    public let dueDay: PlanDay?
    public let days: Int
    /// Open blockers that are nodes, in relation order.
    public let blockers: [String]
    /// Open blockers that are not nodes: other projects, or epics that are not open.
    public let external: [String]
    /// The keys of `external` with no known state: a project that OverSire does not watch.
    public let unknown: [String]
    /// Open keys that are not nodes and wait on this item.
    public let outsideDependents: [String]

    public init(key: String, epic: EpicID?, title: String, state: PlanState, started: Bool, startDay: PlanDay?, dueDay: PlanDay?,
                days: Int, blockers: [String], external: [String], unknown: [String] = [], parent: String? = nil,
                outsideDependents: [String] = []) {
        self.key = key
        self.epic = epic
        self.parent = parent
        self.title = title
        self.state = state
        self.started = started
        self.startDay = startDay
        self.dueDay = dueDay
        self.days = days
        self.blockers = blockers
        self.external = external
        self.unknown = unknown
        self.outsideDependents = outsideDependents
    }

    public var isOpen: Bool { state != .done }
    public var hasOpenBlocker: Bool { !blockers.isEmpty || !external.isEmpty }
}

/// A blocker edge: `to` waits for `from`.
public struct PlanEdge: Equatable, Hashable, Sendable {
    public let from: String
    public let to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

/// The items of a scope and their open blocker edges. Keys are upper case.
public struct PlanGraph: Equatable, Sendable {
    public static let defaultDays = 2

    public let nodes: [String: PlanNode]
    /// Topological order. Ties go by key.
    public let order: [String]
    /// The edges that closed a cycle in the tracker data.
    public let dropped: [PlanEdge]
    /// The open epics (planned, active or paused), in the given order.
    public let epics: [Epic]
    /// The open edges with no transitive edge, in graph order. An edge a→c is left out when a path a→b→…→c exists.
    public let reducedEdges: [PlanEdge]
    /// The nodes with no epic, in graph order.
    public let loose: [String]
    private let depths: [String: Int]
    private let blockersMap: [String: [String]]
    private let dependentsMap: [String: [String]]

    /// `scope` picks the nodes. `root` is the key of the parent item of `.under`: with no root, that graph is empty.
    /// `outside` tells if a key that no snapshot of this app holds is done.
    public static func build(_ snap: ProjectSnapshot, epics: [Epic], relations: [String: [ItemRelation]], signals: PlanSignals,
                             today: Date, calendar: Calendar = .current, defaultDays: Int = PlanGraph.defaultDays,
                             outside: (String) -> Bool? = { _ in nil }, scope: PlanScope = .openEpics, root: String? = nil) -> PlanGraph {
        let open = epics.filter { !$0.state.isClosed }
        let finished = finishedKeys(snap)
        let sel = PlanSelection.select(scope, snap: snap, open: Set(open.map(\.id)), finished: finished, root: root)
        let items = sel.items
        let keys = items.keys.sorted(by: keyOrder)

        let working = Dictionary(signals.working.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        let input = Dictionary(signals.input.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { a, _ in a })

        // blockedBy of the item first, then the blocks relations of the other items.
        var raw: [String: [String]] = [:]
        let sortedRelations = relations.sorted { keyOrder($0.key.uppercased(), $1.key.uppercased()) }
        for (k, rels) in sortedRelations {
            for r in rels where r.kind == .blockedBy { raw[k.uppercased(), default: []].append(r.item.key.uppercased()) }
        }
        for (k, rels) in sortedRelations {
            for r in rels where r.kind == .blocks { raw[r.item.key.uppercased(), default: []].append(k.uppercased()) }
        }
        // A parent that folds into its leaves takes the place of the leaves in each of its links.
        func unfolded(_ list: [String]) -> [String] { list.flatMap { sel.leaves[$0] ?? [$0] } }
        func blockersOf(_ k: String) -> [String] {
            unfolded(raw[k] ?? []) + (sel.folded[k] ?? []).flatMap { unfolded(raw[$0] ?? []) }
        }

        var blockers: [String: [String]] = [:]
        var external: [String: [String]] = [:]
        var unknown: [String: [String]] = [:]
        var dropped: [PlanEdge] = []
        func reaches(_ a: String, _ b: String) -> Bool {
            var seen: Set<String> = []
            var stack = [a]
            while let n = stack.popLast() {
                if n == b { return true }
                guard seen.insert(n).inserted else { continue }
                stack += blockers[n] ?? []
            }
            return false
        }
        for k in keys where !finished[k, default: false] {
            var seen: Set<String> = []
            for b in blockersOf(k) where seen.insert(b).inserted {
                if items[b] != nil {
                    guard !finished[b, default: false] else { continue }
                    if b == k || reaches(b, k) {
                        dropped.append(PlanEdge(from: b, to: k))
                    } else {
                        blockers[k, default: []].append(b)
                    }
                } else if let done = finished[b] {
                    if !done { external[k, default: []].append(b) }
                } else {
                    switch outside(b) {
                    case true?: break
                    case false?: external[k, default: []].append(b)
                    case nil:
                        external[k, default: []].append(b)
                        unknown[k, default: []].append(b)
                    }
                }
            }
        }
        // The keys that are not nodes and wait on a node.
        var outsideDependents: [String: [String]] = [:]
        for (rk, rels) in sortedRelations {
            let k = rk.uppercased()
            guard items[k] != nil, finished[k, default: false] == false else { continue }
            var seen: Set<String> = []
            for r in rels where r.kind == .blocks {
                let t = r.item.key.uppercased()
                guard items[t] == nil, seen.insert(t).inserted, !(finished[t] ?? (outside(t) ?? false)) else { continue }
                outsideDependents[k, default: []].append(t)
            }
        }

        let day0 = calendar.startOfDay(for: today)
        func dayOf(_ text: String?) -> PlanDay? { parse(text, calendar: calendar).map { day($0, from: day0, calendar: calendar) } }
        var nodes: [String: PlanNode] = [:]
        for k in keys {
            let i = items[k]!
            let b = blockers[k] ?? [], x = external[k] ?? []
            let state: PlanState
            if finished[k, default: false] { state = .done }
            else if working[k] != nil { state = .working }
            else if input[k] != nil { state = .input }
            else if !b.isEmpty || !x.isEmpty { state = .waits }
            else if snap.unplanned(i) != nil { state = .nospec }
            else { state = .ready }
            let started = state != .done
                && (state == .working || state == .input || [.progress, .review].contains(snap.option(i.statusOptionId)?.category))
            nodes[k] = PlanNode(key: k, epic: sel.epic[k], title: i.title, state: state, started: started,
                                startDay: started ? dayOf(i.fields["Start"]) : nil, dueDay: dayOf(i.fields["Due"]),
                                days: duration(i, calendar: calendar, defaultDays: defaultDays), blockers: b, external: x,
                                unknown: unknown[k] ?? [], parent: sel.parent[k], outsideDependents: outsideDependents[k] ?? [])
        }
        return PlanGraph(nodes: nodes, epics: open, dropped: dropped)
    }

    /// The keys whose relations a plan graph reads: the open nodes and the parents that fold into their leaves,
    /// in epic order, then the keys with no epic. With a `root`, the keys under it, in key order.
    public static func scopeKeys(_ snap: ProjectSnapshot, epics: [Epic], root: String? = nil) -> [String] {
        let open = epics.filter { !$0.state.isClosed }
        let finished = finishedKeys(snap)
        let sel = PlanSelection.select(root == nil ? .project : .under, snap: snap, open: Set(open.map(\.id)), finished: finished, root: root)
        let keys = Set(sel.leaves.keys).union(sel.items.keys.filter { finished[$0] != true })
        if root != nil { return keys.sorted(by: keyOrder) }
        let byEpic = Dictionary(grouping: keys, by: { sel.epic[$0] })
        return open.flatMap { byEpic[$0.id, default: []].sorted(by: keyOrder) } + byEpic[nil, default: []].sorted(by: keyOrder)
    }

    /// Key → closed, with no open sub-item. Also for the items that only the index holds.
    private static func finishedKeys(_ snap: ProjectSnapshot) -> [String: Bool] {
        var finished: [String: Bool] = [:]
        for s in snap.index ?? [] { if let k = s.key { finished[k.uppercased()] = snap.isClosed(s.stateId) } }
        for i in snap.items { finished[i.key.uppercased()] = snap.isFinished(i) }
        return finished
    }

    init(nodes: [String: PlanNode], epics: [Epic], dropped: [PlanEdge] = []) {
        self.nodes = nodes
        self.epics = epics
        self.dropped = dropped
        var deps: [String: [String]] = [:]
        var indegree: [String: Int] = [:]
        var blockersMap: [String: [String]] = [:]
        for k in nodes.keys.sorted(by: Self.keyOrder) {
            indegree[k] = nodes[k]!.blockers.count
            blockersMap[k] = nodes[k]!.blockers
            for b in nodes[k]!.blockers { deps[b, default: []].append(k) }
        }
        var ready = indegree.filter { $0.value == 0 }.map(\.key).sorted(by: Self.keyOrder)
        var order: [String] = []
        var depths: [String: Int] = [:]
        while !ready.isEmpty {
            let k = ready.removeFirst()
            order.append(k)
            depths[k] = 1 + (nodes[k]!.blockers.compactMap { depths[$0] }.max() ?? 0)
            for d in deps[k] ?? [] {
                indegree[d]! -= 1
                if indegree[d] == 0 {
                    ready.insert(d, at: ready.firstIndex { Self.keyOrder(d, $0) } ?? ready.endIndex)
                }
            }
        }
        self.order = order
        self.depths = depths
        self.blockersMap = blockersMap
        self.dependentsMap = deps
        // An edge a→c has a transitive edge when a dependent of a, other than c, reaches c.
        reducedEdges = order.flatMap { k in
            (blockersMap[k] ?? []).filter { a in !(deps[a] ?? []).contains { $0 != k && Self.reachable($0, deps).contains(k) } }
                .map { PlanEdge(from: $0, to: k) }
        }
        loose = order.filter { nodes[$0]?.epic == nil }
    }

    /// The nodes that `from` reaches over `next`, without `from` itself.
    private static func reachable(_ from: String, _ next: [String: [String]]) -> Set<String> {
        var seen: Set<String> = []
        var stack = next[from] ?? []
        while let n = stack.popLast() {
            guard seen.insert(n).inserted else { continue }
            stack += next[n] ?? []
        }
        return seen
    }

    /// `max(1, days(Start…Due) + 1)` when the item has both dates, else the days of its Estimate, else `defaultDays`.
    public static func duration(_ item: Item, calendar: Calendar, defaultDays: Int) -> Int {
        if let s = parse(item.fields["Start"], calendar: calendar), let e = parse(item.fields["Due"], calendar: calendar) {
            return max(1, day(e, from: s, calendar: calendar) + 1)
        }
        return estimateDays(item.estimate) ?? defaultDays
    }

    /// The days of an Estimate label: a whole number from 1 to 60, or S = 1, M = 2, L = 4, XL = 8. No case. Nil for the rest.
    public static func estimateDays(_ text: String?) -> Int? {
        guard let t = text?.trimmingCharacters(in: .whitespaces).uppercased(), !t.isEmpty else { return nil }
        if let n = Int(t) { return (1...60).contains(n) ? n : nil }
        switch t {
        case "S": return 1
        case "M": return 2
        case "L": return 4
        case "XL": return 8
        default: return nil
        }
    }

    /// The calendar days from the day of `today` to the day of `date`.
    public static func day(_ date: Date, from today: Date, calendar: Calendar) -> PlanDay {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: date)).day ?? 0
    }

    /// A "YYYY-MM-DD" field, at the start of that day in the calendar.
    static func parse(_ text: String?, calendar: Calendar) -> Date? {
        guard let text else { return nil }
        let n = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard n.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: n[0], month: n[1], day: n[2]))
    }

    /// The prefix A to Z, then the number: ENG-9 comes before ENG-10.
    public static func keyOrder(_ a: String, _ b: String) -> Bool {
        func split(_ k: String) -> (String, Int?) {
            guard let dash = k.lastIndex(of: "-") else { return (k, nil) }
            return (String(k[..<dash]), Int(k[k.index(after: dash)...]))
        }
        let (pa, na) = split(a), (pb, nb) = split(b)
        if pa != pb { return pa < pb }
        if let na, let nb, na != nb { return na < nb }
        return a < b
    }

    /// The open nodes that `key` blocks, in key order.
    public func dependents(of key: String) -> [String] { dependentsMap[key.uppercased()] ?? [] }

    /// All open nodes that wait on `key`, also through other nodes.
    public func downstream(of key: String) -> Set<String> { Self.reachable(key.uppercased(), dependentsMap) }

    /// All open nodes that `key` waits on, also through other nodes.
    public func upstream(of key: String) -> Set<String> { Self.reachable(key.uppercased(), blockersMap) }

    /// The key, all open nodes that it waits on and all open nodes that wait on it, also through other nodes, in graph
    /// order. A key that is not a node gives an empty list.
    public func chain(of key: String) -> [String] {
        let k = key.uppercased()
        guard nodes[k] != nil else { return [] }
        let linked = upstream(of: k).union(downstream(of: k))
        return order.filter { $0 == k || linked.contains($0) }
    }

    /// 1 for a node with no open blocker, else 1 + the largest depth of its blockers.
    public func depth(_ key: String) -> Int { depths[key.uppercased()] ?? 1 }

    /// The Map column: 0 for done, else the depth, at most 4.
    public func column(_ key: String) -> Int {
        nodes[key.uppercased()]?.state == .done ? 0 : min(depth(key), 4)
    }

    /// The nodes of the epic, in graph order.
    public func members(of epic: EpicID) -> [String] { order.filter { nodes[$0]?.epic == epic } }

    /// All open edges, in graph order.
    public var edges: [PlanEdge] {
        order.flatMap { k in (nodes[k]?.blockers ?? []).map { PlanEdge(from: $0, to: k) } }
    }
}

/// The items of a plan scope. Keys are upper case.
struct PlanSelection {
    /// The nodes: key → item.
    var items: [String: Item] = [:]
    /// Node key → its epic: its own, else the epic of its nearest ancestor with one.
    var epic: [String: EpicID] = [:]
    /// Node key → the key of its open parent.
    var parent: [String: String] = [:]
    /// The key of a parent that folds into its leaves → those open leaf nodes, in key order.
    var leaves: [String: [String]] = [:]
    /// Node key → the parents that fold above it, nearest first.
    var folded: [String: [String]] = [:]

    /// `open`: the ids of the open epics. `finished`: key → closed, with no open sub-item. `root`: the key of the parent item
    /// of `.under`. A `.under` scope with no root is empty.
    static func select(_ scope: PlanScope, snap: ProjectSnapshot, open: Set<EpicID>, finished: [String: Bool], root: String?) -> PlanSelection {
        var sel = PlanSelection()
        switch scope {
        case .openEpics:
            for i in snap.items where i.epicId.map(open.contains) ?? false {
                let k = i.key.uppercased()
                sel.items[k] = i
                sel.epic[k] = i.epicId
            }
        case .project:
            sel = project(snap, open: open, finished: finished, root: nil)
        case .under:
            if let root { sel = project(snap, open: open, finished: finished, root: root) }
        }
        return sel
    }

    private enum Place { case node, folds }

    /// A leaf is a node when it is in an open epic, or when it has no epic, is open and is not in Backlog or Triage.
    /// A parent with open leaf nodes under it folds into them. A parent with no open leaf node under it stays a node,
    /// because the index holds sub-items that the snapshot does not load.
    /// With a `root` (`.under`), only the items under the root count: each open leaf is a node, also in Backlog and in a closed epic.
    private static func project(_ snap: ProjectSnapshot, open: Set<EpicID>, finished: [String: Bool], root: String?) -> PlanSelection {
        var sel = PlanSelection()
        var kids: [String: [Item]] = [:]
        for i in snap.items { if let p = i.parentId { kids[p, default: []].append(i) } }
        let byId = Dictionary(snap.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let isDone = { (i: Item) in finished[i.key.uppercased()] ?? false }
        // The root and the items under it, at any depth.
        var below: Set<String> = []
        if let root {
            var stack = snap.items.filter { $0.key.uppercased() == root.uppercased() }.map(\.id)
            while let id = stack.popLast() {
                guard below.insert(id).inserted else { continue }
                stack += kids[id]?.map(\.id) ?? []
            }
        }

        var place: [String: Place] = [:]
        var epic: [String: EpicID] = [:]
        for i in snap.items {
            if root != nil, !below.contains(i.id) { continue }
            let e = snap.epicSource(of: i.id)?.epicId
            if root == nil {
                if let e, !open.contains(e) { continue }
                guard e != nil || snap.unplanned(i) == nil else { continue }
            }
            if snap.openSubItems(of: i.id) == 0 {
                // Under a root, only an open leaf is a node. In the project plan, a done item of an open epic is a node too.
                guard !isDone(i) || (root == nil && e != nil) else { continue }
                place[i.id] = .node
            } else {
                place[i.id] = .folds
            }
            if let e { epic[i.id] = e }
        }

        // The open leaf nodes under a parent. A parent with none is a node.
        var under: [String: [String]] = [:]
        var visiting: Set<String> = []
        func leavesUnder(_ id: String) -> [String] {
            if let known = under[id] { return known }
            guard visiting.insert(id).inserted else { return [] }
            defer { visiting.remove(id) }
            var out: [String] = []
            for c in kids[id] ?? [] {
                let ck = c.key.uppercased()
                switch place[c.id] {
                case .node: if !isDone(c) { out.append(ck) }
                case .folds:
                    let l = leavesUnder(c.id)
                    out += l.isEmpty ? [ck] : l
                case nil: out += leavesUnder(c.id)
                }
            }
            under[id] = out
            return out
        }
        for i in snap.items where place[i.id] == .folds {
            let k = i.key.uppercased(), l = leavesUnder(i.id).sorted(by: PlanGraph.keyOrder)
            if l.isEmpty { place[i.id] = .node } else { sel.leaves[k] = l }
        }

        for i in snap.items {
            guard let p = place[i.id] else { continue }
            let k = i.key.uppercased()
            if let e = epic[i.id] { sel.epic[k] = e }
            guard p == .node else { continue }
            sel.items[k] = i
            if let pid = i.parentId, let parent = byId[pid], !isDone(parent) { sel.parent[k] = parent.key.uppercased() }
            var chain: [String] = [], seen: Set<String> = []
            var id = i.parentId
            while let pid = id, seen.insert(pid).inserted, let parent = byId[pid], place[pid] == .folds {
                chain.append(parent.key.uppercased())
                id = parent.parentId
            }
            if !chain.isEmpty { sel.folded[k] = chain }
        }
        return sel
    }
}
