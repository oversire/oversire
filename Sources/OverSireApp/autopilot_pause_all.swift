import Cocoa
import OverSireCore

// ─── Pause all ───────────────────────────────────────────────────────────────
// The global control of autopilot (OVERSIRE-1101), in place of the old global "Auto start": "Pause all ▾" and
// "Resume all". They are on the header of the Work page and in a line of the menu bar popover. A pause stops the new
// starts of all projects until a time. The switch of each project stays as it is.

enum AutopilotPauseAll {
    struct Line: Equatable {
        var text: String
        var paused: Bool
        /// The text for accessibility.
        var label: String
    }

    /// The global state as one line. Nil: no project is on and no global pause holds. Pure over the state of the pilot.
    static func line(_ pilot: QueuePilot, now: Date, calendar: Calendar) -> Line? {
        let o = pilot.overview(here: nil)
        if let until = o.allPausedUntil {
            let t = AutopilotSwitch.timeText(until, now: now, calendar: calendar)
            return Line(text: "‖ All paused until \(t)", paused: true, label: "All projects are paused until \(t)")
        }
        let on = o.projects.filter { $0.state != .off }
        guard !on.isEmpty else { return nil }
        let n = on.count, running = on.reduce(0) { $0 + ($1.busy ?? 0) }
        let projects = "\(n) project\(n == 1 ? "" : "s")"
        return Line(text: "● Autopilot on in \(projects) · \(running) running", paused: false, label: "Autopilot is on in \(projects), \(running) running")
    }

    /// "Resume all" while the global pause holds, else "Pause all ▾". `click` runs the action with its args.
    static func button(_ line: Line, calendar: Calendar = .current, click: @escaping (_ id: String, _ args: [String: JSONValue]) -> Void) -> NSView {
        if line.paused { return ActionButton("Resume all") { click("autopilot.resumeAll", [:]) } }
        let b = PauseMenuButton("Pause all ▾")
        b.makeMenu = { AutopilotSwitch.pauseMenu(now: Date(), calendar: calendar, pick: { spec in click("autopilot.pauseAll", ["for": .string(spec)]) }) }
        b.toolTip = line.text
        return b
    }

    /// The control for the header of the Work page: "Pause all ▾", or the line and "Resume all" while the pause holds.
    /// Nil: no project is on and no global pause holds.
    static func control(_ d: AppData, now: Date = Date()) -> NSView? {
        guard let line = line(d.pilot, now: now, calendar: d.pilot.calendar) else { return nil }
        let b = button(line, calendar: d.pilot.calendar) { id, args in d.actions.click(id, args, in: nil, asked: true) }
        guard line.paused else { return b }
        return NSStackView(h: [NSTextField.text(line.text, size: 12, color: Palette.warn), b], spacing: 8)
    }
}
