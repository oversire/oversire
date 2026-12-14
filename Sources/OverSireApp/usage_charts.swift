import Cocoa
import OverSireCore

// ─── Usage charts ────────────────────────────────────────────────────────────
// Plain AppKit drawing views of the usage tabs. Each segment, lane and day has an accessibility element with the numbers in words.
// Color is never the only signal: each phase has a word and a letter, and Orchestration has a hatch.
// Sub-items 2 to 4 add their views to this file.

enum UsageColor {
    private static func rgb(_ hex: UInt32, _ k: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255 * k, green: CGFloat((hex >> 8) & 0xFF) / 255 * k,
                blue: CGFloat(hex & 0xFF) / 255 * k, alpha: 1)
    }

    /// The Okabe-Ito color of a phase. The light theme gets a darker tone, for contrast on white.
    static func phase(_ p: UsagePhase) -> NSColor {
        let hex = PhaseLook.of(p).hex
        return NSColor(name: nil) { a in Palette.isDark(a) ? rgb(hex) : rgb(hex, 0.78) }
    }

    /// Black or white ink for text on a fill.
    static func ink(on fill: NSColor) -> NSColor {
        let c = fill.usingColorSpace(.sRGB) ?? fill
        let lum = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        return lum > 0.5 ? NSColor(srgbRed: 0.06, green: 0.07, blue: 0.08, alpha: 1) : .white
    }
}

/// Diagonal lines over a rounded rect: the mark of Orchestration.
private func drawHatch(in r: NSRect, radius: CGFloat, base: NSColor, line: NSColor) {
    let clip = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
    base.setFill()
    clip.fill()
    NSGraphicsContext.saveGraphicsState()
    clip.addClip()
    line.setStroke()
    let p = NSBezierPath()
    p.lineWidth = 2
    var x = r.minX - r.height
    while x < r.maxX {
        p.move(to: NSPoint(x: x, y: r.minY))
        p.line(to: NSPoint(x: x + r.height, y: r.maxY))
        x += 9
    }
    p.stroke()
    NSGraphicsContext.restoreGraphicsState()
}

// One rounded bar that splits into one segment for each phase with a value.
final class PhaseBar: NSView {
    private let slices: [UsageFigures.PhaseSlice]
    private let measure: UsageMeasure
    private var cells: [NSAccessibilityElement] = []
    private let gap: CGFloat = 2
    static let height: CGFloat = 26

    /// The slices with a value, in order.
    private var shown: [UsageFigures.PhaseSlice] { slices.filter { $0.value(measure) > 0 } }

    init(_ slices: [UsageFigures.PhaseSlice], measure: UsageMeasure) {
        self.slices = slices
        self.measure = measure
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(measure == .cost ? "Cost by phase" : "Tokens by phase")
        let total = shown.reduce(0) { $0 + $1.value(measure) }
        cells = shown.map { s in
            let e = NSAccessibilityElement()
            e.setAccessibilityRole(.staticText)
            let pct = total > 0 ? Int((s.value(measure) / total * 100).rounded()) : 0
            let what = measure == .cost ? (UsageFormat.cost(s.cost) ?? "") : UsageFormat.words(s.tokens)
            e.setAccessibilityLabel("\(PhaseLook.of(s.phase).word), \(what), \(pct)%")
            e.setAccessibilityParent(self)
            return e
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The accessibility labels, for tests.
    var spoken: [String] { cells.map { $0.accessibilityLabel() ?? "" } }

    override func accessibilityChildren() -> [Any]? { cells }

    private func rects() -> [NSRect] {
        let list = shown
        let total = list.reduce(0) { $0 + $1.value(measure) }
        guard total > 0 else { return [] }
        let room = max(0, bounds.width - gap * CGFloat(list.count - 1))
        var x: CGFloat = 0
        return list.map { s in
            let w = max(3, room * CGFloat(s.value(measure) / total))
            defer { x += w + gap }
            return NSRect(x: x, y: 0, width: w, height: bounds.height)
        }
    }

    override func layout() {
        super.layout()
        for (e, r) in zip(cells, rects()) { e.setAccessibilityFrameInParentSpace(r) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let list = shown, rs = rects()
        guard !list.isEmpty else {
            Palette.raise.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
            return
        }
        for (s, r) in zip(list, rs) {
            let look = PhaseLook.of(s.phase)
            let fill = UsageColor.phase(s.phase)
            if look.hatch {
                drawHatch(in: r, radius: 4, base: fill, line: fill.blended(withFraction: 0.35, of: .white) ?? fill)
            } else {
                fill.setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            }
            let value = measure == .cost ? (UsageFormat.cost(s.cost) ?? "") : UsageFormat.tokens(s.tokens)
            let ink = look.hatch ? NSColor.black : UsageColor.ink(on: fill)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: ink]
            var text = NSAttributedString(string: "\(look.word) \(value)", attributes: attrs)
            if text.size().width + 12 > r.width { text = NSAttributedString(string: look.letter, attributes: attrs) }
            guard text.size().width + 8 <= r.width else { continue }
            text.draw(at: NSPoint(x: r.minX + 6, y: r.midY - text.size().height / 2))
        }
    }
}

// The legend under the phase bar: "■ Plan", "▨ Orchestration", "□ Review: none".
final class PhaseLegend: NSStackView {
    init(_ slices: [UsageFigures.PhaseSlice], measure: UsageMeasure = .tokens) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        translatesAutoresizingMaskIntoConstraints = false
        var items: [NSView] = []
        for s in slices {
            let look = PhaseLook.of(s.phase)
            let none = s.value(measure) <= 0
            let mark = none ? "□" : look.hatch ? "▨" : "■"
            let m = NSTextField.text(mark, size: 12, color: none ? Palette.dim : UsageColor.phase(s.phase))
            let w = NSTextField.text(look.word + (none ? ": none" : ""), size: 11.5, color: Palette.mut)
            let item = NSStackView(h: [m, w], spacing: 4)
            item.setAccessibilityElement(true)
            item.setAccessibilityRole(.staticText)
            item.setAccessibilityLabel(look.word + (none ? ": none" : ""))
            items.append(item)
        }
        addFull(Wrap(items))
    }
    required init(coder: NSCoder) { fatalError() }
}

// One lane for each agent on a time axis. A bar runs from the first to the last message of the agent.
final class AgentLanes: NSView {
    private final class Lane: NSAccessibilityElement {
        var press: () -> Void = {}
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }

