import Foundation

/// Why an item has its place in the queue order (OVERSIRE-1091).
public enum QueueWhy: Equatable, Sendable {
    case pinned, critical, slack(Int), notPlanned

    /// "pinned", "critical", "slack 3 d" or "not planned".
    public var text: String {
        switch self {
        case .pinned: return "pinned"
        case .critical: return "critical"
        case .slack(let days): return "slack \(days) d"
        case .notPlanned: return "not planned"
        }
    }
}

/// What starts for an item: the Plan runbook and then Ship, or Ship.
public enum QueueRun: Equatable, Sendable {
    case planThenShip, ship
}

/// The order of the queue of a project. Pins come first. Then the map: critical items, least slack, most unblocked work.
/// Then the key. Pure: it reads the graph and the schedule only.
public enum QueueOrder {
    /// The place of one key. The fields are in compare order inside the group.
    private struct Place {
        var group: Int               // 0: a pin, 1: a node of the graph, 2: outside the graph
        var pin: Int                 // the index in the pins
        var critical: Bool
        var slack: Int
        var unblocks: Int            // the open nodes that wait on the key
        var fallback: Int
        var given: Int               // the index in `keys`
    }

    /// `keys` in queue order: the pins in pin order, then the keys of the graph by rank, then the keys outside the graph
    /// by `fallback`, then in the given order. A pin that names no key of `keys` adds nothing. The keys are upper case.
    public static func sorted(_ keys: [String], graph: PlanGraph, schedule: PlanSchedule, pins: [String], fallback: (String) -> Int = { _ in 0 }) -> [String] {
        let pinOf = Dictionary(pins.enumerated().map { ($1.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let rows: [(key: String, place: Place)] = keys.enumerated().map { i, k in
            let key = k.uppercased()
            if let p = pinOf[key] { return (key, Place(group: 0, pin: p, critical: false, slack: 0, unblocks: 0, fallback: 0, given: i)) }
            if graph.nodes[key] != nil {
                let slot = schedule.slots[key]
                return (key, Place(group: 1, pin: 0, critical: slot?.critical ?? false, slack: slot?.slack ?? .max, unblocks: graph.downstream(of: key).count,
                                   fallback: 0, given: i))
            }
            return (key, Place(group: 2, pin: 0, critical: false, slack: 0, unblocks: 0, fallback: fallback(key), given: i))
        }
        return rows.sorted { before($0.place, $1.place, $0.key, $1.key) }.map(\.key)
    }

    /// The open nodes that can start now: state ready or no spec, no open blocker, not in `excluding`. In queue order.
    public static func ready(graph: PlanGraph, schedule: PlanSchedule, pins: [String], excluding: Set<String> = []) -> [String] {
        let out = Set(excluding.map { $0.uppercased() })
        let keys = graph.order.filter { k in
            guard let n = graph.nodes[k], n.isOpen, n.state == .ready || n.state == .nospec, !n.hasOpenBlocker else { return false }
            return !out.contains(k)
        }
        return sorted(keys, graph: graph, schedule: schedule, pins: pins)
    }

    /// The open nodes that wait on an open blocker and that no agent works on, in graph order.
    public static func waiting(graph: PlanGraph) -> [String] {
        graph.order.filter { k in
            guard let n = graph.nodes[k], n.isOpen, n.hasOpenBlocker else { return false }
            return n.state != .working && n.state != .input
        }
    }

    /// Why `key` has its place. A node with no slot is not planned.
    public static func why(_ key: String, graph: PlanGraph, schedule: PlanSchedule, pins: [String]) -> QueueWhy {
        let k = key.uppercased()
        if pins.contains(where: { $0.uppercased() == k }) { return .pinned }
        guard let slot = schedule.slots[k], graph.nodes[k] != nil else { return .notPlanned }
        return slot.critical ? .critical : .slack(slot.slack)
    }

    /// `.planThenShip` for a node with no spec, else `.ship`.
    public static func run(_ key: String, graph: PlanGraph) -> QueueRun {
        graph.nodes[key.uppercased()]?.state == .nospec ? .planThenShip : .ship
    }

    private static func before(_ a: Place, _ b: Place, _ ka: String, _ kb: String) -> Bool {
        if a.group != b.group { return a.group < b.group }
        switch a.group {
        case 0: return a.pin < b.pin
        case 1:
            if a.critical != b.critical { return a.critical }
            if a.slack != b.slack { return a.slack < b.slack }
            if a.unblocks != b.unblocks { return a.unblocks > b.unblocks }
            return PlanGraph.keyOrder(ka, kb)
        default: return a.fallback != b.fallback ? a.fallback < b.fallback : a.given < b.given
        }
    }
}
