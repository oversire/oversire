import Cocoa
import OverSireCore

// The Test load tab: what the Verify broker did on the machines. The org filter limits the requests and the repositories;
// the slots, the hours and the waits are the machine totals.
enum InsightsLoad {
    static func rows(stats s: VerifyStats) -> [PageRow] {
        var rows = [PageRow("tiles", s.counts, s.previous) { tiles(s) }]
        // An old daemon gives no bypass block.
        if let b = s.bypass { rows.append(PageRow("bypass", b) { bypass(b) }) }
        return rows + [
            PageRow("slots", s.slots) {
                let c = Card(title: "Slots in use", trailing: [NSTextField.text("by machine, now", size: 11.5, color: Palette.dim)], spacing: 8)
                for m in s.slots {
                    let busy = m.total > 0 && m.used >= Double(m.total)
                    c.add(ValueBar(m.machine, value: m.used, max: Double(m.total), text: "\(InsightsFormat.one(m.used)) of \(m.total)",
                                   color: busy ? Palette.warn : Palette.acc, titleWidth: 160))
                }
                if s.slots.isEmpty { c.add(NSTextField.text("No machine gave its slots.", size: 12.5, color: Palette.dim)) }
                return c
            },
            PageRow("hours", s.byHour) {
                let c = Card(title: "Requests by hour", trailing: [NSTextField.text("all organizations · darker: more", size: 11.5, color: Palette.dim)])
                c.add(HourHeat(s.byHour))
                return c
            },
            PageRow("waits", s.waits) {
                let c = Card(title: "Waits in the queue")
                let w = s.waits
                var facts = [("Median wait for a slot", InsightsFormat.clock(w.medianSeconds)), ("p90 wait", InsightsFormat.clock(w.p90Seconds)),
                             ("Runs that waited over 5 min", InsightsFormat.int(w.over5min)),
                             ("Peak at the same time", "\(w.peakQueue) request\(w.peakQueue == 1 ? "" : "s")" + (w.peakAt.map { " · " + peak($0) } ?? ""))]
                if let p = w.memoryPressure { facts.append(("Memory pressure", pressure(p))) }
                c.add(FactList(facts))
                return c
            },
            PageRow("repos", s.repos) {
                StatTable(title: "By repository", columns: [
                    .init(title: "Organization / repository", right: false), .init(title: "Requests", width: 70), .init(title: "Cached", width: 64),
                    .init(title: "Median run", width: 80), .init(title: "Selected", width: 130), .init(title: "Map", width: 180, right: false),
                ], lines: s.repos.map { r in
                    let map = mapText(r)
                    return StatTable.Line(cells: [
                        RepoLabel(r.repo), StatTable.num(InsightsFormat.int(r.requests)), StatTable.num(pct(r.cachedRate)),
                        StatTable.num(InsightsFormat.clock(r.medianSeconds)), StatTable.num(selected(r), color: Palette.mut),
                        NSTextField.text(map.text, size: 12, color: map.color),
                    ], label: "\(r.repo): \(r.requests) requests, \(pct(r.cachedRate)) cached, median run \(InsightsFormat.clock(r.medianSeconds)), \(map.text)")
                })
            },
        ]
    }

    /// The use of Verify by the agents: the totals, then the agents and the repositories.
    private static func bypass(_ b: VerifyStats.Bypass) -> NSView {
        let c = Card(title: "Verify or local", trailing: [NSTextField.text("agents · from the hooks", size: 11.5, color: Palette.dim)], spacing: 10)
        c.add(FactList(bypassFacts(b)))
        func table(_ title: String, _ rows: [VerifyStats.Bypass.Row], repo: Bool) -> StatTable {
            StatTable(title: title, columns: [
                .init(title: repo ? "Organization / repository" : "Agent", right: false), .init(title: "Verify", width: 64), .init(title: "Local", width: 64),
                .init(title: "Escapes", width: 64), .init(title: "Git hooks", width: 72), .init(title: "Refused", width: 64), .init(title: "Not seen", width: 72),
            ], lines: rows.prefix(5).map { r in
                let name = r.name.isEmpty ? "No repository" : r.name
                let first: NSView = repo && !r.name.isEmpty ? RepoLabel(r.name) : NSTextField.text(name, size: 12.5, color: r.name.isEmpty ? Palette.dim : Palette.fg)
                return StatTable.Line(cells: [
                    first, StatTable.num(InsightsFormat.int(r.verified)), StatTable.num(InsightsFormat.int(r.local)),
                    StatTable.num(InsightsFormat.int(r.escapes), color: r.escapes > 0 ? Palette.warn : Palette.fg),
                    StatTable.num(InsightsFormat.int(r.hookBypasses ?? 0), color: (r.hookBypasses ?? 0) > 0 ? Palette.warn : Palette.fg),
                    StatTable.num(InsightsFormat.int(r.refused)), StatTable.num(InsightsFormat.int(r.unseenTurns), color: Palette.mut),
                ], label: "\(name): \(r.verified) through Verify, \(r.local) local, \(r.escapes) escapes, \(r.hookBypasses ?? 0) git hook skips, \(r.refused) refused, \(r.unseenTurns) turns not seen")
            })
        }
        c.add(table("By agent", b.agents, repo: false))
        c.add(table("By repository", b.repos, repo: true))
        return c
    }