    private let rows: [UsageFigures.AgentRow]
    private let span: (start: Date, end: Date)
    private let measure: UsageMeasure
    private let zone: TimeZone
    private let onPick: (String) -> Void
    private var lanes: [Lane] = []
    private(set) var selected: Int?
    private let labelWidth: CGFloat = 220, valueWidth: CGFloat = 64, axisHeight: CGFloat = 18, laneHeight: CGFloat = 24

    init(_ rows: [UsageFigures.AgentRow], span: (Date, Date), measure: UsageMeasure, zone: TimeZone, onPick: @escaping (String) -> Void) {
        self.rows = rows
        self.span = (span.0, max(span.1, span.0.addingTimeInterval(60)))
        self.measure = measure
        self.zone = zone
        self.onPick = onPick
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: axisHeight + laneHeight * CGFloat(rows.count) + 4).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Agents over time")
        lanes = rows.map { r in
            let e = Lane()
            e.setAccessibilityRole(.button)
            e.setAccessibilityLabel(Self.spoken(r, measure: measure, zone: zone))
            e.setAccessibilityParent(self)
            e.press = { onPick(r.id) }
            return e
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    static func spoken(_ r: UsageFigures.AgentRow, measure: UsageMeasure, zone: TimeZone) -> String {
        let value = measure == .cost ? (UsageFormat.cost(r.cost) ?? UsageFormat.words(r.tokens.total)) : UsageFormat.words(r.tokens.total)
        return "\(r.title), \(PhaseLook.of(r.phase).word), \(UsageFormat.clock(r.first, zone: zone)) to \(UsageFormat.clock(r.last, zone: zone)), \(value)"
    }

    /// The accessibility labels of the lanes, for tests.
    var spoken: [String] { lanes.map { $0.accessibilityLabel() ?? "" } }
    var laneRoles: [NSAccessibility.Role?] { lanes.map { $0.accessibilityRole() } }
    func press(_ i: Int) { _ = lanes[i].accessibilityPerformPress() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !rows.isEmpty }
    override func accessibilityChildren() -> [Any]? { lanes }

    private var track: (x: CGFloat, w: CGFloat) { (labelWidth + 8, max(40, bounds.width - labelWidth - valueWidth - 16)) }

    private func x(_ d: Date) -> CGFloat {
        let t = track, f = d.timeIntervalSince(span.start) / span.end.timeIntervalSince(span.start)
        return t.x + t.w * CGFloat(min(1, max(0, f)))
    }

    private func laneRect(_ i: Int) -> NSRect { NSRect(x: 0, y: axisHeight + laneHeight * CGFloat(i), width: bounds.width, height: laneHeight) }

    override func layout() {
        super.layout()
        for (i, e) in lanes.enumerated() { e.setAccessibilityFrameInParentSpace(laneRect(i)) }
    }

    /// The hour step of the axis: 4 to 6 ticks, whole hours.
    static func tickStep(hours: Double) -> Double {
        [1.0, 2, 3, 6, 12, 24, 48, 96, 168].first { hours / $0 <= 6 } ?? 168
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: Palette.dim]
        let t = track
        let hours = span.end.timeIntervalSince(span.start) / 3600
        let step = Self.tickStep(hours: hours) * 3600
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = step >= 86_400 ? "MMM d" : "HH:mm"
        // The first tick is the first whole step after the start, counted from local midnight.
        let midnight = cal.startOfDay(for: span.start).timeIntervalSince1970
        var tick = midnight + (((span.start.timeIntervalSince1970 - midnight) / step).rounded(.up)) * step
        var lastEnd = t.x - 100
        while tick <= span.end.timeIntervalSince1970 {
            let px = x(Date(timeIntervalSince1970: tick))
            let s = NSAttributedString(string: f.string(from: Date(timeIntervalSince1970: tick)), attributes: dim)
            if px - s.size().width / 2 > lastEnd + 6, px + s.size().width / 2 <= bounds.width {
                s.draw(at: NSPoint(x: px - s.size().width / 2, y: 2))
                lastEnd = px + s.size().width / 2
            }
            Palette.line.setFill()
            NSRect(x: px, y: axisHeight - 3, width: 1, height: 3).fill()
            tick += step
        }
        let head = NSAttributedString(string: "Agent", attributes: dim)
        head.draw(at: NSPoint(x: 0, y: 2))
        let valueHead = NSAttributedString(string: measure == .cost ? "Cost" : "Tokens", attributes: dim)
        valueHead.draw(at: NSPoint(x: bounds.width - valueHead.size().width, y: 2))

        for (i, r) in rows.enumerated() {
            let lr = laneRect(i)
            if selected == i {
                Palette.sel.setFill()
                NSBezierPath(roundedRect: lr, xRadius: 4, yRadius: 4).fill()
                if window?.firstResponder === self {
                    Palette.acc.setStroke()
                    NSBezierPath(roundedRect: lr.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4).stroke()
                }
            }
            let model = r.models.first.map { " · " + UsageLabels.model($0) } ?? ""
            let name = NSMutableParagraphStyle()
            name.lineBreakMode = .byTruncatingTail
            let label = NSAttributedString(string: r.title + model, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: Palette.fg, .paragraphStyle: name])
            label.draw(in: NSRect(x: 4, y: lr.minY + 4, width: labelWidth - 4, height: 16))
            let bar = NSRect(x: t.x, y: lr.minY + 4, width: t.w, height: 16)
            Palette.raise.setFill()
            NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
            let from = x(r.first), to = max(from + 4, x(r.last))
            let b = NSRect(x: from, y: bar.minY, width: min(to - from, t.x + t.w - from), height: bar.height)
            let fill = UsageColor.phase(r.phase)
            if PhaseLook.of(r.phase).hatch {
                drawHatch(in: b, radius: 3, base: fill, line: fill.blended(withFraction: 0.35, of: .white) ?? fill)
            } else {
                fill.setFill()
                NSBezierPath(roundedRect: b, xRadius: 3, yRadius: 3).fill()
            }
            let value = measure == .cost ? (UsageFormat.cost(r.cost) ?? "–") : UsageFormat.tokens(r.tokens.total)
            let vs = NSAttributedString(string: value, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: Palette.fg])
            vs.draw(at: NSPoint(x: bounds.width - vs.size().width, y: lr.minY + 5))
        }
    }

    private func lane(at p: NSPoint) -> Int? {
        let i = Int((p.y - axisHeight) / laneHeight)
        return p.y >= axisHeight && rows.indices.contains(i) ? i : nil
    }

    override func mouseDown(with e: NSEvent) {
        guard let i = lane(at: convert(e.locationInWindow, from: nil)) else { return }
        selected = i
        window?.makeFirstResponder(self)
        needsDisplay = true
        onPick(rows[i].id)
    }

    override func becomeFirstResponder() -> Bool {
        if selected == nil, !rows.isEmpty { selected = 0 }
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 125, 126:
            let d = e.keyCode == 125 ? 1 : -1
            selected = min(rows.count - 1, max(0, (selected ?? (d > 0 ? -1 : rows.count)) + d))
            needsDisplay = true
        case 36, 76, 49:
            if let i = selected { onPick(rows[i].id) }
        default:
            super.keyDown(with: e)
        }
    }

    /// Selects a lane. For tests.
    func select(_ i: Int?) { selected = i }
}

