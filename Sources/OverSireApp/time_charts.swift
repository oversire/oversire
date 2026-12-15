import Cocoa
import OverSireCore

// ─── Agent time charts (OVERSIRE-920) ────────────────────────────────────────
// Plain AppKit drawing views of the Time tab. Color is never the only signal: each kind has a pattern, and a letter or a word.
// Model: solid sky blue. Machine: slanted stripes. Remote: flat lines. You: dots. Tools: solid orange.

enum TimeColor {
    private static func rgb(_ hex: UInt32, _ k: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255 * k, green: CGFloat((hex >> 8) & 0xFF) / 255 * k,
                blue: CGFloat(hex & 0xFF) / 255 * k, alpha: 1)
    }

    static func hex(_ k: TimeKind) -> UInt32 {
        switch k {
        case .model: return 0x56B4E9
        case .machine: return 0x009E73
        case .remote: return 0x0072B2
        case .you: return 0xCC79A7
        case .tool: return 0xE69F00
        }
    }

    /// The Okabe-Ito color of a kind. The light theme gets a darker tone, for contrast on white.
    static func color(_ k: TimeKind) -> NSColor {
        let h = hex(k)
        return NSColor(name: nil) { a in Palette.isDark(a) ? rgb(h) : rgb(h, 0.82) }
    }

    /// The ink of the pattern on the fill of a kind.
    private static func ink(_ k: TimeKind) -> NSColor {
        switch k {
        case .machine: return NSColor.black.withAlphaComponent(0.45)
        case .remote: return NSColor.white.withAlphaComponent(0.4)
        case .you: return NSColor.black.withAlphaComponent(0.5)
        case .model, .tool: return .clear
        }
    }

    /// Fills a rect with the color and the pattern of a kind.
    static func draw(_ k: TimeKind, in r: NSRect, radius: CGFloat = 2) {
        guard r.width > 0, r.height > 0 else { return }
        let clip = NSBezierPath(roundedRect: r, xRadius: min(radius, r.width / 2), yRadius: min(radius, r.height / 2))
        color(k).setFill()
        clip.fill()
        guard k == .machine || k == .remote || k == .you else { return }
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        ink(k).set()
        switch k {
        case .machine:
            let p = NSBezierPath()
            p.lineWidth = 1.5
            var x = r.minX - r.height
            while x < r.maxX {
                p.move(to: NSPoint(x: x, y: r.minY))
                p.line(to: NSPoint(x: x + r.height, y: r.maxY))
                x += 5
            }
            p.stroke()
        case .remote:
            var y = r.minY + 1.5
            while y < r.maxY {
                NSRect(x: r.minX, y: y, width: r.width, height: 1).fill()
                y += 3.5
            }
        default:
            var y = r.minY + 1.2
            var row = 0
            while y < r.maxY {
                var x = r.minX + (row % 2 == 0 ? 1 : 3)
                while x < r.maxX {
                    NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 1.6, height: 1.6)).fill()
                    x += 4
                }
                y += 3
                row += 1
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Black or white text on the fill of a kind.
    static func text(on k: TimeKind) -> NSColor { k == .remote ? .white : NSColor(srgbRed: 0.06, green: 0.07, blue: 0.08, alpha: 1) }
}

/// The letter of a kind in a small square with its pattern.
final class KindSquare: NSView {
    private let kind: TimeKind
    static let side: CGFloat = 14

    init(_ kind: TimeKind) {
        self.kind = kind
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.side).isActive = true
        heightAnchor.constraint(equalToConstant: Self.side).isActive = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        TimeColor.draw(kind, in: bounds, radius: 3)
        let font = NSFont.systemFont(ofSize: 9, weight: .heavy)
        let t = NSAttributedString(string: kind.letter, attributes: [.font: font, .foregroundColor: TimeColor.text(on: kind)])
        let back = NSRect(x: bounds.midX - 4.5, y: bounds.midY - 5, width: 9, height: 10)
        if kind != .model, kind != .tool {
            TimeColor.color(kind).withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: back, xRadius: 2, yRadius: 2).fill()
        }
        t.draw(at: NSPoint(x: bounds.midX - t.size().width / 2, y: bounds.midY - t.size().height / 2))
    }
}

extension KindSquare {
    /// A square and a word: "▣ Remote · CI".
    static func label(_ k: TimeKind, _ text: String? = nil, size: CGFloat = 12.5, sub: String? = nil) -> NSStackView {
        var views: [NSView] = [KindSquare(k), NSTextField.text(text ?? k.title, size: size)]
        if let sub { views.append(NSTextField.text("· " + sub, size: size - 1, color: Palette.dim)) }
        let s = NSStackView(h: views, spacing: 5)
        s.setAccessibilityElement(true)
        s.setAccessibilityRole(.staticText)
        s.setAccessibilityLabel((text ?? k.title) + (sub.map { ", " + $0 } ?? ""))
        return s
    }
}

// The legend of the kinds: a square with the letter and the pattern, then the word.
final class TimeLegend: NSStackView {
    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 12
        translatesAutoresizingMaskIntoConstraints = false
        TimeKind.allCases.forEach { addArrangedSubview(KindSquare.label($0, size: 12)) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Kinds: M model, P machine with slanted stripes, R remote with flat lines, Y you with dots, T tools")
    }
    required init(coder: NSCoder) { fatalError() }
}

