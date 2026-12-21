import Cocoa
import OverSireCore

/// The facts of one plan item, for the tip and the selected item panel. The text follows Map.dc.html.
struct PlanItemFacts {
    struct Link {
        let key: String
        /// "426 Keyboard review"
        let label: String
        /// "Cloud store · ○ ready". The epic shows only when it is not the epic of the item.
        let sub: String
    }

    let key: String
    let epic: EpicID?
    let epicName: String?
    let title: String
    let stateText: String
    let stateColor: NSColor
    let dates: String
    let question: String?
    let waits: [Link]
    let blocks: [Link]
    let why: String
    /// Nil when the item is not on the critical path, or the toolbar hides the path.
    let critical: String?
    let epicWhy: String?
    /// "◆ critical" or "slack 3 d". Empty when the item has no slot.
    let slack: String
    /// "part of 433" for a sub-item.
    let parent: String?
    /// "Dec 20 – Dec 21": the forecast span, in the app date format.
    let forecast: String
    /// The items that wait on this item through other items.
    let unblocksLater: Int
    /// The items of other projects that wait on this item.
    let unblocksOutside: [Link]
    /// The item waits on an item of another project. The forecast does not count that item.
    let waitsOutside: Bool

    init?(key raw: String, model m: PlanModel, showCritical: Bool) {
        let k = raw.uppercased()
        guard let n = m.graph.nodes[k] else { return nil }
        let slot = m.schedule.slots[k]
        let deps = m.graph.dependents(of: k)
        key = k
        epic = n.epic
        epicName = n.epic.map(m.name)
        title = n.title
        (stateText, stateColor) = Self.state(n, m)

        if let slot {
            let d = slot.days, span = "\(d) day\(d == 1 ? "" : "s")"
            dates = n.started ? "Started \(m.date(slot.start)) · ends \(m.date(slot.end - 1)) · \(span)"
                              : "\(m.date(slot.start)) → \(m.date(slot.end - 1)) · \(span)"
        } else {
            dates = n.state == .done ? "Done" : "Not scheduled"
        }
        // The span of the forecast. Its start can be before today for a started item.
        forecast = slot.map { "\(m.date($0.start)) – \(m.date($0.end - 1))" } ?? dates
        slack = slot.map { $0.critical ? "◆ critical" : "slack \($0.slack) d" } ?? ""
        question = n.state == .input ? m.signals.input[k].flatMap { $0.isEmpty ? nil : $0 } : nil

        func link(_ x: String) -> Link {
            let other = m.graph.nodes[x]?.epic
            let ep = other != nil && other != n.epic ? m.name(other!) + " · " : (other == nil ? "other project · " : "")
            let title = m.graph.nodes[x]?.title
            let tail = other == nil ? (n.unknown.contains(x) ? "state unknown" : "open") : m.state(x).text
            return Link(key: x, label: m.short(x) + (title.map { " " + $0 } ?? ""), sub: ep + tail)
        }
        waits = (n.blockers + n.external).map(link)
        blocks = deps.map(link)
        unblocksOutside = n.outsideDependents.map {
            Link(key: $0, label: m.short($0) + (m.outsideTitle($0).map { " " + $0 } ?? ""), sub: "other project · " + m.outsideState($0))
        }
        parent = n.parent.map { "part of " + m.short($0) }
        unblocksLater = max(0, m.graph.downstream(of: k).count - deps.count)
        waitsOutside = !n.external.isEmpty

        let epics = Set(deps.compactMap { m.graph.nodes[$0]?.epic })
        var why = deps.isEmpty ? "Nothing waits on it."
            : "It unblocks \(deps.count) item\(deps.count == 1 ? "" : "s")" + (epics.count > 1 ? " in \(epics.count) epics." : ".")
        if let slot {
            why += slot.critical ? " No slack." : " It can slip \(slot.slack) day\(slot.slack == 1 ? "" : "s") with no delay to the end."
        }
        self.why = why

        let end = m.date(m.schedule.end - 1)
        if showCritical, let slot, slot.critical {
            if !n.started && n.blockers.isEmpty {
                let planned = n.epic.flatMap(m.epic)?.state == .planned
                critical = "Start of the critical path." + (planned ? " Its epic is planned, but start this item now." : " Start it first.")
            } else if deps.isEmpty {
                critical = "End of the critical path. It sets the end date: \(end)."
            } else {
                critical = "On the critical path. Each day of delay here moves the end (\(end)) by 1 day."
            }
        } else {
            critical = nil
        }
        epicWhy = n.epic.map { id in
            m.name(id) + ": " + (m.status(id) ?? "No goal yet.")
                + (deps.contains { m.graph.nodes[$0]?.epic != id } ? " Other epics need this item too." : "")
        }
    }

