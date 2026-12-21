import Foundation
import OverSireCore

/// The keys that the Map selects, in one project (OVERSIRE-1085). A click selects one key. ⇧ or ⌘ with a click adds a
/// key or removes it. A ⇧ drag and "Select its chain" add many keys. The anchor is the key of the last click.
struct MapSelection: Equatable, Sendable {
    private(set) var keys: Set<String> = []
    /// The key of the last click. Nil when no key is selected.
    private(set) var anchor: String?
    /// The keys in the order in which they came. The last key is the newest.
    private var order: [String] = []

    var isMany: Bool { keys.count > 1 }
    var isEmpty: Bool { keys.isEmpty }

    /// With no extend, only this key is selected. With extend, the key joins the selection or leaves it.
    /// The anchor is then the newest key that stays selected.
    mutating func click(_ key: String, extend: Bool) {
        let k = key.uppercased()
        guard extend else {
            keys = [k]
            order = [k]
            anchor = k
            return
        }
        if keys.contains(k) {
            keys.remove(k)
            order.removeAll { $0 == k }
        } else {
            keys.insert(k)
            order.append(k)
        }
        anchor = order.last
    }

    /// Adds the keys that are not selected: the nodes in a ⇧ drag, or the chain of a key.
    mutating func add(_ new: [String]) {
        for key in new {
            let k = key.uppercased()
            guard keys.insert(k).inserted else { continue }
            order.append(k)
        }
        if anchor == nil { anchor = order.first }
    }

    mutating func clear() {
        keys = []
        order = []
        anchor = nil
    }

    /// Drops each key that is not valid: a new map can lose a key.
    mutating func keep(_ valid: Set<String>) {
        order.removeAll { !valid.contains($0) }
        keys = Set(order)
        if let a = anchor, !keys.contains(a) { anchor = order.last }
    }

    /// Map order: the start day of the schedule, then the graph order, then the key. A key that is not a node of the
    /// graph goes last, in key order.
    func ordered(graph: PlanGraph, schedule: PlanSchedule?) -> [String] {
        let rank = Dictionary(uniqueKeysWithValues: graph.order.enumerated().map { ($1, $0) })
        return keys.sorted { a, b in
            switch (rank[a], rank[b]) {
            case (nil, nil): return PlanGraph.keyOrder(a, b)
            case (nil, _): return false
            case (_, nil): return true
            case let (x?, y?):
                let (sa, sb) = (schedule?.slots[a]?.start ?? Int.max, schedule?.slots[b]?.start ?? Int.max)
                if sa != sb { return sa < sb }
                return x != y ? x < y : PlanGraph.keyOrder(a, b)
            }
        }
    }

    /// Two selections are equal when they hold the same keys and the same anchor.
    static func == (a: MapSelection, b: MapSelection) -> Bool { a.keys == b.keys && a.anchor == b.anchor }
}
