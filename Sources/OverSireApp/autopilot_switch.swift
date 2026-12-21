import Cocoa
import OverSireCore

// ─── Autopilot switch ────────────────────────────────────────────────────────
// The Autopilot control of the header of a project (OVERSIRE-1101): the label, the switch, the state text, and "Pause ▾"
// or "Resume". Each tab and each Plan segment shows it. Settings › Projects shows the same control. A click runs the
// action of the app with `asked`, so the event row names the user and no confirm shows.

final class AutopilotSwitch: Box {
    /// The last lines of the pause menu.
    static let pauseNote = ["No new item starts. Running steps finish.", "Autopilot comes back at the time."]

    let phase: QueueAutopilotPhase
    let switchControl: PilotSwitch
    /// "Pause ▾" while autopilot is on.
    private(set) var pauseButton: PauseMenuButton?
    /// "Resume" or "Resume all" while a pause holds.
    private(set) var resumeButton: ActionButton?

    /// The border and the state text follow the state: ok for on, warn for a pause, the line color for off.
    init(project: ProjectSummary, phase: QueueAutopilotPhase, slots: Int, now: Date = Date(), set: @escaping (Bool) -> Void,
         pause: @escaping (String) -> Void, resume: @escaping () -> Void, resumeAll: @escaping () -> Void) {
        let name = AutopilotConfirm.name(project)
        let text = Self.stateText(phase, slots: slots, now: now, calendar: .current)
        self.phase = phase
        let tone: NSColor, border: NSColor
        switch phase {
        case .off: (tone, border) = (Palette.mut, Palette.line)
        case .on: (tone, border) = (Palette.ok, Palette.ok.withAlphaComponent(0.45))
        case .paused: (tone, border) = (Palette.warn, Palette.warn.withAlphaComponent(0.4))
        }
        switchControl = PilotSwitch(on: phase != .off, label: "Autopilot for \(name)", set)
        super.init(fill: Palette.panel, border: border, radius: 10)
        // The label keeps its text. In a tight header the state text gives way after the caption of the page and before
        // its title, down to the glyph and the first words. The tooltip and the accessibility label have all of it.
        let state = NSTextField.text(text, size: 12, color: tone)
        state.lineBreakMode = .byTruncatingTail
        state.toolTip = text
        state.setContentCompressionResistancePriority(.init(245), for: .horizontal)
        state.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        let title = NSTextField.text("Autopilot", size: 12.5, weight: .semibold)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
        var views: [NSView] = [title, switchControl, state]
        switch phase {
        case .on:
            let b = PauseMenuButton("Pause ▾")
            b.makeMenu = { AutopilotSwitch.pauseMenu(now: Date(), calendar: .current, pick: pause) }
            pauseButton = b
            views.append(b)
        case .paused(_, let all):
            let b = ActionButton(all ? "Resume all" : "Resume") { if all { resumeAll() } else { resume() } }
            resumeButton = b
            views.append(b)
        case .off: break
        }
        let row = NSStackView(h: views, spacing: 8)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Autopilot for \(name): \(text)")
        for v in views where !(v is NSButton) { v.setAccessibilityElement(false) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Puts the switch back on the state of the record, after a click that changed nothing.
    func reset() { switchControl.state = phase == .off ? .off : .on }

    /// "off", "● on · 2 slots", "‖ paused · until 16:45", "‖ all paused · until Mon 09:00". Pure.
    static func stateText(_ phase: QueueAutopilotPhase, slots: Int, now: Date, calendar: Calendar) -> String {
        switch phase {
        case .off: return "off"
        case .on: return "● on · \(slots) slot\(slots == 1 ? "" : "s")"
        case .paused(let until, let all):
            return "\(all ? "‖ all paused" : "‖ paused") · until \(timeText(until, now: now, calendar: calendar))"
        }
    }

    /// The one format of an end time: "16:45" today, "Sat 09:00" in the next 6 days, else "Fri 25 Dec 09:00". Pure.
    static func timeText(_ end: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: end)).day ?? 0
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = days == 0 ? "HH:mm" : days <= 6 ? "EEE HH:mm" : "EEE d MMM HH:mm"
        return f.string(from: end)
    }

    /// The rows of the pause menu, each with the text of its end time. Pure.
    static func menuTimes(now: Date, calendar: Calendar) -> [(spec: String, title: String, time: String)] {
        QueueAutopilotPause.menu.map { row in
            let time = (try? QueueAutopilotPause.until(row.spec, now: now, calendar: calendar)).map { timeText($0, now: now, calendar: calendar) } ?? row.title
            return (row.spec, row.title, time)
        }
    }

