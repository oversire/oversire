import AppKit
import OverSireCore

// ┊ OVERSIRE-702 One artifact of the ticket panel: what it is, where it goes, and its state ┊

/// What the ticket panel shows for one artifact (OVERSIRE-702). The glyph and the word name the target, the symbol and
/// the text name the state: color is never the only signal.
struct ArtifactRowModel: Hashable {
    enum Button: Hashable {
        case view, open, openLocal, copyLink, share

        var title: String {
            switch self {
            case .view: return "Open in OverSire"
            case .open: return "Open"
            case .openLocal: return "Open local"
            case .copyLink: return "Copy link"
            case .share: return "Share…"
            }
        }

        /// The accessibility label of the button of an artifact.
        func label(_ name: String) -> String {
            switch self {
            case .view: return "Open \(name) in OverSire"
            case .open: return "Open \(name)"
            case .openLocal: return "Open the local copy of \(name)"
            case .copyLink: return "Copy the link of \(name)"
            case .share: return "Share \(name)…"
            }
        }
    }

    /// One target of Move to…: its raw target and its title. This Mac is `mac`.
    struct MoveTarget: Hashable {
        let target: String
        let title: String
    }
    enum MenuItem: Hashable { case moveTo([MoveTarget]), publishAgain, showVersions, copyTailnetLink, copyPath }

    /// The target chip: the letter of the target, its word and its Okabe-Ito color.
    struct Chip: Hashable {
        let glyph: String
        let word: String
        let hex: UInt32
        var color: NSColor { ArtifactRowModel.color(hex) }
    }

    /// The state line: the symbol, the text and the tone of the symbol.
    struct State: Hashable {
        let symbol: String
        let text: String
        let tone: Tone

        static func == (l: State, r: State) -> Bool {
            l.symbol == r.symbol && l.text == r.text && l.tone.symbol == r.tone.symbol && l.tone.word == r.tone.word
        }
        func hash(into h: inout Hasher) {
            h.combine(symbol)
            h.combine(text)
            h.combine(tone.symbol)
            h.combine(tone.word)
        }
    }

    let row: ArtifactRow
    let name: String
    let kindGlyph: String
    let kindWord: String
    let chip: Chip
    let state: State
    let buttons: [Button]
    let menu: [MenuItem]
    /// `row.path` on this machine, else `<machine>:<path>`.
    let copyPath: String
    let accessibilityLabel: String

