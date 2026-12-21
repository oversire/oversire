import XCTest
import OverSireCore
@testable import OverSireApp

final class CleanupPlanTests: XCTestCase {
    let known: Set<String> = ["OVERSIRE"]
    let clean = CheckoutState(branch: "oversire-196", dirty: 0, ahead: 0, base: "main")

    func card(_ id: String, path: String, kind: Workspace.Kind = .worktree, agents: [AgentSession] = []) -> Workspace {
        Workspace(id: id, repo: "oversire", path: path, name: "oversire-196", comment: nil, liveTerminals: 0, lastActivity: .distantPast,
                  agents: agents, kind: kind, branch: "oversire-196")
    }

    func pr(_ n: Int, _ state: String, head: String = "oversire-196") -> ChangeRequest {
        ChangeRequest(number: n, title: "t", state: state, author: .init(login: "me"), headRefName: head, baseRefName: "main",
                      url: "https://github.com/o/r/pull/\(n)", createdAt: "", updatedAt: "", reviewDecision: nil, additions: 0, deletions: 0,
                      isDraft: false, labels: [], body: nil)
    }

    func testSafeWorktreeAndBranches() {
        var f = CleanupFacts()
        f.states["/orca/oversire-196"] = clean
        f.branches["/src/oversire"] = [GitBranch(name: "oversire-196", merged: true, checkedOut: true),
                                       GitBranch(name: "OVERSIRE-196-old", merged: true, checkedOut: false),
                                       GitBranch(name: "oversire-196-wip", merged: false, checkedOut: false),
                                       GitBranch(name: "other", merged: true, checkedOut: false)]
        f.bases["/src/oversire"] = "main"
        f.remotes["/src/oversire"] = ["oversire-196", "OVERSIRE-196-old", "main"]
        f.repos["/src/oversire"] = "o/r"
        f.pulls["o/r|oversire-196"] = [pr(9, "MERGED")]
        f.pulls["o/r|OVERSIRE-196-old"] = [pr(8, "CLOSED")]
        let w = card("c1", path: "/orca/oversire-196")
        let co = Checkout(path: "/orca/oversire-196", repo: "o/r", branch: "oversire-196", head: "a", key: "OVERSIRE-196", cardId: "c1")
        let lines = Cleaner.plan(key: "OVERSIRE-196", cards: [w], checkouts: [co], openPRs: [], facts: f, known: known)
        XCTAssertEqual(lines.map(\.kind), [.worktree, .localBranch, .remoteBranch])
        XCTAssertTrue(lines.allSatisfy(\.safe))
        XCTAssertEqual(lines[1].action, .localBranch(main: "/src/oversire", name: "OVERSIRE-196-old"))
        XCTAssertEqual(lines[2].action, .remoteBranch(repo: "o/r", name: "oversire-196", main: "/src/oversire"), "a closed PR keeps the remote branch")
    }

    func testRisksAndLookLines() {
        var f = CleanupFacts()
        f.states["/orca/a"] = CheckoutState(branch: "oversire-196", dirty: 3, ahead: 0, base: "main")
        f.remotes["/src/oversire"] = ["oversire-196"]
        f.repos["/src/oversire"] = "o/r"
        f.pulls["o/r|oversire-196"] = [pr(7, "OPEN"), pr(6, "MERGED")]
        let working = AgentSession(phase: .working, since: .distantPast, card: "c2", paneKey: "p")
        let lines = Cleaner.plan(key: "OVERSIRE-196", cards: [card("c1", path: "/orca/a"), card("c2", path: "/orca/b", agents: [working]),
                                                               card("c3", path: "/src/oversire", kind: .main)],
                                 checkouts: [], openPRs: [("o/r", pr(7, "OPEN")), ("o/r", pr(5, "OPEN", head: "x"))], facts: f, known: known)
        XCTAssertEqual(lines.map(\.kind), [.worktree, .session, .pr, .pr], "the main checkout never shows; an open PR shows once")
        XCTAssertFalse(lines[0].safe)
        XCTAssertTrue(lines[0].detail.contains("3 files with changes"))
        XCTAssertEqual(lines[1].action, .none)
        XCTAssertEqual(lines[2].url, "https://github.com/o/r/pull/7")
        XCTAssertFalse(lines.contains { $0.kind == .remoteBranch }, "an open PR keeps the remote branch")
    }

