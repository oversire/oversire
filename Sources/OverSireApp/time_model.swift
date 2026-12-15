import Foundation
import OverSireCore

// ─── Agent time (OVERSIRE-920) ───────────────────────────────────────────────
// The figures of the Time tab: the tiles, the phases, the lanes of the agents with their pieces, the turns and the Timeline marks.
// The lanes copy the flatten rule of `cli/agenttime`: the page gives only the sums.

/// A counted kind of agent time. Each kind has a letter, a color and a pattern (time_charts.swift).
enum TimeKind: CaseIterable, Hashable {
    case model, machine, remote, you, tool

    init?(_ k: AgentSpanKind) {
        switch k {
        case .model: self = .model
        case .machine: self = .machine
        case .remote: self = .remote
        case .you: self = .you
        case .tool: self = .tool
        default: return nil
        }
    }

    var letter: String {
        switch self {
        case .model: return "M"
        case .machine: return "P"
        case .remote: return "R"
        case .you: return "Y"
        case .tool: return "T"
        }
    }

    var title: String {
        switch self {
        case .model: return "Model"
        case .machine: return "Machine"
        case .remote: return "Remote"
        case .you: return "You"
        case .tool: return "Tools"
        }
    }

    /// The order of the spans of the same depth: the higher rank wins.
    var rank: Int {
        switch self {
        case .model: return 1
        case .tool: return 2
        case .machine: return 3
        case .remote: return 4
        case .you: return 5
        }
    }

    func ms(_ s: AgentTimeSplit) -> Int {
        switch self {
        case .model: return s.model
        case .machine: return s.machine
        case .remote: return s.remote
        case .you: return s.you
        case .tool: return s.tool
        }
    }
}

extension AgentTimeSplit {
    mutating func add(_ k: TimeKind, _ ms: Int) {
        switch k {
        case .model: model += ms
        case .machine: machine += ms
        case .remote: remote += ms
        case .you: you += ms
        case .tool: tool += ms
        }
    }
}

/// The time mark of a Timeline row: "18m 02s · Remote 8m 48s · Machine 6m 54s · Model 2m 00s". A press opens the Time tab at the turn.
struct TimeMark: Hashable {
    let text: String
    let spoken: String
    let split: AgentTimeSplit
    /// "time-turn:<startMs>-<endMs>": the window of the row.
    let focus: String
}

enum TimeFigures {
    /// A stretch longer than this shrinks to a break mark on the lanes.
    static let breakAfter: TimeInterval = 30 * 60
    static let focusPrefix = "time-turn:"

    // MARK: Text

    /// "820 ms", "42s", "18m 02s", "1h 04m". The same text as `oversire item time`.
    static func duration(_ ms: Int) -> String {
        if ms < 1000 { return "\(max(0, ms)) ms" }
        if ms < 60_000 { return "\(ms / 1000)s" }
        if ms < 3_600_000 { return String(format: "%dm %02ds", ms / 60_000, ms / 1000 % 60) }
        return String(format: "%dh %02dm", ms / 3_600_000, ms / 60_000 % 60)
    }

    /// The time of one span in the turn detail: "820 ms", "28.1s", "2m 39.1s".
    static func precise(_ ms: Int) -> String {
        if ms < 1000 { return "\(max(0, ms)) ms" }
        if ms < 60_000 { return String(format: "%d.%ds", ms / 1000, ms / 100 % 10) }
        if ms < 3_600_000 { return String(format: "%dm %02d.%ds", ms / 60_000, ms / 1000 % 60, ms / 100 % 10) }
        return duration(ms)
    }

    /// A time whose end is not exact: "≈ 1m 02s".
    static func approx(_ s: String) -> String { "≈ " + s }