    /// `targets` is the popup model of the project with `current` set to the target of the row: its titles name the
    /// target, and Move to lists each other target.
    init(_ row: ArtifactRow, thisMachine: String, targets: ArtifactsPopupModel) {
        self.row = row
        name = row.name
        (kindGlyph, kindWord) = row.kind.map(Self.kind) ?? ("", "")
        chip = Self.chip(row.target, word: targets.title(for: row.target))
        state = Self.state(row, targets: targets)
        buttons = Self.buttons(row, thisMachine: thisMachine)
        var moves: [MoveTarget] = []
        for (t, title) in zip(targets.targets, targets.titles) {
            let target = t ?? "mac"
            if target != row.target { moves.append(MoveTarget(target: target, title: title)) }
        }
        menu = [.moveTo(moves), .publishAgain, .showVersions] + (row.copy == nil ? [] : [.copyTailnetLink])
            + (row.path == nil ? [] : [.copyPath])
        copyPath = row.path.map { row.machine == thisMachine ? $0 : "\(row.machine):\($0)" } ?? ""
        accessibilityLabel = [row.name, kindWord, chip.word, state.text].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The glyph and the word of the kind of the bundle.
    static func kind(_ k: String) -> (glyph: String, word: String) {
        switch k {
        case "html": return ("</>", "HTML")
        case "react": return ("</>", "React")
        case "doc": return ("¶", "Doc")
        case "canvas": return ("▦", "Canvas")
        case "design-system": return ("◐", "Design system")
        case "report": return ("▤", "Report")
        case let other: return ("•", other.prefix(1).uppercased() + other.dropFirst())
        }
    }

    /// The chip of a target. This Mac is sky blue and Claude orange (Okabe-Ito).
    static func chip(_ target: String, word: String) -> Chip {
        switch target {
        case "mac": return Chip(glyph: "M", word: word, hex: 0x56B4E9)
        case let t where t.hasPrefix("claude:"): return Chip(glyph: "C", word: word, hex: 0xE69F00)
        default: return Chip(glyph: "?", word: word, hex: 0x999999)
        }
    }

    static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// The state line, by the first rule that matches: no version yet, refused, failed, waiting, private, static,
    /// then published. A copy the daemon could not check says so, and the comments of the artifact count at the end.
    static func state(_ row: ArtifactRow, targets: ArtifactsPopupModel) -> State {
        guard let c = row.copy else {
            return State(symbol: "circle.dashed", text: "No version yet", tone: Tone(symbol: "circle.dashed", color: Palette.mut, word: "No version yet"))
        }
        let reason = c.reason.map { " · \($0)" } ?? ""
        let tone: Tone
        var text: String
        switch c.state {
        case .refused:
            tone = Tone(symbol: "nosign", color: Palette.bad, word: "Not published")
            text = "Not published" + reason
        case .failed:
            tone = Tone(symbol: "xmark.circle.fill", color: Palette.bad, word: "Failed")
            text = "Failed" + reason
        case .waiting:
            tone = Tone(symbol: "clock", color: Palette.warn, word: "Waiting")
            text = "Waiting for \(targets.title(for: row.target)) · v\(c.version)" + reason
        case .published:
            if c.isPrivate == true {
                tone = Tone(symbol: "lock.fill", color: Palette.acc, word: "Private")
                text = "Private · share in claude.ai · v\(c.version)"
            } else if c.isStatic == true {
                tone = Tone(symbol: "doc.text", color: Palette.acc, word: "Static copy")
                text = "Static copy · v\(c.version) · the charts do not update on Claude"
            } else {
                tone = Tone(symbol: "checkmark.circle.fill", color: Palette.ok, word: "Published")
                text = "Published · v\(c.version)" + (row.target.hasPrefix("claude:") ? " · shared with the org" : "")
            }
        }
        if c.isUnchecked == true { text += " · account not checked" }
        if row.comments > 0 { text += " · \(row.comments) comment\(row.comments == 1 ? "" : "s")" }
        return State(symbol: tone.symbol, text: text, tone: tone)
    }

    /// The buttons: Open in OverSire when the artifact has a link that loads here, then Open and Copy link for a
    /// shared page on Claude, Open for a static copy or This Mac, Open local while the copy waits or did not go, and
    /// Share for a private page.
    static func buttons(_ row: ArtifactRow, thisMachine: String) -> [Button] {
        var out: [Button] = []
        if ArtifactViewerWindow.url(for: row, version: nil, thisMachine: thisMachine) != nil { out.append(.view) }
        guard let c = row.copy else { return out }
        switch c.state {
        case .waiting, .refused, .failed: return out + [.openLocal]
        case .published:
            if c.isStatic == true || row.target == "mac" { return out + [.open] }
            if c.isPrivate == true { return out + [.share] }
            return out + [.open, .copyLink]
        }
    }
}

/// A filled circle with the letter of the target, in the color of the target. The word next to it names the target.
final class TargetDot: NSView {
    private let color: NSColor
    private let glyph: String

    init(_ chip: ArtifactRowModel.Chip) {
        color = chip.color
        glyph = chip.glyph
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 14).isActive = true
        heightAnchor.constraint(equalToConstant: 14).isActive = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .bold),
                                                    .foregroundColor: NSColor.black.withAlphaComponent(0.75)]
        let size = (glyph as NSString).size(withAttributes: attrs)
        (glyph as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }
}

/// One artifact row: the kind, the name and the target chip, the state under them, the buttons and the ⋯ menu at the right.
/// The row is one accessibility element that names the artifact; Space opens the menu.
final class ArtifactRowView: Box {
    private let more: ActionButton

