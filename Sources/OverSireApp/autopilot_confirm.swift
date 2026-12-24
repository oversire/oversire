import Cocoa
import OverSireCore

// ─── Autopilot confirm ───────────────────────────────────────────────────────
// An agent turns autopilot on through autopilot.set (OVERSIRE-1100). The daemon holds the ask in the switch record
// (OVERSIRE-1273). The app shows a sheet for it. Use the ask book on the main thread, as QueuePilot.

/// The sheets for the asks of the agents: one for each new ask that waits. Your answer goes to `autopilot.answer`.
final class AutopilotAsks {
    private let data: () -> AppData?
    /// The time of the ask that had a sheet, by store key.
    private var shown: [String: Date] = [:]
    /// Shows the sheet. Tests answer at once.
    var present: (AutopilotConfirm.Content, @escaping (_ yes: Bool, _ letAgents: Bool) -> Void) -> Void = { AutopilotConfirm.present($0, answer: $1) }

    init(data: @escaping () -> AppData?) { self.data = data }

    /// Shows a sheet for each new ask of a loaded project.
    func show() {
        guard let d = data() else { return }
        for p in d.projectStore.snapshots.values.map(\.summary) {
            let key = p.ref.storeKey
            guard let ask = d.pilot.setting(key)?.ask, ask.state == .waits, shown[key] != ask.at else { continue }
            shown[key] = ask.at
            let options = QueueAutopilotOptions(slots: ask.slots, epic: ask.epic.map { EpicID(rawValue: $0) }, keys: ask.keys, plans: ask.plans)
            let content = AutopilotConfirm.content(p, agent: ask.agent, preview: d.pilot.preview(p, options: options), calendar: d.pilot.calendar)
            present(content) { [weak self] yes, letAgents in
                let answer = !yes ? "no" : letAgents ? "always" : "yes"
                self?.data()?.actions.daemonCall("autopilot.answer", ["project": .string(p.identifier), "answer": .string(answer)])
            }
        }
    }
}

/// The book of the app. `wirePilot` runs it on each tick of QueuePilot.
let AUTOPILOT_ASKS = AutopilotAsks(data: { NSApp.delegate as? AppData })

/// The sheet that asks you to turn autopilot on for an agent.
enum AutopilotConfirm {
    struct Content: Equatable {
        /// The identifier of the project. The window opens on the Queue segment of this project.
        var project: String
        var title: String
        var from: String
        var lines: [String]
        var check: String
        /// The lines of the dry run, behind the disclosure.
        var preview: [String]
    }

    static let check = "Let agents turn on autopilot for this project with no question"
    private static let width: CGFloat = 380

    /// The name of the project in a sentence: its title, else its identifier.
    static func name(_ p: ProjectSummary) -> String { p.title.isEmpty ? p.identifier : p.title }

    /// "Mon 09:00", in the calendar of the pilot.
    static func dayTime(_ d: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.setLocalizedDateFormatFromTemplate("EEE HH:mm")
        return f.string(from: d)
    }

    /// The text of the sheet. Pure.
    static func content(_ p: ProjectSummary, agent: String, preview: QueueAutopilotPreview, calendar: Calendar = .current) -> Content {
        let name = Self.name(p), slots = preview.slots
        let ready = preview.order.count + (preview.moreReady ?? 0), all = ready + (preview.later ?? 0)
        let steps = preview.runbooks?.plan == nil ? "Ship" : "Plan, then Ship"
        let merge = preview.merge.map { " · merges to \($0.base ?? "the base branch") (\($0.mode.rawValue))" } ?? ""
        var lines = ["\(slots) slot\(slots == 1 ? "" : "s") · \(ready) ready item\(ready == 1 ? "" : "s") now, \(all) in all", steps + merge,
                     preview.plans == .review ? "Plans stop for you" : "Plans that pass their review go on to Ship",
                     "No push · you can pause it or turn it off at any time"]
        if let until = preview.allPausedUntil { lines.append("All projects are paused until \(dayTime(until, calendar: calendar)). Autopilot starts then.") }
        let harness = agent.split(separator: " ").first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Agent"
        return Content(project: p.identifier, title: "Turn on autopilot for \(name)?", from: "The \(harness) session in \(name) asks for it.",
                       lines: lines, check: check, preview: dryRun(preview))
    }