    static func bypassFacts(_ b: VerifyStats.Bypass) -> [(String, String)] {
        [
            ("Through Verify", verifyShare(b)),
            ("Local runs", InsightsFormat.int(b.local)),
            ("With OVERSIRE_VERIFY=off", InsightsFormat.int(b.escapes)),
            ("Git hooks skipped", InsightsFormat.int(b.hookBypasses ?? 0)),
            ("Refused by the gate", InsightsFormat.int(b.refused)),
            ("Turns the hooks did not see", b.unseenTurns > 0 ? "▲ \(InsightsFormat.int(b.unseenTurns))" : "0"),
        ]
    }

    /// "18 of 113 · 16%": the runs through Verify of all test runs. "—" when no run.
    static func verifyShare(_ b: VerifyStats.Bypass) -> String {
        let total = b.verified + b.local
        guard total > 0 else { return "—" }
        return "\(InsightsFormat.int(b.verified)) of \(InsightsFormat.int(total)) · \(pct(Double(b.verified) / Double(total)))"
    }

    private static func tiles(_ s: VerifyStats) -> NSView {
        let n = max(1, s.requests)
        func share(_ x: Int) -> String { s.requests == 0 ? "" : " · " + pct(Double(x) / Double(n)) }
        let saved = s.savedSeconds >= 3600 ? InsightsFormat.one(s.savedSeconds / 3600).replacingOccurrences(of: ".0", with: "") + " h"
            : InsightsFormat.span(s.savedSeconds)
        return InsightTile.line([
            InsightTile(InsightsFormat.int(s.requests), "test requests",
                     delta: InsightsOverview.delta(Double(s.requests), was: Double(s.previous.requests), upIsBad: nil, format: InsightsFormat.int)),
            InsightTile(InsightsFormat.int(s.ran), "ran" + share(s.ran)),
            InsightTile(InsightsFormat.int(s.cached), "cached" + share(s.cached)),
            InsightTile(InsightsFormat.int(s.shared), "shared a run"),
            InsightTile(s.ciJobsCovered.map(InsightsFormat.int) ?? "—", "CI jobs covered"),
            InsightTile(saved, "machine time saved"),
        ])
    }

    private static let peakFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, HH:mm"
        f.locale = Locale(identifier: "en_US")
        return f
    }()

    static func peak(_ d: Date) -> String { peakFmt.string(from: d) }

    static func pressure(_ p: VerifyStats.Pressure) -> String {
        switch p {
        case .normal: return "Normal"
        case .warn: return "▲ Warning"
        case .critical: return "▲ Critical"
        }
    }

    /// "3 of 11 targets", "all", or "—".
    static func selected(_ r: VerifyStats.Repo) -> String {
        guard let t = r.targets, t > 0 else { return "—" }
        guard let n = r.selected, n < t else { return "all" }
        return "\(n) of \(t) targets"
    }

    /// The map kind, or a draft that waits for approval.
    static func mapText(_ r: VerifyStats.Repo) -> (text: String, color: NSColor) {
        let kind = r.mapKind.map(mapKind) ?? "—"
        if r.mapState == "draft" { return ("● AI draft, not approved", Palette.warn) }
        return (kind, r.mapKind == nil ? Palette.dim : Palette.fg)
    }

    static func mapKind(_ k: String) -> String {
        switch k {
        case "swiftpm": return "SwiftPM graph"
        case "go": return "Go graph"
        case "cargo": return "Cargo graph"
        case "xcode": return "Xcode plans"
        case "npm", "node": return "npm workspaces"
        default: return k
        }
    }
}
