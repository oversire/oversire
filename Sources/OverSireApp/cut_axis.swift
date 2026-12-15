import Foundation

// ─── Cut axis (OVERSIRE-939) ─────────────────────────────────────────────────
// A time axis that cuts each long gap with no agent active into a narrow column.
// Each part between two cuts has its own linear scale and a width for its time.

struct CutAxis: Equatable {
    /// A gap is cut only when it is longer than both limits.
    static let minGap: TimeInterval = 6 * 3600
    static let minShare = 0.1
    static let cutWidth: CGFloat = 34
    /// The floor of a part: a share of the room with 2 parts, a width with more parts.
    static let twoPartShare: CGFloat = 0.3
    static let minPartWidth: CGFloat = 60

    struct Frame: Equatable {
        let x: CGFloat
        let width: CGFloat
        var maxX: CGFloat { x + width }
    }

    enum Place: Equatable {
        case part(Int)
        case cut(Int)
    }

    let start: Date
    let end: Date
    let cuts: [DateInterval]
    /// The time between the cuts, in order. One more than the cuts.
    let parts: [DateInterval]

    init(start: Date, end: Date, cuts: [DateInterval]) {
        let last = max(start, end)
        self.start = start
        self.end = last
        self.cuts = cuts.filter { $0.start >= start && $0.end <= last && $0.duration > 0 }.sorted { $0.start < $1.start }
        var parts: [DateInterval] = []
        var at = start
        for c in self.cuts {
            parts.append(DateInterval(start: at, end: c.start))
            at = c.end
        }
        parts.append(DateInterval(start: at, end: last))
        self.parts = parts
    }

    /// Cuts each gap between two active intervals that is longer than `minGap` and longer than `minShare` of the full time.
    init(start: Date, end: Date, active: [DateInterval]) {
        let full = max(0, end.timeIntervalSince(start))
        let cuts = Self.gaps(active, start: start, end: end).filter { $0.duration > Self.minGap && $0.duration > full * Self.minShare }
        self.init(start: start, end: end, cuts: cuts)
    }

    /// The gaps between the merged intervals, in start..end. No gap before the first or after the last interval.
    static func gaps(_ active: [DateInterval], start: Date, end: Date) -> [DateInterval] {
        let list = active.compactMap { a -> (Date, Date)? in
            let s = max(a.start, start), e = min(a.end, end)
            return s <= e ? (s, e) : nil
        }.sorted { $0.0 < $1.0 }
        var out: [DateInterval] = []
        var reach: Date?
        for (s, e) in list {
            if let r = reach, s > r { out.append(DateInterval(start: r, end: s)) }
            reach = max(reach ?? e, e)
        }
        return out
    }

    var isCut: Bool { !cuts.isEmpty }
    var cutTime: TimeInterval { cuts.reduce(0) { $0 + $1.duration } }

    /// The width of each part: its share of the time, but not less than the floor. Equal widths when the floors do not fit.
    static func widths(_ durations: [TimeInterval], room: CGFloat) -> [CGFloat] {
        let n = durations.count, room = max(0, room)
        guard n > 1 else { return n == 1 ? [room] : [] }
        let floor = n == 2 ? room * twoPartShare : minPartWidth
        let equal = Array(repeating: room / CGFloat(n), count: n)
        guard floor * CGFloat(n) < room else { return equal }
        var fixed = Set<Int>()
        while true {
            let free = room - floor * CGFloat(fixed.count)
            let open = durations.indices.filter { !fixed.contains($0) }
            let total = open.reduce(0) { $0 + max(0, durations[$1]) }
            let share: (Int) -> CGFloat = { total > 0 ? free * CGFloat(max(0, durations[$0]) / total) : free / CGFloat(open.count) }
            let small = open.filter { share($0) < floor }
            if small.isEmpty || small.count == open.count {
                return durations.indices.map { fixed.contains($0) || small.contains($0) ? floor : share($0) }
            }
            fixed.formUnion(small)
        }
    }

