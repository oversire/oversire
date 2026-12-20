import Cocoa
import OverSireCore


// ─── Icon ────────────────────────────────────────────────────────────────────

// What the menu bar icon shows. Color and badge come from the runs; the dot shows an agent that waits or unread Plane activity.
struct MenuIconState: Equatable {
    let color: NSColor
    let badge: String?
    let label: String
    let active: Bool
    let dot: Bool
    /// The stuck runs. They give the dot and the label, and no pulse.
    let stuck: Int
    /// The open OverSire problems. The ▲ shows only when the Logs settings keep the mark on.
    let problems: Int
    /// The Verify runs that wait for a slot longer than 2 minutes. They give the hourglass mark.
    let verifyWaits: Int
    /// The running Verify runs with a stall mark. They give the dot and the label.
    let verifyStalls: Int
    /// The limited sessions with no plan to resume. They give the dot and the label.
    let limitedAgents: Int
    /// An agent account at High or Reached that nobody acknowledged. It gives the ◆ or ■ mark.
    let limitMark: AgentLimitLevel?

    /// `runbooks`: the runs that wait for the user, at a gate or paused. `reviews`: the reviews where it is your turn.
    init(runs: [(String, [Run])], waitingAgents: Int, unread: Int, unreadDot: Bool, problems: Int = 0, questions: Int = 0, runbooks: Int = 0,
         reviews: Int = 0, verifyWaits: Int = 0, verifyStalls: Int = 0, limitedAgents: Int = 0, limitMark: AgentLimitLevel? = nil,
         limitText: String? = nil, now: Date = Date()) {
        let (c, b, l) = overallStatus(runs, now: now)
        color = c; badge = b
        active = hasActive(runs, now: now)
        stuck = stuckRuns(runs, now: now).count
        dot = waitingAgents > 0 || questions > 0 || runbooks > 0 || reviews > 0 || stuck > 0 || verifyStalls > 0 || limitedAgents > 0 || (unreadDot && unread > 0)
        self.problems = problems
        let ci = stuck > 0 ? "\(l) · \(stuck) run\(stuck == 1 ? "" : "s") stuck" : l
        var text = waitingAgents > 0 ? "\(ci) · \(waitingAgents) session\(waitingAgents == 1 ? "" : "s") wait\(waitingAgents == 1 ? "s" : "")" : ci
        if questions > 0 { text += " · \(questions) question\(questions == 1 ? "" : "s")" }
        if runbooks > 0 { text += " · \(runbooks) runbook\(runbooks == 1 ? "" : "s") wait\(runbooks == 1 ? "s" : "")" }
        if reviews > 0 { text += " · \(reviews) review\(reviews == 1 ? "" : "s") to do" }
        if problems > 0 { text += " · \(problems) problem\(problems == 1 ? "" : "s")" }
        self.verifyWaits = verifyWaits
        if verifyWaits > 0 { text += " · \(verifyWaits) test\(verifyWaits == 1 ? "" : "s") wait\(verifyWaits == 1 ? "s" : "") > 2 min" }
        self.verifyStalls = verifyStalls
        if verifyStalls > 0 { text += " · \(verifyStalls) test\(verifyStalls == 1 ? "" : "s") stalled" }
        self.limitedAgents = limitedAgents
        if limitedAgents > 0 { text += " · \(limitedAgents) session\(limitedAgents == 1 ? "" : "s") limited" }
        self.limitMark = limitMark
        if let limitText { text += " · " + limitText }
        label = text
    }
}

// The "Status lens" mark (brand/MenuBarIcon.svg): three arcs around one status light, in an 18 pt box.
enum Lens {
    static let size = NSSize(width: 18, height: 18)

    static func ring(in r: NSRect) -> NSBezierPath {
        let k = r.width / 18
        let c = NSPoint(x: r.midX, y: r.midY)
        let p = NSBezierPath()
        p.lineWidth = 2 * k
        // Three arcs of 101° with 19° gaps, clockwise from the top, as in the SVG.
        for i in 0..<3 {
            let start = 80 - CGFloat(i) * 120
            let arc = NSBezierPath()
            arc.appendArc(withCenter: c, radius: 6.5 * k, startAngle: start, endAngle: start - 101, clockwise: true)
            p.append(arc)
        }
        return p
    }

    static func light(in r: NSRect) -> NSBezierPath {
        let k = r.width / 18, d = 5.2 * k
        return NSBezierPath(ovalIn: NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d))
    }
}

