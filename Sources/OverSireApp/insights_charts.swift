import Cocoa

// A number tile with a caption and a line that compares it with the period before.
final class InsightTile: Row {
    struct Delta: Hashable {
        let text: String
        let color: NSColor
        /// The words for VoiceOver, for example "up 18%, was 7,560".
        let spoken: String
    }

    init(_ value: String, _ caption: String, delta: Delta? = nil, note: String? = nil, captionLines: Int = 2, onClick: (() -> Void)? = nil) {
        let v = NSTextField.text(value, size: 21, weight: .semibold)
        v.font = .monospacedDigitSystemFont(ofSize: 21, weight: .semibold)
        var lines: [NSView] = [v, NSTextField.text(caption, size: 12, color: Palette.mut, lines: captionLines)]
        if let delta { lines.append(NSTextField.text(delta.text, size: 11.5, weight: .medium, color: delta.color)) }
        if let note { lines.append(NSTextField.text(note, size: 11.5, color: Palette.dim, lines: 2)) }
        let col = NSStackView(v: lines, spacing: 2)
        let spoken = [value + " " + caption, delta?.spoken, note].compactMap { $0 }.joined(separator: ", ")
        super.init([col], height: 76, inset: 14, label: spoken, onClick: onClick)
        restFill = Palette.panel
        restBorder = Palette.line
        radius = 10
    }
    required init?(coder: NSCoder) { fatalError() }

    /// One line of tiles with the same height.
    static func line(_ tiles: [InsightTile]) -> NSView {
        let g = Grid(tiles, columns: tiles.count)
        for t in tiles.dropFirst() { t.heightAnchor.constraint(equalTo: tiles[0].heightAnchor).isActive = true }
        return g
    }
}

// A bar with a title and the value as text. The text carries the value; the bar only shows the size.
final class ValueBar: NSStackView {
    init(_ title: String, value: Double, max top: Double, text: String, color: NSColor = Palette.acc, titleWidth: CGFloat = 200) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false
        let name = NSTextField.text(title, size: 12.5)
        name.widthAnchor.constraint(equalToConstant: titleWidth).isActive = true
        let track = Box(fill: Palette.raise, border: Palette.line, radius: 4)
        let bar = Box(fill: color, border: nil, radius: 4)
        track.addSubview(bar)
        NSLayoutConstraint.activate([
            track.heightAnchor.constraint(equalToConstant: 10),
            bar.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            bar.topAnchor.constraint(equalTo: track.topAnchor), bar.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            bar.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: Swift.max(0.005, Swift.min(1, top > 0 ? value / top : 0))),
        ])
        track.setContentHuggingPriority(.init(1), for: .horizontal)
        let v = NSTextField.text(text, size: 12.5, weight: .medium)
        v.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        v.alignment = .right
        v.widthAnchor.constraint(equalToConstant: 110).isActive = true
        [name, track, v].forEach(addArrangedSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(title): \(text)")
    }
    required init(coder: NSCoder) { fatalError() }
}

// Rows of a name and a value, for a short list of facts.
final class FactList: NSStackView {
    init(_ facts: [(String, String)], nameWidth: CGFloat = 220) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        for (name, value) in facts {
            let n = NSTextField.text(name, size: 12.5, color: Palette.mut)
            n.widthAnchor.constraint(equalToConstant: nameWidth).isActive = true
            let v = NSTextField.text(value, size: 12.5, weight: .medium, lines: 0)
            v.setContentHuggingPriority(.init(1), for: .horizontal)
            let line = NSStackView(h: [n, v], spacing: 10, align: .top)
            line.setAccessibilityElement(true)
            line.setAccessibilityRole(.staticText)
            line.setAccessibilityLabel("\(name): \(value)")
            addFull(line)
        }
    }
    required init(coder: NSCoder) { fatalError() }
}

// A small table in a card. The first column takes the free width; the others have a fixed width.
final class StatTable: Card {
    struct Column {
        let title: String
        var width: CGFloat = 70
        var right = true
    }

