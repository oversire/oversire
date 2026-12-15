import Foundation
import OverSireCore

// ─── Epic › Time (OVERSIRE-921) ──────────────────────────────────────────────
// The figures of the Time tab of an epic: one row for the epic itself, one for each item and one for the work with no item.
// Agent time adds the time of each agent. Wall time counts each second once: the agents at work in a second share it.

enum EpicTimeMode: String { case agent, wall }

struct EpicTime: Hashable {
    enum Tiles: Hashable {
        case agent(TimeFigures.Tiles)
        case wall([Tile])
    }

    struct Tile: Hashable {
        let value: String
        let caption: String
    }

    struct Row: Hashable {
        /// Nil: the epic itself. "": the work with no item.
        let key: String?
        let title: String
        /// The item title, or the phases of the epic work.
        let detail: String
        let split: AgentTimeSplit
        let activeMs, openMs, wallMs, aloneMs: Int
        /// The words of the tie: "task text", "worktree".
        let tie: String
        var hasTime: Bool { activeMs > 0 || wallMs > 0 }
    }

    struct WaitRow: Hashable {
        let title: String
        let count, totalMs, medianMs, longestMs: Int
        let longestName: String?
    }

    let mode: EpicTimeMode
    let tiles: Tiles
    let rows: [Row]
    let total: Row
    let waits: [WaitRow]
    let wall: AgentTimePage.Wall?
    /// A part of the time of You has no exact end.
    let youApprox: Bool

    static let epicTitle = "The epic itself"
    static let notTiedTitle = "Not tied"

    /// The rows in the order of `members`. An item of the page that is not a member (a sub-item) comes after the members.
    /// The open time of an item runs from its first span to its last merge, when the merge is after the first span.
    /// In wall mode the rows with no time are out and the items sort by wall share.
    static func build(_ p: AgentTimePage, epicKey: String, members: [(key: String, title: String)], merges: [String: Date],
                      mode: EpicTimeMode) -> EpicTime {
        let epic = epicKey.uppercased()
        var byItem: [String: AgentTimePage.ItemRow] = [:]
        for r in p.items { byItem[r.item.uppercased()] = r }
        func row(_ key: String?, title: String, detail: String) -> Row {
            let k = key ?? epic
            guard let r = byItem[k] else {
                return Row(key: key, title: title, detail: detail, split: AgentTimeSplit(), activeMs: 0, openMs: 0, wallMs: 0, aloneMs: 0, tie: "")
            }
            var open = r.openMs
            if let first = r.first, let m = merges[k], m > first { open = ms(m.timeIntervalSince(first)) }
            return Row(key: key, title: title, detail: detail, split: r.time, activeMs: r.activeMs, openMs: open, wallMs: r.wallMs ?? 0,
                       aloneMs: r.aloneMs ?? 0, tie: tieWords(r.tie))
        }
        let epicPhases = TimeFigures.phaseOrder.filter { ph in p.agents.contains { $0.item?.uppercased() == epic && $0.phase.shown == ph } }
            .map { PhaseLook.of($0).word.lowercased() }.joined(separator: ", ")
        let head = row(nil, title: epicTitle, detail: epicPhases)
        var seen: Set<String> = [epic, ""]
        var items: [Row] = []
        for m in members where !seen.contains(m.key.uppercased()) {
            seen.insert(m.key.uppercased())
            items.append(row(m.key.uppercased(), title: m.key, detail: m.title))
        }
        for r in p.items where !seen.contains(r.item.uppercased()) {
            seen.insert(r.item.uppercased())
            items.append(row(r.item.uppercased(), title: r.item, detail: ""))
        }
        let loose = byItem[""] == nil ? nil : row("", title: notTiedTitle, detail: "work with no item")
        var rows: [Row]
        if mode == .wall {
            let sorted = items.filter(\.hasTime).enumerated()
                .sorted { $0.element.wallMs != $1.element.wallMs ? $0.element.wallMs > $1.element.wallMs : $0.offset < $1.offset }.map(\.element)
            rows = (head.hasTime ? [head] : []) + sorted + (loose.map { [$0] } ?? [])
        } else {
            rows = [head] + items + (loose.map { [$0] } ?? [])
        }
        rows = rows.filter { mode == .agent || $0.hasTime }
        var open = p.openMs
        if let first = p.first, let last = merges.values.filter({ $0 > first }).max() { open = max(open, ms(last.timeIntervalSince(first))) }
        let total = Row(key: nil, title: "Total", detail: "", split: p.total, activeMs: p.activeMs, openMs: open,
                        wallMs: p.wall?.wallMs ?? rows.reduce(0) { $0 + $1.wallMs }, aloneMs: rows.reduce(0) { $0 + $1.aloneMs }, tie: "")
        let tiles: Tiles = mode == .wall ? .wall(wallTiles(p.wall)) : .agent(TimeFigures.tiles(p))
        return EpicTime(mode: mode, tiles: tiles, rows: rows, total: total, waits: waits(p.waits), wall: p.wall, youApprox: (p.approxMs ?? 0) > 0)
    }

