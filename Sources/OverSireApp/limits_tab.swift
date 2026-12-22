import Cocoa
import OverSireCore

// ─── Limits tab ──────────────────────────────────────────────────────────────
// One card for each agent account of the group (OVERSIRE-844). The data comes from LimitsBook.
// Each level has a shape and a word. Color is never the only signal.

func limitColor(_ l: AgentLimitLevel) -> NSColor {
    switch l {
    case .ok: return Palette.ok
    case .warn: return Palette.warn
    case .high, .reached: return Palette.bad
    default: return Palette.dim
    }
}

extension TabVC {
    static let limitsAckNote = "Acknowledge removes the mark from the tab and the menu bar light. "
        + "The mark comes back when the account goes to a higher level, or when the window resets and reaches the level again."

    func buildLimitsContent(_ w: CGFloat) -> [NSView] { limitsRows(limits, w: w, small: false) }
}

/// The rows of a Limits tab. `small` is the small popover: short cards, no sessions, and one line for the accounts with no numbers.
@MainActor
func limitsRows(_ book: LimitsBook, w: CGFloat, small: Bool) -> [NSView] {
    let board = book.board
    let inset: CGFloat = small ? 4 : 16
    let machines: (title: String, run: () -> Void) = ("Machines ›", { (NSApp.delegate as? GHActionsBar)?.open(.settings(.machines)) })
    switch book.status {
    case .noDaemon:
        return [LimitsNoticeRow(book.status.text ?? "", icon: "desktopcomputer", button: machines, w: w)]
    case .oldHome:
        return [LimitsNoticeRow(book.status.text ?? "", icon: "arrow.up.circle", button: machines, w: w)]
    case .homeOffline where book.page == nil:
        return [LimitsNoticeRow(book.status.text ?? "", icon: "wifi.slash", button: nil, w: w)]
    case .failed where book.page == nil:
        return [LimitsNoticeRow(book.status.text ?? "", icon: "exclamationmark.triangle", button: nil, w: w)]
    case .idle where book.page == nil, .loading where book.page == nil:
        return [LoadingRow(w: w)]
    default:
        break
    }

    var problem: String?
    switch book.status {
    case .homeOffline, .failed: problem = book.status.text
    default: problem = book.lastError
    }
    let cards = small ? board.cards.filter { !$0.windows.isEmpty } : board.cards
    var rows: [NSView] = [
        LimitsHeaderRow(count: board.cards.count, readAt: board.readAt ?? book.loadedAt, home: small ? nil : board.home, status: book.status,
                        error: problem, canAckAll: board.worstOpen != nil, w: w, inset: inset) { Task { _ = await book.acknowledgeAll() } },
    ]
    if let header = board.paceHeader {
        rows.append(LimitsPaceRow(header, legend: board.paceSettings?.on == true, w: w, inset: inset) { (NSApp.delegate as? GHActionsBar)?.open(.settings(.agents, tab: .pacing)) })
    }
    for c in cards {
        let ack: () -> Void = { Task { _ = await book.acknowledge(c.id) } }
        let undo: () -> Void = { Task { _ = await book.undo(c.id) } }
        rows.append(small ? LimitMiniCard(c, w: w, ack: ack, undo: undo) : LimitCard(c, w: w, ack: ack, undo: undo))
    }
    if board.cards.isEmpty {
        rows.append(LimitsNoticeRow("No agent account yet. OverSire adds one when a Mac of the group runs a session or has a harness login.",
                                    icon: "person.2", button: nil, w: w))
    }
    var lines: [String] = []
    if small {
        lines = [board.noNumbersText, board.noLimitsText].compactMap { $0 }
    } else {
        lines = (board.cards.isEmpty ? [] : [TabVC.limitsAckNote]) + [board.noLimitsText].compactMap { $0 }
    }
    let pacing = book.pace?.settings.on == true
    let link: (title: String, run: () -> Void)? = small
        ? (pacing ? "Pacing in Settings ›" : "Levels in Settings ›",
           { (NSApp.delegate as? GHActionsBar)?.open(pacing ? .settings(.agents, tab: .pacing) : .settings(.agents, anchor: "limits")) }) : nil
    if !lines.isEmpty || link != nil { rows.append(LimitsNoteRow(lines: lines, w: w, inset: inset, link: link)) }
    if board.paceSettings != nil {
        // The full popover has "Pause all" in its own footer (OVERSIRE-1101). The small popover has no such line: its Limits footer holds it.
        let pause = small ? (NSApp.delegate as? AppData).flatMap { AutopilotPauseAll.control($0) } : nil
        rows.append(LimitsPaceFooter(workers: book.workers, held: book.held().values.reduce(0, +), pause: pause, w: w, inset: inset))
    }
    return rows
}