// The letter of a phase in a small square of the phase look.
final class PhaseSquare: NSView {
    private let phase: UsagePhase
    static let side: CGFloat = 14

    init(_ phase: UsagePhase) {
        self.phase = phase
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.side).isActive = true
        heightAnchor.constraint(equalToConstant: Self.side).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let look = PhaseLook.of(phase)
        let fill = UsageColor.phase(phase)
        if look.hatch {
            drawHatch(in: bounds, radius: 4, base: fill, line: fill.blended(withFraction: 0.35, of: .white) ?? fill)
        } else {
            fill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        let ink = look.hatch ? NSColor.black : UsageColor.ink(on: fill)
        let t = NSAttributedString(string: look.letter, attributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .bold), .foregroundColor: ink])
        t.draw(at: NSPoint(x: bounds.midX - t.size().width / 2, y: bounds.midY - t.size().height / 2))
    }
}

// The token mark of a Timeline row: the phase letter and "9.5M tok · $3.34". A press opens the Usage tab at the agent.
final class TokenChip: Chiplet {
    let mark: TokenMark

    init(_ m: TokenMark, onOpen: @escaping () -> Void) {
        mark = m
        super.init(m.text, icon: m.phase.map { PhaseSquare($0) }, color: Palette.fg, onClick: onOpen)
        radius = 10
        toolTip = "Open Usage at this agent"
        setAccessibilityLabel("Token usage: \(m.spoken). Open Usage")
    }
    required init?(coder: NSCoder) { fatalError() }
}