    /// The long state text: "● Working · claude", "⏸ Waits for 421, 440", "◌ No spec yet. Plan it first."
    private static func state(_ n: PlanNode, _ m: PlanModel) -> (String, NSColor) {
        let color = m.state(n.key).color
        switch n.state {
        case .done: return ("✓ Done", color)
        case .working: return ("● Working" + (m.signals.working[n.key].map { " · " + $0 } ?? ""), color)
        case .input: return ("▲ Needs your answer", color)
        default: break
        }
        if n.hasOpenBlocker { return ("⏸ Waits for " + (n.blockers + n.external).map(m.short).joined(separator: ", "), color) }
        return n.state == .nospec ? ("◌ No spec yet. Plan it first.", color) : ("○ Ready to start", color)
    }
}

/// The facts of an item of another project on the Map: a blocker or a dependent of an item of the project.
struct PlanOutsideFacts {
    /// The text of the callout of an item that waits on another project.
    static let waitsNote = "Waits on another project. The forecast does not count it."

    let key: String
    /// The title of the project, or the prefix of the key when no snapshot is loaded.
    let project: String
    let title: String?
    /// The status name, or "state unknown".
    let state: String
    /// A loaded snapshot holds the item.
    let watched: Bool
    /// The nodes of the project that wait on the item.
    let blocks: [String]
    /// The nodes of the project that the item waits on.
    let waitsOn: [String]

    /// Nil for a node of the project, or for a key that has no link to the project.
    init?(key: String, model m: PlanModel) {
        let k = key.uppercased()
        guard m.graph.nodes[k] == nil else { return nil }
        blocks = m.graph.order.filter { m.graph.nodes[$0]?.external.contains(k) == true }
        waitsOn = m.graph.order.filter { m.graph.nodes[$0]?.outsideDependents.contains(k) == true }
        let found = m.outsideItem(k)
        guard found != nil || !blocks.isEmpty || !waitsOn.isEmpty else { return nil }
        self.key = k
        project = found?.snap.summary.title ?? String(k.prefix { $0 != "-" })
        title = found?.item.title
        state = m.outsideState(k)
        watched = found != nil
    }

    /// A link to a node of the project, for the tip: "433 Conflict rules · Cloud store · ⏸ waits for 432".
    func link(_ x: String, _ m: PlanModel) -> PlanItemFacts.Link {
        let n = m.graph.nodes[x]!
        return PlanItemFacts.Link(key: x, label: m.short(x) + " " + n.title, sub: (n.epic.map { m.name($0) + " · " } ?? "") + m.state(x).text)
    }
}

/// The key of an item with a copy word: "OVERSIRE-421 Copy". A click copies the key and shows "Copied ✓".
final class PlanKeyButton: Box {
    private let key: String
    private let word = NSTextField.text("Copy", size: 10.5, color: Palette.dim)

    init(_ key: String) {
        self.key = key
        super.init(fill: Palette.sel, border: Palette.line, radius: 5)
        let k = NSTextField.text(key, size: 11, color: Palette.fg, mono: true)
        k.setContentCompressionResistancePriority(.required, for: .horizontal)
        word.setContentCompressionResistancePriority(.required, for: .horizontal)
        let s = NSStackView(h: [k, word], spacing: 6)
        addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7), s.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            s.topAnchor.constraint(equalTo: topAnchor, constant: 2), s.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Copy \(key)")
        toolTip = "Copy \(key)"
    }
    required init?(coder: NSCoder) { fatalError() }

    func copyKey() {
        RowActions.copy(key)
        word.stringValue = "Copied ✓"
        word.textColor = Palette.ok
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            self?.word.stringValue = "Copy"
            self?.word.textColor = Palette.dim
        }
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { copyKey() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func accessibilityPerformPress() -> Bool { copyKey(); return true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode) { copyKey() } else { super.keyDown(with: event) }
    }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}