    /// The lines of the dry run: the order, then the rules.
    static func dryRun(_ pv: QueueAutopilotPreview) -> [String] {
        var out = ["\(pv.slots) slot\(pv.slots == 1 ? "" : "s"), in the map order"]
        for (i, r) in pv.order.enumerated() {
            var s = "\(i + 1). \(r.key) · \(r.run == .planShip ? "plan, then ship" : "ship")"
            if r.critical == true { s += " · critical" }
            else if let d = r.slack { s += " · \(d) day\(d == 1 ? "" : "s") of slack" }
            else { s += " · pinned" }
            if let u = r.unblocks, u > 0 { s += " · unblocks \(u)" }
            out.append(s)
        }
        if let m = pv.moreReady, m > 0 { out.append("… and \(m) more ready item\(m == 1 ? "" : "s") now") }
        if let l = pv.later, l > 0 { out.append("… and \(l) more when their blockers merge") }
        if let b = pv.runbooks {
            let books = [b.plan, b.ship].compactMap { $0 }.map { "\($0.name ?? $0.id) (\($0.steps ?? 0) steps)" }
            if !books.isEmpty { out.append("Runbooks: " + books.joined(separator: ", ")) }
        }
        if let m = pv.merge { out.append("Merges to \(m.base ?? "the base branch") (\(m.method ?? m.mode.rawValue)), on the home") }
        if let stops = pv.stops, !stops.isEmpty { out.append("Stops an item for: " + stops.joined(separator: "; ")) }
        if let e = pv.forecastEnd { out.append("The order ends \(e)") }
        return out
    }

    /// Opens the window on Plan › Queue of the project and shows the sheet. It does not block the main thread.
    /// `answer` gets your answer and the state of the check box.
    static func present(_ c: Content, answer: @escaping (Bool, Bool) -> Void) {
        let show = {
            guard let app = NSApp.delegate as? GHActionsBar, let window = app.pages?.window else { return }
            let id = c.project.uppercased()
            ProjectPage.pending[id] = PlanFocus(segment: .queue, key: nil, epic: nil)
            app.open(.project(id))
            let (view, dry) = accessory(c)
            let alert = AlertConfirm.show(.init(title: c.title, info: c.from, buttons: ["Turn on", "Cancel"], accessory: view, suppression: c.check), in: window) {
                answer($0.button == 0, $0.checked)
            }
            dry.relayout = { [weak alert] in alert?.layout() }
        }
        if Thread.isMainThread { show() } else { DispatchQueue.main.async(execute: show) }
    }

    /// The lines of the ask, then the dry run behind a disclosure. The view keeps its frame, as an alert needs.
    static func accessory(_ c: Content) -> (view: NSView, disclosure: DryRunDisclosure) {
        let dry = DryRunDisclosure(c.preview, width: width)
        let labels = c.lines.map { line -> NSTextField in
            let f = NSTextField.text(line, size: 12.5, lines: 0)
            f.preferredMaxLayoutWidth = width
            return f
        }
        let v = NSStackView(v: labels + [dry], spacing: 5)
        v.translatesAutoresizingMaskIntoConstraints = true
        v.frame = NSRect(x: 0, y: 0, width: width, height: v.fittingSize.height)
        return (v, dry)
    }
}

/// The "Dry run…" row of the sheet: a disclosure button that shows or hides the lines of the dry run.
final class DryRunDisclosure: NSStackView {
    private let detail: NSTextField
    private let button = NSButton(title: "", target: nil, action: nil)
    /// Lays the sheet out again after the height changed. The sheet sets it.
    var relayout: (() -> Void)?

    init(_ lines: [String], width: CGFloat) {
        detail = NSTextField.text(lines.joined(separator: "\n"), size: 12, color: Palette.dim, lines: 0)
        detail.preferredMaxLayoutWidth = width
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        button.bezelStyle = .disclosure
        button.setButtonType(.pushOnPushOff)
        button.target = self
        button.action = #selector(press)
        apply()
        addArrangedSubview(NSStackView(h: [button, NSTextField.text("Dry run…", size: 12.5, color: Palette.acc)], spacing: 6))
        addArrangedSubview(detail)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Opens or closes the dry run, then fits the accessory view of the sheet.
    @objc func press() {
        apply()
        if let v = superview { v.frame.size.height = v.fittingSize.height }
        relayout?()
    }

    private func apply() {
        let on = button.state == .on
        detail.isHidden = !on
        button.setAccessibilityLabel(on ? "Hide the dry run" : "Show the dry run")
        button.setAccessibilityExpanded(on)
    }

    var isOpen: Bool { button.state == .on }

    /// Clicks the button, for a test with no window.
    func toggle() {
        button.state = isOpen ? .off : .on
        press()
    }
}