// One row for each item: the item, a phase bar scaled to the largest row, and the value.
final class ItemPhaseBars: NSStackView {
    static let labelWidth: CGFloat = 230, valueWidth: CGFloat = 70

    /// The phases of a row as slices.
    static func slices(_ r: UsageFigures.ItemSplitRow) -> [UsageFigures.PhaseSlice] {
        PhaseLook.order.map { UsageFigures.PhaseSlice(phase: $0, tokens: r.phases[$0] ?? 0, cost: r.phaseCosts[$0] ?? .absent) }
    }

    static func value(_ r: UsageFigures.ItemSplitRow, _ m: UsageMeasure) -> Double { m == .cost ? r.cost.amount ?? 0 : Double(r.tokens) }

    init(_ rows: [UsageFigures.ItemSplitRow], measure: UsageMeasure, go: @escaping (Route) -> Void) {
        super.init(frame: .zero)
        orientation = .vertical
        spacing = 4
        translatesAutoresizingMaskIntoConstraints = false
        let top = rows.map { Self.value($0, measure) }.max() ?? 0
        for r in rows {
            let name = NSTextField.text(r.own || r.key.isEmpty ? r.title : r.key + "  " + r.title, size: 12.5, weight: r.own ? .semibold : .regular,
                                        color: r.isEmpty && !r.own ? Palette.dim : Palette.fg)
            name.toolTip = name.stringValue
            name.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true
            let host = NSView()
            host.translatesAutoresizingMaskIntoConstraints = false
            host.setContentHuggingPriority(.init(1), for: .horizontal)
            host.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            let shown: String
            if r.isEmpty {
                let note = NSTextField.text(r.key.isEmpty ? "" : "No agent recorded for this item.", size: 11.5, color: Palette.dim)
                note.translatesAutoresizingMaskIntoConstraints = false
                host.addSubview(note)
                NSLayoutConstraint.activate([note.leadingAnchor.constraint(equalTo: host.leadingAnchor), note.centerYAnchor.constraint(equalTo: host.centerYAnchor),
                                             host.heightAnchor.constraint(equalToConstant: PhaseBar.height)])
                shown = "–"
            } else {
                let bar = PhaseBar(Self.slices(r), measure: measure)
                host.addSubview(bar)
                let f = top > 0 ? min(1, max(0.04, Self.value(r, measure) / top)) : 1
                NSLayoutConstraint.activate([
                    bar.leadingAnchor.constraint(equalTo: host.leadingAnchor), bar.topAnchor.constraint(equalTo: host.topAnchor),
                    bar.bottomAnchor.constraint(equalTo: host.bottomAnchor), bar.widthAnchor.constraint(equalTo: host.widthAnchor, multiplier: f),
                ])
                shown = (measure == .cost ? UsageFormat.cost(r.cost) : nil) ?? UsageFormat.tokens(r.tokens)
            }
            let value = StatTable.num(shown, color: r.isEmpty ? Palette.dim : Palette.fg)
            value.alignment = .right
            value.widthAnchor.constraint(equalToConstant: Self.valueWidth).isActive = true
            let spoken = r.isEmpty ? "\(r.title): no agent recorded" : "\(r.title): \(UsageFormat.words(r.tokens))"
            let click: (() -> Void)? = r.own || r.key.isEmpty ? nil : { go(.item(r.key, .usage)) }
            let line = Row([name, host, value], height: 30, inset: 4, label: spoken, onClick: click)
            addFull(line)
        }
    }
    required init(coder: NSCoder) { fatalError() }
}

