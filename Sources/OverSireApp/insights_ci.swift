import Cocoa
import OverSireCore

// The CI tab: where the run-minutes go. With a focus repository, the lists show only that repository.
enum InsightsCI {
    /// A short name for a GitHub event.
    static func trigger(_ event: String, short: Bool = false) -> String {
        switch event {
        case "push": return "push"
        case "pull_request": return short ? "PR" : "pull request"
        case "pull_request_target": return short ? "PR target" : "pull request target"
        case "workflow_dispatch": return short ? "manual" : "manual dispatch"
        case "repository_dispatch": return "repo dispatch"
        case "schedule": return "schedule"
        case "workflow_run": return "workflow run"
        default: return event.replacingOccurrences(of: "_", with: " ")
        }
    }

    static func rows(stats s: CIStats, focus: String?, go: @escaping (Route) -> Void) -> [PageRow] {
        let mine = { (repo: String) in focus == nil || repo == focus }
        let workflows = s.workflows.filter { mine($0.repo) }
        let longest = s.longest.filter { mine($0.repo) }
        let flaky = s.failThenPass.filter { mine($0.repo) }
        var rows: [PageRow] = []
        if let focus {
            rows.append(PageRow("focus", focus) {
                let chip = Chiplet(focus, symbol: "xmark", color: Palette.fg, fill: Palette.acc.withAlphaComponent(0.18)) { go(.insights(.ci)) }
                chip.setAccessibilityLabel("Show all repositories, now \(focus)")
                return NSStackView(h: [NSTextField.text("Repository", size: 12, color: Palette.dim), chip, Spacer()], spacing: 6)
            })
        }
        if let r = s.repos.first(where: { $0.repo == focus }) {
            rows.append(PageRow("tiles", r) { tiles(r) })
        } else {
            rows.append(PageRow("tiles", s.current, s.previous, s.releaseShare, s.rerunTop, s.runnerWait) { tiles(s) })
        }
        let all = focus == nil ? "" : " (all repositories)"
        rows.append(PageRow("triggers", s.byTrigger, all) {
            let c = Card(title: "Run-minutes by trigger" + all, spacing: 8)
            let top = s.byTrigger.map(\.minutes).max() ?? 0
            for t in s.byTrigger {
                c.add(ValueBar(trigger(t.event), value: t.minutes, max: top, text: InsightsFormat.int(t.minutes) + " min"))
            }
            if s.byTrigger.isEmpty { c.add(NSTextField.text("No runs in this period.", size: 12.5, color: Palette.dim)) }
            return c
        })
        rows.append(PageRow("weekly", s.weekly, all) {
            let c = Card(title: "Runs for each 7 days" + all, spacing: 8)
            let top = Double(s.weekly.map(\.runs).max() ?? 0)
            for w in s.weekly {
                let end = InsightsFormat.isoDate(w.weekStart).map { InsightsFormat.day($0.addingTimeInterval(6 * 86_400)) } ?? w.weekStart
                c.add(ValueBar("to \(end)", value: Double(w.runs), max: top, text: "\(InsightsFormat.int(w.runs)) runs", titleWidth: 120))
            }
            return c
        })
        rows.append(PageRow("workflows", workflows) {
            StatTable(title: "Workflows by run-minutes", columns: [
                .init(title: "Organization / repository", right: false), .init(title: "Workflow", width: 170, right: false),
                .init(title: "Trigger", width: 110, right: false), .init(title: "Runs", width: 56), .init(title: "Minutes", width: 70),
                .init(title: "Avg", width: 56), .init(title: "Failed", width: 60),
            ], lines: workflows.map { w in
                let trig = w.trigger.split(separator: ",").map { trigger($0.trimmingCharacters(in: .whitespaces), short: true) }.joined(separator: ", ")
                return StatTable.Line(cells: [
                    RepoLabel(w.repo), NSTextField.text(w.workflow, size: 12.5), NSTextField.text(trig, size: 12, color: Palette.mut),
                    StatTable.num(InsightsFormat.int(w.runs)), StatTable.num(InsightsFormat.int(w.minutes)), StatTable.num(InsightsFormat.one(w.avgMinutes)),
                    StatTable.num(InsightsFormat.int(w.failed), color: w.failed > 0 ? Palette.bad : Palette.dim),
                ], label: "\(w.repo), \(w.workflow): \(w.runs) runs, \(InsightsFormat.int(w.minutes)) minutes, \(w.failed) failed")
            })
        })
        rows.append(PageRow("longest", longest) {
            StatTable(title: "Longest runs", columns: [
                .init(title: "Run", right: false), .init(title: "Trigger", width: 110, right: false), .init(title: "Day", width: 60, right: false),
                .init(title: "Result", width: 110, right: false), .init(title: "Minutes", width: 80),
            ], lines: longest.map { r in
                let look = result(r.conclusion)
                return StatTable.Line(cells: [
                    NSTextField.text("\(r.repo) · \(r.workflow) #\(r.number)", size: 12.5),
                    NSTextField.text(r.event.map { trigger($0) } ?? "", size: 12, color: Palette.mut),
                    NSTextField.text(r.at.map(InsightsFormat.day) ?? "", size: 12, color: Palette.mut),
                    VerifyLook.label(look), StatTable.num(InsightsFormat.int(r.minutes) + " min", weight: .medium),
                ], label: "\(r.repo), \(r.workflow) run \(r.number): \(look.word), \(InsightsFormat.int(r.minutes)) minutes") {
                    go(.run(repo: r.repo, id: r.run))
                }
            })
        })
        rows.append(PageRow("flaky", flaky) {
            let groups = Dictionary(grouping: flaky) { "\($0.repo)|\($0.workflow)" }.values
                .map { list in (first: list[0], count: list.count) }
                .sorted { ($0.count, $1.first.repo) > ($1.count, $0.first.repo) }
            return StatTable(title: "Fail, then pass on the same commit", trailing: [NSTextField.text("flaky candidates", size: 11.5, color: Palette.dim)],
                             columns: [.init(title: "Workflow", right: false), .init(title: "Trigger", width: 150, right: false), .init(title: "Times", width: 70)],
                             lines: groups.map { g in
                                 StatTable.Line(cells: [
                                     NSTextField.text("\(g.first.repo) · \(g.first.workflow)", size: 12.5),
                                     NSTextField.text(g.first.event.map { trigger($0) } ?? "", size: 12, color: Palette.mut),
                                     StatTable.num("\(g.count) time\(g.count == 1 ? "" : "s")"),
                                 ], label: "\(g.first.repo), \(g.first.workflow): failed, then passed, \(g.count) times") {
                                     go(.run(repo: g.first.repo, id: g.first.failedRun))
                                 }
                             }, empty: "No workflow failed and then passed on the same commit.")
        })
        return rows
    }