    /// The menu of the pause times. Each row shows its end time at the right, then two lines that say what a pause does.
    /// The project "Pause ▾" and the global "Pause all ▾" use it.
    static func pauseMenu(now: Date, calendar: Calendar, pick: @escaping (String) -> Void) -> NSMenu {
        let m = NSMenu()
        let rows = menuTimes(now: now, calendar: calendar)
        let menuFont = NSFont.menuFont(ofSize: 0), small = NSFont.systemFont(ofSize: 11)
        func width(_ s: String, _ font: NSFont) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
        // The end times end at one tab stop, past the widest title. The notes set the width of the menu when they are wider.
        let timeW = rows.map { width($0.time, menuFont) }.max() ?? 60
        let titleW = rows.map { width($0.title, menuFont) }.max() ?? 120
        let noteW = pauseNote.map { width($0, small) }.max() ?? 170
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: max(titleW + timeW + 32, noteW + 16))]
        for r in rows {
            let item = ClosureItem(r.title) { pick(r.spec) }
            item.attributedTitle = NSAttributedString(string: "\(r.title)\t\(r.time)", attributes: [.paragraphStyle: style])
            item.representedObject = r.spec
            m.addItem(item)
        }
        m.addItem(.separator())
        for line in pauseNote {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.attributedTitle = NSAttributedString(string: line, attributes: [.font: small, .foregroundColor: NSColor.secondaryLabelColor])
            item.isEnabled = false
            m.addItem(item)
        }
        return m
    }

    /// The switch of a project for the header of its page and for its settings. Each control runs its action.
    static func controls(_ d: AppData, _ p: ProjectSummary, window: @escaping () -> NSWindow?) -> AutopilotSwitch {
        let key = p.ref.storeKey, project = p.identifier
        var made: AutopilotSwitch?
        func click(_ id: String, _ args: [String: JSONValue] = [:], resets: Bool = false) {
            d.actions.click(id, args, in: window(), asked: true) { r in
                // A refusal changes nothing, so the page does not build again: the switch goes back.
                var ok = false
                if case .ok = r { ok = true }
                if resets, !ok { made?.reset() }
            }
        }
        let sw = AutopilotSwitch(project: p, phase: d.pilot.phase(key), slots: AGENTS.slots(key),
                                 set: { on in click("autopilot.set", ["project": .string(project), "on": .bool(on)], resets: true) },
                                 pause: { spec in click("autopilot.pause", ["project": .string(project), "for": .string(spec)]) },
                                 resume: { click("autopilot.resume", ["project": .string(project)]) },
                                 resumeAll: { click("autopilot.resumeAll") })
        made = sw
        return sw
    }
}

/// The switch of Autopilot. ← and ↑ turn it off, → and ↓ turn it on.
final class PilotSwitch: NSSwitch {
    private let pick: (Bool) -> Void

    init(on: Bool, label: String, _ pick: @escaping (Bool) -> Void) {
        self.pick = pick
        super.init(frame: .zero)
        state = on ? .on : .off
        controlSize = .small
        setAccessibilityLabel(label)
        target = self
        action = #selector(changed)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed() { pick(state == .on) }

    override func keyDown(with event: NSEvent) {
        let want: NSControl.StateValue?
        switch event.keyCode {
        case 123, 126: want = .off     // ← ↑
        case 124, 125: want = .on      // → ↓
        default: want = nil
        }
        guard let want, want != state else { super.keyDown(with: event); return }
        state = want
        sendAction(action, to: target)
    }
}

/// "Pause ▾" and "Pause all ▾": a click, Space, Return or ↓ opens the menu that `makeMenu` gives.
final class PauseMenuButton: NSButton {
    var makeMenu: (() -> NSMenu)?
    /// The menu of the last open. A test fires its items.
    private(set) var current: NSMenu?

    init(_ title: String) {
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        controlSize = .regular
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        target = self
        action = #selector(press)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(title.replacingOccurrences(of: " ▾", with: ""))
        setAccessibilityHelp("Opens the menu of the pause times")
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Builds the menu and keeps it.
    @discardableResult
    func prepare() -> NSMenu {
        let m = makeMenu?() ?? NSMenu()
        current = m
        return m
    }

    @objc private func press() {
        prepare().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 3), in: self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 125 { press(); return }   // ↓ opens the menu, as a pop-up button does
        super.keyDown(with: event)
    }
}