    struct Line {
        var cells: [NSView]
        var label: String
        var group = false
        var onClick: (() -> Void)?
        /// Nil: `StatTable.height`. A two-line cell needs more.
        var height: CGFloat?
        /// The identifier of the row view. A page finds the row with it.
        var id: String?
        /// The entries of the row menu.
        var menu: (() -> [NSMenuItem])?
    }

    static let height: CGFloat = 32

    /// `footer` is a total row under a line.
    init(title: String?, trailing: [NSView] = [], columns: [Column], lines: [Line], footer: Line? = nil, empty: String = "No data in this period.") {
        super.init(title: title, trailing: trailing, padding: 10, spacing: 0)
        let head = Self.line(columns.map { NSTextField.text($0.title, size: 11, weight: .semibold, color: Palette.dim) }, columns: columns)
        let headRow = Row(head, height: 26, inset: 8)
        headRow.setAccessibilityElement(false)
        add(headRow)
        if lines.isEmpty { add(Padded(NSTextField.text(empty, size: 12.5, color: Palette.dim), vertical: 8, side: 8)) }
        for l in lines {
            let row = Row(Self.line(l.cells, columns: columns), height: l.height ?? Self.height, inset: 8, label: l.label, onClick: l.onClick)
            if l.group { row.restFill = Palette.raise }
            l.id.map { row.identifier = NSUserInterfaceItemIdentifier($0) }
            row.menuItems = l.menu
            add(row)
        }
        if let f = footer {
            let rule = Box(fill: Palette.line, border: nil, radius: 0)
            rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
            add(rule)
            add(Row(Self.line(f.cells, columns: columns), height: f.height ?? Self.height, inset: 8, label: f.label, onClick: f.onClick))
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func line(_ cells: [NSView], columns: [Column]) -> [NSView] {
        cells.enumerated().map { i, v -> NSView in
            guard i > 0, i < columns.count else {
                // The spacer takes the free width, so each row puts the fixed columns at the same place.
                v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
                let box = NSStackView(h: [v, Spacer()], spacing: 0)
                box.setContentCompressionResistancePriority(.init(1), for: .horizontal)
                return box
            }
            let c = columns[i]
            if let t = v as? NSTextField { t.alignment = c.right ? .right : .left }
            let box = NSStackView(h: c.right ? [Spacer(), v] : [v, Spacer()], spacing: 0)
            box.widthAnchor.constraint(equalToConstant: c.width).isActive = true
            return box
        }
    }

    /// A number cell.
    static func num(_ s: String, color: NSColor = Palette.fg, weight: NSFont.Weight = .regular) -> NSTextField {
        let f = NSTextField.text(s, size: 12.5, weight: weight, color: color)
        f.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: weight)
        return f
    }
}

// Bars for each day. The bars of the period before are gray, behind the bars of this period. The top bar has its value.
final class DayBars: NSView {
    struct Day: Hashable {
        let date: String
        let value: Double
        let previous: Double
    }

    private let days: [Day]
    private let unit: String
    private var cells: [NSAccessibilityElement] = []