// One bar that splits into one part for each kind with time. A part has its word, or its letter when it is narrow.
final class TimeBar: NSView {
    private let split: AgentTimeSplit
    private let parts: [(kind: TimeKind, ms: Int)]
    private var cells: [NSAccessibilityElement] = []
    private let gap: CGFloat = 2
    static let height: CGFloat = 26

    init(_ split: AgentTimeSplit, label: String = "Where the agent time went", height: CGFloat = TimeBar.height) {
        self.split = split
        parts = TimeKind.allCases.map { (kind: $0, ms: $0.ms(split)) }.filter { $0.ms > 0 }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label)
        let total = max(1, split.active)
        cells = parts.map { p in
            let e = NSAccessibilityElement()
            e.setAccessibilityRole(.staticText)
            e.setAccessibilityLabel("\(p.kind.title), \(TimeFigures.words(p.ms)), \(p.ms * 100 / total)%")
            e.setAccessibilityParent(self)
            return e
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The accessibility labels, for tests.
    var spoken: [String] { cells.map { $0.accessibilityLabel() ?? "" } }
    override func accessibilityChildren() -> [Any]? { cells }

    private func rects() -> [NSRect] {
        let total = parts.reduce(0) { $0 + $1.ms }
        guard total > 0 else { return [] }
        let room = max(0, bounds.width - gap * CGFloat(parts.count - 1))
        var x: CGFloat = 0
        return parts.map { p in
            let w = max(3, room * CGFloat(p.ms) / CGFloat(total))
            defer { x += w + gap }
            return NSRect(x: x, y: 0, width: w, height: bounds.height)
        }
    }

    override func layout() {
        super.layout()
        for (e, r) in zip(cells, rects()) { e.setAccessibilityFrameInParentSpace(r) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rs = rects()
        guard !rs.isEmpty else {
            Palette.raise.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
            return
        }
        for (p, r) in zip(parts, rs) {
            TimeColor.draw(p.kind, in: r, radius: 4)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: TimeColor.text(on: p.kind)]
            var text = NSAttributedString(string: p.kind.title, attributes: attrs)
            if text.size().width + 14 > r.width { text = NSAttributedString(string: p.kind.letter, attributes: attrs) }
            guard r.width > 18, text.size().width + 8 <= r.width else { continue }
            let at = NSRect(x: r.minX + 4, y: r.midY - text.size().height / 2 - 1, width: text.size().width + 6, height: text.size().height + 2)
            if p.kind != .model, p.kind != .tool {
                TimeColor.color(p.kind).setFill()
                NSBezierPath(roundedRect: at, xRadius: 3, yRadius: 3).fill()
            }
            text.draw(at: NSPoint(x: at.minX + 3, y: at.minY + 1))
        }
    }
}

// A small strip of a split, 60 × 6 pt, for a Timeline row.
final class TimeStrip: NSView {
    private let split: AgentTimeSplit

    init(_ split: AgentTimeSplit, width: CGFloat = 60, height: CGFloat = 6) {
        self.split = split
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let total = CGFloat(max(1, split.active))
        var x: CGFloat = 0
        for k in TimeKind.allCases where k.ms(split) > 0 {
            let w = max(1.5, bounds.width * CGFloat(k.ms(split)) / total)
            TimeColor.draw(k, in: NSRect(x: x, y: 0, width: min(w, bounds.width - x), height: bounds.height), radius: 1)
            x += w
        }
    }
}

// The time mark of a Timeline row: a strip and "18m 02s · Remote 8m 48s · …" in words. A press opens the Time tab at the turn.
final class TimeChip: Chiplet {
    let mark: TimeMark

    init(_ m: TimeMark, onOpen: @escaping () -> Void) {
        mark = m
        // A box as tall as the text, so that the thin strip does not set the height of the chip.
        let strip = TimeStrip(m.split), box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(strip)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: 14),
            strip.leadingAnchor.constraint(equalTo: box.leadingAnchor), strip.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            strip.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        super.init(m.text, icon: box, color: Palette.fg, onClick: onOpen)
        radius = 10
        toolTip = "\(m.text) · Open Time at this turn"
        setAccessibilityLabel("Agent time: \(m.spoken). Open Time at this turn")
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }
}

// One lane for each agent on a time axis: each piece to scale, a dashed box for a wait on a subagent, a mark for a long stretch.
// A click, or Return on the selected turn, opens the turn detail. Up and Down pick the lane; Left and Right pick the turn.
// With `atWork`, a last row shows the count of agents at work on the same axis (the epic wall time).
// A long gap with no agent active is cut into a narrow "⫽" column (OVERSIRE-939). Each part has its own ticks.
final class TimeLanesView: NSView {
    private final class TurnCell: NSAccessibilityElement {
        var press: () -> Void = {}
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }

    private let lanes: [TimeFigures.TimeLane]
    private let axis: TimeFigures.Axis
    private let zone: TimeZone
    private let onTurn: (TimeFigures.TurnSlice) -> Void
    private var cells: [(lane: Int, turn: Int, cell: TurnCell)] = []
    private var cutCells: [NSAccessibilityElement] = []
    private(set) var selected: (lane: Int, turn: Int)?
    private let atWork: AtWorkRow?
    private let labelWidth: CGFloat = 200, laneHeight: CGFloat = 38, axisHeight: CGFloat = 20, barHeight: CGFloat = 14, atWorkHeight: CGFloat = 52

