import Cocoa
import OverSireCore

// ─── --uishots: conductor runs (OVERSIRE-1151) ───────────────────────────────
// The run page of the boards "Run page, pace holds" and "Run page, workers parked". The books are frozen: no network call runs.
// The runs are built in code: a shot on another Mac than the build cannot read the contract fixtures, because the binary keeps
// the source paths of the machine of the build.

/// A ticket of a board run of `--uishots`: its number, its title, its state, and the ticket that it waits for.
private struct BoardTicket {
    let n: Int
    let title: String
    let state: ConductWorkerState
    var waits: Int? = nil

    init(_ n: Int, _ title: String, _ state: ConductWorkerState, _ waits: Int? = nil) {
        self.n = n
        self.title = title
        self.state = state
        self.waits = waits
    }
}

extension UIShots {
    /// The id of the sample run of the run page: the held run of the board.
    static let runID = "r-4a44bd"

    /// conduct-run-parked: the board "Run page, workers parked". run/conduct/<runID>, a route sample: "Run page, pace holds".
    static let runScenes: Set<String> = ["conduct-run-parked", "run/conduct/\(runID)"]

    /// The two runs of the boards in the book: the held run as the sample run, and the parked run, paused, under a second id.
    func seedConductRuns() {
        MainActor.assumeIsolated {
            CONDUCT.apply(Self.boardRun(parked: false))
            CONDUCT.apply(Self.boardRun(parked: true))
        }
    }

    /// A run page scene, with the pace of its board in the limits. `shootReset` ends the limits.
    func conductRunScene(parked: Bool, in w: AppWindow) {
        MainActor.assumeIsolated {
            LIMITS.set(page: UIShots.paceAccounts(), pace: UIShots.boardPace(parked: parked), sessions: UIShots.paceSessions(), status: .ok, frozen: true)
            w.router.go(.conductRun(parked ? UIShots.runID + "-2" : UIShots.runID))
        }
    }

    /// The pace of the GLM account as the boards show it. Held: 45% of the 5 h window, the line at 29%, back on pace in 62 min.
    /// Parked: 80%, at the reserve, reset in 63 min. The account matches the run by its defined id, `opencode:glm`.
    static func boardPace(parked: Bool, now: Date = Date()) -> PacePage {
        var page = pacePage("limits-pace", now: now)!
        let at = { (m: Double) in now.addingTimeInterval(m * 60) }
        let reset = at(parked ? 63 : 193), used = parked ? 80.0 : 45.0, level: PaceLevel = parked ? .atReserve : .ahead
        let window = PaceWindow(ref: "five_hour", minutes: 300, used: used, line: 29, reserve: 20, headroom: 100 - 20 - used, state: level,
                                resetsAt: reset, until: parked ? reset : at(62), reserveAt: parked ? nil : at(15))
        page.accounts[0] = PaceState(account: glmAccount, harness: "opencode", plan: "GLM Coding Max", defined: "opencode:glm", machines: ["mbp"], state: level,
                                     worst: "five_hour", line: 29, used: used, headroom: 100 - 29 - used, until: window.until, wakeAt: parked ? reset : nil, since: at(-50),
                                     reserve: page.settings.reserve, windows: [window, page.accounts[0].windows[1]])
        return page
    }

