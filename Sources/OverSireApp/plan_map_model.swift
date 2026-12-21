import Foundation
import OverSireCore

/// The geometry of the Map: lanes, nodes and edges in content points, with the top left at 0,0. x is the forecast start
/// day. The lanes and the rows come from `PlanMapLayout`. The ruler and the gutter are not part of the content.
struct PlanMapModel: Equatable {
    static let dayW: CGFloat = 75, nodeW: CGFloat = 84, outsideW: CGFloat = 92, nodeH: CGFloat = 24, rowH: CGFloat = 32, pad: CGFloat = 6,
               laneGap: CGFloat = 6, x0: CGFloat = 24, gutterW: CGFloat = 176, rulerH: CGFloat = 26
    /// A lane is at least this tall.
    static let minLaneH: CGFloat = 50
    /// The node sits in the middle of its row.
    static let rowInset: CGFloat = (rowH - nodeH) / 2

    /// The state of a node as a shape, so color is never the only signal.
    enum Glyph: Equatable {
        /// An agent works on it.
        case runs
        /// An open run of the Plan runbook.
        case planning
        /// The item is started and no agent works on it.
        case you
        case ready
        /// It waits on an open blocker.
        case waits
        /// An agent needs an answer.
        case input
        /// An item of another project.
        case outside

        var mark: String {
            switch self {
            case .runs: return "●"
            case .planning: return "◇"
            case .you: return "◐"
            case .ready: return "○"
            case .waits: return "◌"
            case .input: return "▲"
            case .outside: return "↗"
            }
        }

        var word: String {
            switch self {
            case .runs: return "runs"
            case .planning: return "planning"
            case .you: return "you"
            case .ready: return "ready"
            case .waits: return "waits"
            case .input: return "needs your answer"
            case .outside: return "other project"
            }
        }
    }

    /// How an edge draws: solid in an epic, dashed between epics, dotted to another project.
    enum Line: Equatable { case within, crossEpic, outside }

    enum Direction { case left, right, up, down }

    struct Node: Equatable {
        let key: String
        let frame: CGRect
        /// The index of the lane in `lanes`.
        let lane: Int
        let glyph: Glyph
        let critical: Bool
        /// The item has no spec: a dashed node.
        let noSpec: Bool
        /// The key is an item of another project.
        let outside: Bool
        /// The item waits on an item of another project.
        let waitsOutside: Bool
        let epic: EpicID?
        /// The VoiceOver label.
        let label: String
    }

    /// A blocker edge: `to` waits for `from`.
    struct Edge: Equatable {
        let from: String
        let to: String
        let line: Line
        let critical: Bool
        /// A cubic curve: start, two control points, end. The end is 1 point before the left edge of the node.
        let path: [CGPoint]
    }

    struct Lane: Equatable {
        let id: PlanMapLaneID
        let y: CGFloat
        let height: CGFloat
        /// The open nodes of the project in the lane.
        let open: Int
        /// The critical nodes in the lane.
        let critical: Int
    }

    let lanes: [Lane]
    let nodes: [Node]
    let edges: [Edge]
    let size: CGSize
    /// The first day after all open work.
    let end: PlanDay