/// "Pacing on · keep 20% for you", the legend of the bars, and a link to the Pacing tab (OVERSIRE-1146).
final class LimitsPaceRow: Flipped {
    init(_ header: String, legend: Bool, w: CGFloat, inset: CGFloat, open: @escaping () -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: legend ? 42 : 26))
        let ink: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Palette.fg]
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Palette.dim]
        let parts = header.components(separatedBy: " · ")
        let text = NSMutableAttributedString(string: parts[0], attributes: ink)
        if parts.count > 1 { text.append(NSAttributedString(string: " · " + parts[1], attributes: dim)) }
        let title = NSTextField(labelWithAttributedString: text)
        title.sizeToFit()
        title.frame.origin = NSPoint(x: inset, y: 5)
        addSubview(title)
        let b = limitButton("Settings", id: "limits-pacing", link: true, open)
        b.frame.origin = NSPoint(x: w - inset - b.frame.width, y: 4)
        addSubview(b)
        guard legend else { return }
        let line = NSMutableAttributedString(string: "▮ use · ", attributes: dim)
        line.append(NSAttributedString(string: "|", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Palette.fg]))
        line.append(NSAttributedString(string: " pace line · ▨ your reserve", attributes: dim))
        let l = NSTextField(labelWithAttributedString: line)
        l.sizeToFit()
        l.frame.origin = NSPoint(x: inset, y: 23)
        l.setAccessibilityLabel("Bars: use, pace line, your reserve")
        addSubview(l)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// "5 workers · 2 held starts", and "Pause all ▾" at the end of the small popover: the automatic work of the accounts.
final class LimitsPaceFooter: Flipped {
    init(workers: Int, held: Int, pause: NSView? = nil, w: CGFloat, inset: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: 38))
        identifier = NSUserInterfaceItemIdentifier("limits-pace-footer")
        let sep = NSBox(frame: NSRect(x: inset, y: 6, width: w - 2 * inset, height: 1))
        sep.boxType = .separator
        addSubview(sep)
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Palette.fg]
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Palette.dim]
        let text = NSMutableAttributedString(string: "\(workers)", attributes: bold)
        text.append(NSAttributedString(string: workers == 1 ? " worker · " : " workers · ", attributes: dim))
        text.append(NSAttributedString(string: "\(held)", attributes: bold))
        text.append(NSAttributedString(string: held == 1 ? " held start" : " held starts", attributes: dim))
        let l = NSTextField(labelWithAttributedString: text)
        l.sizeToFit()
        l.frame.origin = NSPoint(x: inset, y: 16)
        addSubview(l)
        guard let pause else { return }
        // A frame-based row: the control takes the size of its content.
        pause.translatesAutoresizingMaskIntoConstraints = true
        if let b = pause as? NSButton { b.sizeToFit() } else { pause.frame.size = pause.fittingSize }
        pause.frame.origin = NSPoint(x: w - inset - pause.frame.width, y: (38 - pause.frame.height) / 2)
        addSubview(pause)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// A small button of a frame-based row.
private func limitButton(_ title: String, id: String, link: Bool = false, color: NSColor = Palette.acc, _ run: @escaping () -> Void) -> ActionButton {
    let b = ActionButton(title, style: link ? .link : .plain, run)
    b.translatesAutoresizingMaskIntoConstraints = true
    b.identifier = NSUserInterfaceItemIdentifier(id)
    let font = NSFont.systemFont(ofSize: 11.5, weight: link ? .regular : .medium)
    if link {
        b.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: color, .font: font])
    } else {
        b.bezelStyle = .inline
        b.font = font
    }
    let tw = ceil((title as NSString).size(withAttributes: [.font: font]).width)
    b.frame.size = NSSize(width: tw + (link ? 6 : 20), height: 20)
    return b
}