/// The parts that the tip and the panel share.
enum PlanItemKit {
    static func epicChip(_ name: String) -> NSView {
        let c = Chiplet(name, symbol: "circle.fill", color: EpicColor.accent, fill: EpicColor.accent.withAlphaComponent(0.14))
        c.border = nil
        c.radius = 9
        return c
    }

    /// A label of 64 points and a value: "State  ● Working · claude".
    static func row(_ label: String, _ value: NSView, width: CGFloat) -> NSView {
        let l = NSTextField.text(label, size: 12, color: Palette.dim)
        l.widthAnchor.constraint(equalToConstant: 64).isActive = true
        value.widthAnchor.constraint(equalToConstant: width - 72).isActive = true
        return NSStackView(h: [l, value], spacing: 8, align: .top)
    }

    static func wrap(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = Palette.fg, width: CGFloat) -> NSTextField {
        wrap(NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]), width: width)
    }

    static func wrap(_ s: NSAttributedString, width: CGFloat) -> NSTextField {
        let t = NSTextField.text("", size: 12, color: Palette.fg, lines: 0)
        t.attributedStringValue = s
        t.preferredMaxLayoutWidth = width
        t.setContentCompressionResistancePriority(.required, for: .vertical)
        return t
    }

    /// The forecast line of the tip: "Dec 20 – Dec 21 · slack 3 d". A critical item shows "◆ critical" in the color of the path.
    static func forecast(_ f: PlanItemFacts, width: CGFloat) -> NSView {
        let font = NSFont.systemFont(ofSize: 12)
        let line = NSMutableAttributedString(string: f.forecast, attributes: [.font: font, .foregroundColor: Palette.fg])
        if !f.slack.isEmpty {
            line.append(NSAttributedString(string: " · ", attributes: [.font: font, .foregroundColor: Palette.dim]))
            line.append(NSAttributedString(string: f.slack, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                                                          .foregroundColor: f.slack.hasPrefix("◆") ? PlanColor.critical : Palette.fg]))
        }
        return wrap(line, width: width)
    }

    /// The ◆ box or the ▲ box: a glyph and the text on a tint.
    static func callout(_ glyph: String, _ text: String, color: NSColor, width: CGFloat) -> NSView {
        let box = Box(fill: color.withAlphaComponent(0.12), border: nil, radius: 6)
        let g = NSTextField.text(glyph, size: 12, color: color)
        g.setContentCompressionResistancePriority(.required, for: .horizontal)
        let t = wrap(text, size: 12, color: color, width: width - 16 - 18)
        let s = NSStackView(h: [g, t], spacing: 6, align: .top)
        box.addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8), s.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -8),
            s.topAnchor.constraint(equalTo: box.topAnchor, constant: 6), s.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
        ])
        box.widthAnchor.constraint(equalToConstant: width).isActive = true
        box.setAccessibilityElement(true)
        box.setAccessibilityRole(.staticText)
        box.setAccessibilityLabel(text)
        return box
    }

    /// The Waits for or Blocks list. A click on a link jumps to that item. `later` adds "+N later" for the items that wait through other items.
    static func links(_ links: [PlanItemFacts.Link], none: String, width: CGFloat, later: Int = 0, jump: @escaping (String) -> Void) -> NSView {
        guard !links.isEmpty else { return wrap(none, size: 12, color: Palette.mut, width: width) }
        let col = NSStackView(v: [], spacing: 2)
        for l in links {
            let b = ActionButton(l.label, style: .link) { jump(l.key) }
            let t = NSMutableAttributedString(string: l.label + " ", attributes: [.foregroundColor: Palette.acc, .font: NSFont.systemFont(ofSize: 12)])
            t.append(NSAttributedString(string: l.sub, attributes: [.foregroundColor: Palette.dim, .font: NSFont.systemFont(ofSize: 12)]))
            b.attributedTitle = t
            b.truncates()
            b.alignment = .left
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            b.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
            b.setAccessibilityLabel("Go to \(l.key) \(l.label), \(l.sub)")
            col.addArrangedSubview(b)
        }
        if later > 0 { col.addArrangedSubview(wrap("+\(later) later", size: 12, color: Palette.dim, width: width)) }
        return col
    }
}

