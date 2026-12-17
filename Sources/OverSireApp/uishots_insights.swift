import Foundation
import OverSireCore

// The Insights sample of the approved preview: 16 repositories in 4 organizations, 8 findings, 2 machines and 7 Verify runs.
extension UIShots {
    static let findingID = "f-sample"
    static let progressID = "f-progress"
    static let progressItem = "BTD-41"
    static let rerunsID = "f-reruns"

    func seedInsights() {
        let shot = ShotInsights(now: Date())
        insights = shot
        VerifyRunPage.source = ShotVerifySource(runs: shot.runs)
    }

    /// The Fix run of f-progress on BTD-41, at step 2 of 4. Only the f-progress shot sets it.
    func seedFixRun() {
        guard let book = PROJECTS_CFG.runtime.runbook(Runbook.fixID) else { return }
        let project = ProjectRef(account: AccountID(provider: "plane", id: "big-time-data"), id: "btd", key: "BTD")
        let ref = ItemRef(project: project, id: "btd-41", key: Self.progressItem, url: URL(string: "https://plane.so/btd/41")!)
        let t0 = Date().addingTimeInterval(-40 * 60)
        let run = RunbookRun(id: RunbookRunID(rawValue: "rb_findings"), item: ref, title: "Fix CI waste: CI runs again after a merge (Big-Time-Data/big-timer)",
                             machine: "mini", runtime: "orca", repo: "/Users/fritz/BTD/big-timer", runbook: book, agents: [:], state: .running,
                             current: book.steps[1].id, steps: [StepRun(step: book.steps[0].id, state: .done, started: t0, ended: t0.addingTimeInterval(1500)),
                                                                StepRun(step: book.steps[1].id, state: .working, started: t0.addingTimeInterval(1560))],
                             started: t0, updated: Date())
        RUNBOOKS.set([run])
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
    var mayRank: Bool { true }
    func rankAgain() {}

    var note: VerifyNote? {
        VerifyNote(week: VerifyFindingsAI.week(of: now), text: [
            "Two hung trebi-ui release runs on Dec 2 make 54% of the minutes of this week. Without them, the minutes are flat: 2,147 against 2,091.",
            "Runs for each 7 days went from 148 to 376 in two weeks. Agents push more often, in smaller commits.",
            "trebi ran 13 of 35 runs a second time (37%). Findings has the cause.",
            "oversire/cli passes 67% of its runs, the lowest of all repositories.",
        ].joined(separator: "\n"), at: now, model: "claude · opus", since: Self.day(now, 7), until: now)
    }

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
                          rule: "No timeout: a run over 3× its median, with no limit", workflow: "release", lastSeen: day(now, 1), rank: 1,
                          why: "The release job has no timeout-minutes, so GitHub stops it only after 6 hours of each job. "
                              + "The two runs waited on the notarization step until you cancelled them.",
                          fixShape: .timeout,
                          diff: ".github/workflows/release.yml\n jobs:\n   release:\n     runs-on: macos-15\n+    timeout-minutes: 30\n     steps:",
                          steps: ["Make the item \"Add a timeout to the trebi-ui release\" in Trebi.",
                                  "Start a session with the agent claude-max on mini, in .wt/<key>.",
                                  "The agent makes the change and runs Verify.",
                                  "trebi-ui uses PRs, so the agent opens a PR. You review and merge it.",
                                  "The finding closes when a release on main has the limit."],
                          aiAt: day(now, 0), aiModel: "claude · opus"),
            VerifyFinding(id: "f-full-suite", repo: "trebi-ai/trebi-pro", detector: "fullSuite", severity: .high, state: .inProgress,
                          title: "Releases run the full suite again", evidence: ev(89, note: "4 organizations · 74% of minutes"),
                          openedAt: day(now, 6), waitsFor: "verify"),
            VerifyFinding(id: UIShots.rerunsID, repo: "trebi-ai/trebi", detector: "reruns", severity: .medium, state: .new,
                          title: "Many second attempts", evidence: ev(43, note: "43 of 114 runs"), openedAt: day(now, 2), rank: 2,
                          why: "Most second attempts are manual reruns of dispatch after notify-pro fails with HTTP 502. The job has no retry."),
            VerifyFinding(id: UIShots.progressID, repo: "Big-Time-Data/big-timer", detector: "mergeRerun", severity: .medium, state: .inProgress,
                          title: "CI runs again after a merge", evidence: ev(32, note: "32 runs"), minutes30d: 279, fix: .workOrder,
                          item: UIShots.progressItem, run: "rb_findings", openedAt: day(now, 9), changedBy: .human, session: "s-findings",
                          pr: "https://github.com/Big-Time-Data/big-timer/pull/96", rank: 3,
                          why: "Each merge to main runs the full CI again on the same tree.", aiAt: day(now, 0)),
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
            VerifyRun(id: "v1", key: "k1", repo: "oversire/oversire", command: "swift test --filter PageReconcileTests/testFiveHundredRowsApplyFast", tool: "swift test", full: false,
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
            VerifyRun(id: "v6", key: "k6", repo: "oversire/cli", dir: "/Users/fritz/Projects/oversire-workspace/cli/verify", path: "verify",
                      command: "go test ./verify/...", tool: "go test", head: "7c3d55b1e2f4a6081c9d3e5f7a0b2c4d6e8f1a3b", clean: false,
                      full: false, machine: "mbp", requester: "claude", session: "work:OVERSIRE-638", item: "OVERSIRE-638", state: .failed, queuedAt: at(31), startedAt: at(30.5),
                      endedAt: at(29.9), durationMs: 38_000, exit: 1, failedTests: ["TestStatsRouteDaysAndSlots"],
                      answers: VerifyRun.Answers(ran: 1, shared: 0, cached: 0), toolchains: [VerifyToolchain(name: "go", version: "go1.26.5 darwin/arm64")]),
            VerifyRun(id: "v7", key: "k7", repo: "oversire/cli", dir: "/Users/fritz/Projects/oversire-workspace/cli", command: "go test ./...", tool: "go test",
                      full: true, machine: "mbp", requester: "claude", session: "work:OVERSIRE-951", item: "OVERSIRE-951", state: .running,
                      queuedAt: at(25.2), startedAt: at(25),
                      stall: VerifyStall(since: at(20), hint: "No output and no CPU for 5 min. The screen is locked. A macOS prompt can block this run. "
                                             + "Unlock the Mac and look for a prompt.", screenLocked: true)),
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
            repos: repos,
            bypass: VerifyStats.Bypass(turns: 412, unseenTurns: 31, verified: 18, local: 95, escapes: 7, refused: 12, hookBypasses: 3, agents: [
                .init(name: "claude/claude-opus-5-5", turns: 300, unseenTurns: 31, verified: 15, local: 80, escapes: 6, refused: 10, hookBypasses: 3),
                .init(name: "codex/gpt-5.5", turns: 112, unseenTurns: 0, verified: 3, local: 15, escapes: 1, refused: 2),
            ], repos: [
                .init(name: "oversire/cli", turns: 210, unseenTurns: 20, verified: 12, local: 52, escapes: 4, refused: 9),
                .init(name: "oversire/oversire", turns: 120, unseenTurns: 6, verified: 5, local: 30, escapes: 2, refused: 2),
                .init(name: "", turns: 82, unseenTurns: 5, verified: 1, local: 13, escapes: 1, refused: 1),
            ]))
    }
}

