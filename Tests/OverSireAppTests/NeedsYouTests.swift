import OverSireCore
import XCTest
import OverSireAI
@testable import OverSireApp

final class NeedsYouTests: XCTestCase {
    private func j(_ key: String, _ v: StatusReply.State, at: TimeInterval, headline: String = "") -> SessionStatus {
        SessionStatus(id: key, key: key, reply: StatusReply(state: v, headline: headline), ticks: [], at: Date(timeIntervalSince1970: at),
                      trigger: .idle, byAI: true, read: "")
    }

    private func n(_ k: NeedsYou.Kind, _ key: String, at: TimeInterval = 0) -> NeedsYou {
        NeedsYou(kind: k, key: key, reason: "", at: Date(timeIntervalSince1970: at), route: .home)
    }

    func testChecksGiveOneRowForEachStatus() {
        let rows = NeedsYou.checks([j("A-1", .done, at: 10), j("A-2", .stuck, at: 20, headline: "Edits the same test"),
                                    j("A-3", .unfinished, at: 30), j("A-4", .blocked, at: 40), j("A-5", .working, at: 50)])
        XCTAssertEqual(rows.map(\.kind), [.done, .stuck, .notFinished])
        XCTAssertEqual(rows.map(\.reason), ["Looks done · approve to free the slot", "Edits the same test", "Not finished"])
        XCTAssertEqual(rows.map(\.act), [.approve("A-1"), .nudge("A-2"), .ask("A-3")])
        XCTAssertTrue(NeedsYou.checks([]).isEmpty)
    }

    func testOneRowForEachItemAndTheMostUrgentWins() {
        let got = NeedsYou.merged([n(.notFinished, "A-1", at: 50), n(.needsInput, "A-1", at: 10), n(.review, "app #3", at: 99),
                                   n(.stuck, "A-2", at: 20), n(.usageLimit, "A-3", at: 5)])
        XCTAssertEqual(got.map(\.key), ["A-1", "A-3", "A-2", "app #3"])
        XCTAssertEqual(got.first?.kind, .needsInput, "the Orca row and the AI row of an item become one row")
    }

    @MainActor
    func testNeedsYouSkipsOverseenTurnEnds() {
        let d = TestAppData()
        let at = Date()
        d.agentIndex.seed("A-1", AgentSession(phase: .waiting, since: at, paneKey: "s-1", message: "Done?", overseer: "claude-1"))
        d.agentIndex.seed("A-2", AgentSession(phase: .waiting, since: at, paneKey: "s-2", message: "Done?"))
        let rows = NeedsYou.collect(d, now: at, runs: [])
        XCTAssertEqual(rows.filter { $0.kind == .needsInput }.map(\.key), ["A-2"], "an overseen session gives no row until it has a question")
    }

    @MainActor
    func testPlannedLimitIsNotInNeedsYou() {
        let d = TestAppData()
        let at = Date()
        let resets = at.addingTimeInterval(600)
        d.agentIndex.seed("A-1", AgentSession(phase: .limited, since: at, paneKey: "s-1",
                                              limit: .init(provider: "zai-coding-plan", resetsAt: resets, resume: .planned,
                                                           resumeAt: resets.addingTimeInterval(60), inRow: 0, cap: 3), machine: "mbp"))
        let rows = NeedsYou.collect(d, now: at, runs: []).filter { $0.kind == .usageLimit }
        XCTAssertTrue(rows.isEmpty)
    }