    /// The run of a board of the run page, with the scope of the canvas: 33 tickets under 7 parents. Held: three workers and the
    /// pace ahead. Parked: two workers parked, the third parks at its next safe point, and the run is paused.
    static func boardRun(parked: Bool, now: Date = Date()) -> ConductRun {
        let m = ConductWorkerState.merged, w = ConductWorkerState.working, o = ConductWorkerState.open
        let tree: [(p: Int, title: String, kids: [BoardTicket])] = [
            (1064, "Critical path map", [BoardTicket(1065, "Plan graph", m), BoardTicket(1066, "Relations load", m), BoardTicket(1067, "Map layout", m),
                                         BoardTicket(1068, "Map canvas", w), BoardTicket(1069, "Tip strip", o, 1068)]),
            (1070, "Agent tabs", [BoardTicket(1071, "Tab list", m), BoardTicket(1072, "Tab switch", m), BoardTicket(1073, "Orca tabs", m)]),
            (1074, "Orca agents", [BoardTicket(1075, "Orca list", m), BoardTicket(1076, "Agent start", m), BoardTicket(1077, "Agent list", m)]),
            (1078, "Project runbooks", [BoardTicket(1079, "Runbook store", m), BoardTicket(1080, "Runbook editor", m), BoardTicket(1083, "Runbook runs", m),
                                        BoardTicket(1081, "Runbooks page", w), BoardTicket(1082, "Work card", o)]),
            (1090, "Queue", [BoardTicket(1092, "Queue lanes", m), BoardTicket(1093, "Queue gate", m), BoardTicket(1094, "Queue map", m),
                             BoardTicket(1091, "Queue map order", w), BoardTicket(1095, "Queue filter", o, 1091), BoardTicket(1096, "Queue stats", o, 1091)]),
            (1097, "Autopilot", [BoardTicket(1098, "Autopilot contract and events", o), BoardTicket(1099, "Autopilot switch", o, 1098),
                                 BoardTicket(1100, "Pause menu", o, 1098), BoardTicket(1101, "Resume rule", o, 1099),
                                 BoardTicket(1102, "Autopilot events", o, 1098), BoardTicket(1103, "Autopilot tests", o, 1098)]),
            (1084, "Map selection", [BoardTicket(1085, "Selection model", m), BoardTicket(1086, "Canvas selection", o, 1068), BoardTicket(1087, "Box select", o, 1086),
                                     BoardTicket(1088, "Zoom to selection", o, 1086), BoardTicket(1089, "Selection history", o, 1087)]),
        ]
        let at = { (min: Double) in now.addingTimeInterval(min * 60) }
        let parkedNotes = [1068: "Parked after commit 7d1e0a2.", 1091: "Parked before its tests.", 1081: "Parks at its next safe point."]
        let tickets = tree.flatMap { p, _, kids in kids.map { k in
            var t = ConductWorker(key: "OVERSIRE-\(k.n)", title: k.title, kind: .subagent, state: k.state, parent: "OVERSIRE-\(p)", blockers: k.waits.map { ["OVERSIRE-\($0)"] },
                                  repos: k.n == 1098 ? ["oversire", "cli", "cloud"] : ["oversire"], subagent: "ses_d69e01\(k.n % 100)", harness: "opencode", model: "glm-5.4",
                                  account: "opencode:glm")
            if k.state == .working {
                t.tokens = TokenCounts(input: 180_000 + 4_300 * (k.n % 60), output: 12_000 + 900 * (k.n % 50), cacheRead: 640_900 + 9_000 * (k.n % 90),
                                       cacheWrite5m: 21_000 + 1_300 * (k.n % 50), reasoning: 3_600 + 130 * (k.n % 40))
                t.started = at(k.n == 1091 ? -18 : k.n == 1081 ? -50 : -52)
                if parked, let note = parkedNotes[k.n] {
                    t.note = note
                    if k.n != 1081 { t.state = .parked; t.until = at(63) }
                }
            } else if k.state == .merged {
                t.tokens = TokenCounts(input: 700_000 + 6_000 * (k.n % 70), output: 50_000 + 2_500 * (k.n % 60), cacheRead: 3_100_000 + 12_000 * (k.n % 90),
                                       cacheWrite5m: 150_000 + 2_400 * (k.n % 60), reasoning: 20_000 + 310 * (k.n % 50))
                t.started = at(-Double(150 + k.n % 60)); t.reported = at(-Double(110 + k.n % 30)); t.merged = at(-Double(100 + k.n % 30))
                t.report = ConductReport(verdict: "done", tests: [ConductTest(cmd: "swift test --filter OverSireAppTests", passed: 300 + k.n % 100, failed: 0)], shots: 3)
                t.merge = ConductMerge(state: "merged", at: t.merged ?? now)
            }
            return t
        } }
        let input = tickets.reduce(0) { $0 + ($1.tokens?.input ?? 0) }, output = tickets.reduce(0) { $0 + ($1.tokens?.output ?? 0) }
        var lines: [(min: Double, text: String, by: ActorType, agent: String?)] = [
            (-180, "Run started: 33 leaf tickets in 7 parents on epic-4a44bd, from main in oversire, cli, cloud.", .human, nil),
            (-168, "1077 started (subagent ses_d69e0163).", .agent, "opencode/ses_d69f83e8"),
            (-162, "1068 started (subagent ses_d69e0185).", .agent, "opencode/ses_d69f83e8"),
            (-160, "1081 started (subagent ses_d69e0192).", .agent, "opencode/ses_d69f83e8"),
            (-131, "1077 merged into epic-4a44bd: oversire be3f1a8, cli 04d9c27. Parents 1070 and 1074 are done.", .agent, "opencode/ses_d69f83e8"),
            (-129, "Check 8 passed: 313 Swift tests.", .system, "oversire"),
            (-128, "1091 started (1065 merged).", .agent, "opencode/ses_d69f83e8"),
        ]
        if parked {
            lines += [(0, "Pace at the reserve: GLM Coding Max is at 80%. 1068 parked after commit 7d1e0a2.", .system, "oversire"),
                      (0, "1091 parked before its tests.", .system, "oversire"), (0, "1081 parks at its next safe point.", .system, "oversire")]
        } else {
            lines += [(-116, "1081: tests passed (localized), 18 tests.", .agent, "opencode/ses_d69e0192"),
                      (-110, "Pace ahead: GLM Coding Max is at 45% of its 5 h window. The start of 1098 is held; back on pace about 23:12.", .system, "oversire")]
        }
        return ConductRun(id: ConductRunID(rawValue: parked ? runID + "-2" : runID),
                          scope: ConductScope(kind: .epic, project: "OVERSIRE", item: "EPIC-7C21B1F0C2D4", title: "Critical path, agent tabs and autopilot",
                                              epic: "4a44bd3c-1e9f-4c2a-9a7e-0b5c1d2e3f40", shortID: "4a44bd"),
                          machine: "mbp", root: "/Users/fritz/Projects/oversire-workspace", branch: "epic-4a44bd", worktree: "/Users/fritz/Projects/oversire-workspace/.wt/epic-4a44bd",
                          files: "/Users/fritz/.config/oversire/conduct-files/r-4a44bd", slots: 4, workers: .subagent,
                          gates: ConductGates(merge: .touched, finish: .merge),
                          conductor: ConductConductor(session: "ses_d69f83e8", harness: "opencode", model: "glm-5.4", account: "opencode:glm"),
                          state: parked ? .paused : .running, started: at(-180), updated: now, reason: parked ? "Paused by you." : nil, tickets: tickets,
                          log: lines.map { ConductLogLine(at: at($0.min), text: $0.text, actorType: $0.by, actor: $0.agent) },
                          tokens: TokenCounts(input: input * 106 / 100, output: output * 106 / 100))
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
