import Foundation

/// How the Map groups its nodes into lanes.
public enum PlanMapGrouping: String, Sendable {
    /// One lane for each open epic, then one lane for the items with no epic.
    case epicLanes
    /// One lane for all the nodes of the project.
    case oneGraph
}

public enum PlanMapLaneID: Hashable, Sendable {
    /// The open blockers and dependents in other projects.
    case other
    case epic(EpicID)
    case noEpic
    /// All the nodes of the project, in the `.oneGraph` grouping.
    case all
}

/// The place of each open node on the Map: a lane, a day column and a row. It has no geometry.
public struct PlanMapLayout: Equatable, Sendable {
    public struct Lane: Equatable, Sendable {
        public let id: PlanMapLaneID
        /// The keys of the lane by day, then row.
        public let keys: [String]
        public let rows: Int

        public init(id: PlanMapLaneID, keys: [String], rows: Int) {
            self.id = id
            self.keys = keys
            self.rows = rows
        }
    }

    public struct Place: Equatable, Sendable {
        public let key: String
        /// The index of the lane in `lanes`.
        public let lane: Int
        /// Calendar days from today. 0 is today.
        public let day: Int
        public let row: Int
        /// The key is an item of another project, not a node of the graph.
        public let outside: Bool

        public init(key: String, lane: Int, day: Int, row: Int, outside: Bool) {
            self.key = key
            self.lane = lane
            self.day = day
            self.row = row
            self.outside = outside
        }
    }

    public let lanes: [Lane]
    /// The open nodes and the outside keys. A done node gets no place.
    public let places: [String: Place]
    /// The first day after all open work. At least 1.
    public let days: Int

    public init(lanes: [Lane], places: [String: Place], days: Int) {
        self.lanes = lanes
        self.places = places
        self.days = days
    }