    func testFolderCardAndGroup() {
        var f = CleanupFacts()
        f.states["/ws/.wt/oversire-196/oversire"] = clean
        f.states["/ws/.wt/oversire-196/cloud"] = CheckoutState(branch: "oversire-196", dirty: 0, ahead: 2, base: "main")
        let folder = card("r::/ws::workspace:u", path: "/ws", kind: .folder)
        let cos = ["oversire", "cloud"].map { Checkout(path: "/ws/.wt/oversire-196/\($0)", repo: "", branch: "oversire-196", head: "a",
                                                       key: "OVERSIRE-196", cardId: folder.id) }
        let lines = Cleaner.plan(key: "OVERSIRE-196", cards: [folder], checkouts: cos, openPRs: [], facts: f, known: known)
        XCTAssertEqual(lines.map(\.kind), [.card, .group])
        XCTAssertTrue(lines[0].safe)
        XCTAssertEqual(lines[1].action, .group(path: "/ws/.wt/oversire-196", worktrees: ["/ws/.wt/oversire-196/cloud", "/ws/.wt/oversire-196/oversire"]))
        XCTAssertFalse(lines[1].safe)
        XCTAssertTrue(lines[1].detail.contains("cloud: 2 commits not in main"))

        f.states["/ws/.wt/oversire-196/cloud"] = clean
        let ok = Cleaner.plan(key: "OVERSIRE-196", cards: [folder], checkouts: cos, openPRs: [], facts: f, known: known)
        XCTAssertTrue(ok[1].safe)
        XCTAssertFalse(Cleaner.plan(key: "OVERSIRE-196", cards: [folder], checkouts: Array(cos.prefix(1)), openPRs: [], facts: CleanupFacts(),
                                    known: known)[1].safe, "a group that git did not check is not safe")
    }

