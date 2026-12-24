import Foundation
import OverSireCore

// The run scope as data and as text, for `EpicActions.runScope`. A conductor run reads it.
extension PlanModel {
    /// The open leaf nodes of a run scope: the nodes of the epic in a `.project` graph, or each node of an `.under` graph.
    private func scopeLeaves(epic: Epic?, graph: PlanGraph) -> [String] {
        (epic.map { graph.members(of: $0.id) } ?? graph.order).filter { graph.nodes[$0]?.isOpen == true }
    }

    /// The run scope of an epic or of a parent item (epic.scope): the open leaves in plan order, each with its open parent, its
    /// open blockers in the scope and its open blockers outside the scope. `graph` is the project plan for an epic, or the
    /// `.under` graph of the parent. `relations` is the progress of the relation reads of the scope keys.
    func scopeJSON(epic: Epic?, shortID: String, parent: Item?, graph: PlanGraph, relations: (loaded: Int, total: Int, failed: Int)) -> JSONValue {
        let items = Dictionary(snap.items.map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let leaves = scopeLeaves(epic: epic, graph: graph)
        let leafSet = Set(leaves)
        let parents = leaves.compactMap { graph.nodes[$0]?.parent }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        var o: [String: JSONValue] = [
            "kind": .string(epic == nil ? "parent" : "epic"), "project": .string(ident),
            "item": .string(epic?.eventKey ?? parent?.key ?? ""), "title": .string(epic?.title ?? parent?.title ?? ""),
            "relations": .object(["loaded": .int(relations.loaded), "total": .int(relations.total), "failed": .int(relations.failed)]),
            "leaves": .array(leaves.compactMap { k -> JSONValue? in
                guard let n = graph.nodes[k] else { return nil }
                // A blocker of the plan that is not a leaf of the run waits outside the run.
                var row: [String: JSONValue] = [
                    "key": .string(k), "title": .string(n.title), "state": .string(n.state.rawValue),
                    "status": .string(items[k].flatMap { snap.statusName($0.statusOptionId) } ?? ""),
                    "blockers": .array(n.blockers.filter(leafSet.contains).map(JSONValue.string)),
                    "external": .array((n.blockers.filter { !leafSet.contains($0) } + n.external).map(JSONValue.string)),
                    "unknown": .array(n.unknown.map(JSONValue.string)),
                ]
                if let p = n.parent { row["parent"] = .string(p) }
                return .object(row)
            }),
            "parents": .array(parents.map { .object(["key": .string($0), "title": .string(items[$0]?.title ?? $0)]) }),
        ]
        if let e = epic { o["epic"] = .string(e.id.rawValue); o["shortId"] = .string(shortID) }
        if let parent { o["key"] = .string(parent.key) }
        return .object(o)
    }

    /// "Review desk: 5 leaf tickets, 2 with a blocker." The relations note comes after it when a read did not end.
    func scopeText(epic: Epic?, parent: Item?, graph: PlanGraph, relations: (loaded: Int, total: Int, failed: Int)) -> String {
        let leaves = scopeLeaves(epic: epic, graph: graph)
        let blocked = leaves.filter { graph.nodes[$0]?.hasOpenBlocker == true }.count
        var s = "\(epic.map { $0.title } ?? "\(parent?.key ?? "") \(parent?.title ?? "")"): \(leaves.count) leaf ticket\(leaves.count == 1 ? "" : "s")"
        if blocked > 0 { s += ", \(blocked) with a blocker" }
        s += "."
        if relations.loaded < relations.total { s += " Relations \(relations.loaded) of \(relations.total) loaded: the order can change." }
        return s
    }
}