    init(_ lanes: [TimeFigures.TimeLane], zone: TimeZone, atWork stretches: [AgentTimePage.AtWork] = [], onTurn: @escaping (TimeFigures.TurnSlice) -> Void) {
        self.lanes = lanes
        let start = (lanes.map(\.first) + stretches.map(\.start)).min() ?? Date()
        let end = (lanes.map(\.last) + stretches.map(\.end)).max() ?? start
        let busy = stretches.filter { $0.agents > 0 }.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
        axis = TimeFigures.Axis(start: start, end: end, folds: TimeFigures.folds(lanes), active: TimeFigures.active(lanes) + busy)
        atWork = stretches.isEmpty ? nil : AtWorkRow(stretches, axis: axis)
        self.zone = zone
        self.onTurn = onTurn
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        atWork.map(addSubview)
        heightAnchor.constraint(equalToConstant: laneHeight * CGFloat(lanes.count) + extra + axisHeight + 4).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Spans by agent")
        for (li, l) in lanes.enumerated() {
            for (ti, t) in l.turns.enumerated() {
                let c = TurnCell()
                c.setAccessibilityRole(.button)
                c.setAccessibilityLabel(Self.spoken(t, zone: zone))
                c.setAccessibilityParent(self)
                c.press = { onTurn(t) }
                cells.append((li, ti, c))
            }
        }
        cutCells = AgentLanes.cutCells(axis.cut, zone: zone, parent: self)
    }

    /// The cut of the axis: the card adds its note when it cuts.
    var cut: CutAxis { axis.cut }
    /// The accessibility labels of the cuts, for tests.
    var spokenCuts: [String] { cutCells.map { $0.accessibilityLabel() ?? "" } }
    required init?(coder: NSCoder) { fatalError() }

    static func spoken(_ t: TimeFigures.TurnSlice, zone: TimeZone) -> String {
        let s = TimeFigures.split(TimeFigures.flatten(t.spans))
        return "\(t.title), \(UsageFormat.clock(t.window.start, zone: zone)) to \(UsageFormat.clock(t.window.end, zone: zone)), \(TimeFigures.spoken(s)). Open the turn"
    }

    /// The accessibility labels of the turns, for tests.
    var spoken: [String] { cells.map { $0.cell.accessibilityLabel() ?? "" } }
    func press(_ i: Int) { _ = cells[i].cell.accessibilityPerformPress() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !cells.isEmpty }
    override var canBecomeKeyView: Bool { !cells.isEmpty }
    override func accessibilityChildren() -> [Any]? { cells.map(\.cell) + cutCells + (atWork.map { [$0] } ?? []) }

    /// The height of the "Agents at work" row.
    private var extra: CGFloat { atWork == nil ? 0 : atWorkHeight }

    private var track: (x: CGFloat, w: CGFloat) { (labelWidth + 8, max(40, bounds.width - labelWidth - 8)) }
    private func x(_ d: Date) -> CGFloat { track.x + axis.x(d, width: track.w) }
    private func laneRect(_ i: Int) -> NSRect { NSRect(x: 0, y: laneHeight * CGFloat(i), width: bounds.width, height: laneHeight) }

    private func turnRect(_ li: Int, _ ti: Int) -> NSRect {
        let t = lanes[li].turns[ti], lr = laneRect(li)
        let a = x(t.window.start), b = max(a + 3, x(t.window.end))
        return NSRect(x: a - 1, y: lr.minY + 4, width: b - a + 2, height: lr.height - 8)
    }

    override func layout() {
        super.layout()
        for c in cells { c.cell.setAccessibilityFrameInParentSpace(turnRect(c.lane, c.turn)) }
        for (e, f) in zip(cutCells, axis.cut.frames(width: track.w).cuts) {
            e.setAccessibilityFrameInParentSpace(NSRect(x: track.x + f.x, y: 0, width: f.width, height: bounds.height))
        }
        atWork?.frame = NSRect(x: track.x, y: laneHeight * CGFloat(lanes.count) + 4, width: track.w, height: atWorkHeight - 6)
    }