/// The color of a pace state. The mark and the word carry the state, not only the color.
func paceColor(_ l: PaceLevel) -> NSColor {
    switch l {
    case .onPace: return Palette.ok
    case .ahead: return Palette.warn
    case .atReserve: return Palette.bad
    default: return Palette.mut
    }
}

/// The head of a card: the pace state of the account, else the level of today.
private func headMark(_ c: AgentLimitsBoard.Card) -> (text: String, color: NSColor) {
    if let p = c.pace { return ("\(p.mark) \(p.word)", paceColor(p.level)) }
    return ("\(c.level.mark) \(c.level.word)", c.state == .acknowledged ? Palette.mut : limitColor(c.level))
}

/// The height of a wrapping label. The cell keeps 2 pt on each side.
private func wrapHeight(_ s: String, font: NSFont, width: CGFloat) -> CGFloat { textHeight(s, font: font, width: width - 4) + 2 }

private func limitLabel(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, mono: Bool = false) -> NSTextField {
    let l = NSTextField.text(s, size: size, weight: weight, color: color, mono: mono)
    l.translatesAutoresizingMaskIntoConstraints = true
    l.lineBreakMode = .byTruncatingTail
    l.sizeToFit()
    return l
}

/// "AGENT ACCOUNTS · 4", the read time and the home, and "Acknowledge all". A second line tells an offline home or a failed change.
final class LimitsHeaderRow: Flipped {
    init(count: Int, readAt: Date?, home: MachineName?, status: LimitsBook.Status, error: String?, canAckAll: Bool, w: CGFloat,
         inset: CGFloat = 16, ackAll: @escaping () -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: error == nil ? 34 : 54))
        let title = limitLabel("AGENT ACCOUNTS · \(count)", size: 11, weight: .semibold, color: Palette.dim)
        title.attributedStringValue = NSAttributedString(string: title.stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Palette.dim, .kern: 0.6,
        ])
        title.sizeToFit()
        title.frame.origin = NSPoint(x: inset, y: 10)
        addSubview(title)
        var right = w - inset
        if canAckAll {
            let b = limitButton("Acknowledge all", id: "limits-ack-all", link: true, ackAll)
            b.setAccessibilityLabel("Acknowledge all accounts")
            b.frame.origin = NSPoint(x: right - b.frame.width, y: 7)
            right = b.frame.minX - 8
            addSubview(b)
        }
        let x = title.frame.maxX + 8
        let stamp = LiveLabel.make(.systemFont(ofSize: 11.5), Palette.dim) {
            let read = readAt.map { "read " + relativeAgo($0) } ?? "not read yet"
            return home.map { "\(read) · merged by home daemon \($0.rawValue)" } ?? read
        }
        stamp.lineBreakMode = .byTruncatingTail
        stamp.frame = NSRect(x: x, y: 9, width: max(40, right - x), height: 16)
        addSubview(stamp)
        if let error {
            let line = limitLabel("▲ " + error, size: 11.5, color: Palette.warn)
            line.frame = NSRect(x: inset, y: 32, width: w - 2 * inset, height: 16)
            line.toolTip = error
            addSubview(line)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// One agent account: the level, the harness, the plan, the account, a bar for each window, and the live sessions.
/// VoiceOver reads the card as one sentence. The buttons stay as children.
final class LimitCard: Flipped {
    static let indent: CGFloat = 90
    let card: AgentLimitsBoard.Card

    init(_ c: AgentLimitsBoard.Card, w: CGFloat, ack: @escaping () -> Void, undo: @escaping () -> Void) {
        card = c
        let pad: CGFloat = 12, cardW = w - 24, inner = cardW - 2 * pad, indent = Self.indent
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: 0))
        let box = Box(fill: Palette.panel, border: c.state == .open ? limitColor(c.openLevel ?? c.level).withAlphaComponent(0.4) : Palette.line, radius: 9)
        box.translatesAutoresizingMaskIntoConstraints = true
        let body = Flipped(frame: .zero)
        var y: CGFloat = 10

        // Head: pace state or level, harness, plan, account, button.
        let head = headMark(c)
        let level = limitLabel(head.text, size: 12, weight: .bold, color: head.color)
        level.frame = NSRect(x: 0, y: y + 1, width: indent - 8, height: 17)
        body.addSubview(level)
        let name = limitLabel(c.harness, size: 13.5, weight: .semibold, color: Palette.fg)
        name.frame.origin = NSPoint(x: indent, y: y)
        body.addSubview(name)
        var x = name.frame.maxX + 8
        if let plan = c.plan {
            let pill = Badge(plan)
            pill.frame.origin = NSPoint(x: x, y: y)
            body.addSubview(pill)
            x = pill.frame.maxX + 8
        }
        var right = inner
        let who = [c.harness, c.plan].compactMap { $0 }.joined(separator: " ")
        switch c.state {
        case .open:
            let b = limitButton("Acknowledge", id: "limits-ack-\(c.id.rawValue)", ack)
            b.setAccessibilityLabel("Acknowledge \(who) at \((c.openLevel ?? c.level).word)")
            b.frame.origin = NSPoint(x: right - b.frame.width, y: y)
            right = b.frame.minX - 8
            body.addSubview(b)
        case .acknowledged:
            let b = limitButton("✓ Acknowledged · Undo", id: "limits-ack-\(c.id.rawValue)", link: true, color: Palette.dim, undo)
            b.setAccessibilityLabel("Undo acknowledge of \(who) at \(c.level.word)")
            b.frame.origin = NSPoint(x: right - b.frame.width, y: y)
            right = b.frame.minX - 8
            body.addSubview(b)
        case .quiet:
            break
        }
        let meta = limitLabel(c.meta, size: 11.5, color: Palette.dim)
        meta.frame = NSRect(x: x, y: y + 2, width: max(0, right - x), height: 16)
        meta.toolTip = c.metaHelp
        body.addSubview(meta)
        y += 28

        // One row for each window: title, bar, percent, reset. With a pace, the bar shows the line and the reserve.
        let resetW: CGFloat = 196, pctW: CGFloat = 54
        let barX = indent + 80, barW = inner - barX - 10 - pctW - 10 - resetW
        func wrap(_ text: String) -> CGFloat {
            let h = wrapHeight(text, font: .systemFont(ofSize: 11.5), width: inner - indent)
            let l = NSTextField(wrappingLabelWithString: text)
            l.font = .systemFont(ofSize: 11.5); l.textColor = Palette.dim
            l.frame = NSRect(x: indent, y: y, width: inner - indent, height: h)
            body.addSubview(l)
            return h + 4
        }
        for r in c.windows {
            let title = limitLabel(r.title, size: 11.5, color: Palette.mut)
            title.frame = NSRect(x: indent, y: y, width: 70, height: 16)
            title.toolTip = r.paceText
            body.addSubview(title)
            let bar = UsageBar(r.fraction, color: r.below ? Palette.dim : limitColor(r.level), width: barW, line: r.line, reserveFrom: r.reserveFrom)
            bar.translatesAutoresizingMaskIntoConstraints = true
            bar.frame = NSRect(x: barX, y: y + 5, width: barW, height: 6)
            bar.toolTip = r.paceText
            body.addSubview(bar)
            let pct = limitLabel(r.percentText, size: 11.5, color: !r.below && r.level.alerts ? limitColor(r.level) : Palette.mut, mono: true)
            pct.alignment = .right
            pct.frame = NSRect(x: barX + barW + 10, y: y, width: pctW, height: 16)
            body.addSubview(pct)
            let resetText = [r.resetText, r.fullText].compactMap { $0 }.joined(separator: " · ")
            let reset = limitLabel(resetText, size: 11, color: Palette.dim)
            reset.frame = NSRect(x: inner - resetW, y: y + 1, width: resetW, height: 15)
            reset.toolTip = resetText
            body.addSubview(reset)
            y += 20
        }

        // What the pace does and when it changes, then the live sessions on the account. They are not buttons.
        if let note = c.pace?.note, !note.isEmpty { y += 2; y += wrap(note) }
        if !c.sessions.isEmpty {
            y += 2
            var cx = indent
            for s in c.sessions {
                let chip = LimitSessionChip(s)
                if cx > indent, cx + chip.frame.width > inner { cx = indent; y += 23 }
                chip.frame.origin = NSPoint(x: cx, y: y)
                body.addSubview(chip)
                cx += chip.frame.width + 5
            }
            y += 23
        }

        if let note = c.note { y += wrap(note) }
        y += 6

        box.frame = NSRect(x: 12, y: 4, width: cardW, height: y)
        body.frame = NSRect(x: pad, y: 0, width: inner, height: y)
        box.addSubview(body)
        addSubview(box)
        frame.size.height = y + 8
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(c.voice)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The short card of the small popover: the head line and one line for each window. No sessions and no note.
final class LimitMiniCard: Flipped {
    let card: AgentLimitsBoard.Card

    init(_ c: AgentLimitsBoard.Card, w: CGFloat, ack: @escaping () -> Void, undo: @escaping () -> Void) {
        card = c
        let pad: CGFloat = 10, inner = w - 2 * pad
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: 0))
        let box = Box(fill: Palette.panel, border: c.state == .open ? limitColor(c.openLevel ?? c.level).withAlphaComponent(0.4) : Palette.line, radius: 9)
        box.translatesAutoresizingMaskIntoConstraints = true
        let body = Flipped(frame: .zero)
        var y: CGFloat = 8

        let levelW: CGFloat = 80
        let head = headMark(c)
        let level = limitLabel(head.text, size: 11.5, weight: .bold, color: head.color)
        level.frame = NSRect(x: 0, y: y + 2, width: levelW, height: 16)
        body.addSubview(level)
        let name = limitLabel(c.harness, size: 13, weight: .semibold, color: Palette.fg)
        name.frame.origin = NSPoint(x: levelW + 6, y: y)
        body.addSubview(name)
        var x = name.frame.maxX + 7
        if let plan = c.plan {
            let pill = Badge(plan)
            pill.frame.origin = NSPoint(x: x, y: y + 1)
            body.addSubview(pill)
            x = pill.frame.maxX + 7
        }
        var right = inner
        let who = [c.harness, c.plan].compactMap { $0 }.joined(separator: " ")
        switch c.state {
        case .open:
            let b = limitButton("Acknowledge", id: "limits-ack-\(c.id.rawValue)", ack)
            b.setAccessibilityLabel("Acknowledge \(who) at \((c.openLevel ?? c.level).word)")
            b.frame.origin = NSPoint(x: right - b.frame.width, y: y)
            right = b.frame.minX - 7
            body.addSubview(b)
        case .acknowledged:
            let b = limitButton("✓ Undo", id: "limits-ack-\(c.id.rawValue)", link: true, color: Palette.dim, undo)
            b.setAccessibilityLabel("Undo acknowledge of \(who) at \(c.level.word)")
            b.toolTip = "Acknowledged"
            b.frame.origin = NSPoint(x: right - b.frame.width, y: y)
            right = b.frame.minX - 7
            body.addSubview(b)
        case .quiet:
            break
        }
        let meta = limitLabel(c.meta, size: 11, color: Palette.dim)
        meta.frame = NSRect(x: x, y: y + 2, width: max(0, right - x), height: 16)
        meta.toolTip = c.metaHelp
        body.addSubview(meta)
        y += 26

        let resetW: CGFloat = 84, pctW: CGFloat = 52, gap: CGFloat = 8
        let barX = levelW + gap, barW = max(40, inner - barX - gap - pctW - gap - resetW)
        for r in c.windows {
            let title = limitLabel(r.title, size: 11, color: Palette.mut)
            title.frame = NSRect(x: 0, y: y, width: levelW, height: 16)
            body.addSubview(title)
            let bar = UsageBar(r.fraction, color: r.below ? Palette.dim : limitColor(r.level), width: barW, line: r.line, reserveFrom: r.reserveFrom)
            bar.translatesAutoresizingMaskIntoConstraints = true
            bar.frame = NSRect(x: barX, y: y + 5, width: barW, height: 6)
            body.addSubview(bar)
            let pct = limitLabel(r.percentText, size: 11, color: !r.below && r.level.alerts ? limitColor(r.level) : Palette.mut, mono: true)
            pct.alignment = .right
            pct.frame = NSRect(x: barX + barW + gap, y: y, width: pctW, height: 16)
            body.addSubview(pct)
            let help = [r.resetText, r.fullText].compactMap { $0 }.joined(separator: " · ")
            let reset = limitLabel(r.resetShort, size: 10.5, color: Palette.dim)
            reset.frame = NSRect(x: inner - resetW, y: y + 1, width: resetW, height: 15)
            reset.toolTip = help
            body.addSubview(reset)
            y += 19
        }
        y += 5

        box.frame = NSRect(x: 0, y: 3, width: w, height: y)
        body.frame = NSRect(x: pad, y: 0, width: inner, height: y)
        box.addSubview(body)
        addSubview(box)
        frame.size.height = y + 6
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(c.voice)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// A session on the account: the state as a shape and the item with the machine.
final class LimitSessionChip: Box {
    init(_ s: AgentLimitsBoard.SessionChip) {
        let tone = Tone(s.state)
        let label = limitLabel(s.label, size: 11, color: Palette.mut)
        let width = 8 + 11 + 4 + label.frame.width + 8
        super.init(fill: Palette.raise, border: Palette.line, radius: 9)
        translatesAutoresizingMaskIntoConstraints = true
        frame = NSRect(x: 0, y: 0, width: width, height: 18)
        let glyph = NSImageView(frame: NSRect(x: 8, y: 3.5, width: 11, height: 11))
        glyph.image = NSImage(systemSymbolName: tone.symbol, accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        glyph.contentTintColor = tone.color
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        label.frame.origin = NSPoint(x: 23, y: 1)
        label.frame.size.height = 16
        label.setAccessibilityElement(false)
        addSubview(label)
        toolTip = s.voice
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(s.voice)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}

/// A state with no cards: no daemon, an old home, an offline home, or no account.
final class LimitsNoticeRow: Flipped {
    init(_ text: String, icon: String, button: (title: String, run: () -> Void)?, w: CGFloat) {
        let font = NSFont.systemFont(ofSize: 12)
        let buttonW: CGFloat = button == nil ? 0 : 110
        let textW = w - 42 - 16 - buttonW
        let h = max(52, wrapHeight(text, font: font, width: textW) + 24)
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: h))
        let iv = NSImageView(frame: NSRect(x: 16, y: (h - 20) / 2, width: 20, height: 20))
        iv.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        iv.contentTintColor = .secondaryLabelColor
        iv.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        addSubview(iv)
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = font; l.textColor = .secondaryLabelColor
        let th = wrapHeight(text, font: font, width: textW)
        l.frame = NSRect(x: 42, y: (h - th) / 2, width: textW, height: th)
        addSubview(l)
        if let button {
            let b = limitButton(button.title, id: "limits-notice", button.run)
            b.frame.origin = NSPoint(x: w - 16 - b.frame.width, y: (h - 20) / 2)
            addSubview(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The small print under the cards, and an optional link.
final class LimitsNoteRow: Flipped {
    init(lines: [String], w: CGFloat, inset: CGFloat = 16, link: (title: String, run: () -> Void)? = nil) {
        let font = NSFont.systemFont(ofSize: 11)
        let textW = w - 2 * inset
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: 0))
        let sep = NSBox(frame: NSRect(x: inset, y: 6, width: w - 2 * inset, height: 1))
        sep.boxType = .separator
        addSubview(sep)
        var y: CGFloat = 14
        for t in lines {
            let h = wrapHeight(t, font: font, width: textW)
            let l = NSTextField(wrappingLabelWithString: t)
            l.font = font; l.textColor = Palette.dim
            l.frame = NSRect(x: inset, y: y, width: textW, height: h)
            addSubview(l)
            y += h + 3
        }
        if let link {
            let b = limitButton(link.title, id: "limits-levels", link: true, link.run)
            b.frame.origin = NSPoint(x: inset - 3, y: y)
            addSubview(b)
            y += b.frame.height + 3
        }
        frame.size.height = y + 10
    }
    required init?(coder: NSCoder) { fatalError() }
}