    init(_ days: [Day], unit: String = "min") {
        self.days = days
        self.unit = unit
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 150).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(unit) each day")
        cells = days.map { d in
            let e = NSAccessibilityElement()
            e.setAccessibilityRole(.staticText)
            e.setAccessibilityLabel("\(d.date): \(InsightsFormat.int(d.value)) \(unit), the period before \(InsightsFormat.int(d.previous))")
            e.setAccessibilityParent(self)
            return e
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityChildren() -> [Any]? { cells }

    private let top: CGFloat = 18, bottom: CGFloat = 18

    private func slot(_ i: Int) -> NSRect {
        let w = bounds.width / CGFloat(max(1, days.count))
        return NSRect(x: CGFloat(i) * w, y: bottom, width: w, height: bounds.height - top - bottom)
    }

    override func layout() {
        super.layout()
        for (i, e) in cells.enumerated() { e.setAccessibilityFrameInParentSpace(slot(i)) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !days.isEmpty else { return }
        let peak = max(1, days.map { max($0.value, $0.previous) }.max() ?? 1)
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: Palette.dim]
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: Palette.fg]
        Palette.line.setFill()
        NSRect(x: 0, y: bottom, width: bounds.width, height: 1).fill()
        let topIndex = days.indices.max { days[$0].value < days[$1].value } ?? 0
        for (i, d) in days.enumerated() {
            let s = slot(i)
            let bw = max(3, s.width * 0.55)
            let h = { (v: Double) in CGFloat(v / peak) * s.height }
            Palette.line.setFill()
            NSBezierPath(roundedRect: NSRect(x: s.midX - bw / 2 + 3, y: bottom, width: bw, height: h(d.previous)), xRadius: 2, yRadius: 2).fill()
            Palette.acc.setFill()
            NSBezierPath(roundedRect: NSRect(x: s.midX - bw / 2 - 1, y: bottom, width: bw, height: max(1, h(d.value))), xRadius: 2, yRadius: 2).fill()
            if i == topIndex {
                let t = NSAttributedString(string: "\(InsightsFormat.int(d.value)) \(unit), \(d.date)", attributes: bold)
                let x = min(max(0, s.midX - t.size().width / 2), bounds.width - t.size().width)
                t.draw(at: NSPoint(x: x, y: bottom + h(d.value) + 2))
            }
        }
        for i in Set([0, days.count / 2, days.count - 1]).sorted() {
            let t = NSAttributedString(string: days[i].date, attributes: label)
            let x = min(max(0, slot(i).midX - t.size().width / 2), bounds.width - t.size().width)
            t.draw(at: NSPoint(x: x, y: 1))
        }
    }
}

// Requests for each hour of the day: 24 cells, darker for more. Each cell has its number, so the shade is not the only signal.
final class HourHeat: NSView {
    private let hours: [Int]
    private(set) var cells: [NSAccessibilityElement] = []

    init(_ hours: [Int]) {
        self.hours = Array((hours + Array(repeating: 0, count: 24)).prefix(24))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 56).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Requests by hour")
        cells = self.hours.enumerated().map { h, n in
            let e = NSAccessibilityElement()
            e.setAccessibilityRole(.staticText)
            e.setAccessibilityLabel("\(h) h: \(n) request\(n == 1 ? "" : "s")")
            e.setAccessibilityParent(self)
            return e
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityChildren() -> [Any]? { cells }

    private func cell(_ h: Int) -> NSRect {
        let w = bounds.width / 24
        return NSRect(x: CGFloat(h) * w + 1, y: 16, width: w - 2, height: bounds.height - 16)
    }

    override func layout() {
        super.layout()
        for (h, e) in cells.enumerated() { e.setAccessibilityFrameInParentSpace(cell(h)) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let peak = Double(max(1, hours.max() ?? 1))
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: Palette.dim]
        for (h, n) in hours.enumerated() {
            let r = cell(h)
            let share = Double(n) / peak
            (n == 0 ? Palette.raise : Palette.acc.withAlphaComponent(0.15 + 0.85 * share)).setFill()
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            Palette.line.setStroke()
            NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3).stroke()
            let ink = share > 0.55 ? NSColor.white : Palette.fg
            let t = NSAttributedString(string: "\(n)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: ink])
            if t.size().width < r.width { t.draw(at: NSPoint(x: r.midX - t.size().width / 2, y: r.midY - t.size().height / 2)) }
        }
        for h in [0, 12, 23] {
            let t = NSAttributedString(string: "\(h) h", attributes: dim)
            let x = min(max(0, cell(h).midX - t.size().width / 2), bounds.width - t.size().width)
            t.draw(at: NSPoint(x: x, y: 0))
        }
    }
}
