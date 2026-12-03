import Cocoa
import OverSireCore

/// The weekly AI text of "What changed". T8 writes it.
struct InsightsNote: Hashable {
    var at: Date
    var lines: [String]
}

extension InsightsNote {
    init(_ n: VerifyNote) { self.init(at: n.at, lines: n.lines) }
}

// The Overview tab: the totals against the period before, the minutes of each day, the AI note and the repositories by minutes.
enum InsightsOverview {
    enum Change { case percent, points, plain }

    /// The compare line of a tile. Up in a bad value is ▲ in the bad color; down is ▼ in the ok color. `upIsBad` nil: no color.
    /// The arrow and the word "was" carry the meaning without the color.
    static func delta(_ now: Double, was: Double, upIsBad: Bool?, change: Change = .percent, format: (Double) -> String) -> InsightTile.Delta {
        let diff = now - was
        let same = change == .points ? abs(diff) < 0.005 : abs(diff) < 0.0001 * max(1, abs(was))
        if same { return InsightTile.Delta(text: "= same · was \(format(was))", color: Palette.dim, spoken: "same as before, was \(format(was))") }
        let up = diff > 0
        let color = upIsBad.map { $0 == up ? Palette.bad : Palette.ok } ?? Palette.dim
        var amount = ""
        switch change {
        case .percent where was > 0: amount = "\(Int((abs(diff) / was * 100).rounded()))%"
        case .points: amount = "\(Int((abs(diff) * 100).rounded())) pts"
        default: break
        }
        let text = (up ? "▲ " : "▼ ") + (amount.isEmpty ? "" : amount + " · ") + "was \(format(was))"
        return InsightTile.Delta(text: text, color: color, spoken: (up ? "up " : "down ") + (amount.isEmpty ? "" : amount + ", ") + "was \(format(was))")
    }

    /// `rank`: the "Rank again" action on the Mac that runs automations. Nil on the other Macs.
    static func rows(stats: CIStats, findings: [VerifyFinding], note: InsightsNote?, rank: (() -> Void)? = nil, go: @escaping (Route) -> Void) -> [PageRow] {
        [
            PageRow("tiles", stats.current, stats.previous, stats.previousDays) { tiles(stats, go: go) },
            PageRow("days", stats.daily, stats.days) {
                let c = Card(title: "Run-minutes each day", trailing: [NSTextField.text("gray: the \(stats.days) days before", size: 11.5, color: Palette.dim)])
                c.add(DayBars(stats.daily.map { DayBars.Day(date: InsightsFormat.day($0.day), value: $0.minutes, previous: $0.previousMinutes) }))
                return c
            },
            PageRow("note", note, rank != nil) { noteCard(note, rank: rank) },
            PageRow("repos", stats.repos, stats.days) {
                StatTable(title: "Organizations and repositories", trailing: [NSTextField.text("by run-minutes", size: 11.5, color: Palette.dim)],
                          columns: columns, lines: repoLines(stats.repos, go: go))
            },
        ]
    }

    private static func tiles(_ s: CIStats, go: @escaping (Route) -> Void) -> NSView {
        let c = s.current, p = s.previous
        let known = (s.previousDays ?? s.days) > 0
        func d(_ now: Double, _ was: Double, _ bad: Bool?, _ change: Change = .percent, _ f: @escaping (Double) -> String = InsightsFormat.int) -> InsightTile.Delta? {
            known ? delta(now, was: was, upIsBad: bad, change: change, format: f) : nil
        }
        let hung = c.hungMinutes.map { "\(InsightsFormat.int($0)) min" }
        return InsightTile.line([
            InsightTile(InsightsFormat.int(c.runs), "runs", delta: d(Double(c.runs), Double(p.runs), nil)) { go(.insights(.ci)) },
            InsightTile(InsightsFormat.int(c.minutes), "run-minutes", delta: d(c.minutes, p.minutes, true)) { go(.insights(.ci)) },
            InsightTile(pct(c.passRate), "pass rate", delta: d(c.passRate, p.passRate, false, .points, pct)),
            InsightTile(InsightsFormat.one(c.medianMinutes) + " min", "median run", delta: d(c.medianMinutes, p.medianMinutes, true, .plain, InsightsFormat.one)),
            InsightTile(InsightsFormat.int(c.reruns), "reruns", delta: d(Double(c.reruns), Double(p.reruns), true, .plain)),
            InsightTile(InsightsFormat.int(c.hung), "hung runs", delta: d(Double(c.hung), Double(p.hung), true, .plain), note: hung) { go(.insights(.findings)) },
        ])
    }

