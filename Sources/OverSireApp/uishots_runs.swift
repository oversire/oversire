import Cocoa
import OverSireCore

// ─── --uishots: conductor runs (OVERSIRE-1151) ───────────────────────────────
// The two runs of the boards "Run page, pace holds" and "Run page, workers parked", from the contract fixtures.
// The books are frozen: no network call runs.

extension UIShots {
    /// The id of the sample run of the run page: the held run of the board.
    static let runID = "r-4a44bd"

    /// A run of a contract fixture conduct-run/<name>. Nil when the file is missing.
    static func conductRun(_ name: String, file: String = #filePath) -> ConductRun? {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return (try? Data(contentsOf: root.appendingPathComponent("Contract/fixtures/conduct-run/\(name).json"))).flatMap { try? DaemonClient.decode($0) }
    }

    /// The held run of the board "Run page, pace holds" as the sample run, and a parked copy under a second id.
    /// With `pace`, the limits hold the pace rows of the boards for the run scenes. The other scenes keep no limits.
    func seedConductRuns(pace: Bool) {
        MainActor.assumeIsolated {
            guard let held = UIShots.conductRun("held"), var parked = UIShots.conductRun("parked") else { print("UISHOTS runs: no fixtures"); return }
            parked.id = ConductRunID(rawValue: UIShots.runID + "-2")
            CONDUCT.apply(held)
            CONDUCT.apply(parked)
            if pace { LIMITS.set(page: UIShots.paceAccounts(), pace: UIShots.pacePage("limits-pace"), sessions: UIShots.paceSessions(), status: .ok, frozen: true) }
        }
    }
}

// ─── --uishots: the start dialog (OVERSIRE-1160) ─────────────────────────────

extension UIShots {
    /// conduct-start, conduct-start-dry-run, conduct-start-parent and epic-overview-run (uishots_runs.swift).
    static let runStartScenes: Set<String> = ["conduct-start", "conduct-start-dry-run", "conduct-start-parent", "epic-overview-run"]

    /// The config and the limits before a run start scene changed them. `endRunStartScene` puts them back.
    private static var beforeRunStart: ProjectsConfig?
    private static var limitsBeforeRunStart: (page: AgentAccountsPage?, pace: PacePage?, status: LimitsBook.Status)?

    /// The epic of the canvas board "Start a run": 33 leaf tickets in 7 parents. Its id ends in 4a44bd, so its short id
    /// and its run id are those of the boards.
    static let canvasEpic: EpicID = "00000000-0000-4000-8000-0000004a44bd"

    /// The pace of the board: on, with the reserve of the defaults (20 % of 5 h).
    private static var runPace: PacePage { PacePage(settings: .defaults, accounts: [], home: "mbp", at: Date()) }

    /// conduct-start and conduct-start-dry-run: the start dialog over the epic page of the canvas board "Start a run", after a dry
    /// run (pace allows 2, a forecast). The lines of the plan come with -dry-run only. conduct-start-parent: the dialog for a
    /// parent with 6 children. epic-overview-run: that epic page with its open run, "Run · 13 of 33 merged".
    /// The project RUN is fake, in memory only: a shot never saves the store or config.json.
    func runStartScene(_ scene: String, in w: AppWindow) {
        Self.beforeRunStart = PROJECTS_CFG
        MainActor.assumeIsolated { Self.limitsBeforeRunStart = (LIMITS.page, LIMITS.pace, LIMITS.status) }
        var cfg = PROJECTS_CFG
        var l = ProjectLocalSettings()
        l.github = ["oversire/oversire", "oversire/cli", "oversire/cloud"]
        l.agent = "claude"
        cfg.setLocal("RUN", l)
        cfg.runtime.profiles["claude"] = AgentProfile(cli: "claude", model: "opus", effort: "max")
        PROJECTS_CFG = cfg
        MainActor.assumeIsolated { LIMITS.set(page: nil, pace: Self.runPace, sessions: [], status: .ok, frozen: true) }

        let now = Date()
        let ref = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p-run", key: "RUN")
        let run = ProjectSummary(ref: ref, identifier: "RUN", title: "Conductor runs", url: "", closed: false)
        let todo = StatusOption(id: "todo", name: "Todo", color: "#3B82F6", group: "unstarted")
        func item(_ n: Int, _ title: String, parent: Int? = nil, epic: EpicID? = nil) -> Item {
            Item(id: "run-\(n)", key: "RUN-\(n)", title: title, url: "", statusOptionId: "todo", fields: [:], assignees: [], labels: [], author: nil, updatedBy: nil,
                 updatedAt: now, activityAt: now, commentCount: 0, lastComment: nil, mentionsMe: false, parentId: parent.map { "run-\($0)" }, epicId: epic)
        }
        let epic = Epic(id: Self.canvasEpic, title: "Critical path, agent tabs and autopilot", state: .active, url: "", project: ref, createdAt: now, updatedAt: now)
        let names = ["Critical path map", "Plan graph", "Relations load", "Map layout", "Agent tabs", "Orca agents", "Project runbooks"]
        var items: [Item] = []
        for p in 0..<7 {
            items.append(item(100 + p, names[p], epic: Self.canvasEpic))
            items += (0..<(p < 5 ? 5 : 4)).map { item(1000 + p * 100 + $0, "Ticket \(p + 1).\($0 + 1)", parent: 100 + p) }
        }
        items.append(item(2000, "Autopilot contract and events"))
        items += (1...6).map { item(2000 + $0, "Contract \($0)", parent: 2000) }
        projectStore.seed(ProjectSnapshot(summary: run, statusOptions: [todo], items: items, fetchedAt: now, epics: [epic]))
        guard let snap = projectStore.snapshot("RUN") else { print("UISHOTS run start: no RUN project"); return }

        switch scene {
        case "conduct-start-parent":
            w.router.go(.item("RUN-2000", .overview))
            RunStartDialog(data: self, scope: .parent(key: "RUN-2000", title: "Autopilot contract and events"), snap: snap).show(in: w.window)
        case "epic-overview-run":
            MainActor.assumeIsolated { CONDUCT.apply(Self.canvasRun(epic, id: "r-canvas", merged: 13)) }
            w.router.go(.epic("RUN", Self.canvasEpic.rawValue, .overview))
        default:
            w.router.go(.epic("RUN", Self.canvasEpic.rawValue, .overview))
            let dialog = RunStartDialog(data: self, scope: .epic(project: "RUN", id: Self.canvasEpic, short: "4a44bd", title: epic.title), snap: snap)
            dialog.show(in: w.window)
            var plan = Self.canvasPreview(epic)
            if scene != "conduct-start-dry-run" { plan.lines = nil }
            dialog.show(plan)
        }
    }

