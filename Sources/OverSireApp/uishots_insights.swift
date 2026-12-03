import Foundation
import OverSireCore

// The Insights sample of the approved preview: 16 repositories in 4 organizations, 8 findings, 2 machines and 6 Verify runs.
extension UIShots {
    static let findingID = "f-sample"

    func seedInsights() {
        insights = ShotInsights(now: Date())
    }
}

final class ShotInsights: InsightsData {
    let findings: [VerifyFinding]
    let runs: [VerifyRun]
    let available: Set<String> = [DaemonInfo.verify, DaemonInfo.verifyFindings, DaemonInfo.ciStats]
    private let now: Date

    init(now: Date) {
        self.now = now
        findings = Self.findings(now)
        runs = Self.runs(now)
    }

    var counts: [VerifyFindingState: Int] { findings.reduce(into: [:]) { $0[$1.state, default: 0] += 1 } }
    var longWaits: Int { waits(now: now) }
    func open(_ id: String) {}

    func stats(days: Int, org: String?) async -> (ci: CIStats?, load: VerifyStats?, error: String?) {
        (Self.ci(days: days, org: org, now: now), Self.load(days: days, org: org, now: now), nil)
    }

    private static func day(_ now: Date, _ back: Double) -> Date { now.addingTimeInterval(-back * 86_400) }

    private static func iso(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }

    private static func findings(_ now: Date) -> [VerifyFinding] {
        func ev(_ count: Int, note: String? = nil, minutes: Double? = nil, runs: [VerifyEvidenceRun]? = nil) -> VerifyEvidence {
            VerifyEvidence(runs: runs, minutes: minutes, count: count, note: note)
        }
        let release = [VerifyEvidenceRun(url: "https://github.com/trebi-ai/trebi-ui/actions/runs/1184", minutes: 1284, at: day(now, 1), number: 1184),
                       VerifyEvidenceRun(url: "https://github.com/trebi-ai/trebi-ui/actions/runs/1186", minutes: 1268, at: day(now, 1), number: 1186)]
        return [
            VerifyFinding(id: UIShots.findingID, repo: "trebi-ai/trebi-ui", detector: "noTimeout", severity: .high, state: .new,
                          title: "Release runs hang with no timeout", evidence: ev(2, note: "median 6.5 min, p90 7.5 min", minutes: 2552, runs: release),
                          minutes30d: 2552, openedAt: day(now, 1), subject: ".github/workflows/release.yml",
                          rule: "No timeout: a run over 3× its median, with no limit", workflow: "release", lastSeen: day(now, 1)),
            VerifyFinding(id: "f-full-suite", repo: "trebi-ai/trebi-pro", detector: "fullSuite", severity: .high, state: .inProgress,
                          title: "Releases run the full suite again", evidence: ev(89, note: "4 organizations · 74% of minutes"),
                          openedAt: day(now, 6), waitsFor: "verify"),
            VerifyFinding(id: "f-reruns", repo: "trebi-ai/trebi", detector: "reruns", severity: .medium, state: .new,
                          title: "Many second attempts", evidence: ev(43, note: "43 of 114 runs"), openedAt: day(now, 2)),
            VerifyFinding(id: "f-merge", repo: "Big-Time-Data/big-timer", detector: "mergeRerun", severity: .medium, state: .inProgress,
                          title: "CI runs again after a merge", evidence: ev(32, note: "32 runs"), minutes30d: 279, openedAt: day(now, 9)),
            VerifyFinding(id: "f-push", repo: "oversire/cli", detector: "pushBeforePass", severity: .medium, state: .new,
                          title: "Pushes before tests pass", evidence: ev(19, note: "19 of 72 runs failed"), openedAt: day(now, 3)),
            VerifyFinding(id: "f-chain", repo: "trebi-ai/trebi", detector: "crossRepo", severity: .medium, state: .new,
                          title: "One push starts a release in another repo", evidence: ev(89, note: "trebi → trebi-pro · 89 runs"), openedAt: day(now, 4)),
            VerifyFinding(id: "f-double", repo: "oversire/oversire", detector: "doubleTrigger", severity: .low, state: .new,
                          title: "Two CI runs for each PR push", evidence: ev(14, note: "push and pull_request"), openedAt: day(now, 5)),
            VerifyFinding(id: "f-sync", repo: "towertail/towertail", detector: "syncedBuild", severity: .low, state: .new,
                          title: "Build folders in a synced folder", evidence: ev(1, note: "This Mac · Syncthing, 1.5 GB"), openedAt: day(now, 5)),
        ]
    }

