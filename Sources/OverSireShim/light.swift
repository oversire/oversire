import AppKit

/// What the menu bar light shows. The daemon gives the state of the work; with no link the light is gray.
struct LightLook: Equatable {
    var color: NSColor
    /// The SF symbol in the middle of the ring. Nil is the plain light.
    var badge: String?
    /// The text after "OverSire, ".
    var label: String
    var shots = 0
    var pulse = false
    var dot = false
    var problem = false
    var wait = false
    var limit = ""

    // The Okabe-Ito hues of the app.
    private static let success = NSColor(srgbRed: 0, green: 0.62, blue: 0.45, alpha: 1)
    private static let failure = NSColor(srgbRed: 0.84, green: 0.37, blue: 0, alpha: 1)
    private static let running = NSColor(srgbRed: 0.34, green: 0.71, blue: 0.91, alpha: 1)
    private static let queued = NSColor(srgbRed: 0.90, green: 0.62, blue: 0, alpha: 1)
    private static let gray = NSColor.systemGray

    var name: String { "OverSire, \(label)" }

    static func of(_ s: HomeState, _ light: StatusLight?, reduceMotion: Bool) -> LightLook {
        func lost(_ badge: String, _ text: String) -> LightLook {
            LightLook(color: gray, badge: "\(badge).circle.fill", label: text)
        }
        switch s {
        case .connecting(let home), .offline(let home): return lost("questionmark", "no connection to \(home)")
        case .unpaired: return lost("exclamationmark", "not paired")
        case .refused(let text): return lost("exclamationmark", text)
        case .old(let home): return lost("exclamationmark", "update oversire on \(home)")
        case .live(let home):
            guard let light else { return lost("questionmark", "no connection to \(home.machine)") }
            let color: NSColor = switch light.state {
            case "running": running
            case "failed": failure
            case "passing": success
            default: .secondaryLabelColor
            }
            let badge: String? = switch light.badge {
            case "hourglass": "hourglass.circle.fill"
            case "cross": "xmark.circle.fill"
            case "check": "checkmark.circle.fill"
            default: nil
            }
            return LightLook(color: color, badge: badge, label: light.label, shots: light.shots, pulse: light.pulse && !reduceMotion,
                             dot: light.dot, problem: light.problem, wait: light.verifyWait, limit: light.limit)
        }
    }

    /// The "Status lens": three arcs around one light or glyph, with the marks in the corners, in an 18 pt box.
    func image() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { [self] rect in
            // The ring follows the menu bar appearance; only the light takes the status color.
            (color == Self.gray ? Self.gray : .labelColor).setStroke()
            Self.ring(in: rect).stroke()
            if let badge, let symbol = NSImage(systemSymbolName: badge, accessibilityDescription: nil) {
                let box = NSRect(x: rect.midX - 4.7, y: rect.midY - 4.7, width: 9.4, height: 9.4)
                NSImage(size: box.size, flipped: false) { [color] r in
                    symbol.draw(in: r)
                    color.set()
                    r.fill(using: .sourceAtop)
                    return true
                }.draw(in: box)
            } else {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.midX - 2.6, y: rect.midY - 2.6, width: 5.2, height: 5.2)).fill()
            }
            // A dot at the upper right: something waits for the user.
            if dot {
                let box = NSRect(x: rect.maxX - 5.5, y: rect.maxY - 5.5, width: 5, height: 5)
                Self.cut { NSBezierPath(ovalIn: box.insetBy(dx: -1.2, dy: -1.2)).fill() }
                Self.running.setFill()
                NSBezierPath(ovalIn: box).fill()
            }
            // A triangle at the lower right for an OverSire problem.
            if problem {
                Self.mark(Self.queued, edge: 2.4, [NSPoint(x: rect.maxX - 7, y: 0), NSPoint(x: rect.maxX, y: 0), NSPoint(x: rect.maxX - 3.5, y: 6)])
            }
            // An hourglass at the lower left when a test run waits for a slot.
            if wait {
                Self.mark(Self.queued, edge: 2, [NSPoint(x: 0, y: 6), NSPoint(x: 5, y: 6), NSPoint(x: 0, y: 0), NSPoint(x: 5, y: 0)])
            }
            // A square (reached) or a diamond (high) at the upper left for an agent account near its limit.
            if limit == "reached" {
                Self.mark(Self.failure, edge: 2.4, [NSPoint(x: 0.5, y: rect.maxY - 5.5), NSPoint(x: 5.5, y: rect.maxY - 5.5),
                                                    NSPoint(x: 5.5, y: rect.maxY - 0.5), NSPoint(x: 0.5, y: rect.maxY - 0.5)])
            } else if limit == "high" {
                Self.mark(Self.failure, edge: 2.4, [NSPoint(x: 3, y: rect.maxY), NSPoint(x: 6, y: rect.maxY - 3),
                                                    NSPoint(x: 3, y: rect.maxY - 6), NSPoint(x: 0, y: rect.maxY - 3)])
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func ring(in rect: NSRect) -> NSBezierPath {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let path = NSBezierPath()
        path.lineWidth = 2
        // Three arcs of 101° with 19° gaps, clockwise from the top.
        for i in 0..<3 {
            let start = 80 - CGFloat(i) * 120
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: 6.5, startAngle: start, endAngle: start - 101, clockwise: true)
            path.append(arc)
        }
        return path
    }

    /// Clears what `draw` paints, so a mark has a gap around it.
    private static func cut(_ draw: () -> Void) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setBlendMode(.destinationOut)
        NSColor.black.set()
        draw()
        context.restoreGState()
    }

    private static func mark(_ color: NSColor, edge: CGFloat, _ points: [NSPoint]) {
        let path = NSBezierPath()
        path.move(to: points[0])
        points.dropFirst().forEach { path.line(to: $0) }
        path.close()
        path.lineWidth = edge
        cut { path.stroke() }
        color.setFill()
        path.fill()
    }
}