    func testRemoveGroupKeepsFilesAndRemovesLinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("group-\(UUID().uuidString)")
        let group = root.appendingPathComponent(".wt/t")
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: target.appendingPathComponent("a.md"))
        try FileManager.default.createSymbolicLink(at: group.appendingPathComponent("docs"), withDestinationURL: target)
        try Data("x".utf8).write(to: group.appendingPathComponent("notes.txt"))
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            try await Cleaner.removeGroup(group.path, worktrees: [], force: false, facts: CleanupFacts(), commands: ProcessRunner())
            XCTFail("a folder with a file must stay")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: group.appendingPathComponent("notes.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("a.md").path), "the link target stays")
        try FileManager.default.removeItem(at: group.appendingPathComponent("notes.txt"))
        try await Cleaner.removeGroup(group.path, worktrees: [], force: false, facts: CleanupFacts(), commands: ProcessRunner())
        XCTAssertFalse(FileManager.default.fileExists(atPath: group.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("a.md").path))
    }

    func testConfigDefaults() throws {
        let c = try JSONDecoder().decode(CleanupConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(c, CleanupConfig())
        XCTAssertFalse(c.auto)
        XCTAssertEqual(c.waitMinutes, 60)
        XCTAssertTrue(c.onlyOurs)
        XCTAssertFalse(c.runHooks)
        XCTAssertEqual(CleanupConfig.waits.map(CleanupConfig.waitText), ["15 minutes", "1 hour", "1 day", "1 week"])
    }

    /// No git for the folders of another Mac (OVERSIRE-430).
    func testPathsOnlyOnThisMac() {
        let here = "/Users/me/.wt/oversire-196/oversire", there = "/Users/other/.wt/oversire-196/cli"
        let co = Checkout(path: here, repo: "o/oversire", branch: "oversire-196", head: "", key: "OVERSIRE-196", cardId: nil)
        let paths = Cleaner.paths(keys: ["OVERSIRE-196"], checkouts: [co], cards: [card("c1", path: there)],
                                  key: { _ in "OVERSIRE-196" }, exists: { $0 == here })
        XCTAssertEqual(paths, [here: "o/oversire"])
        XCTAssertTrue(Cleaner.paths(keys: ["OVERSIRE-196"], checkouts: [], cards: [card("c1", path: there)],
                                    key: { _ in "OVERSIRE-196" }, exists: { _ in true }).keys.contains(there))
    }

    // OVERSIRE-1073: the panes of a finished item in the main workspace.
    private func pane(_ n: Int, _ title: String) -> RuntimeSession {
        RuntimeSession(ref: SessionRef(workspace: WorkspaceRef(account: AccountID(provider: ProviderID(rawValue: "orca"), id: "local"), id: "m"), id: "term_\(n)"),
                       title: title, paneKey: "tab-1:leaf-\(n)", orphaned: false)
    }

    private func mainCard(_ agents: [AgentSession]) -> Workspace {
        Workspace(id: "m", repo: "oversire", path: "/src/oversire", name: "oversire", comment: nil, liveTerminals: agents.count, lastActivity: .distantPast,
                  agents: agents, kind: .main)
    }

    func testFinishedItemPaneGetsACloseLine() {
        let p = pane(1, "OVERSIRE-196 · claude")
        let lines = Cleaner.plan(key: "OVERSIRE-196", cards: [mainCard([])], checkouts: [], openPRs: [], facts: CleanupFacts(), known: known, panes: [p])
        XCTAssertEqual(lines.count, 1, "the main workspace itself is no leftover")
        XCTAssertEqual(lines[0].kind, .pane)
        XCTAssertEqual(lines[0].kind.noun, "Orca pane")
        XCTAssertEqual(lines[0].title, #"Orca pane "OVERSIRE-196 · claude""#)
        XCTAssertEqual(lines[0].action, .closePane(p.ref))
        XCTAssertEqual(lines[0].id, "pane|term_1")
        XCTAssertTrue(lines[0].safe)
        XCTAssertTrue(lines[0].removable)
        XCTAssertFalse(lines[0].isWorktree, "a pane is no worktree: the Worktrees page does not count it")
    }

    func testWorkingPaneGetsAFlagLine() {
        let working = pane(1, "OVERSIRE-196 · claude")
        let idle = pane(2, "Ship 2/4 · OVERSIRE-196")
        let agent = AgentSession(phase: .working, since: .distantPast, card: "m", paneKey: working.paneKey, key: StartKey.work("oversire-196"))
        let lines = Cleaner.plan(key: "OVERSIRE-196", cards: [mainCard([agent])], checkouts: [], openPRs: [], facts: CleanupFacts(), known: known, panes: [working, idle])
        XCTAssertEqual(lines.map(\.kind), [.pane, .pane])
        XCTAssertEqual(lines[0].action, .none, "a live agent keeps its pane")
        XCTAssertFalse(lines[0].safe)
        XCTAssertEqual(lines[0].detail, "An agent of the item is live in this pane.")
        XCTAssertEqual(lines[1].action, .closePane(idle.ref), "a pane with no live agent closes")
        XCTAssertTrue(lines[1].safe)
        XCTAssertEqual(lines[1].title, #"Orca pane "Ship 2/4 · OVERSIRE-196""#)
    }

    /// A pane names an item through the start key of its agent, or through a part of its title that is the key.
    func testItemPanesByName() {
        let work = AgentSession(phase: .done, since: .distantPast, card: "m", paneKey: "tab-1:leaf-1", key: StartKey.work("oversire-196"))
        let plan = AgentSession(phase: .done, since: .distantPast, card: "m", paneKey: "tab-1:leaf-4", key: StartKey.plan("oversire-196"))
        let enhance = AgentSession(phase: .working, since: .distantPast, card: "m", paneKey: "tab-1:leaf-5", key: StartKey.enhance("oversire-196"))
        let started = pane(1, "claude")
        let shell = pane(2, "vim notes")
        let step = pane(3, "Ship 2/4 · OVERSIRE-196")
        let sentence = pane(4, "plan-oversire-196")
        let out = Cleaner.itemPanes([started, shell, step, sentence, pane(5, "claude")], cards: [mainCard([work, plan, enhance])], known: known)
        XCTAssertEqual(out.keys.sorted(), ["OVERSIRE-196"])
        XCTAssertEqual(out["OVERSIRE-196"]?.map(\.title), ["claude", "Ship 2/4 · OVERSIRE-196", "plan-oversire-196", "claude"], "the shell that names no item stays out")

        // The main workspace comes to the plan with the agents of the item only.
        let other = AgentSession(phase: .working, since: .distantPast, card: "m", paneKey: "tab-1:leaf-9", key: StartKey.work("oversire-7"))
        let cards = Cleaner.paneCards(of: "oversire-196", panes: out["OVERSIRE-196"] ?? [], in: [mainCard([work, plan, enhance, other])])
        XCTAssertEqual(cards.map(\.id), ["m"])
        XCTAssertEqual(cards.first?.agents.map { $0.paneKey ?? "" }, ["tab-1:leaf-1", "tab-1:leaf-4", "tab-1:leaf-5"],
                       "a live agent of another item in the main workspace does not count")
        XCTAssertTrue(cards.first?.hasLiveAgent == true, "a live session of the item keeps the item live")
    }
}