    private static func runs(_ now: Date) -> [VerifyRun] {
        func at(_ min: Double) -> Date { now.addingTimeInterval(-min * 60) }
        return [
            VerifyRun(id: "v1", key: "k1", repo: "oversire/oversire", command: "swift test --filter OverSireAppTests", tool: "swift test", full: false,
                      machine: "mbp", requester: "claude", item: "OVERSIRE-639", state: .running, queuedAt: at(2), startedAt: at(1.5)),
            VerifyRun(id: "v2", key: "k2", repo: "trebi-ai/trebi", command: "go test ./...", tool: "go test", full: true, machine: "mini",
                      requester: "codex", state: .queued, queuedAt: at(3)),
            VerifyRun(id: "v3", key: "k3", repo: "trebi-ai/trebi-pro", command: "go test ./api/...", tool: "go test", full: false, machine: "mini",
                      requester: "claude", state: .passed, queuedAt: at(9), startedAt: at(9), endedAt: at(8), durationMs: 41_000,
                      answers: VerifyRun.Answers(ran: 1, shared: 2, cached: 0)),
            VerifyRun(id: "v4", key: "k4", repo: "towertail/towertail", command: "cargo test -p server", tool: "cargo test", full: false, machine: "mbp",
                      requester: "claude", state: .passed, queuedAt: at(14), startedAt: at(14), endedAt: at(13), durationMs: 65_000,
                      answers: VerifyRun.Answers(ran: 1, shared: 0, cached: 3)),
            VerifyRun(id: "v5", key: "k5", repo: "Big-Time-Data/big-timer", command: "xcodebuild test -testPlan Core", tool: "xcodebuild test", full: false,
                      machine: "mini", requester: "human", state: .passed, queuedAt: at(22), startedAt: at(22), endedAt: at(18), durationMs: 220_000),
            VerifyRun(id: "v6", key: "k6", repo: "oversire/cli", command: "go test ./verify/...", tool: "go test", full: false, machine: "mbp",
                      requester: "claude", item: "OVERSIRE-638", state: .failed, queuedAt: at(31), startedAt: at(31), endedAt: at(30), durationMs: 38_000,
                      exit: 1, failedTests: ["TestStatsRouteDaysAndSlots"]),
        ]
    }

    private static func repo(_ r: String, _ runs: Int, _ min: Double, _ was: Double, _ pass: Double, _ med: Double, _ p90: Double, _ f: Int = 0) -> CIRepoStats {
        CIRepoStats(repo: r, org: RunsPage.split(r).org, runs: runs, minutes: min, previousMinutes: was, passRate: pass, medianMinutes: med,
                    p90Minutes: p90, findings: f)
    }