    /// The tick step: at most `ticks` ticks over the time that is not folded.
    static func tickStep(seconds: TimeInterval, ticks: Int = 7) -> TimeInterval {
        [60.0, 120, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200, 86400].first { seconds / $0 <= Double(max(1, ticks)) } ?? 86400
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: Palette.dim]
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: Palette.mut]
        let t = track
        let axisY = laneHeight * CGFloat(lanes.count) + extra + 4
        // The axis: ticks on whole steps of each part, none inside a fold. With cuts, each part starts with a tick that has the date.
        let frames = axis.cut.frames(width: t.w)
        var lastEnd = t.x - 100
        for (p, fr) in zip(axis.cut.parts, frames.parts) {
            let folds = axis.folds(in: p)
            let open = p.duration - folds.reduce(0) { $0 + $1.duration }
            let step = Self.tickStep(seconds: max(60, open), ticks: axis.cut.isCut ? min(7, max(1, Int(fr.width / 70))) : 7)
            let right = axis.cut.isCut ? t.x + fr.maxX : bounds.width
            if axis.cut.isCut {
                var s = NSAttributedString(string: CutAxis.label(p.start, step: step, zone: zone, first: true), attributes: dim)
                if s.size().width > fr.width { s = NSAttributedString(string: CutAxis.label(p.start, step: 86_400, zone: zone), attributes: dim) }
                let px = t.x + fr.x
                Palette.line.setFill()
                NSRect(x: px, y: axisY, width: 1, height: 3).fill()
                if s.size().width <= fr.width + 4 {
                    s.draw(at: NSPoint(x: px + 2, y: axisY + 4))
                    lastEnd = px + 2 + s.size().width
                }
            }
            for d in CutAxis.ticks(p, step: step, zone: zone) where !folds.contains(where: { $0.start < d && d < $0.end }) {
                let px = x(d)
                let s = NSAttributedString(string: CutAxis.label(d, step: min(step, 3600), zone: zone), attributes: dim)
                Palette.line.setFill()
                NSRect(x: px, y: axisY, width: 1, height: 3).fill()
                if px - s.size().width / 2 > lastEnd + 6, px + s.size().width / 2 <= right {
                    s.draw(at: NSPoint(x: px - s.size().width / 2, y: axisY + 4))
                    lastEnd = px + s.size().width / 2
                }
            }
        }
        for f in frames.cuts { AgentLanes.drawCut(x: t.x + f.x + f.width / 2, axis: (axisY + 2, axisY + 18), line: (0, axisY)) }
        // The folds: a light band with two slanted lines.
        for fold in axis.folds {
            let a = x(fold.start), b = x(fold.end)
            Palette.raise.withAlphaComponent(0.6).setFill()
            NSRect(x: a, y: 0, width: b - a, height: axisY).fill()
            Palette.dim.setStroke()
            for dx in [b - a - 8, b - a - 4].map({ a + $0 / 2 }) {
                let p = NSBezierPath()
                p.lineWidth = 1
                p.move(to: NSPoint(x: dx - 2, y: axisY + 7))
                p.line(to: NSPoint(x: dx + 2, y: axisY - 1))
                p.stroke()
            }
        }

        if let row = atWork {
            let y = laneHeight * CGFloat(lanes.count) + 4
            NSAttributedString(string: "Agents at work", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Palette.fg])
                .draw(at: NSPoint(x: 0, y: y + 8))
            NSAttributedString(string: "0 to \(row.peak) · dots: all wait on you", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Palette.dim])
                .draw(at: NSPoint(x: 0, y: y + 24))
        }
        for (li, l) in lanes.enumerated() {
            let lr = laneRect(li)
            if let sel = selected, sel.lane == li {
                let r = turnRect(li, sel.turn).insetBy(dx: -2, dy: -2)
                Palette.sel.setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
                if window?.firstResponder === self {
                    Palette.acc.setStroke()
                    NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4).stroke()
                }
            }
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            NSAttributedString(string: l.title, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Palette.fg, .paragraphStyle: para])
                .draw(in: NSRect(x: 0, y: lr.minY + 3, width: labelWidth, height: 16))
            NSAttributedString(string: l.detail, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Palette.dim, .paragraphStyle: para])
                .draw(in: NSRect(x: 0, y: lr.minY + 19, width: labelWidth, height: 15))
            let mid = lr.midY
            // The run of the lane: a thin line from the first to the last time, in each part.
            Palette.line.setFill()
            for p in axis.cut.parts where l.first <= p.end && l.last >= p.start {
                let a = x(max(l.first, p.start)), b = x(min(l.last, p.end))
                NSRect(x: a, y: mid - 0.5, width: max(1, b - a), height: 1).fill()
            }
            for w in l.waits {
                let a = x(w.start), b = max(a + 4, x(w.end))
                let r = NSRect(x: a, y: mid - barHeight / 2 - 2, width: b - a, height: barHeight + 4)
                let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
                p.setLineDash([3, 2], count: 2, phase: 0)
                p.lineWidth = 1
                Palette.mut.setStroke()
                p.stroke()
                let s = NSAttributedString(string: w.text, attributes: small)
                if s.size().width + 12 < r.width { s.draw(at: NSPoint(x: r.minX + 6, y: r.midY - s.size().height / 2)) }
            }
            for p in l.pieces {
                let a = x(p.start), b = max(a + 1.5, x(p.end))
                TimeColor.draw(p.kind, in: NSRect(x: a, y: mid - barHeight / 2, width: b - a, height: barHeight), radius: 1.5)
            }
            for br in l.breaks where !axis.cut.cuts.contains(where: { $0.start < br.end && br.start < $0.end }) {
                let a = x(br.start), b = x(br.end)
                let r = NSRect(x: a + 2, y: mid - 8, width: b - a - 4, height: 16)
                Palette.panel.setFill()
                NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
                let s = NSAttributedString(string: br.text, attributes: small)
                s.draw(at: NSPoint(x: r.midX - s.size().width / 2, y: r.midY - s.size().height / 2))
            }
        }
    }

    private func hit(_ p: NSPoint) -> (lane: Int, turn: Int)? {
        let li = Int(p.y / laneHeight)
        guard p.y >= 0, lanes.indices.contains(li), !lanes[li].turns.isEmpty else { return nil }
        let rects = lanes[li].turns.indices.map { turnRect(li, $0) }
        if let i = rects.firstIndex(where: { $0.insetBy(dx: -3, dy: 0).contains(NSPoint(x: p.x, y: $0.midY)) }) { return (li, i) }
        let i = rects.indices.min { abs(rects[$0].midX - p.x) < abs(rects[$1].midX - p.x) }!
        return (li, i)
    }

    override func mouseDown(with e: NSEvent) {
        guard let h = hit(convert(e.locationInWindow, from: nil)) else { return }
        selected = h
        window?.makeFirstResponder(self)
        needsDisplay = true
        onTurn(lanes[h.lane].turns[h.turn])
    }

    override func becomeFirstResponder() -> Bool {
        if selected == nil, let li = lanes.firstIndex(where: { !$0.turns.isEmpty }) { selected = (li, 0) }
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    override func keyDown(with e: NSEvent) {
        guard let sel = selected else { return super.keyDown(with: e) }
        switch e.keyCode {
        case 125, 126:
            let d = e.keyCode == 125 ? 1 : -1
            var li = sel.lane + d
            while lanes.indices.contains(li), lanes[li].turns.isEmpty { li += d }
            if lanes.indices.contains(li) { selected = (li, min(sel.turn, lanes[li].turns.count - 1)) }
        case 123, 124:
            let n = lanes[sel.lane].turns.count
            selected = (sel.lane, min(n - 1, max(0, sel.turn + (e.keyCode == 124 ? 1 : -1))))
        case 36, 76, 49:
            onTurn(lanes[sel.lane].turns[sel.turn])
        default:
            super.keyDown(with: e)
        }
        needsDisplay = true
    }
}