    static func result(_ conclusion: String) -> VerifyLook.Look {
        switch conclusion {
        case "success": return VerifyLook.Look(shape: "✓", word: "Passed", color: Palette.ok)
        case "cancelled": return VerifyLook.Look(shape: "✕", word: "Cancelled", color: Palette.dim)
        case "timed_out": return VerifyLook.Look(shape: "✕", word: "Timed out", color: Palette.bad)
        case "": return VerifyLook.Look(shape: "◐", word: "Running", color: Palette.run)
        default: return VerifyLook.Look(shape: "✕", word: "Failed", color: Palette.bad)
        }
    }

    /// The tiles of the focus repository.
    private static func tiles(_ r: CIRepoStats) -> NSView {
        InsightTile.line([
            InsightTile(InsightsFormat.int(r.minutes), "run-minutes", delta: InsightsOverview.delta(r.minutes, was: r.previousMinutes, upIsBad: true,
                                                                                                 format: InsightsFormat.int)),
            InsightTile(InsightsFormat.int(r.runs), "runs"),
            InsightTile(pct(r.passRate), "pass rate"),
            InsightTile("\(InsightsFormat.one(r.medianMinutes)) / \(InsightsFormat.one(r.p90Minutes))", "median / p90 minutes"),
            InsightTile(InsightsFormat.int(r.findings), "open findings"),
        ])
    }

    private static func tiles(_ s: CIStats) -> NSView {
        let c = s.current
        let failed = Int((Double(c.runs) * c.failedRate).rounded())
        let reruns = s.rerunTop.map { " · \(InsightsFormat.int($0.reruns)) in \(RunsPage.split($0.repo).name)" } ?? ""
        let w = s.runnerWait
        let top = w.topRepo.map { r in " · \(RunsPage.split(r).name) " + InsightsFormat.one((w.topRepoSeconds ?? 0) / 60) } ?? ""
        return InsightTile.line([
            InsightTile(InsightsFormat.int(c.minutes), "run-minutes", delta: InsightsOverview.delta(c.minutes, was: s.previous.minutes, upIsBad: true,
                                                                                                 format: InsightsFormat.int)),
            InsightTile(pct(s.releaseShare), "in release, deploy and dispatch workflows"),
            InsightTile("\(InsightsFormat.one(c.medianMinutes)) / \(InsightsFormat.one(c.p90Minutes))", "median / p90 minutes"),
            InsightTile(InsightsFormat.int(failed), "failed runs · " + pct(c.failedRate)),
            InsightTile(InsightsFormat.int(c.reruns), "reruns" + reruns),
            InsightTile(InsightsFormat.one(w.medianSeconds / 60) + " min", "wait for a runner" + top),
        ])
    }
}