    static func ci(days: Int, org: String?, now: Date) -> CIStats {
        let repos = [
            repo("trebi-ai/trebi-ui", 14, 2622, 56, 0.75, 7.0, 8.5, 1), repo("trebi-ai/trebi-pro", 40, 234, 130, 1, 6.8, 7.4, 1),
            repo("trebi-ai/trebi", 35, 148, 71, 1, 2.8, 8.2, 1), repo("trebi-ai/trebi-connectors", 13, 85, 121, 0.85, 4.0, 12.6),
            repo("trebi-ai/trebi-cloud", 6, 12, 20, 1, 1.4, 4.4), repo("trebi-ai/trebi-cli", 4, 8, 18, 1, 1.2, 2.0),
            repo("trebi-ai/trebi-docs", 3, 4, 12, 1, 1.0, 1.4), repo("trebi-ai/trebi-site", 1, 2, 8, 1, 1.1, 1.1),
            repo("Big-Time-Data/big-timer", 60, 863, 455, 0.92, 12.8, 26.4, 1),
            repo("towertail/towertail", 102, 392, 378, 0.93, 1.1, 12.1), repo("towertail/towertail-web", 14, 61, 70, 0.86, 2.4, 6.3),
            repo("towertail/towertail-cli", 8, 20, 22, 0.88, 2.1, 4.0), repo("towertail/towertail-docs", 3, 8, 10, 1, 1.4, 2.0),
            repo("oversire/oversire", 8, 181, 596, 1, 22.7, 27.6, 1), repo("oversire/cli", 12, 59, 117, 0.67, 4.2, 5.0, 1),
            repo("oversire/agent-binder", 0, 0, 8, 0, 0, 0),
        ].filter { org == nil || $0.org == org }
        let daily = [(6, 182, 290), (5, 240, 310), (4, 205, 280), (3, 268, 330), (2, 236, 300), (1, 3332, 281), (0, 236, 300)].map { back, m, p in
            CIStats.Day(day: iso(day(now, Double(back))), minutes: Double(m), previousMinutes: Double(p))
        }
        let weekly = [(27, 148), (20, 159), (13, 376), (6, 323)].map { back, n in
            CIStats.Week(weekStart: iso(day(now, Double(back))), runs: n, minutes: Double(n) * 9)
        }
        let wf = { (r: String, w: String, t: String, n: Int, m: Double, f: Int) in
            CIStats.Workflow(repo: r, workflow: w, trigger: t, runs: n, minutes: m, avgMinutes: m / Double(max(1, n)), failed: f)
        }
        let long = { (r: String, w: String, n: Int, m: Double, c: String, e: String, back: Double) in
            CIStats.LongRun(repo: r, workflow: w, run: "\(n)00\(n)", number: n, url: "https://github.com/\(r)/actions/runs/\(n)", minutes: m,
                            conclusion: c, event: e, at: day(now, back))
        }
        let flaky = { (r: String, w: String, e: String, sha: String) in
            CIStats.FailThenPass(repo: r, workflow: w, event: e, sha: sha, failedRun: "1\(sha.count)", passedRun: "2\(sha.count)", minutes: 4)
        }
        return CIStats(
            days: days, org: org, since: day(now, Double(days)), until: now, previousDays: days,
            current: CITotals(runs: 323, minutes: 4699, passRate: 0.92, medianMinutes: 5.1, p90Minutes: 15.5, reruns: 34, hung: 2,
                              hungMinutes: 2552, failedRate: 0.08),
            previous: CITotals(runs: 376, minutes: 2091, passRate: 0.89, medianMinutes: 3.4, p90Minutes: 12.2, reruns: 17, hung: 0, failedRate: 0.11),
            daily: daily,
            byTrigger: [CIStats.Trigger(event: "push", minutes: 5636, runs: 702), CIStats.Trigger(event: "workflow_dispatch", minutes: 1720, runs: 31),
                        CIStats.Trigger(event: "pull_request", minutes: 783, runs: 190), CIStats.Trigger(event: "repository_dispatch", minutes: 587, runs: 89),
                        CIStats.Trigger(event: "schedule", minutes: 196, runs: 33)],
            weekly: weekly, repos: repos,
            workflows: [wf("trebi-ai/trebi-ui", "release", "push", 41, 1501, 9), wf("trebi-ai/trebi-ui", "release", "workflow_dispatch", 2, 1275, 0),
                        wf("oversire/oversire", "Release", "push", 52, 1236, 3), wf("trebi-ai/trebi", "dispatch", "push", 66, 736, 7),
                        wf("trebi-ai/trebi-pro", "release", "repository_dispatch", 89, 587, 0),
                        wf("Big-Time-Data/big-timer", "Big-Timer CI", "push, pull_request", 48, 501, 3),
                        wf("Big-Time-Data/big-timer", "Release Big-Timer", "workflow_dispatch", 16, 360, 0),
                        wf("towertail/towertail", "server", "push, pull_request", 70, 355, 10), wf("oversire/cli", "CI", "push", 40, 210, 13)],
            longest: [long("trebi-ai/trebi-ui", "release", 1184, 1284, "cancelled", "push", 1),
                      long("trebi-ai/trebi-ui", "release", 1186, 1268, "cancelled", "workflow_dispatch", 1),
                      long("trebi-ai/trebi", "dispatch", 811, 70, "failure", "push", 15), long("oversire/oversire", "Release", 402, 47, "success", "push", 13),
                      long("Big-Time-Data/big-timer", "Release Big-Timer", 96, 46, "cancelled", "workflow_dispatch", 1),
                      long("oversire/cli", "CI", 233, 9, "failure", "push", 2)],
            failThenPass: [flaky("towertail/towertail", "CLA", "pull_request_target", "a1"), flaky("towertail/towertail", "CLA", "pull_request_target", "b22"),
                           flaky("trebi-ai/trebi-cloud", "e2e-remote-mcp", "workflow_dispatch", "c333"),
                           flaky("trebi-ai/trebi-cloud", "e2e-relay", "workflow_dispatch", "d4444"), flaky("trebi-ai/trebi-cloud", "check", "push", "e5"),
                           flaky("oversire/cli", "CI", "push", "f6")],
            runnerWait: CIStats.RunnerWait(medianSeconds: 66, p90Seconds: 240, topRepo: "trebi-ai/trebi", topRepoSeconds: 306),
            rerunTop: CIStats.RerunTop(repo: "trebi-ai/trebi", reruns: 43), releaseShare: 0.74)
    }