// The count of agents at work over time, as a step area. A band with the dots of You marks the time when each agent at work waits on you.
final class AtWorkRow: NSView {
    private let stretches: [AgentTimePage.AtWork]
    private let axis: TimeFigures.Axis
    let peak: Int

    init(_ stretches: [AgentTimePage.AtWork], axis: TimeFigures.Axis) {
        self.stretches = stretches
        self.axis = axis
        peak = max(1, stretches.map(\.agents).max() ?? 0)
        super.init(frame: .zero)
        let blocked = stretches.filter(\.blocked).reduce(0) { $0 + Int(($1.end.timeIntervalSince($1.start) * 1000).rounded()) }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Agents at work: at most \(peak), blocked on you \(TimeFigures.words(blocked))")
    }
    required init?(coder: NSCoder) { fatalError() }

    private func x(_ d: Date) -> CGFloat { axis.x(d, width: bounds.width) }

    override func draw(_ dirtyRect: NSRect) {
        let room = bounds.height - 2
        for s in stretches where s.blocked {
            let a = x(s.start), b = max(a + 2, x(s.end))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setAlpha(0.6)
            TimeColor.draw(.you, in: NSRect(x: a, y: 0, width: b - a, height: bounds.height), radius: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
        let line = NSBezierPath()
        line.lineWidth = 1.2
        line.move(to: NSPoint(x: 0, y: 0.5))
        for s in stretches {
            let a = x(s.start), b = x(s.end)
            let h = 0.5 + room * CGFloat(s.agents) / CGFloat(peak)
            line.line(to: NSPoint(x: a, y: h))
            line.line(to: NSPoint(x: b, y: h))
            if s.agents > 0 {
                Palette.acc.withAlphaComponent(0.16).setFill()
                NSRect(x: a, y: 0, width: b - a, height: h).fill()
            }
        }
        line.line(to: NSPoint(x: x(stretches.last?.end ?? axis.end), y: 0.5))
        Palette.acc.setStroke()
        line.stroke()
        Palette.line.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

// The split of one row, scaled to the largest row of a table: no words, the patterns only.
final class TimeSplitBar: NSView {
    private let split: AgentTimeSplit
    private let share: CGFloat

    init(_ split: AgentTimeSplit, share: CGFloat, width: CGFloat, height: CGFloat = 12) {
        self.split = split
        self.share = min(1, max(0, share))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        widthAnchor.constraint(equalToConstant: width).isActive = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let parts = TimeKind.allCases.map { (kind: $0, ms: $0.ms(split)) }.filter { $0.ms > 0 }
        let total = parts.reduce(0) { $0 + $1.ms }
        guard total > 0 else { return }
        let gap: CGFloat = 2
        let room = max(0, bounds.width * share - gap * CGFloat(parts.count - 1))
        var x: CGFloat = 0
        for p in parts {
            let w = max(3, room * CGFloat(p.ms) / CGFloat(total))
            TimeColor.draw(p.kind, in: NSRect(x: x, y: 0, width: w, height: bounds.height), radius: 2)
            x += w + gap
        }
    }
}

// Two bars on one scale: the agent time and the wall time, each split by kind, with the total at the end.
final class TimeCompareBars: NSStackView {
    init(agent: AgentTimeSplit, wall: AgentTimeSplit) {
        super.init(frame: .zero)
        orientation = .vertical
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        let top = max(1, agent.active, wall.active)
        for (title, split) in [("Agent time", agent), ("Wall time", wall)] {
            let name = NSTextField.text(title, size: 12.5)
            name.widthAnchor.constraint(equalToConstant: 110).isActive = true
            let track = NSView()
            track.translatesAutoresizingMaskIntoConstraints = false
            track.setContentHuggingPriority(.init(1), for: .horizontal)
            let bar = TimeBar(split, label: title, height: 22)
            track.addSubview(bar)
            NSLayoutConstraint.activate([
                track.heightAnchor.constraint(equalToConstant: 22),
                bar.leadingAnchor.constraint(equalTo: track.leadingAnchor), bar.topAnchor.constraint(equalTo: track.topAnchor),
                bar.bottomAnchor.constraint(equalTo: track.bottomAnchor),
                bar.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: max(0.005, CGFloat(split.active) / CGFloat(top))),
            ])
            let value = StatTable.num(TimeFigures.duration(split.active), weight: .semibold)
            value.alignment = .right
            value.widthAnchor.constraint(equalToConstant: 70).isActive = true
            let line = NSStackView(h: [name, track, value], spacing: 10)
            line.setAccessibilityElement(true)
            line.setAccessibilityRole(.group)
            line.setAccessibilityLabel("\(title): \(TimeFigures.spoken(split).replacingOccurrences(of: "agent time ", with: ""))")
            addFull(line)
        }
    }
    required init(coder: NSCoder) { fatalError() }
}

// The turn to scale: each piece of the turn on a linear axis from +0m.
final class TurnScaleView: NSView {
    private let pieces: [TimeFigures.Piece]
    private let waits: [TimeFigures.Wait]
    private let range: DateInterval
    private let barHeight: CGFloat = 24, axisHeight: CGFloat = 18

    init(_ t: TimeFigures.TurnSlice, waits: [TimeFigures.Wait]) {
        pieces = TimeFigures.flatten(t.spans)
        self.waits = waits
        range = t.window
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: barHeight + axisHeight + 4).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("The turn to scale: " + TimeFigures.spoken(TimeFigures.split(pieces)))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func x(_ d: Date) -> CGFloat {
        CGFloat(d.timeIntervalSince(range.start) / max(0.001, range.duration)) * bounds.width
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.raise.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width, height: barHeight), xRadius: 3, yRadius: 3).fill()
        for w in waits {
            let r = NSRect(x: x(w.start), y: 0.5, width: max(4, x(w.end) - x(w.start)), height: barHeight - 1)
            let p = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
            p.setLineDash([3, 2], count: 2, phase: 0)
            Palette.mut.setStroke()
            p.stroke()
        }
        for p in pieces {
            let a = x(p.start)
            TimeColor.draw(p.kind, in: NSRect(x: a, y: 0, width: max(1.5, x(p.end) - a), height: barHeight), radius: 1)
        }
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: Palette.dim]
        let minutes = range.duration / 60
        let step = [0.25, 0.5, 1, 2, 3, 5, 10, 15, 30, 60, 120].first { minutes / $0 <= 6 } ?? 240
        var m = 0.0
        while m <= minutes + 0.0001 {
            let px = CGFloat(m / max(minutes, 0.0001)) * bounds.width
            let text = step < 1 ? "+\(Int(m * 60))s" : "+\(Int(m))m"
            let s = NSAttributedString(string: text, attributes: dim)
            s.draw(at: NSPoint(x: min(bounds.width - s.size().width, max(0, px - s.size().width / 2)), y: barHeight + 4))
            m += step
        }
    }
}