    @MainActor
    func testUnknownResetGivesARowWithResumeNow() {
        let d = TestAppData()
        let at = Date()
        d.agentIndex.seed("A-1", AgentSession(phase: .limited, since: at, paneKey: "s-1",
                                              limit: .init(provider: "openai", resume: .unknownReset, inRow: 0, cap: 3), machine: "mbp"))
        let rows = NeedsYou.collect(d, now: at, runs: []).filter { $0.kind == .usageLimit }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.reason, "Limited · reset time unknown · resume by hand")
        XCTAssertEqual(rows.first?.act, .resume("A-1"))
        XCTAssertEqual(rows.first?.tone.word, "Limited")
        XCTAssertEqual(rows.first?.tone.symbol, "hourglass.circle.fill")
        XCTAssertEqual(rows.first?.tone.color, Palette.limit)
    }

    @MainActor
    func testDaemonLimitWinsOverTheScreen() {
        let d = TestAppData()
        let at = Date()
        var w = SessionWatch(at: at)
        w.limit = "3pm"
        d.agentIndex.seed("A-1", AgentSession(phase: .limited, since: at, paneKey: "s-1",
                                              limit: .init(provider: "openai", resetsAt: at.addingTimeInterval(600), resume: .off, inRow: 0, cap: 3),
                                              machine: "mbp"),
                          watch: w)
        let rows = NeedsYou.collect(d, now: at, runs: []).filter { $0.kind == .usageLimit }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.reason, "Limited · auto-resume off")
        let l = d.agentIndex.limits.first
        XCTAssertEqual(l?.resetsAt, at.addingTimeInterval(600))
        XCTAssertNotEqual(l?.text, "3pm")
    }

    @MainActor
    func testStuckRunsGiveOneRow() {
        func run(_ n: Int, _ status: String, _ created: String, _ updated: String? = nil) -> Run {
            Run(id: "\(n)id", name: "release", displayTitle: "t", status: status, conclusion: status == "completed" ? "success" : nil, headBranch: "main",
                headSha: "s", event: "push", url: "https://github.com/trebi-ai/trebi-ui/actions/runs/\(n)", updatedAt: updated ?? created, createdAt: created,
                startedAt: nil, number: n, workflowName: "release", actorLogin: "a", attempt: 1)
        }
        let d = TestAppData()
        d.grouped = [("trebi-ai/trebi-ui", [run(136, "completed", "2026-12-02T17:17:00Z", "2026-12-02T17:24:00Z"),
                                            run(135, "queued", "2026-12-02T17:13:00Z"), run(134, "queued", "2026-12-02T16:58:00Z")])]
        let rows = NeedsYou.collect(d, now: parseISO("2026-12-03T08:10:00Z")!, runs: []).filter { $0.kind == .runsStuck }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].reason, "2 runs are stuck")
        XCTAssertEqual(rows[0].detail, "trebi-ui · release #134, #135 · queued 15 h")
        XCTAssertEqual(rows[0].key, "trebi-ui")
        XCTAssertEqual(rows[0].route, .runs(.all))
        XCTAssertNil(NeedsYou.runsStuck([], now: Date()))
    }

    func testFilters() {
        let kinds: [NeedsYou.Kind] = [.needsInput, .blocked, .usageLimit, .stuck, .notFinished, .openSubItems, .done, .runFailed, .runsStuck, .review, .mention]
        func of(_ f: NeedsYou.Filter) -> [NeedsYou.Kind] { kinds.filter(f.has) }
        XCTAssertEqual(of(.all), kinds)
        XCTAssertEqual(of(.blocked), [.needsInput, .blocked])
        XCTAssertEqual(of(.stuck), [.usageLimit, .stuck, .runsStuck])
        XCTAssertEqual(of(.notFinished), [.notFinished, .openSubItems])
        XCTAssertEqual(NeedsYou.Filter.allCases.map(\.title), ["All", "Blocked", "Stuck", "Not finished"])
    }

    func testDoneWithOpenSubItems() {
        let now = Date()
        let done = StatusOption(id: "d", name: "Done", color: "", group: "completed")
        let todo = StatusOption(id: "t", name: "Todo", color: "", group: "unstarted")
        func item(_ id: String, _ state: String, parent: String? = nil, ago: TimeInterval = 60) -> Item {
            Item(id: id, key: "A-\(id)", title: "T\(id)", url: "u", statusOptionId: state, fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: now, activityAt: now.addingTimeInterval(-ago), commentCount: 0, lastComment: nil,
                 mentionsMe: false, parentId: parent)
        }
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ProjectRef(workspace: "w", id: "p"), identifier: "A", title: "A", url: "", closed: false),
                                   statusOptions: [todo, done],
                                   items: [item("1", "d"), item("2", "t", parent: "1"), item("3", "t", parent: "1"),
                                           item("4", "d"), item("5", "d", parent: "4"),
                                           item("6", "d", ago: 8 * 86400), item("7", "t", parent: "6")],
                                   fetchedAt: now)
        let rows = NeedsYou.openSubItems([snap], now: now)
        XCTAssertEqual(rows.map(\.key), ["A-1"], "a finished parent and an old one give no row")
        XCTAssertEqual(rows.first?.reason, "Done with 2 open sub-items · T1")
        XCTAssertEqual(rows.first?.act, .closeSubItems("A-1"))
        XCTAssertEqual(rows.first?.kind.rawValue, NeedsYou.Kind.notFinished.rawValue + 1)
    }

    func testStepsInAFewWords() {
        func s(_ kind: String, _ text: String = "x") -> StatusReply.Step { StatusReply.Step(text: text, kind: kind) }
        XCTAssertEqual(NeedsYou.steps([]), "Blocked on you")
        XCTAssertEqual(NeedsYou.steps([s("approval", "Approve the cloud Worker deploy")]), "Approve the cloud Worker deploy")
        XCTAssertEqual(NeedsYou.steps([s("manual-check"), s("manual-check")]), "2 manual checks")
        XCTAssertEqual(NeedsYou.steps([s("secret"), s("approval"), s("login")]), "3 steps for you")
    }

    func testFailedRunCountsOnTheDefaultBranchOrOnMyPR() {
        func run(_ branch: String) -> Run {
            Run(id: "1", name: "ci", displayTitle: "", status: "completed", conclusion: "failure", headBranch: branch, headSha: "", event: "push",
                url: "", updatedAt: "", createdAt: "", startedAt: nil, number: 1, workflowName: "ci", actorLogin: nil)
        }
        func pr(_ branch: String, mine: Bool) -> ChangeRequest {
            ChangeRequest(number: 1, title: "", state: "OPEN", author: .init(login: "a"), headRefName: branch, baseRefName: "main", url: "",
                          createdAt: "", updatedAt: "", reviewDecision: nil, additions: 0, deletions: 0, isDraft: false, labels: [], body: nil, mine: mine)
        }
        let prs = [("o/app", [pr("fix-1", mine: true), pr("theirs", mine: false)])]
        XCTAssertTrue(NeedsYou.counts(run("main"), repo: "o/app", prs: prs))
        XCTAssertTrue(NeedsYou.counts(run("fix-1"), repo: "o/app", prs: prs))
        XCTAssertFalse(NeedsYou.counts(run("theirs"), repo: "o/app", prs: prs), "a PR of another author")
        XCTAssertFalse(NeedsYou.counts(run("fix-1"), repo: "o/other", prs: prs), "the PR is in another repo")
        XCTAssertFalse(NeedsYou.counts(run("spike"), repo: "o/app", prs: prs))
    }

    func testSnoozeHidesTheRowUntilItChanges() {
        let path = NSTemporaryDirectory() + "snoozes-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let now = Date(timeIntervalSince1970: 1_000_000)
        let row = n(.stuck, "A-1", at: 100)
        let s = Snoozes(path: path)
        XCTAssertFalse(s.has(row.id, now: now))
        s.snooze(row.id, now: now)
        XCTAssertTrue(s.has(row.id, now: now.addingTimeInterval(3600)))
        XCTAssertFalse(s.has(row.id, now: now.addingTimeInterval(86401)), "one day")
        XCTAssertFalse(s.has(n(.stuck, "A-1", at: 200).id, now: now), "a new status shows again")
        XCTAssertTrue(Snoozes(path: path).has(row.id, now: now), "saved")
    }
}