    /// For VoiceOver: "18 minutes 2 seconds", "1 hour 4 minutes", "820 milliseconds".
    static func words(_ ms: Int) -> String {
        func n(_ v: Int, _ unit: String) -> String { "\(v) \(unit)\(v == 1 ? "" : "s")" }
        if ms < 1000 { return n(max(0, ms), "millisecond") }
        if ms < 60_000 { return n(ms / 1000, "second") }
        if ms < 3_600_000 {
            let s = ms / 1000 % 60
            return n(ms / 60_000, "minute") + (s > 0 ? " " + n(s, "second") : "")
        }
        let m = ms / 60_000 % 60
        return n(ms / 3_600_000, "hour") + (m > 0 ? " " + n(m, "minute") : "")
    }

    /// The kinds with time, the largest first.
    static func ranked(_ s: AgentTimeSplit) -> [(kind: TimeKind, ms: Int)] {
        TimeKind.allCases.map { (kind: $0, ms: $0.ms(s)) }.filter { $0.ms > 0 }.enumerated()
            .sorted { $0.element.ms != $1.element.ms ? $0.element.ms > $1.element.ms : $0.offset < $1.offset }.map(\.element)
    }

    /// "agent time 18 minutes 2 seconds: remote 8 minutes 48 seconds, machine 6 minutes 54 seconds, model 2 minutes".
    static func spoken(_ s: AgentTimeSplit) -> String {
        let parts = ranked(s).map { "\($0.kind.title.lowercased()) \(words($0.ms))" }
        return "agent time \(words(s.active))" + (parts.isEmpty ? "" : ": " + parts.joined(separator: ", "))
    }

    /// The label of a sub-kind: "tests", "CI", "git push".
    static func subLabel(_ sub: String?) -> String {
        switch sub ?? "" {
        case "": return "other"
        case "test": return "tests"
        case "build": return "builds"
        case "ci": return "CI"
        case "gh": return "gh"
        case "verify": return "Verify"
        default: return sub!.replacingOccurrences(of: "-", with: " ")
        }
    }