    /// The lanes are `.other` when an outside key exists, then one lane for each open epic with an open node, then `.noEpic`
    /// when an item with no epic is open. The `.oneGraph` grouping has one lane `.all` in place of the epic lanes.
    /// `day` is the forecast start of the node, at least 0. An outside blocker sits `step` days before the first node that
    /// it blocks. An outside dependent sits at the last end of its blockers.
    /// Rows, per lane and per day: a node with drawn blockers in the lane takes the free row nearest to their mean row.
    /// Then each node with dependents takes the first free row with room below it. Then each other node takes the first free row.
    /// Ties: critical first, then epic order, then key order.
    public static func build(_ graph: PlanGraph, schedule: PlanSchedule, grouping: PlanMapGrouping, step: Int = 2) -> PlanMapLayout {
        let open = graph.order.filter { graph.nodes[$0]?.isOpen == true }
        let outside = outsideDays(graph, open: open, schedule: schedule, step: max(0, step))
        var ids: [PlanMapLaneID] = outside.isEmpty ? [] : [.other]
        switch grouping {
        case .epicLanes:
            ids += graph.epics.filter { e in open.contains(where: { graph.nodes[$0]?.epic == e.id }) }.map { .epic($0.id) }
            if open.contains(where: { graph.nodes[$0]?.epic == nil }) { ids.append(.noEpic) }
        case .oneGraph:
            if !open.isEmpty { ids.append(.all) }
        }
        func lane(of key: String) -> PlanMapLaneID? {
            if outside[key] != nil { return .other }
            guard let n = graph.nodes[key], n.isOpen else { return nil }
            return grouping == .oneGraph ? .all : (n.epic.map(PlanMapLaneID.epic) ?? .noEpic)
        }
        func day(of key: String) -> Int { outside[key] ?? max(0, schedule.slots[key]?.start ?? 0) }

        var drawnBlockers: [String: [String]] = [:], drawnDependents: [String: [String]] = [:]
        for e in graph.reducedEdges {
            drawnBlockers[e.to, default: []].append(e.from)
            drawnDependents[e.from, default: []].append(e.to)
        }
        let epicIndex = Dictionary(graph.epics.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        func epicRank(_ k: String) -> Int { graph.nodes[k]?.epic.flatMap { epicIndex[$0] } ?? graph.epics.count }
        func before(_ a: String, _ b: String) -> Bool {
            let (ca, cb) = (schedule.slots[a]?.critical == true, schedule.slots[b]?.critical == true)
            if ca != cb { return ca }
            let (ea, eb) = (epicRank(a), epicRank(b))
            return ea != eb ? ea < eb : PlanGraph.keyOrder(a, b)
        }

        var places: [String: Place] = [:]
        var lanes: [Lane] = []
        let keys = Set(graph.nodes.keys).union(outside.keys).sorted(by: PlanGraph.keyOrder)
        for (li, id) in ids.enumerated() {
            var rows = 0
            var placed: [(day: Int, row: Int, key: String)] = []
            let byDay = Dictionary(grouping: keys.filter { lane(of: $0) == id }) { day(of: $0) }
            for day in byDay.keys.sorted() {
                var used = Rows()
                /// The rows of the drawn blockers of `k` that have a place in this lane before this day.
                func pull(_ k: String) -> [Int] {
                    drawnBlockers[k, default: []].compactMap { b in places[b].flatMap { $0.lane == li && $0.day < day ? $0.row : nil } }
                }
                func place(_ k: String, _ row: Int) {
                    places[k] = Place(key: k, lane: li, day: day, row: row, outside: outside[k] != nil)
                    placed.append((day, row, k))
                }
                let column = byDay[day]!
                for k in column.filter({ !pull($0).isEmpty }).sorted(by: before) {
                    let p = pull(k)
                    place(k, used.take(nearest: Double(p.reduce(0, +)) / Double(p.count)))
                }
                let rest = column.filter { pull($0).isEmpty }.sorted(by: before)
                for k in rest.filter({ !drawnDependents[$0, default: []].isEmpty }) {
                    place(k, used.takeFirst(room: drawnDependents[k, default: []].filter { lane(of: $0) == id }.count))
                }
                for k in rest.filter({ drawnDependents[$0, default: []].isEmpty }) { place(k, used.takeFirst()) }
                rows = max(rows, used.count)
            }
            lanes.append(Lane(id: id, keys: placed.sorted { ($0.day, $0.row) < ($1.day, $1.row) }.map(\.key), rows: rows))
        }
        return PlanMapLayout(lanes: lanes, places: places, days: max(1, schedule.end))
    }

    /// The day of each outside key. A blocker sits `step` days before the first start of the nodes that it blocks. A dependent
    /// sits at the last end of the nodes that block it. A key that does both takes the later day. No day is before today.
    private static func outsideDays(_ graph: PlanGraph, open: [String], schedule: PlanSchedule, step: Int) -> [String: Int] {
        var blocker: [String: Int] = [:], dependent: [String: Int] = [:]
        for k in open {
            guard let n = graph.nodes[k], let slot = schedule.slots[k] else { continue }
            for x in n.external { blocker[x] = min(blocker[x] ?? Int.max, slot.start - step) }
            for x in n.outsideDependents { dependent[x] = max(dependent[x] ?? Int.min, slot.end) }
        }
        return Dictionary(uniqueKeysWithValues: Set(blocker.keys).union(dependent.keys).map { ($0, max(0, blocker[$0] ?? 0, dependent[$0] ?? 0)) })
    }
}

/// The rows in use in one day column of a lane.
private struct Rows {
    private var used: Set<Int> = []
    /// One more than the last row in use.
    var count: Int { (used.max() ?? -1) + 1 }

    /// Takes the free row nearest to `mean`. A tie takes the lower row.
    mutating func take(nearest mean: Double) -> Int {
        let free = (0...max(count, Int(mean.rounded(.up)))).filter { !used.contains($0) }
        let row = free.min { abs(Double($0) - mean) < abs(Double($1) - mean) } ?? 0
        used.insert(row)
        return row
    }

    /// Takes the first free row that has `room` free rows below it.
    mutating func takeFirst(room: Int = 0) -> Int {
        var row = 0
        while (row...(row + room)).contains(where: used.contains) { row += 1 }
        used.insert(row)
        return row
    }
}