extension StatTable {
    private static func phaseCell(_ r: UsageFigures.ItemSplitRow, _ p: UsagePhase, _ measure: UsageMeasure) -> NSTextField {
        let text: String?
        if measure == .cost { text = (r.phaseCosts[p]).flatMap { $0.amount == nil ? nil : UsageFormat.cost($0) } }
        else { text = r.phases[p].flatMap { $0 > 0 ? UsageFormat.tokens($0) : nil } }
        guard let text else { return StatTable.num("–", color: Palette.dim) }
        // An epic phase on a member row has the mark of its share.
        let epicPhase = [UsagePhase.plan, .specCheck, .orchestration].contains(p)
        return StatTable.num((epicPhase ? r.share.map { $0.text + " " } : nil).map { $0 + text } ?? text, color: Palette.mut)
    }

    /// The table of a parent item or an epic: the item itself, then each sub-item or each item, by phase.
    /// `go` opens the Usage tab of the item of a row. The measured column is bold. `total` adds a total row.
    static func usageItems(title: String, rows: [UsageFigures.ItemSplitRow], measure: UsageMeasure, hasCost: Bool,
                           total: UsageFigures.ItemSplitRow? = nil, go: @escaping (Route) -> Void) -> StatTable {
        var columns: [Column] = [
            .init(title: "Item", right: false), .init(title: "Plan", width: 62), .init(title: "Spec check", width: 76), .init(title: "Work", width: 62),
            .init(title: "Review", width: 62), .init(title: "Orchestration", width: 98), .init(title: "Model", width: 110, right: false),
            .init(title: "Tokens", width: 74),
        ]
        if hasCost { columns.append(.init(title: "Est. cost", width: 84)) }
        func line(_ r: UsageFigures.ItemSplitRow, footer: Bool) -> Line {
            let name = r.own || r.key.isEmpty ? r.title : r.key + "  " + r.title
            let dim = r.isEmpty && !footer
            let item = NSTextField.text(name, size: 12.5, weight: r.own ? .semibold : .regular, color: dim ? Palette.dim : Palette.fg)
            let models = r.models.map(UsageLabels.model).joined(separator: ", ")
            var cells: [NSView] = [item]
            cells += [UsagePhase.plan, .specCheck, .work, .review, .orchestration].map { phaseCell(r, $0, measure) }
            if footer { cells += [NSView()] } else { cells.append(NSTextField.text(models.isEmpty ? "–" : models, size: 12, color: dim ? Palette.dim : Palette.mut)) }
            cells.append(r.isEmpty && !footer ? StatTable.num("–", color: Palette.dim)
                                              : StatTable.num(UsageFormat.tokens(r.tokens), weight: measure == .tokens || footer ? .semibold : .regular))
            var spoken = "\(name): \(r.isEmpty && !footer ? "no agent recorded" : UsageFormat.words(r.tokens))"
            if hasCost {
                let c = r.isEmpty && !footer ? "–" : UsageFormat.cost(r.cost) ?? "–"
                let note = r.isEmpty ? nil : UsageFormat.costNote(r.cost)
                cells.append(StatTable.num(note.map { c + " · " + $0 } ?? c, color: dim ? Palette.dim : Palette.fg,
                                           weight: measure == .cost || footer ? .semibold : .regular))
                if c != "–" { spoken += ", \(c)" }
            }
            let click: (() -> Void)? = r.own || r.key.isEmpty || footer ? nil : { go(.item(r.key, .usage)) }
            return Line(cells: cells, label: spoken, onClick: click)
        }
        return StatTable(title: title, columns: columns, lines: rows.map { line($0, footer: false) }, footer: total.map { line($0, footer: true) })
    }
}