func loadGHIcon() -> NSImage? {
    let img = NSImage(size: Lens.size, flipped: false) { r in
        NSColor.black.set()
        Lens.ring(in: r).stroke()
        Lens.light(in: r).fill()
        return true
    }
    img.isTemplate = true
    return img
}

func tintedIcon(_ base: NSImage?, _ color: NSColor) -> NSImage {
    guard let base = base else { return NSImage() }
    let img = NSImage(size: base.size, flipped: false) { rect in
        base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
        color.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    img.isTemplate = false
    return img
}

// Menu bar icon: the ring with a status glyph (check / cross / hourglass) as its light.
// The shape conveys state independently of the tint colour. Without a glyph, a plain light shows.
func statusBadgedIcon(_ base: NSImage?, color: NSColor, badge: String?, dot: Bool = false, problem: Bool = false, wait: Bool = false,
                      limit: AgentLimitLevel? = nil) -> NSImage {
    guard let base = base else { return NSImage() }
    let sz = base.size
    let img = NSImage(size: sz, flipped: false) { rect in
        // The ring follows the menu bar appearance; only the light takes the status color.
        NSColor.labelColor.setStroke()
        Lens.ring(in: rect).stroke()
        if let name = badge, let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            let b = 9.4 * rect.width / 18
            let bRect = NSRect(x: rect.midX - b / 2, y: rect.midY - b / 2, width: b, height: b)
            let tinted = NSImage(size: bRect.size, flipped: false) { r in
                sym.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1.0)
                color.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: bRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        } else {
            color.setFill()
            Lens.light(in: rect).fill()
        }
        // A blue dot for unread project items. The CI color keeps priority; the dot only adds information.
        if dot {
            let d: CGFloat = 5
            let dRect = NSRect(x: sz.width - d - 0.5, y: sz.height - d - 0.5, width: d, height: d)
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.setBlendMode(.destinationOut)
                NSColor.black.set()
                NSBezierPath(ovalIn: dRect.insetBy(dx: -1.2, dy: -1.2)).fill()
                ctx.restoreGState()
            }
            C_RUNNING.setFill()
            NSBezierPath(ovalIn: dRect).fill()
        }
        // An amber ▲ at the lower corner for an OverSire problem. The light keeps the state of the work.
        if problem {
            let w: CGFloat = 7, h: CGFloat = 6
            let tri = NSBezierPath()
            tri.move(to: NSPoint(x: sz.width - w, y: 0))
            tri.line(to: NSPoint(x: sz.width, y: 0))
            tri.line(to: NSPoint(x: sz.width - w / 2, y: h))
            tri.close()
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.setBlendMode(.destinationOut)
                NSColor.black.setStroke()
                tri.lineWidth = 2.4
                tri.stroke()
                ctx.restoreGState()
            }
            C_QUEUED.setFill()
            tri.fill()
        }
        // An amber hourglass at the lower left when Verify runs wait for a slot.
        if wait {
            let w: CGFloat = 5, h: CGFloat = 6
            let glass = NSBezierPath()
            glass.move(to: NSPoint(x: 0, y: h))
            glass.line(to: NSPoint(x: w, y: h))
            glass.line(to: NSPoint(x: 0, y: 0))
            glass.line(to: NSPoint(x: w, y: 0))
            glass.close()
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.setBlendMode(.destinationOut)
                NSColor.black.setStroke()
                glass.lineWidth = 2
                glass.stroke()
                ctx.restoreGState()
            }
            C_QUEUED.setFill()
            glass.fill()
        }
        // A vermillion ◆ (High) or ■ (Reached) at the upper left for an agent account near its limit.
        if limit == .high || limit == .reached {
            let s: CGFloat = 6
            let r = NSRect(x: 0, y: sz.height - s, width: s, height: s)
            let mark: NSBezierPath
            if limit == .reached {
                mark = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5))
            } else {
                mark = NSBezierPath()
                mark.move(to: NSPoint(x: r.midX, y: r.maxY))
                mark.line(to: NSPoint(x: r.maxX, y: r.midY))
                mark.line(to: NSPoint(x: r.midX, y: r.minY))
                mark.line(to: NSPoint(x: r.minX, y: r.midY))
                mark.close()
            }
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.setBlendMode(.destinationOut)
                NSColor.black.setStroke()
                mark.lineWidth = 2.4
                mark.stroke()
                ctx.restoreGState()
            }
            C_FAILURE.setFill()
            mark.fill()
        }
        return true
    }
    img.isTemplate = false
    return img
}