    private static func noteCard(_ note: InsightsNote?, rank: (() -> Void)?) -> NSView {
        var trailing: [NSView] = [NSTextField.text(note.map { "AI summary, " + InsightsFormat.day($0.at) } ?? "AI summary", size: 11.5, color: Palette.dim)]
        if let rank { trailing.append(ActionButton("Rank again", symbol: "arrow.clockwise", style: .link) { rank() }) }
        let c = Card(title: "What changed", trailing: trailing)
        if let note, !note.lines.isEmpty {
            for l in note.lines {
                c.add(NSStackView(h: [Glyph("lightbulb", color: Palette.warn, size: 12), NSTextField.text(l, size: 12.5, lines: 0)], spacing: 8, align: .top))
            }
        } else {
            c.add(NSTextField.text("No summary yet. The weekly AI job writes it.", size: 12.5, color: Palette.dim))
        }
        if rank == nil { c.add(NSTextField.text("The Mac that runs automations writes it.", size: 11.5, color: Palette.dim)) }
        return c
    }

    static let columns: [StatTable.Column] = [
        .init(title: "Organization / repository", right: false), .init(title: "Runs", width: 60), .init(title: "Minutes", width: 76),
        .init(title: "Change", width: 90), .init(title: "Pass", width: 56), .init(title: "Median", width: 60), .init(title: "p90", width: 56),
        .init(title: "Findings", width: 72),
    ]

    /// The shown repositories of each organization.
    static let shownRepos = 4

    /// One row for each organization, then its repositories, the most minutes first. A repository row opens CI with that repository.
    static func repoLines(_ repos: [CIRepoStats], go: @escaping (Route) -> Void) -> [StatTable.Line] {
        let byOrg = Dictionary(grouping: repos, by: \.org)
        let orgs = byOrg.map { org, list in (org: org, list: list.sorted { $0.minutes > $1.minutes }, total: sum(list, org: org)) }
            .sorted { $0.total.minutes > $1.total.minutes }
        var out: [StatTable.Line] = []
        for o in orgs {
            let n = o.list.count
            let name = NSStackView(h: [Glyph("circle.fill", color: repoColor(o.org), size: 7), NSTextField.text(o.org, size: 12.5, weight: .semibold),
                                       NSTextField.text("· \(n) repositor\(n == 1 ? "y" : "ies")", size: 12, color: Palette.dim)], spacing: 5)
            out.append(line(o.total, name: name, label: "\(o.org), \(n) repositories", group: true, go: nil))
            for r in o.list.prefix(shownRepos) {
                out.append(line(r, name: RepoLabel(r.repo), label: r.repo, group: false) { go(.insights(.ci, focus: r.repo)) })
            }
            if n > shownRepos {
                let rest = Array(o.list.dropFirst(shownRepos))
                out.append(line(sum(rest, org: o.org), name: NSTextField.text("\(o.org) / \(rest.count) more", size: 12, color: Palette.dim),
                                label: "\(o.org), \(rest.count) more repositories", group: false, go: nil))
            }
        }
        return out
    }

    private static func sum(_ list: [CIRepoStats], org: String) -> CIRepoStats {
        let runs = list.reduce(0) { $0 + $1.runs }
        let w = { (f: (CIRepoStats) -> Double) in runs == 0 ? 0 : list.reduce(0.0) { $0 + f($1) * Double($1.runs) } / Double(runs) }
        return CIRepoStats(repo: org, org: org, runs: runs, minutes: list.reduce(0) { $0 + $1.minutes },
                           previousMinutes: list.reduce(0) { $0 + $1.previousMinutes }, passRate: w(\.passRate),
                           medianMinutes: w(\.medianMinutes), p90Minutes: w(\.p90Minutes), findings: list.reduce(0) { $0 + $1.findings })
    }

    private static func line(_ r: CIRepoStats, name: NSView, label: String, group: Bool, go: (() -> Void)?) -> StatTable.Line {
        let diff = r.minutes - r.previousMinutes
        let change = abs(diff) < 0.5 ? "=" : (diff > 0 ? "▲ +" : "▼ −") + InsightsFormat.int(abs(diff))
        let weight: NSFont.Weight = group ? .semibold : .regular
        var findings: NSView = NSTextField.text("", size: 12)
        if r.findings > 0 {
            let p = Pill(.warning, text: "\(r.findings)")
            p.setAccessibilityLabel("\(r.findings) open finding\(r.findings == 1 ? "" : "s")")
            findings = p
        }
        let cells: [NSView] = [
            name, StatTable.num(InsightsFormat.int(r.runs), weight: weight), StatTable.num(InsightsFormat.int(r.minutes), weight: weight),
            StatTable.num(change, color: abs(diff) < 0.5 ? Palette.dim : diff > 0 ? Palette.bad : Palette.ok, weight: .medium),
            StatTable.num(pct(r.passRate), weight: weight), StatTable.num(InsightsFormat.one(r.medianMinutes)),
            StatTable.num(InsightsFormat.one(r.p90Minutes)), findings,
        ]
        let spoken = "\(label): \(r.runs) runs, \(InsightsFormat.int(r.minutes)) minutes, " + (diff > 0 ? "up " : "down ")
            + "\(InsightsFormat.int(abs(diff))), \(pct(r.passRate)) passed" + (r.findings > 0 ? ", \(r.findings) findings" : "")
        return StatTable.Line(cells: cells, label: spoken, group: group, onClick: go)
    }
}