// Rows of a sub-kind, a bar with the pattern of the kind and the time: "Tests ▰▰▰ 31m".
final class SubBars: NSStackView {
    init(_ rows: [AgentTimePage.SubMs], kind: TimeKind) {
        super.init(frame: .zero)
        orientation = .vertical
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        let top = rows.map(\.ms).max() ?? 0
        for r in rows {
            let title = TimeFigures.subTitle(r.sub) + (r.host.map { " on \($0)" } ?? "")
            let name = NSTextField.text(title, size: 12.5)
            name.widthAnchor.constraint(equalToConstant: 140).isActive = true
            let bar = SubBar(kind: kind, share: top > 0 ? CGFloat(r.ms) / CGFloat(top) : 0)
            let value = StatTable.num(TimeFigures.duration(r.ms))
            value.alignment = .right
            value.widthAnchor.constraint(equalToConstant: 70).isActive = true
            let line = NSStackView(h: [name, bar, value], spacing: 10)
            line.setAccessibilityElement(true)
            line.setAccessibilityRole(.staticText)
            line.setAccessibilityLabel("\(title): \(TimeFigures.words(r.ms))")
            addFull(line)
        }
        if rows.isEmpty { addFull(NSTextField.text("None", size: 12.5, color: Palette.dim)) }
    }
    required init(coder: NSCoder) { fatalError() }

    private final class SubBar: NSView {
        let kind: TimeKind
        let share: CGFloat
        init(kind: TimeKind, share: CGFloat) {
            self.kind = kind
            self.share = share
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            heightAnchor.constraint(equalToConstant: 10).isActive = true
            setContentHuggingPriority(.init(1), for: .horizontal)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ dirtyRect: NSRect) {
            Palette.raise.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
            TimeColor.draw(kind, in: NSRect(x: 0, y: 0, width: max(3, bounds.width * min(1, share)), height: bounds.height), radius: 3)
        }
    }
}

extension StatTable {
    /// The kind cell of a span: "▣ Remote · CI".
    static func kindCell(_ s: AgentSpan) -> NSView {
        guard let k = TimeKind(s.kind) else {
            return NSTextField.text("Subagent wait", size: 12.5, color: Palette.dim)
        }
        return KindSquare.label(k, sub: s.sub.map { TimeFigures.subLabel($0) })
    }

    /// The text of a span: the tool or the command, or the model and the output tokens.
    static func spanWhat(_ s: AgentSpan) -> String {
        if let n = s.name, !n.isEmpty { return n }
        var parts: [String] = []
        if let m = s.model { parts.append(UsageLabels.model(m)) }
        if let o = s.outputTokens { parts.append("\(UsageFormat.tokens(o)) out") }
        return parts.isEmpty ? "–" : parts.joined(separator: " · ")
    }

    static func spanTime(_ s: AgentSpan, precise: Bool) -> String {
        let ms = Int((s.end.timeIntervalSince(s.start) * 1000).rounded())
        let t = precise ? TimeFigures.precise(ms) : TimeFigures.duration(ms)
        return s.approx == true ? TimeFigures.approx(t) : t
    }

    static func clockMs(_ d: Date, zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "HH:mm:ss.SSS"
        return f.string(from: d)
    }