/// The tip of a plan item, an item of another project or a group (the done items, an epic bar). It stays open while the
/// pointer is on it.
final class PlanItemTip: Box {
    enum Content: Equatable {
        case item(String)
        /// A blocker or a dependent of the project, by key.
        case outside(String)
        /// An epic chip, a progress text, a title, a body and one labeled row.
        case group(epic: String, progress: String, title: String, body: String, row: String, value: String, valueColor: NSColor)
    }

    static let width: CGFloat = 300
    let content: Content
    var onHover: (Bool) -> Void = { _ in }
    private var tracking: NSTrackingArea?

    init(_ content: Content, model: PlanModel, showCritical: Bool, jump: @escaping (String) -> Void) {
        self.content = content
        super.init(fill: Palette.raise, border: Palette.line, radius: 10)
        translatesAutoresizingMaskIntoConstraints = true
        shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 16
            s.shadowOffset = NSSize(width: 0, height: -6)
            s.shadowColor = NSColor.black.withAlphaComponent(0.45)
            return s
        }()
        let w = Self.width - 28
        let col = NSStackView(v: [], spacing: 8)
        /// The rule and the hint at the end of an item tip.
        func footer() {
            let rule = Box(fill: Palette.line, border: nil, radius: 0)
            rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
            rule.widthAnchor.constraint(equalToConstant: w).isActive = true
            col.addArrangedSubview(rule)
            col.addArrangedSubview(PlanItemKit.wrap("Click the key to copy it. Click a link to go to that item.", size: 11, color: Palette.dim, width: w))
        }
        switch content {
        case .item(let key):
            guard let f = PlanItemFacts(key: key, model: model, showCritical: showCritical) else { break }
            var head: [NSView] = [PlanKeyButton(f.key)]
            if let e = f.epicName { head.append(PlanItemKit.epicChip(e)) }
            if let p = f.parent { head.append(NSTextField.text(p, size: 12, color: Palette.mut)) }
            col.addArrangedSubview(NSStackView(h: head + [Spacer()], spacing: 8))
            col.addArrangedSubview(PlanItemKit.wrap(f.title, size: 14, weight: .bold, width: w))
            col.addArrangedSubview(PlanItemKit.row("State", PlanItemKit.wrap(f.stateText, size: 12, color: f.stateColor, width: w - 72), width: w))
            col.addArrangedSubview(PlanItemKit.row("Forecast", PlanItemKit.forecast(f, width: w - 72), width: w))
            if let q = f.question { col.addArrangedSubview(PlanItemKit.callout("▲", q, color: Palette.warn, width: w)) }
            col.addArrangedSubview(PlanItemKit.row("Waits for", PlanItemKit.links(f.waits, none: "Nothing. It can start now.", width: w - 72, jump: jump), width: w))
            col.addArrangedSubview(PlanItemKit.row("Blocks", PlanItemKit.links(f.blocks + f.unblocksOutside, none: "Nothing.", width: w - 72, later: f.unblocksLater, jump: jump), width: w))
            if f.waitsOutside { col.addArrangedSubview(PlanItemKit.callout("▲", PlanOutsideFacts.waitsNote, color: Palette.warn, width: w)) }
            if let c = f.critical { col.addArrangedSubview(PlanItemKit.callout("◆", c, color: PlanColor.critical, width: w)) }
            footer()
            setAccessibilityLabel("\(f.key), \(f.title). \(f.stateText). \(f.forecast), \(f.slack). \(f.why)")
        case .outside(let key):
            guard let f = PlanOutsideFacts(key: key, model: model) else { break }
            let none = "No item of \(model.ident.uppercased())."
            col.addArrangedSubview(NSStackView(h: [PlanKeyButton(f.key), Chiplet("↗ " + f.project, color: Palette.mut), Spacer()], spacing: 8))
            col.addArrangedSubview(PlanItemKit.wrap(f.title ?? "Item of another project", size: 14, weight: .bold, width: w))
            col.addArrangedSubview(PlanItemKit.row("State", PlanItemKit.wrap(f.state, size: 12, color: f.watched ? Palette.fg : Palette.dim, width: w - 72), width: w))
            col.addArrangedSubview(PlanItemKit.row("Blocks", PlanItemKit.links(f.blocks.map { f.link($0, model) }, none: none, width: w - 72, jump: jump), width: w))
            col.addArrangedSubview(PlanItemKit.row("Waits on", PlanItemKit.links(f.waitsOn.map { f.link($0, model) }, none: none, width: w - 72, jump: jump), width: w))
            // An external blocker ends today, so the forecast of the project does not wait for it.
            if !f.blocks.isEmpty {
                col.addArrangedSubview(PlanItemKit.callout("↗", "The forecast of \(model.ident.uppercased()) does not wait for this item of another project. It counts it as done today.",
                                                           color: Palette.mut, width: w))
            }
            footer()
            setAccessibilityLabel("\(f.key), \(f.title ?? "item"), \(f.project), \(f.state)")
        case let .group(epic, progress, title, body, row, value, valueColor):
            col.addArrangedSubview(NSStackView(h: [PlanItemKit.epicChip(epic), NSTextField.text(progress, size: 11, color: Palette.dim), Spacer()], spacing: 8))
            col.addArrangedSubview(PlanItemKit.wrap(title, size: 14, weight: .bold, width: w))
            if !body.isEmpty { col.addArrangedSubview(PlanItemKit.wrap(body, size: 12, color: Palette.mut, width: w)) }
            col.addArrangedSubview(PlanItemKit.row(row, PlanItemKit.wrap(value, size: 12, color: valueColor, width: w - 72), width: w))
            setAccessibilityLabel("\(epic), \(title). \(body)")
        }
        addSubview(col)
        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), col.widthAnchor.constraint(equalToConstant: w),
            col.topAnchor.constraint(equalTo: topAnchor, constant: 12),
        ])
        layoutSubtreeIfNeeded()
        frame.size = NSSize(width: Self.width, height: ceil(col.fittingSize.height) + 24)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityRoleDescription("tip")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
}