    /// The label of a sub-kind at the start of a line: "Tests", "CI".
    static func subTitle(_ sub: String?) -> String {
        let s = subLabel(sub)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    // MARK: Timeline marks

    /// The mark of a `turn.ended`, `subagent.ended` or `session.ended` row with a time block, or of a `wait.ended` row.
    static func mark(_ e: Event) -> TimeMark? {
        let payload = e.payload
        let split: AgentTimeSplit
        let text: String
        let spoken: String
        let seconds: Int
        switch e.kind {
        case .turnEnded, .subagentEnded, .sessionEnded:
            guard let t = e.agentTime else { return nil }
            split = t
            let top = ranked(t).prefix(1).map { "\($0.kind.title) \(duration($0.ms))" }
            text = ([duration(t.active)] + top).joined(separator: " · ")
            spoken = self.spoken(t)
            seconds = payload?["durationSec"]?.intValue ?? t.active / 1000
        case .waitEnded:
            guard let w = payload?["waitedSec"]?.intValue, w > 0 else { return nil }
            split = AgentTimeSplit(you: w * 1000)
            text = "You " + duration(w * 1000)
            spoken = "waited on you " + words(w * 1000)
            seconds = w
        default:
            return nil
        }
        let end = Int((e.at.timeIntervalSince1970 * 1000).rounded())
        return TimeMark(text: text, spoken: spoken, split: split, focus: "\(focusPrefix)\(end - seconds * 1000)-\(end)")
    }

    /// The window of a focus id "time-turn:<startMs>-<endMs>".
    static func window(_ focus: String) -> DateInterval? {
        guard focus.hasPrefix(focusPrefix) else { return nil }
        let p = focus.dropFirst(focusPrefix.count).split(separator: "-")
        guard p.count == 2, let a = Double(p[0]), let b = Double(p[1]), b >= a else { return nil }
        return DateInterval(start: Date(timeIntervalSince1970: a / 1000), end: Date(timeIntervalSince1970: b / 1000))
    }

    // MARK: Tiles

    struct Tiles: Hashable {
        let active: Int
        let idle: Int
        let split: AgentTimeSplit
        /// A part of the time of You has no exact end.
        let youApprox: Bool
        /// The words after the share of each kind: "tests, builds".
        let notes: [TimeKind: String]

        /// The share of a kind in the active time, in whole percent.
        func share(_ k: TimeKind) -> Int { active > 0 ? k.ms(split) * 100 / active : 0 }
    }

    static func tiles(_ p: AgentTimePage, spans: [AgentSpan]? = nil) -> Tiles {
        func top(_ rows: [AgentTimePage.SubMs]) -> String {
            rows.sorted { $0.ms > $1.ms }.prefix(3).map { subLabel($0.sub) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .joined(separator: ", ")
        }
        var notes: [TimeKind: String] = [.model: "waits on the LLM"]
        notes[.machine] = top(p.machine)
        notes[.remote] = top(p.remote)
        var waits: [String] = []
        if p.waits.approvals.count > 0 { waits.append("approvals") }
        if p.waits.questions.count > 0 { waits.append("questions") }
        if (p.waits.reviews?.count ?? 0) > 0 { waits.append("reviews") }
        notes[.you] = waits.joined(separator: ", ")
        var tools: [String: Int] = [:]
        for s in spans ?? [] where s.kind == .tool { tools[subLabel(s.sub), default: 0] += Int(s.end.timeIntervalSince(s.start) * 1000) }
        notes[.tool] = tools.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map(\.key).joined(separator: ", ")
        return Tiles(active: p.activeMs, idle: p.idleMs, split: p.total, youApprox: (p.approxMs ?? 0) > 0, notes: notes.filter { !$0.value.isEmpty })
    }

    // MARK: Phases

    struct PhaseRow: Hashable {
        /// Nil: the total row.
        let phase: UsagePhase?
        let title: String
        let time: AgentTimeSplit
    }

    static let phaseOrder: [UsagePhase] = [.orchestration, .plan, .specCheck, .work, .review, .other]

    /// One row for each phase with time, in the order of `phaseOrder`, then the total row.
    static func phases(_ p: AgentTimePage) -> [PhaseRow] {
        var by: [UsagePhase: AgentTimeSplit] = [:]
        for r in p.phases {
            var t = by[r.phase.shown] ?? AgentTimeSplit()
            TimeKind.allCases.forEach { t.add($0, $0.ms(r.time)) }
            by[r.phase.shown] = t
        }
        let rows = phaseOrder.compactMap { ph in by[ph].flatMap { $0.active > 0 ? PhaseRow(phase: ph, title: PhaseLook.of(ph).word, time: $0) : nil } }
        guard !rows.isEmpty else { return [] }
        return rows + [PhaseRow(phase: nil, title: "Total", time: p.total)]
    }

    // MARK: Flatten

    /// One piece of the time of one agent with one kind.
    struct Piece: Hashable {
        var start: Date
        var end: Date
        let kind: TimeKind
        let sub: String?
        let span: String
        let approx: Bool
        var ms: Int { Int((end.timeIntervalSince(start) * 1000).rounded()) }
    }

    /// The spans of one agent as pieces in time order. Each piece takes the kind of the deepest span that covers it.
    /// A span with a parent in the set, or inside another span, is deeper. Same depth: you > remote > machine > tool > model,
    /// then the later start, the earlier end and the id. A subagent span, an unknown kind and a span with no length give no piece.
    static func flatten(_ spans: [AgentSpan]) -> [Piece] {
        let all = spans.filter { TimeKind($0.kind) != nil && $0.end > $0.start }
        let input = all.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end > b.end }
            return a.id < b.id
        }
        guard !input.isEmpty else { return [] }
        let depth = depths(input)
        func better(_ i: Int, _ j: Int) -> Bool {
            let a = input[i], b = input[j]
            if depth[i] != depth[j] { return depth[i] > depth[j] }
            let ra = TimeKind(a.kind)!.rank, rb = TimeKind(b.kind)!.rank
            if ra != rb { return ra > rb }
            if a.start != b.start { return a.start > b.start }
            if a.end != b.end { return a.end < b.end }
            return a.id < b.id
        }
        let bounds = Array(Set(input.flatMap { [$0.start, $0.end] })).sorted()
        var out: [Piece] = []
        var active: [Int] = []
        var next = 0
        for k in 0..<(bounds.count - 1) {
            let a = bounds[k], b = bounds[k + 1]
            while next < input.count, input[next].start <= a {
                active.append(next)
                next += 1
            }
            active.removeAll { input[$0].end <= a }
            guard var best = active.first else { continue }
            for i in active.dropFirst() where better(i, best) { best = i }
            let s = input[best]
            if let last = out.last, last.span == s.id, last.end == a {
                out[out.count - 1].end = b
                continue
            }
            out.append(Piece(start: a, end: b, kind: TimeKind(s.kind)!, sub: s.sub, span: s.id, approx: s.approx ?? false))
        }
        return out
    }

