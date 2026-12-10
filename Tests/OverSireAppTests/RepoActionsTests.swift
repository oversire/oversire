import OverSireAssistant
import OverSireCore
import XCTest
@testable import OverSireApp

/// The PR writes of the app: the agent rights, the shipMerges gate and the event rows (OVERSIRE-660).
@MainActor
final class RepoActionsTests: XCTestCase {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(ChangeAction, String, Int)] = []
        var all: [(ChangeAction, String, Int)] { lock.withLock { list } }
        func add(_ a: ChangeAction, _ repo: String, _ n: Int) { lock.withLock { list.append((a, repo, n)) } }
    }

    private var data: TestAppData!
    private var calls: Calls!
    private var rights: CIOpsTests.Box<AgentPRRights>!
    private var specs: [String: ActionSpec] = [:]
    private var savedProjects: ProjectsConfig!

    override func setUp() async throws {
        savedProjects = PROJECTS_CFG
        data = TestAppData()
        calls = Calls()
        rights = CIOpsTests.Box(AgentPRRights())
        data.prGrouped = [("o/r", [Self.change(5, branch: "OVERSIRE-660/x")])]
        let (calls, rights) = (calls!, rights!)
        let actions = RepoActions(link: ActionLink(data), ci: CIOpsTests.Rig().ops, rights: { rights.get() },
                                  perform: { a, repo, n in calls.add(a, repo, n); return nil })
        specs = Dictionary(uniqueKeysWithValues: actions.specs.map { ($0.id, $0) })
    }

    override func tearDown() async throws {
        PROJECTS_CFG = savedProjects
    }

    static func change(_ n: Int, branch: String) -> ChangeRequest {
        ChangeRequest(number: n, title: "T", state: "OPEN", author: .init(login: "me"), headRefName: branch, baseRefName: "main",
                      url: "https://github.com/o/r/pull/\(n)", createdAt: "2026-10-01T10:00:00Z", updatedAt: "2026-10-01T10:00:00Z",
                      reviewDecision: nil, additions: 0, deletions: 0, isDraft: false, labels: [], body: nil)
    }

    private func run(_ id: String, agent: String?, _ extra: [String: JSONValue] = [:]) async -> ActionResult {
        var args: [String: JSONValue] = ["repo": .string("o/r"), "number": .int(5)]
        args.merge(extra) { $1 }
        return await specs[id]!.perform(ActionArgs(.object(args), caller: .cli(agent: agent)))
    }

    func testAgentMergeRefusedByDefault() async {
        let r = await run("pr.merge", agent: "codex")
        XCTAssertEqual(r, .notAllowed("Agents may not merge pull requests. Turn it on in Settings › Agents › Pull requests."))
        XCTAssertEqual(calls.all.count, 0)
        for id in ["pr.approve", "pr.close"] {
            let no = await run(id, agent: "codex")
            guard case .notAllowed = no else { return XCTFail("\(id): \(no)") }
        }
        let change = await run("pr.requestChanges", agent: "codex", ["body": .string("Fix it.")])
        guard case .notAllowed = change else { return XCTFail("\(change)") }
        XCTAssertEqual(calls.all.count, 0)
    }

    func testAgentCommentAllowed() async {
        let r = await run("pr.comment", agent: "codex", ["body": .string("Looks good.")])
        guard case .ok = r else { return XCTFail("\(r)") }
        XCTAssertEqual(calls.all.map(\.0), [.comment("Looks good.")])
        rights.set(AgentPRRights(comment: false))
        let off = await run("pr.comment", agent: "codex", ["body": .string("Again.")])
        XCTAssertEqual(off, .notAllowed("Agents may not comment on pull requests. Turn it on in Settings › Agents › Pull requests."))
        XCTAssertEqual(calls.all.count, 1)
    }

    func testUserMergeRuns() async {
        let r = await run("pr.merge", agent: nil, ["method": .string("rebase")])
        XCTAssertEqual(r, .ok(summary: "o/r#5 is merged (rebase)."))
        XCTAssertEqual(calls.all.map(\.0), [.merge(.rebase)])
        let close = await run("pr.close", agent: nil)
        guard case .ok = close else { return XCTFail("\(close)") }
        XCTAssertEqual(calls.all.count, 2)
    }

    func testAgentMergeNeedsShipMerges() async {
        rights.set(AgentPRRights(merge: true))
        var local = PROJECTS_CFG.local("OVERSIRE")
        local.review.shipMerges = false
        PROJECTS_CFG.setLocal("OVERSIRE", local)
        let no = await run("pr.merge", agent: "codex")
        XCTAssertEqual(no, .notAllowed("This project does not let an agent merge. A person merges o/r#5 on GitHub."))
        XCTAssertEqual(calls.all.count, 0)
        let person = await run("pr.merge", agent: nil)
        guard case .ok = person else { return XCTFail("\(person)") }
        local.review.shipMerges = true
        PROJECTS_CFG.setLocal("OVERSIRE", local)
        let yes = await run("pr.merge", agent: "codex")
        guard case .ok = yes else { return XCTFail("\(yes)") }
        XCTAssertEqual(calls.all.count, 2)
    }

    func testMergeAndCloseWriteTheActor() async {
        actor Outlet: EventOutlet {
            var rows: [EventDraft] = []
            func append(_ drafts: [EventDraft]) async { rows += drafts }
            func link(_ l: [ItemLink]) async {}
        }
        let outlet = Outlet()
        let desk = EventDesk(outlet: outlet)
        desk.machine = { "mba" }
        data.projectStore.events = desk
        rights.set(AgentPRRights(close: true))
        _ = await run("pr.close", agent: "codex")
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.map(\.kind), [.prClosed])
        XCTAssertEqual(rows.first?.actorType, .agent)
        XCTAssertEqual(rows.first?.actor, "codex")
        XCTAssertEqual(rows.first?.item, "OVERSIRE-660")
    }

    func testRightsDefaultsAndDecode() throws {
        XCTAssertEqual(AgentPRRights(), AgentPRRights(comment: true, review: false, merge: false, close: false, deleteBranch: true))
        let old = try JSONDecoder().decode(AgentsConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(old.pr, AgentPRRights())
        let some = try JSONDecoder().decode(AgentPRRights.self, from: Data(#"{"merge":true}"#.utf8))
        XCTAssertEqual(some, AgentPRRights(merge: true))
    }
}