/// Shows one PlanItemTip in a container view, near a target rect in container points. The tip stays while the pointer
/// is on the target or on the tip, and goes 0.22 s after the pointer leaves both.
final class PlanTipPresenter {
    private weak var container: NSView?
    private(set) var tip: PlanItemTip?
    private var hideWork: DispatchWorkItem?
    /// A shot keeps its tip: the real pointer can pass over the window.
    var pinned = false

    init(container: NSView) { self.container = container }

    var content: PlanItemTip.Content? { tip?.content }

    func show(_ content: PlanItemTip.Content, model: PlanModel, showCritical: Bool, near rect: NSRect, jump: @escaping (String) -> Void) {
        guard let c = container else { return }
        hold()
        if tip?.content != content {
            tip?.removeFromSuperview()
            let t = PlanItemTip(content, model: model, showCritical: showCritical, jump: jump)
            t.onHover = { [weak self] inside in inside ? self?.hold() : self?.release() }
            c.addSubview(t, positioned: .above, relativeTo: nil)
            tip = t
        }
        guard let t = tip else { return }
        let size = t.frame.size, b = c.bounds
        // Top of the target, measured from the top of the container.
        let top = c.isFlipped ? rect.minY : b.height - rect.maxY
        let bottom = top + rect.height
        var y = top < b.height * 0.48 ? bottom + 8 : top - 8 - size.height
        y = min(max(4, y), max(4, b.height - size.height - 4))
        let x = min(max(4, rect.minX - 4), max(4, b.width - size.width - 4))
        t.frame.origin = NSPoint(x: x, y: c.isFlipped ? y : b.height - y - size.height)
    }

    func hold() {
        hideWork?.cancel()
        hideWork = nil
    }

    func release() {
        guard !pinned else { return }
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: w)
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        tip?.removeFromSuperview()
        tip = nil
    }
}