    /// "Longest spans": start, end, time, kind, agent and what.
    static func timeLongest(_ spans: [AgentSpan], agents: [String: String], zone: TimeZone) -> StatTable {
        let columns: [Column] = [.init(title: "Start", right: false), .init(title: "End", width: 96, right: false), .init(title: "Time", width: 72),
                                 .init(title: "Kind", width: 150, right: false), .init(title: "Agent", width: 100, right: false),
                                 .init(title: "What", width: 250, right: false)]
        let lines = spans.map { s -> Line in
            let agent = agents[TimeFigures.laneID(s.session, s.subagent)] ?? "–"
            let what = NSTextField.text(spanWhat(s), size: 12, mono: s.name != nil)
            what.toolTip = what.stringValue
            let time = spanTime(s, precise: false)
            return Line(cells: [StatTable.num(clockMs(s.start, zone: zone), color: Palette.mut), StatTable.num(clockMs(s.end, zone: zone), color: Palette.mut),
                                StatTable.num(time, weight: .semibold), kindCell(s), NSTextField.text(agent, size: 12.5, color: Palette.mut), what],
                        label: "\(TimeKind(s.kind)?.title ?? "Subagent wait") \(TimeFigures.subLabel(s.sub)), \(time), \(agent), \(spanWhat(s))")
        }
        return StatTable(title: "Longest spans", columns: columns, lines: lines, empty: "No spans.")
    }

    /// "By phase": the five kinds and the active time of each phase, then the total.
    static func timePhases(_ rows: [TimeFigures.PhaseRow]) -> StatTable {
        var columns: [Column] = [.init(title: "Phase", right: false)]
        columns += TimeKind.allCases.map { Column(title: $0.title, width: 80) } + [.init(title: "Active", width: 80)]
        func line(_ r: TimeFigures.PhaseRow) -> Line {
            let bold: NSFont.Weight = r.phase == nil ? .semibold : .regular
            let cells: [NSView] = [NSTextField.text(r.title, size: 12.5, weight: bold)]
                + TimeKind.allCases.map { k in
                    let ms = k.ms(r.time)
                    return StatTable.num(ms > 0 ? TimeFigures.duration(ms) : "–", color: ms > 0 ? Palette.fg : Palette.dim, weight: bold)
                }
                + [StatTable.num(TimeFigures.duration(r.time.active), weight: .semibold)]
            return Line(cells: cells, label: "\(r.title): \(TimeFigures.spoken(r.time))")
        }
        let body = rows.filter { $0.phase != nil }
        return StatTable(title: "By phase", columns: columns, lines: body.map(line), footer: rows.last { $0.phase == nil }.map(line), empty: "No agent time.")
    }

    // MARK: Epic

    /// The item cell of an epic row: the key (or the title) and the item title under it. `onTie` adds "Tie to item…" to the Not tied row.
    private static func epicItemCell(_ r: EpicTime.Row, bold: Bool, onTie: (() -> Void)? = nil) -> NSView {
        let dim = !r.hasTime && r.key != nil
        var head: NSView = NSTextField.text(r.title, size: 12.5, weight: bold ? .semibold : .medium, color: dim ? Palette.mut : Palette.fg)
        if r.key == "", let onTie {
            let b = ActionButton(tieTitle, symbol: "link", style: .link, onTie)
            b.setAccessibilityLabel("Tie the agent time with no item to an item")
            head = NSStackView(h: [head, b], spacing: 8)
        }
        guard !r.detail.isEmpty else { return head }
        let detail = NSTextField.text(r.detail, size: 11.5, color: Palette.dim)
        detail.lineBreakMode = .byTruncatingTail
        detail.toolTip = r.detail
        return NSStackView(v: [head, detail], spacing: 1)
    }

    private static func epicClick(_ r: EpicTime.Row, go: @escaping (Route) -> Void, onTie: (() -> Void)?) -> (() -> Void)? {
        if r.key == "" { return onTie }
        guard let k = r.key else { return nil }
        return { go(.item(k, .time)) }
    }

    static let tieTitle = "Tie to item…"

    /// The menu of the Not tied row.
    private static func epicMenu(_ r: EpicTime.Row, onTie: (() -> Void)?) -> (() -> [NSMenuItem])? {
        guard r.key == "", let onTie else { return nil }
        return { [ClosureItem(tieTitle, onTie)] }
    }

    /// The words that the Not tied row adds to its label when it offers the tie.
    private static func tieLabel(_ r: EpicTime.Row, onTie: (() -> Void)?) -> String {
        r.key == "" && onTie != nil ? ". Press to tie it to an item" : ""
    }