    /// A run of the canvas epic: 33 tickets under the 7 parents, the first `merged` of them merged, on mbp.
    private static func canvasRun(_ epic: Epic, id: String, merged: Int) -> ConductRun {
        let now = Date(), short = "4a44bd"
        let tickets = (0..<33).map { n in
            ConductWorker(key: "RUN-\(1000 + n)", title: "Ticket \(n / 5 + 1).\(n % 5 + 1)", kind: .subagent, state: n < merged ? .merged : .open, parent: "RUN-\(100 + n / 5)")
        }
        return ConductRun(id: ConductRunID(rawValue: id), scope: ConductScope(kind: .epic, project: "RUN", item: epic.eventKey, title: epic.title, epic: epic.id.rawValue, shortID: short),
                          machine: "mbp", root: "/Users/fritz/Projects/run", branch: "epic-\(short)", worktree: "/Users/fritz/Projects/run/.wt/epic-\(short)",
                          files: "/Users/fritz/.config/oversire/conduct-files/\(id)", slots: 4, workers: .subagent,
                          gates: ConductGates(merge: .touched, finish: .merge), conductor: ConductConductor(harness: "claude", model: "opus"), state: .running,
                          started: now.addingTimeInterval(-3600), updated: now, tickets: tickets)
    }

    /// The plan of the dry run of the board: the pace allows 2 starts, and the forecast and the lines as `conduct start
    /// --dry-run` prints them (cli/conduct.PreviewLines).
    private static func canvasPreview(_ epic: Epic) -> ConductPreview {
        var run = canvasRun(epic, id: "r-4a44bd", merged: 0)
        run.started = Date()
        run.updated = run.started
        run.forecast = ConductForecast(remaining: 20, medianSec: 4800, allowed: 2, done: run.started.addingTimeInterval(6 * 3600 + 40 * 60),
                                       text: "About 6 h 40 m: 20 tickets left, 1 h 20 m each, 2 slots.")
        let forecast = run.forecast?.text ?? ""
        return ConductPreview(run: run, allowed: 2, account: "claude:max", lines: [
            "Run r-4a44bd · epic 4a44bd \"\(epic.title)\"",
            "  scope    33 leaf tickets in 7 parents · oversire, cli, cloud",
            "  branch   epic-4a44bd from main in each repo",
            "  workers  subagents of the conductor · slots 4 (pace allows 2 now)",
            "  gates    1 localized · 2 after merges that touch merged files · 3 full suites and selftest, then merge to main",
            "  pace     claude:max lets the starts now",
            "  forecast \(forecast)",
        ])
    }

    /// Ends a run start scene: the config and the limits of before, and the canvas run is no longer open.
    func endRunStartScene() {
        MainActor.assumeIsolated {
            if let saved = Self.beforeRunStart { PROJECTS_CFG = saved; Self.beforeRunStart = nil }
            if let saved = Self.limitsBeforeRunStart {
                LIMITS.set(page: saved.page, pace: saved.pace, sessions: [], status: saved.status, frozen: true)
                Self.limitsBeforeRunStart = nil
            }
            if var r = CONDUCT.run("r-canvas"), r.state.isOpen {
                r.state = .stopped
                r.reason = "The scene ended."
                r.updated = Date()
                CONDUCT.apply(r)
            }
        }
    }
}