/// The runs of the shot data and a fixed log with a failed test.
final class ShotVerifySource: VerifyRunSource {
    private let runs: [VerifyRun]

    init(runs: [VerifyRun]) { self.runs = runs }

    func run(_ id: String) async throws -> VerifyRun {
        guard let r = runs.first(where: { $0.id == id }) else { throw ProviderError.notFound }
        return r
    }

    func log(_ id: String, after: Int, wait: TimeInterval) async throws -> VerifyLog {
        let data = after == 0 ? Self.lines.joined(separator: "\n") + "\n" : ""
        return VerifyLog(run: id, data: data, next: Self.lines.joined(separator: "\n").utf8.count + 1, done: after != 0)
    }

    private static let lines = [
        "=== RUN   TestStatsRouteDays",
        "--- PASS: TestStatsRouteDays (0.01s)",
        "=== RUN   TestStatsRouteDaysAndSlots",
        "    stats_test.go:88: slots = 3, want 4",
        "    stats_test.go:91: days = [6 5 4], want [6 5 4 3]",
        "--- FAIL: TestStatsRouteDaysAndSlots (0.02s)",
        "=== RUN   TestStatsRouteOrg",
        "--- PASS: TestStatsRouteOrg (0.00s)",
        "=== RUN   TestLedgerKeepsRuns",
        "--- PASS: TestLedgerKeepsRuns (0.04s)",
        "=== RUN   TestLedgerTrimsOldRuns",
        "--- PASS: TestLedgerTrimsOldRuns (0.03s)",
        "=== RUN   TestBrokerQueuesWhenFull",
        "--- PASS: TestBrokerQueuesWhenFull (0.12s)",
        "=== RUN   TestBrokerSharesAnIdenticalRun",
        "--- PASS: TestBrokerSharesAnIdenticalRun (0.21s)",
        "=== RUN   TestBrokerCachesAPass",
        "--- PASS: TestBrokerCachesAPass (0.09s)",
        "=== RUN   TestBrokerCancel",
        "--- PASS: TestBrokerCancel (0.05s)",
        "=== RUN   TestRemoteLogProxy",
        "--- PASS: TestRemoteLogProxy (0.31s)",
        "=== RUN   TestRemoteLogOffline",
        "--- PASS: TestRemoteLogOffline (0.02s)",
        "=== RUN   TestLogKeepsTheLast20MB",
        "--- PASS: TestLogKeepsTheLast20MB (1.80s)",
        "=== RUN   TestLogWaitStopsAt30s",
        "--- PASS: TestLogWaitStopsAt30s (0.01s)",
        "=== RUN   TestFindingsWeeklyJob",
        "--- PASS: TestFindingsWeeklyJob (0.07s)",
        "=== RUN   TestToolchainPins",
        "--- PASS: TestToolchainPins (0.02s)",
        "FAIL",
        "FAIL\tgithub.com/oversire/cli/verify\t3.84s",
        "FAIL",
    ]
}