    /// The time of the last `git.merge` row of each item key.
    static func merges(_ rows: [Event]) -> [String: Date] {
        var out: [String: Date] = [:]
        for e in rows where e.kind == .gitMerge {
            guard let k = e.item?.uppercased(), !k.isEmpty else { continue }
            if out[k].map({ e.at > $0 }) ?? true { out[k] = e.at }
        }
        return out
    }

    /// Approvals, questions, then reviews when the page has them.
    static func waits(_ w: AgentTimePage.Waits) -> [WaitRow] {
        func row(_ title: String, _ s: AgentWaitStats) -> WaitRow {
            WaitRow(title: title, count: s.count, totalMs: s.totalMs, medianMs: s.medianMs, longestMs: s.longestMs, longestName: s.longestName)
        }
        return [row("approvals", w.approvals), row("questions", w.questions)] + (w.reviews.map { [row("reviews", $0)] } ?? [])
    }

    /// The five wall tiles: the wall time, the agent time, the parallel factor, the time blocked on you and the idle time.
    static func wallTiles(_ w: AgentTimePage.Wall?) -> [Tile] {
        guard let w else { return [] }
        return [Tile(value: TimeFigures.duration(w.wallMs), caption: "wall time with an agent at work"),
                Tile(value: TimeFigures.duration(w.agentMs), caption: "agent time, all agents added"),
                Tile(value: factor(w.parallel), caption: "parallel factor"),
                Tile(value: TimeFigures.duration(w.blockedMs), caption: "blocked on you · all agents wait"),
                Tile(value: TimeFigures.duration(w.idleMs), caption: "idle · no agent at work, not counted")]
    }

    /// "1.8×".
    static func factor(_ v: Double) -> String { String(format: "%.1f×", v) }

    /// The words of a tie: how the time of a span was tied to its item.
    static func tieWords(_ tie: String?) -> String {
        switch tie ?? "" {
        case "": return ""
        case "task": return "task text"
        case "prompt": return "prompt"
        case "ledger": return "ledger"
        case "session": return "session key"
        case "worktree": return "worktree"
        case "parent": return "parent session"
        case let t: return t
        }
    }

    /// The lanes of the agents, each with its item: "Work · OVERSIRE-860", "Main session · OVERSIRE-861".
    static func lanes(_ p: AgentTimePage, spans: [AgentSpan], epicKey: String) -> [(lane: TimeFigures.TimeLane, item: String?)] {
        let rows = Dictionary(p.agents.map { (TimeFigures.laneID($0.session, $0.subagent), $0) }, uniquingKeysWith: { a, _ in a })
        let firstItem = Dictionary(grouping: spans) { TimeFigures.laneID($0.session, $0.subagent) }.mapValues { $0.first { $0.item != nil }?.item }
        return TimeFigures.lanes(p, spans: spans).map { l in
            let a = rows[l.id]
            let item = (a?.item ?? firstItem[l.id] ?? nil).flatMap { $0.isEmpty ? nil : $0.uppercased() }
            let base = a.map { $0.subagent == nil ? "Main session" : PhaseLook.of($0.phase).word } ?? l.title
            let title = item.map { $0 == epicKey.uppercased() ? base : "\(base) · \($0)" } ?? base
            let lane = TimeFigures.TimeLane(id: l.id, agent: l.agent, title: title, detail: l.detail, first: l.first, last: l.last, pieces: l.pieces,
                                            waits: l.waits, breaks: l.breaks, turns: l.turns, time: l.time)
            return (lane, item)
        }
    }

    private static func ms(_ t: TimeInterval) -> Int { Int((t * 1000).rounded()) }
}

