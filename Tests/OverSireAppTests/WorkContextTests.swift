import XCTest
import OverSireCore
@testable import OverSireApp

final class WorkContextTests: XCTestCase {
    private let ref = ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "SLING")
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let session = SessionRef(workspace: WorkspaceRef(account: AccountID(provider: "orca", id: "local"), id: "w1"), id: "t1")

    override func tearDown() {
        MachinesController.shared.use(MachinesSnapshot())
    }

    private func item(_ n: Int, title: String? = nil, parent: String? = nil, status: String = "s1") -> Item {
        var i = Item(id: "i\(n)", key: "SLING-\(n)", title: title ?? "Item \(n)", url: "https://plane/SLING-\(n)", statusOptionId: status,
                     fields: ["Priority": "High"], assignees: ["ada"], labels: ["sync"], author: nil, updatedBy: nil, updatedAt: t0, activityAt: t0,
                     commentCount: 2, lastComment: nil, mentionsMe: false)
        i.parentId = parent
        i.body = "The sync drops rows."
        return i
    }

    private func pr(_ n: Int, head: String, updated: String) -> ChangeRequest {
        ChangeRequest(number: n, title: "Fix part \(n)", state: "OPEN", author: .init(login: "ada"), headRefName: head, baseRefName: "main",
                      url: "https://github.com/o/r/pull/\(n)", createdAt: updated, updatedAt: updated, reviewDecision: nil, additions: 3,
                      deletions: 1, isDraft: false, labels: [], body: "Body \(n)", mine: true)
    }

    private func run(_ id: Int, branch: String, conclusion: String) -> Run {
        Run(id: "\(id)", name: "CI", displayTitle: "Run \(id)", status: "completed", conclusion: conclusion, headBranch: branch, headSha: "sha\(id)",
            event: "pull_request", url: "https://github.com/o/r/actions/runs/\(id)", updatedAt: "2026-10-20T10:0\(id % 10):00Z",
            createdAt: "2026-10-20T09:00:00Z", startedAt: "2026-10-20T09:00:00Z", number: id, workflowName: "CI", actorLogin: nil)
    }

    private func remote(_ branch: String) -> MachinesSnapshot {
        var s = MachinesSnapshot()
        s.sessions["studio"] = [DaemonSession(id: "s-9", machine: "studio", runtime: "oversire", harness: "codex", cwd: "/w", repo: "o/r", branch: branch,
                                              state: .waiting, reason: .question, lastMessage: "Which schema?", stateSince: t0, updatedAt: t0, sources: ["wire"])]
        return s
    }

    /// SLING-1 with a sub-item, 2 PRs, a failed run on a PR head, a local session, a session on "studio" and an open question.
    private func seeded() -> TestAppData {
        let d = TestAppData()
        let items = [item(1, title: "Fix the sync"), item(2, parent: "i1", status: "s2"), item(3)]
        d.projectStore.seed(ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false),
                                            statusOptions: [StatusOption(id: "s1", name: "Todo", color: "#000", group: "unstarted"),
                                                            StatusOption(id: "s2", name: "Done", color: "#000", group: "completed")],
                                            items: items, fetchedAt: t0))
        d.prGrouped = [("o/r", [pr(11, head: "sling-1/fix", updated: "2026-10-20T10:00:00Z"), pr(12, head: "sling-1/docs", updated: "2026-10-21T10:00:00Z")])]
        d.grouped = [("o/r", [run(29, branch: "sling-1/fix", conclusion: "failure"), run(22, branch: "sling-1/docs", conclusion: "success"),
                              run(23, branch: "main", conclusion: "success")])]
        d.agentIndex.seed("SLING-1", AgentSession(phase: .working, since: t0, card: "w1", paneKey: "w1:1", repo: "o/r", message: "Tests run."))
        let q = SessionQuestion(id: QuestionID(rawValue: "fake:q1"), session: session, origin: .session,
                                items: [QuestionItem(id: "q1", text: "Drop the old rows?", kind: .single, options: [.init(label: "Yes"), .init(label: "No")])],
                                via: .form, askedAt: t0)
        d.questions.seed([QuestionBoard.Entry(question: q, state: .open, firstSeen: t0)], keys: [session: "SLING-1"])
        d.workstreams.rebuild(store: d.projectStore, agents: d.agentIndex, runs: d.grouped, prs: d.prGrouped)
        return d
    }

    // MARK: WorkContext

    func testFactsHoldPRsRunsSessionsAndQuestions() async {
        let d = seeded()
        let snap = remote("sling-1/fix")
        let f = await MainActor.run {
            var ctx = WorkContext(d)
            ctx.machines = { snap }
            return ctx.facts("sling-1")
        }

        XCTAssertEqual(f.item?.key, "SLING-1")
        XCTAssertEqual(f.item?.status, "Todo")
        XCTAssertEqual(f.subItems.map(\.key), ["SLING-2"])
        XCTAssertEqual(f.progress, WorkFacts.Progress(done: 1, total: 1))
        XCTAssertEqual(f.prs.map(\.number), [12, 11])
        XCTAssertEqual(f.branch, "sling-1/docs")
        XCTAssertEqual(f.branchFrom, "pr")

        let failed = f.runs.first { $0.id == "29" }
        XCTAssertEqual(failed?.pr, 11)
        XCTAssertEqual(f.runs.first { $0.id == "23" }?.onBase, true)
        XCTAssertEqual(f.ci, "failed")

        XCTAssertEqual(f.sessions.count, 2)
        XCTAssertEqual(f.sessions.first { $0.local }?.machine, "this Mac")
        let other = f.sessions.first { !$0.local }
        XCTAssertEqual(other?.machine, "studio")
        XCTAssertEqual(other?.state, "needsInput")

        XCTAssertEqual(f.questions.map(\.text), ["Drop the old rows?"])
    }

    func testUnknownKeyGivesNoItem() async {
        let d = seeded()
        let f = await MainActor.run { WorkContext(d).facts("NOPE-1") }
        XCTAssertNil(f.item)
    }

    // MARK: Read tools

    func testReadToolsAreReadKind() {
        let kind = Dictionary(uniqueKeysWithValues: TestAppData().actions.all.map { ($0.id, $0.kind) })
        for id in ["session.list", "cloud.status"] {
            XCTAssertEqual(kind[id], .read, id)
        }
    }
}