    /// `label` gives the VoiceOver label of a key. The lane height is at least 50 points.
    static func build(_ layout: PlanMapLayout, graph: PlanGraph, schedule: PlanSchedule, signals: PlanSignals,
                      label: (String) -> String) -> PlanMapModel {
        var lanes: [Lane] = [], nodes: [Node] = []
        var frames: [String: CGRect] = [:]
        var y: CGFloat = 0
        for l in layout.lanes {
            let h = max(minLaneH, CGFloat(l.rows) * rowH + 2 * pad)
            var open = 0, critical = 0
            for key in l.keys {
                guard let p = layout.places[key] else { continue }
                let n = p.outside ? nil : graph.nodes[key]
                let crit = n != nil && (schedule.slots[key]?.critical ?? false)
                if n != nil {
                    open += 1
                    if crit { critical += 1 }
                }
                let frame = CGRect(x: x0 + CGFloat(p.day) * dayW, y: y + pad + CGFloat(p.row) * rowH + rowInset,
                                   width: p.outside ? outsideW : nodeW, height: nodeH)
                frames[key] = frame
                nodes.append(Node(key: key, frame: frame, lane: lanes.count, glyph: glyph(n, key: key, outside: p.outside, signals: signals),
                                  critical: crit, noSpec: n?.state == .nospec, outside: p.outside, waitsOutside: n?.external.isEmpty == false,
                                  epic: n?.epic, label: label(key)))
            }
            lanes.append(Lane(id: l.id, y: y, height: h, open: open, critical: critical))
            y += h + laneGap
        }
        func line(_ a: String, _ b: String) -> Line {
            // Two items with no epic share the lane "No epic": their edge is solid, as in an epic.
            return graph.nodes[a]?.epic == graph.nodes[b]?.epic ? .within : .crossEpic
        }
        var edges: [Edge] = []
        /// A cubic curve from the right middle of one node to the left middle of the other.
        func edge(_ from: String, _ to: String, _ line: Line) {
            guard let a = frames[from], let b = frames[to] else { return }
            let x1 = a.maxX, y1 = a.midY, x2 = b.minX - 1, y2 = b.midY
            let dx = max(10, min(40, (x2 + 1 - x1) / 2))
            edges.append(Edge(from: from, to: to, line: line, critical: schedule.criticalEdge(from: from, to: to),
                              path: [CGPoint(x: x1, y: y1), CGPoint(x: x1 + dx, y: y1), CGPoint(x: x2 - dx, y: y2), CGPoint(x: x2, y: y2)]))
        }
        for e in graph.reducedEdges { edge(e.from, e.to, line(e.from, e.to)) }
        for k in graph.order where layout.places[k] != nil {
            guard let n = graph.nodes[k] else { continue }
            for x in n.external { edge(x, k, .outside) }
            for x in n.outsideDependents { edge(k, x, .outside) }
        }
        let height = max(60, y - (lanes.isEmpty ? 0 : laneGap))
        return PlanMapModel(lanes: lanes, nodes: nodes, edges: edges, size: CGSize(width: x0 + CGFloat(layout.days) * dayW + 24, height: height),
                            end: layout.days)
    }

    /// An agent first, then an answer, then a plan run, then a blocker, then "started".
    static func glyph(_ n: PlanNode?, key: String, outside: Bool, signals: PlanSignals) -> Glyph {
        guard !outside, let n else { return .outside }
        if n.state == .working { return .runs }
        if n.state == .input { return .input }
        if signals.planning.contains(key) { return .planning }
        if n.state == .waits { return .waits }
        return n.started ? .you : .ready
    }

    /// The VoiceOver label of a key on the Map: "OVERSIRE-426 Keyboard review, waits for 421, Nov 18 to Nov 19, slack 2 days".
    /// An outside key gives its project and its state.
    static func spoken(_ key: String, plan: PlanModel) -> String {
        let k = key.uppercased()
        guard let n = plan.graph.nodes[k] else {
            let project = plan.outsideItem(k)?.snap.summary.title ?? String(k.prefix { $0 != "-" })
            return "\(k), \(plan.outsideTitle(k) ?? "item"), \(project), \(plan.outsideState(k))"
        }
        var s = "\(k), \(n.title)"
        switch glyph(n, key: k, outside: false, signals: plan.signals) {
        case .outside: break
        case .runs, .waits, .input: s += ", " + String(plan.state(k).text.drop { !$0.isLetter })
        case .planning: s += ", planning"
        case .you: s += ", started, no agent"
        case .ready: s += ", ready"
        }
        if n.state == .nospec { s += ", no spec" }
        if let slot = plan.schedule.slots[k] {
            let d = slot.slack
            s += ", \(plan.date(slot.start)) to \(plan.date(slot.end - 1)), " + (slot.critical ? "critical" : "slack \(d) day\(d == 1 ? "" : "s")")
        }
        return s
    }

    func node(_ key: String) -> Node? { nodes.first { $0.key == key.uppercased() } }