    /// "Agent time by item": the split bar, the five kinds, Active and Open of each row, then the total.
    static func epicAgentTime(_ t: EpicTime, go: @escaping (Route) -> Void, onTie: (() -> Void)? = nil) -> StatTable {
        var columns: [Column] = [.init(title: "Item", right: false), .init(title: "Split", width: 150, right: false)]
        columns += TimeKind.allCases.map { Column(title: $0.title, width: 64) } + [.init(title: "Active", width: 64), .init(title: "Open", width: 64)]
        let top = max(1, t.rows.map(\.activeMs).max() ?? 0)
        func line(_ r: EpicTime.Row, footer: Bool) -> Line {
            let weight: NSFont.Weight = footer ? .semibold : .regular
            var cells: [NSView] = [epicItemCell(r, bold: footer, onTie: footer ? nil : onTie)]
            if !footer, !r.hasTime {
                cells.append(NSTextField.text(r.key == "" || r.key == nil ? "no time" : "no agent yet", size: 12, color: Palette.dim))
            } else {
                cells.append(footer ? NSView() : TimeSplitBar(r.split, share: CGFloat(r.activeMs) / CGFloat(top), width: 140))
            }
            for k in TimeKind.allCases {
                let ms = k.ms(r.split)
                var text = ms > 0 ? TimeFigures.duration(ms) : "–"
                if footer, k == .you, t.youApprox, ms > 0 { text = TimeFigures.approx(text) }
                cells.append(StatTable.num(text, color: ms > 0 ? Palette.fg : Palette.dim, weight: weight))
            }
            cells.append(StatTable.num(r.activeMs > 0 ? TimeFigures.duration(r.activeMs) : "–", color: r.activeMs > 0 ? Palette.fg : Palette.dim, weight: .semibold))
            cells.append(StatTable.num(r.openMs > 0 ? TimeFigures.duration(r.openMs) : "–", color: footer ? Palette.fg : Palette.mut, weight: weight))
            let label = "\(r.title)\(r.detail.isEmpty ? "" : ", " + r.detail): "
                + (r.hasTime ? TimeFigures.spoken(r.split) + (r.openMs > 0 ? ", open \(TimeFigures.words(r.openMs))" : "") : "no agent time")
                + (footer ? "" : tieLabel(r, onTie: onTie))
            return Line(cells: cells, label: label, onClick: footer ? nil : epicClick(r, go: go, onTie: onTie), height: r.detail.isEmpty ? nil : 42,
                        menu: footer ? nil : epicMenu(r, onTie: onTie))
        }
        return StatTable(title: "Agent time by item", trailing: [TimeLegend()], columns: columns, lines: t.rows.map { line($0, footer: false) },
                         footer: line(t.total, footer: true), empty: "No items.")
    }

    /// "By item" of the wall time: the split, the agent time, the wall share, the time that the item ran alone and the tie.
    static func epicWallTime(_ t: EpicTime, go: @escaping (Route) -> Void, onTie: (() -> Void)? = nil) -> StatTable {
        let columns: [Column] = [.init(title: "Item", right: false), .init(title: "Agent time split", width: 300, right: false),
                                 .init(title: "Agent time", width: 90), .init(title: "Wall share", width: 90), .init(title: "Ran alone", width: 90),
                                 .init(title: "Tied by", width: 110)]
        let top = max(1, t.rows.map(\.activeMs).max() ?? 0)
        func line(_ r: EpicTime.Row, footer: Bool) -> Line {
            let cells: [NSView] = [epicItemCell(r, bold: footer, onTie: footer ? nil : onTie),
                                   footer ? NSView() : TimeSplitBar(r.split, share: CGFloat(r.activeMs) / CGFloat(top), width: 290),
                                   StatTable.num(TimeFigures.duration(r.activeMs), weight: footer ? .semibold : .regular),
                                   StatTable.num(TimeFigures.duration(r.wallMs), weight: .semibold),
                                   StatTable.num(TimeFigures.duration(r.aloneMs), weight: footer ? .semibold : .regular),
                                   NSTextField.text(r.tie.isEmpty ? (footer ? "" : "–") : r.tie, size: 12, color: Palette.mut)]
            let label = "\(r.title): agent time \(TimeFigures.words(r.activeMs)), wall share \(TimeFigures.words(r.wallMs)), "
                + "ran alone \(TimeFigures.words(r.aloneMs))" + (r.tie.isEmpty ? "" : ", tied by \(r.tie)") + (footer ? "" : tieLabel(r, onTie: onTie))
            return Line(cells: cells, label: label, onClick: footer ? nil : epicClick(r, go: go, onTie: onTie), menu: footer ? nil : epicMenu(r, onTie: onTie))
        }
        return StatTable(title: "By item", trailing: [TimeLegend()], columns: columns, lines: t.rows.map { line($0, footer: false) },
                         footer: line(t.total, footer: true), empty: "No agent time.")
    }

    /// "Waits on you": one column for each kind of wait, with the count, the total, the median and the longest.
    static func epicWaits(_ rows: [EpicTime.WaitRow]) -> Card {
        let c = Card(title: "Waits on you", spacing: 8)
        let columns = rows.map { w -> NSView in
            let head = NSMutableAttributedString(string: "\(w.count)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold),
                                                                                    .foregroundColor: Palette.fg])
            let noun = w.count == 1 ? String(w.title.dropLast()) : w.title
            head.append(NSAttributedString(string: " \(noun)" + (w.count > 0 ? " · " : ""), attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: Palette.fg]))
            if w.count > 0 {
                head.append(NSAttributedString(string: TimeFigures.duration(w.totalMs), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold),
                                                                                                  .foregroundColor: Palette.fg]))
            }
            let first = NSTextField(labelWithAttributedString: head)
            let longest = TimeFigures.duration(w.longestMs) + (w.longestName.map { " (\($0))" } ?? "")
            let detail = w.count > 0 ? "median \(TimeFigures.duration(w.medianMs)) · longest \(longest)" : "none"
            let col = NSStackView(v: [first, NSTextField.text(detail, size: 12, color: Palette.mut)], spacing: 2)
            col.setAccessibilityElement(true)
            col.setAccessibilityRole(.staticText)
            col.setAccessibilityLabel("\(w.count) \(noun), \(TimeFigures.words(w.totalMs))" + (w.count > 0 ? ", median \(TimeFigures.words(w.medianMs)), longest \(TimeFigures.words(w.longestMs))" : ""))
            return col
        }
        c.add(Grid(columns, columns: max(1, columns.count)))
        return c
    }
}