    /// The frames of the parts and of the cuts in a track of `width`.
    func frames(width: CGFloat) -> (parts: [Frame], cuts: [Frame]) {
        let ws = Self.widths(parts.map(\.duration), room: width - Self.cutWidth * CGFloat(cuts.count))
        var ps: [Frame] = [], cs: [Frame] = []
        var x: CGFloat = 0
        for (i, w) in ws.enumerated() {
            ps.append(Frame(x: x, width: w))
            x += w
            if i < cuts.count {
                cs.append(Frame(x: x, width: Self.cutWidth))
                x += Self.cutWidth
            }
        }
        return (ps, cs)
    }

    /// The part or the cut of a time. A time on the edge of a cut is in the part.
    func place(_ d: Date) -> Place {
        for (i, p) in parts.enumerated() {
            if d <= p.end || i == parts.count - 1 { return .part(i) }
            if d < parts[i + 1].start { return .cut(i) }
        }
        return .part(0)
    }

    /// The x of a time: linear in its part, or in the column of its cut.
    func x(_ d: Date, width: CGFloat) -> CGFloat {
        let f = frames(width: width)
        let t = min(end, max(start, d))
        switch place(t) {
        case .part(let i): return f.parts[i].x + f.parts[i].width * Self.fraction(t, in: parts[i])
        case .cut(let i): return f.cuts[i].x + Self.cutWidth * Self.fraction(t, in: cuts[i])
        }
    }

    /// The x range of an interval in each part that it touches. An interval across a cut gives one range on each side.
    func segments(_ from: Date, _ to: Date, width: CGFloat) -> [(part: Int, from: CGFloat, to: CGFloat)] {
        let f = frames(width: width)
        return parts.enumerated().compactMap { i, p in
            let a = max(from, p.start), b = min(to, p.end)
            guard a <= b else { return nil }
            let fr = f.parts[i]
            return (i, fr.x + fr.width * Self.fraction(a, in: p), fr.x + fr.width * Self.fraction(b, in: p))
        }
    }

    private static func fraction(_ d: Date, in p: DateInterval) -> CGFloat {
        p.duration > 0 ? CGFloat(min(1, max(0, d.timeIntervalSince(p.start) / p.duration))) : 0
    }

    // MARK: Ticks

    /// The ticks of a part: each whole `step` from the local midnight, in the part.
    static func ticks(_ p: DateInterval, step: TimeInterval, zone: TimeZone) -> [Date] {
        guard step > 0 else { return [] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let midnight = cal.startOfDay(for: p.start).timeIntervalSince1970
        var t = midnight + ((p.start.timeIntervalSince1970 - midnight) / step).rounded(.up) * step
        var out: [Date] = []
        while t <= p.end.timeIntervalSince1970 {
            out.append(Date(timeIntervalSince1970: t))
            t += step
        }
        return out
    }

    /// The label of a tick. The first tick of a part has the date: "Nov 25 11:14". A tick at midnight is the date: "Dec 10".
    static func label(_ d: Date, step: TimeInterval, zone: TimeZone, first: Bool = false) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        let midnight = cal.startOfDay(for: d) == d
        if step >= 86_400 || (midnight && !first) { f.dateFormat = "MMM d" }
        else { f.dateFormat = first ? "MMM d HH:mm" : "HH:mm" }
        return f.string(from: d)
    }

    // MARK: Text

    /// "13 d 19 h", "9 h 20 m".
    static func text(_ t: TimeInterval) -> String {
        let m = Int((t / 60).rounded())
        return m >= 1440 ? "\(m / 1440) d \(m / 60 % 24) h" : "\(m / 60) h \(m % 60) m"
    }

    /// "13 days 19 hours", "9 hours 20 minutes".
    static func words(_ t: TimeInterval) -> String {
        func n(_ v: Int, _ unit: String) -> String { "\(v) \(unit)\(v == 1 ? "" : "s")" }
        let m = Int((t / 60).rounded())
        return m >= 1440 ? n(m / 1440, "day") + " " + n(m / 60 % 24, "hour") : n(m / 60, "hour") + " " + n(m % 60, "minute")
    }

    /// The line under the lanes: "⫽ Cut: 13 d 19 h with no agent active". Nil with no cut.
    var note: String? { isCut ? "⫽ Cut: \(Self.text(cutTime)) with no agent active" : nil }

    /// The note in words, for VoiceOver.
    var spoken: String? { isCut ? "Cut: \(Self.words(cutTime)) with no agent active" : nil }
}