    /// The key of the node at a content point, else nil. The node that draws last wins.
    func hit(_ p: CGPoint) -> String? { nodes.last { $0.frame.contains(p) }?.key }

    /// The key, its upstream, its downstream and its outside links, for the dim. Only the keys on the Map.
    func chain(of key: String, graph: PlanGraph) -> Set<String> {
        let k = key.uppercased()
        var out: Set<String> = [k]
        if let n = graph.nodes[k] {
            out.formUnion(graph.upstream(of: k))
            out.formUnion(graph.downstream(of: k))
            out.formUnion(n.external)
            out.formUnion(n.outsideDependents)
        } else {
            for m in graph.order where graph.nodes[m]?.external.contains(k) == true || graph.nodes[m]?.outsideDependents.contains(k) == true { out.insert(m) }
        }
        return out.filter { node($0) != nil }
    }

    /// The nearest node in that direction: left and right need a smaller or a larger x, up and down a smaller or a larger y.
    func next(from key: String, _ dir: Direction) -> String? {
        guard let n = node(key) else { return nodes.first?.key }
        let c = CGPoint(x: n.frame.midX, y: n.frame.midY)
        func pick(x: (CGFloat) -> Bool, y: (CGFloat) -> Bool) -> Node? {
            nodes.filter { $0.key != n.key && x($0.frame.midX - c.x) && y($0.frame.midY - c.y) }
                .min { (abs($0.frame.midX - c.x) + abs($0.frame.midY - c.y), $0.lane, $0.frame.minX) < (abs($1.frame.midX - c.x) + abs($1.frame.midY - c.y), $1.lane, $1.frame.minX) }
        }
        switch dir {
        case .left: return pick(x: { $0 < 0 }, y: { _ in true })?.key
        case .right: return pick(x: { $0 > 0 }, y: { _ in true })?.key
        case .up: return pick(x: { _ in true }, y: { $0 < 0 })?.key
        case .down: return pick(x: { _ in true }, y: { $0 > 0 })?.key
        }
    }

    /// Tab order: lane by lane, then left to right, then top to bottom.
    var order: [String] {
        nodes.sorted { ($0.lane, $0.frame.minX, $0.frame.minY) < ($1.lane, $1.frame.minX, $1.frame.minY) }.map(\.key)
    }
}

/// The zoom and pan of the canvas. A content point `p` is at `p * k + (tx, ty)` in the canvas. Pure: no views.
struct PlanCanvasTransform: Equatable {
    var k: CGFloat
    var tx: CGFloat
    var ty: CGFloat

    static let minK: CGFloat = 0.35, maxK: CGFloat = 3, titleK: CGFloat = 1.6
    static let identity = PlanCanvasTransform(k: 1, tx: 0, ty: 0)

    func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * k + tx, y: p.y * k + ty) }
    func toContent(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - tx) / k, y: (p.y - ty) / k) }

    /// The point `p` of the canvas stays under the same content point.
    mutating func zoom(by f: CGFloat, at p: CGPoint) {
        let c = toContent(p)
        k = min(Self.maxK, max(Self.minK, k * f))
        tx = p.x - c.x * k
        ty = p.y - c.y * k
    }

    mutating func pan(dx: CGFloat, dy: CGFloat) {
        tx += dx
        ty += dy
    }

    /// Shows all the content at 90 to 140 percent. The content starts 8 points from the left and 6 from the top.
    static func fit(content: CGSize, in view: CGSize) -> PlanCanvasTransform {
        let k = max(0.9, min(1.4, (view.width - 24) / (content.width + 40), (view.height - 16) / (content.height + 8)))
        return PlanCanvasTransform(k: k, tx: 8, ty: 6)
    }

    /// Keeps the content in the canvas: all of it when it fits, else each edge in turn.
    mutating func clamp(content: CGSize, in view: CGSize) {
        let right = view.width - content.width * k - 8, bottom = view.height - content.height * k - 6
        tx = min(max(tx, min(8, right)), max(8, right))
        ty = min(max(ty, min(6, bottom)), max(6, bottom))
    }

    var showsTitles: Bool { k >= Self.titleK }
}
