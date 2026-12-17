import Cocoa
import OverSireCore

// The shapes, words and colors of findings and Verify runs. The word always shows, so color is never the only signal.
enum VerifyLook {
    struct Look: Hashable {
        let shape: String
        let word: String
        let color: NSColor
    }

    static func severity(_ s: VerifySeverity) -> Look {
        switch s {
        case .high: return Look(shape: "▲", word: "High", color: Palette.bad)
        case .medium: return Look(shape: "●", word: "Medium", color: Palette.warn)
        case .low: return Look(shape: "○", word: "Low", color: Palette.run)
        }
    }

    /// "fullSuite" gives "Full suite". The detail shows it when the finding has no rule text.
    static func detector(_ name: String) -> String {
        var out = ""
        for c in name {
            if c.isUppercase, !out.isEmpty { out += " " + c.lowercased() } else { out.append(c) }
        }
        return out.prefix(1).uppercased() + out.dropFirst()
    }

    static func state(_ f: VerifyFinding) -> Look {
        switch f.state {
        case .new: return Look(shape: "✦", word: "New", color: Palette.warn)
        case .open: return Look(shape: "○", word: "Open", color: Palette.mut)
        case .inProgress where f.waitsFor == "verify": return Look(shape: "◐", word: "Waits for Verify", color: Palette.intake)
        case .inProgress: return Look(shape: "◐", word: "In progress", color: Palette.run)
        case .fixed: return Look(shape: "✓", word: "Fixed", color: Palette.ok)
        case .ignored:
            return Look(shape: "–", word: f.until.map { "Ignored until " + InsightsFormat.day($0) } ?? "Ignored", color: Palette.dim)
        }
    }

    static func run(_ r: VerifyRun) -> Look {
        if r.isStalled { return Look(shape: "⚠", word: "Stalled", color: Palette.warn) }
        switch r.state {
        case .running: return Look(shape: "◐", word: "Running", color: Palette.run)
        case .queued: return Look(shape: "⧗", word: "Waits", color: Palette.warn)
        case .failed, .timedOut, .error: return Look(shape: "✕", word: "Failed", color: Palette.bad)
        case .cancelled: return Look(shape: "–", word: "Cancelled", color: Palette.dim)
        case .passed:
            if (r.answers?.shared ?? 0) > 0 { return Look(shape: "⇄", word: "Shared", color: Palette.acc) }
            if (r.answers?.cached ?? 0) > 0 { return Look(shape: "✓", word: "Passed, cached", color: Palette.ok) }
            return Look(shape: "✓", word: "Passed", color: Palette.ok)
        }
    }

    /// The banner of a stalled run: "No output and no CPU since 09:47 on mbp" and the hint. Nil when the run moves.
    static func stall(_ r: VerifyRun, zone: TimeZone = .current) -> (title: String, body: String)? {
        guard r.isStalled, let s = r.stall else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "HH:mm"
        return ("No output and no CPU since \(f.string(from: s.since)) on \(r.machine)", s.hint)
    }

    /// "waits 3 min", "ran 41 s", "shared with 2".
    static func time(_ r: VerifyRun, now: Date) -> String {
        switch r.state {
        case .queued: return "waits " + InsightsFormat.span(now.timeIntervalSince(r.queuedAt))
        case .running: return "runs " + InsightsFormat.span(now.timeIntervalSince(r.startedAt ?? r.queuedAt))
        default:
            let ran = r.durationMs.map { "ran " + InsightsFormat.span(Double($0) / 1000) } ?? "ended"
            if let n = r.answers?.shared, n > 0 { return ran + " · shared with \(n)" }
            if let n = r.answers?.cached, n > 0 { return ran + " · cached \(n) time\(n == 1 ? "" : "s")" }
            return ran
        }
    }

    /// A shape and a word in one label, in the color of the look.
    static func label(_ l: Look, size: CGFloat = 12, weight: NSFont.Weight = .medium) -> NSTextField {
        let f = NSTextField.text("\(l.shape) \(l.word)", size: size, weight: weight, color: l.color)
        f.setContentCompressionResistancePriority(.required, for: .horizontal)
        f.setAccessibilityLabel(l.word)
        return f
    }
}

// Number and time texts of the Insights tabs.
enum InsightsFormat {
    private static let grouped: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        f.locale = Locale(identifier: "en_US")
        return f
    }()
    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        f.locale = Locale(identifier: "en_US")
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()
    private static let isoDay: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    /// 4699 → "4,699".
    static func int(_ x: Double) -> String { grouped.string(from: NSNumber(value: x.rounded())) ?? "\(Int(x))" }
    static func int(_ x: Int) -> String { int(Double(x)) }
    /// 5.06 → "5.1".
    static func one(_ x: Double) -> String { String(format: "%.1f", x) }
    /// A UTC day: "Dec 2".
    static func day(_ d: Date) -> String { dayFmt.string(from: d) }
    /// "2026-12-02" → "Dec 2".
    static func day(_ iso: String) -> String { isoDate(iso).map(day) ?? iso }
    static func isoDate(_ s: String) -> Date? { isoDay.date(from: s) }
    /// 18 → "0:18", 160 → "2:40".
    static func clock(_ secs: Double) -> String {
        let s = Int(secs.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    /// 41 → "41 s", 180 → "3 min", 7200 → "2 h".
    static func span(_ secs: Double) -> String {
        let s = max(0, secs)
        if s < 1 { return String(format: "%.1f s", s) }
        if s < 60 { return "\(Int(s.rounded())) s" }
        if s < 3600 { return "\(Int((s / 60).rounded())) min" }
        return one(s / 3600).replacingOccurrences(of: ".0", with: "") + " h"
    }
}