    /// For each span (sorted by start, the longest first): the count of the other spans that hold it.
    /// A span with a parent in the set is at least one deeper than its parent.
    private static func depths(_ input: [AgentSpan]) -> [Int] {
        var d = [Int](repeating: 0, count: input.count)
        var open: [Int] = []
        for (i, s) in input.enumerated() {
            open.removeAll { input[$0].end <= s.start }
            for j in open {
                let o = input[j]
                if o.end >= s.end, !(o.start == s.start && o.end == s.end) { d[i] += 1 }
            }
            open.append(i)
        }
        let index = Dictionary(input.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        for _ in input.indices {
            var changed = false
            for (i, s) in input.enumerated() {
                if let p = s.parent.flatMap({ index[$0] }), p != i, d[i] <= d[p] {
                    d[i] = d[p] + 1
                    changed = true
                }
            }
            if !changed { break }
        }
        return d
    }

    /// The milliseconds of each kind in the pieces.
    static func split(_ pieces: [Piece]) -> AgentTimeSplit {
        var t = AgentTimeSplit()
        for p in pieces { t.add(p.kind, p.ms) }
        return t
    }

    // MARK: Lanes

    /// A wait on a subagent: a dashed box that counts no time.
    struct Wait: Hashable {
        let start: Date
        let end: Date
        let span: String
        let text: String
    }

    /// A stretch over `breakAfter` that shrinks to a mark: "You 14h 40m", "Idle 6h 05m".
    struct Break: Hashable {
        let start: Date
        let end: Date
        let text: String
    }

    /// One turn of one agent, by the `turn` field of its spans.
    struct TurnSlice: Hashable {
        /// "turn:<lane>:<n>".
        let id: String
        let lane: String
        let title: String
        let detail: String
        let turn: Int
        let window: DateInterval
        let spans: [AgentSpan]
    }

    struct TimeLane: Hashable {
        /// "<session>:<subagent or main>".
        let id: String
        /// The agent filter value: "main" or the subagent id.
        let agent: String
        let title: String
        let detail: String
        let first: Date
        let last: Date
        let pieces: [Piece]
        let waits: [Wait]
        var breaks: [Break]
        let turns: [TurnSlice]
        let time: AgentTimeSplit
    }

    /// The title of each agent: "Main session", or the phase of a subagent ("Work", "Work 2").
    static func titles(_ p: AgentTimePage) -> [String: String] {
        var out: [String: String] = [:]
        var used: [String: Int] = [:]
        for a in p.agents {
            let base = a.subagent == nil ? "Main session" : PhaseLook.of(a.phase).word
            used[base, default: 0] += 1
            out[laneID(a.session, a.subagent)] = used[base]! > 1 ? "\(base) \(used[base]!)" : base
        }
        return out
    }

    static func laneID(_ session: String, _ subagent: String?) -> String { "\(session):\(subagent ?? AgentTimeQuery.main)" }

    /// One lane for each agent of the page, in page order. The spans of an agent that the page does not name go to a lane at the end.
    static func lanes(_ p: AgentTimePage, spans: [AgentSpan]) -> [TimeLane] {
        let names = titles(p)
        var bySub: [String: String] = [:]
        for a in p.agents { if let s = a.subagent { bySub[s] = names[laneID(a.session, s)] } }
        let grouped = Dictionary(grouping: spans) { laneID($0.session, $0.subagent) }
        var order = p.agents.map { laneID($0.session, $0.subagent) }
        order += grouped.keys.filter { !order.contains($0) }.sorted()
        var out: [TimeLane] = []
        for id in order {
            let own = grouped[id] ?? []
            let row = p.agents.first { laneID($0.session, $0.subagent) == id }
            let sub = row?.subagent ?? own.first?.subagent
            let title = names[id] ?? (sub == nil ? "Main session" : own.first?.subagentType ?? "Subagent")
            var parts: [String] = []
            if sub == nil {
                if let m = row?.model ?? own.first?.model { parts.append(UsageLabels.model(m)) }
                if let ph = row?.phase { parts.append(PhaseLook.of(ph).word.lowercased()) }
            } else {
                if let t = row?.subagentType ?? own.first?.subagentType { parts.append(t) }
                if let m = row?.model ?? own.first?.model { parts.append(UsageLabels.model(m)) }
            }
            let detail = parts.joined(separator: " · ")
            let pieces = flatten(own)
            let waits = own.filter { $0.kind == .subagent && $0.end > $0.start }.sorted { $0.start < $1.start }.map { w in
                Wait(start: w.start, end: w.end, span: w.id, text: "waits on " + (w.waitsOn.flatMap { bySub[$0] } ?? "a subagent"))
            }
            let first = row?.first ?? own.map(\.start).min() ?? p.first ?? Date.distantPast
            let last = row?.last ?? own.map(\.end).max() ?? first
            let laneTurns = Dictionary(grouping: own.filter { $0.turn != nil }, by: { $0.turn! }).sorted { $0.key < $1.key }.map { n, list in
                let w = DateInterval(start: list.map(\.start).min()!, end: list.map(\.end).max()!)
                let ms = Int((w.duration * 1000).rounded())
                let d = ([detail.isEmpty ? nil : detail, duration(ms), "\(list.count) span\(list.count == 1 ? "" : "s")"] as [String?]).compactMap { $0 }
                return TurnSlice(id: "turn:\(id):\(n)", lane: id, title: "\(title) turn \(n)", detail: d.joined(separator: " · "), turn: n, window: w,
                                 spans: list.sorted { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id })
            }
            out.append(TimeLane(id: id, agent: sub ?? AgentTimeQuery.main, title: title, detail: detail, first: first, last: last, pieces: pieces,
                                waits: waits, breaks: [], turns: laneTurns, time: split(pieces)))
        }
        let fs = folds(out)
        for i in out.indices { out[i].breaks = breaks(out[i], folds: fs) }
        return out
    }

    /// The stretches over `breakAfter` that hold no edge of a piece or a box in any lane. Each lane is the same in all of a stretch.
    static func folds(_ lanes: [TimeLane]) -> [DateInterval] {
        var edges = Set<Date>()
        for l in lanes {
            edges.formUnion([l.first, l.last])
            for p in l.pieces { edges.formUnion([p.start, p.end]) }
            for w in l.waits { edges.formUnion([w.start, w.end]) }
        }
        let sorted = edges.sorted()
        return zip(sorted, sorted.dropFirst()).filter { $1.timeIntervalSince($0) > breakAfter }.map { DateInterval(start: $0, end: $1) }
    }

    /// The marks of a lane in the folds: the kind and length of the piece over it, or the idle time inside the lane.
    static func breaks(_ l: TimeLane, folds: [DateInterval]) -> [Break] {
        folds.compactMap { f in
            if let p = l.pieces.first(where: { $0.start <= f.start && $0.end >= f.end }) {
                return Break(start: f.start, end: f.end, text: "\(p.kind.title) \(duration(p.ms))")
            }
            guard l.first <= f.start, l.last >= f.end, !l.waits.contains(where: { $0.start <= f.start && $0.end >= f.end }) else { return nil }
            return Break(start: f.start, end: f.end, text: "Idle \(duration(Int((f.duration * 1000).rounded())))")
        }
    }

    /// The turns of all lanes.
    static func turns(_ lanes: [TimeLane]) -> [TurnSlice] { lanes.flatMap(\.turns) }

    /// The turn with the most overlap with the window, then the one with the least time out of it.
    /// Why overlap: `durationSec` and `waitedSec` are whole seconds.
    static func turn(for window: DateInterval, in turns: [TurnSlice]) -> TurnSlice? {
        func overlap(_ t: TurnSlice) -> TimeInterval { t.window.intersection(with: window)?.duration ?? -1 }
        let hits = turns.filter { overlap($0) >= 0 }
        return hits.max { a, b in
            let oa = overlap(a), ob = overlap(b)
            if abs(oa - ob) > 0.0005 { return oa < ob }
            return a.window.duration - oa > b.window.duration - ob
        }
    }

    // MARK: Axis

    /// A time axis where each fold has the same small width. A long gap with no agent active is a cut (OVERSIRE-939):
    /// the axis maps a time to its part first, then through the folds of the part.
    struct Axis {
        let start: Date
        let end: Date
        /// The folds that are not in a cut.
        let folds: [DateInterval]
        let foldWidth: CGFloat
        let cut: CutAxis

        init(start: Date, end: Date, folds: [DateInterval], foldWidth: CGFloat = 84, active: [DateInterval] = []) {
            let last = max(end, start.addingTimeInterval(1))
            self.start = start
            self.end = last
            cut = CutAxis(start: start, end: last, active: active)
            let cuts = cut.cuts
            self.folds = folds.filter { f in f.start >= start && f.end <= last && !cuts.contains { $0.start < f.end && f.start < $0.end } }
            self.foldWidth = foldWidth
        }

        /// The folds in a part.
        func folds(in p: DateInterval) -> [DateInterval] { folds.filter { $0.start >= p.start && $0.end <= p.end } }

        /// The x of a time in a track of `width`.
        func x(_ d: Date, width: CGFloat) -> CGFloat {
            let t = min(end, max(start, d))
            guard case .part(let i) = cut.place(t) else { return cut.x(t, width: width) }
            let fr = cut.frames(width: width).parts[i]
            return fr.x + Self.foldX(t, part: cut.parts[i], folds: folds(in: cut.parts[i]), width: fr.width, foldWidth: foldWidth)
        }

        /// The x of a time in one part: each fold has the same width, at most half of the part for all folds.
        private static func foldX(_ t: Date, part: DateInterval, folds: [DateInterval], width: CGFloat, foldWidth: CGFloat) -> CGFloat {
            let open = part.duration - folds.reduce(0) { $0 + $1.duration }
            let fw = folds.isEmpty ? 0 : min(foldWidth, width / CGFloat(2 * folds.count))
            let room = max(1, width - fw * CGFloat(folds.count))
            var x: CGFloat = 0
            var at = part.start
            for f in folds {
                if t <= f.start { break }
                x += room * CGFloat(f.start.timeIntervalSince(at) / max(open, 0.001))
                if t < f.end { return x + fw * CGFloat(t.timeIntervalSince(f.start) / f.duration) }
                x += fw
                at = f.end
            }
            return x + room * CGFloat(t.timeIntervalSince(at) / max(open, 0.001))
        }
    }

    /// The active time of the lanes, for the cut of the axis: the pieces and the waits of all lanes.
    static func active(_ lanes: [TimeLane]) -> [DateInterval] {
        lanes.flatMap { l in l.pieces.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) } + l.waits.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) } }
    }
}

extension AgentTimeQuery {
    /// The agent filter value of the main session.
    static let main = "main"
}