    init(_ m: ArtifactRowModel, actions: ArtifactActions) {
        more = ActionButton("", symbol: "ellipsis")
        super.init(fill: nil, border: nil, radius: 6)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(m.accessibilityLabel)

        let kind = Self.label(m.kindGlyph, size: 12, weight: .semibold, color: Palette.mut, mono: true)
        let name = Self.label(m.name, size: 13, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.toolTip = m.name
        let chip = NSStackView(h: [TargetDot(m.chip), Self.label(m.chip.word, size: 12, weight: .medium, color: m.chip.color)], spacing: 5)
        chip.setAccessibilityElement(false)
        more.setAccessibilityLabel("More for \(m.name)")
        more.toolTip = "Move to… · Publish again · Show versions · Copy tailnet link · Copy the bundle path"
        more.onClick = { [weak more] in
            guard let more else { return }
            Self.showMenu(m, from: more, actions: actions)
        }
        var trailing: [NSView] = m.buttons.map { Self.button($0, of: m, actions: actions) }
        trailing.append(more)
        let head = NSStackView(h: [kind, name, chip, Spacer()] + trailing, spacing: 8)
        let line = NSStackView(h: [Glyph(m.state.symbol, color: m.state.tone.color, size: 11),
                                   Self.label(m.state.text, size: 12, color: Palette.mut, lines: 2)], spacing: 5)
        line.alignment = .top
        let body = NSStackView(v: [head, line], spacing: 4)
        addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            body.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            head.widthAnchor.constraint(equalTo: body.widthAnchor),
            line.widthAnchor.constraint(equalTo: body.widthAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func label(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = Palette.fg,
                              lines: Int = 1, mono: Bool = false) -> NSTextField {
        let f = NSTextField.text(s, size: size, weight: weight, color: color, lines: lines, mono: mono)
        f.setAccessibilityElement(false)
        return f
    }

    private static func button(_ b: ArtifactRowModel.Button, of m: ArtifactRowModel, actions: ArtifactActions) -> ActionButton {
        let a: ActionButton
        switch b {
        case .view: a = ActionButton(b.title, style: .link) { actions.view(m.row) }
        case .open: a = ActionButton(b.title, style: .link) { actions.open(m.row) }
        case .openLocal: a = ActionButton(b.title, style: .link) { actions.openLocal(m.row) }
        case .copyLink: a = ActionButton(b.title, style: .link) { actions.copyLink(m.row) }
        case .share: a = ActionButton(b.title, style: .link) { Task { await actions.share(m.row) } }
        }
        a.setAccessibilityLabel(b.label(m.name))
        return a
    }

    /// The ⋯ menu: Move to… (each other target), Publish again, Show versions and Copy the bundle path.
    private static func showMenu(_ m: ArtifactRowModel, from view: NSView, actions: ArtifactActions) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in m.menu {
            switch item {
            case .moveTo(let list):
                let move = NSMenuItem(title: "Move to…", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.autoenablesItems = false
                for t in list { sub.addItem(ClosureItem(t.title) { Task { await actions.move(m.row, to: t.target) } }) }
                move.submenu = sub
                menu.addItem(move)
            case .publishAgain: menu.addItem(ClosureItem("Publish again") { Task { await actions.publishAgain(m.row) } })
            case .showVersions: menu.addItem(ClosureItem("Show versions") { Task { await actions.showVersions(m.row, from: view) } })
            case .copyTailnetLink: menu.addItem(ClosureItem("Copy tailnet link") { Task { await actions.copyTailnetLink(m.row) } })
            case .copyPath: menu.addItem(ClosureItem("Copy the bundle path") { actions.copyPath(m.row) })
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 3), in: view)
    }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        // Space, Return and Enter open the menu, as for a Row.
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 { more.onClick?(); return }
        super.keyDown(with: event)
    }
    override func accessibilityPerformShowMenu() -> Bool {
        more.onClick?()
        return true
    }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}

/// The Artifacts card of the ticket panel (OVERSIRE-702): a title, one row for each artifact, and a note when a read failed.
final class ArtifactsCard: Box {
    init(key: String, rows: [ArtifactRowModel], error: String?, actions: ArtifactActions) {
        super.init(fill: Palette.panel, border: Palette.line, radius: 10)
        let body = NSStackView(v: [], spacing: 2)
        body.addFull(SectionTitle("Artifacts", count: rows.count))
        for m in rows { body.addFull(ArtifactRowView(m, actions: actions)) }
        if let error {
            body.addFull(NSTextField.text("The artifacts did not load from \(error). The app tries again at the next change.",
                                          size: 12, color: Palette.bad, lines: 2))
        }
        addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            body.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Artifacts of \(key)")
    }
    required init?(coder: NSCoder) { fatalError() }
}