    static func load(days: Int, org: String?, now: Date) -> VerifyStats {
        let hours = [0, 0, 0, 0, 0, 0, 1, 4, 18, 41, 46, 39, 22, 35, 52, 48, 37, 29, 18, 12, 9, 6, 3, 1]
        let repos = [
            VerifyStats.Repo(repo: "oversire/oversire", requests: 131, cachedRate: 0.48, medianSeconds: 52, selected: 3, targets: 11, mapKind: "swiftpm",
                             mapState: "active"),
            VerifyStats.Repo(repo: "trebi-ai/trebi", requests: 96, cachedRate: 0.39, medianSeconds: 31, selected: 4, targets: 38, mapKind: "go",
                             mapState: "active"),
            VerifyStats.Repo(repo: "Big-Time-Data/big-timer", requests: 74, cachedRate: 0.35, medianSeconds: 220, selected: 1, targets: 3, mapKind: "xcode",
                             mapState: "active"),
            VerifyStats.Repo(repo: "towertail/towertail", requests: 62, cachedRate: 0.44, medianSeconds: 65, selected: 2, targets: 9, mapKind: "cargo",
                             mapState: "active"),
            VerifyStats.Repo(repo: "trebi-ai/trebi-ui", requests: 49, cachedRate: 0.31, medianSeconds: 108, mapKind: "npm", mapState: "draft"),
        ].filter { org == nil || RunsPage.split($0.repo).org == org }
        return VerifyStats(
            days: days, org: org, since: day(now, Double(days)), until: now,
            counts: VerifyCounts(requests: 412, ran: 171, cached: 168, shared: 41, ciJobsCovered: 32, savedSeconds: 68_400),
            previous: VerifyCounts(requests: 350, ran: 160, cached: 130, shared: 30, savedSeconds: 50_000),
            slots: [VerifyStats.Slots(machine: "mbp", used: 1.3, total: 2), VerifyStats.Slots(machine: "mini", used: 2, total: 4)],
            byHour: hours,
            waits: VerifyStats.Waits(medianSeconds: 18, p90Seconds: 160, over5min: 6, peakQueue: 9, peakAt: day(now, 2), memoryPressure: .normal),
            repos: repos)
    }
}
