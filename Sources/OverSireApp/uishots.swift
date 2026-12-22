import Cocoa
import AgentBinder
import OverSireCore
import OverSireAI
import OverSireSync
import OverSireAssistant
import RuntimeDaemon

// `oversire --uishots <dir> [path …]` opens the window with real data, read only, and saves
// one PNG per route and theme. It sends no global input, so it is safe while someone uses the Mac.
// Plane state is a copy; re-run, write-back and agent starts do nothing here.
final class UIShots: NSObject, AppData, NSApplicationDelegate {
    var grouped: [(String, [Run])] = []
    let bus = ChangeBus.shared
    var prGrouped: [(String, [ChangeRequest])] = []
    var lastUpdate = Date()
    var firstLoad = true
    /// A client scene sets it. OVERSIRE_UISHOTS_CLIENT seeds it.
    var clientLink: ClientLink? = UIShots.clientSeed {
        didSet { wireClient() }
    }
    var clientName: String { "mbp" }
    var clientCounts: (items: Int, repos: Int) { clientLink == nil ? (0, 0) : (2140, 38) }
    private let linkBox = ClientLinkBox(nil)

    /// A client scene gives the catalog a forward and the link, so the gated controls turn off as on a client.
    func wireClient() {
        linkBox.value = clientLink
        guard clientLink != nil else { return }
        if actions.forward == nil { actions.forward = { _ in throw ProviderError.transport("uishots") } }
        actions.sourceName = { "mbp" }
        let box = linkBox
        actions.linkState = { box.value }
        NotificationCenter.default.post(name: AppActionCatalog.availabilityChanged, object: nil)
    }
    /// `seedInsights` puts the sample findings, Verify runs and stats here.
    var insights: InsightsData = VERIFY
    let projectStore: ProjectStore
    let writes = StoreWrites(store: LocalStore(dir: URL(fileURLWithPath: UIShots.tmp + "/store")))
    lazy var agentIndex = AgentIndex(writes: writes)
    private var machineHub: MachineHub?
    let workstreams = WorkstreamIndex()
    let cleaner = Cleaner(defaults: UserDefaults(suiteName: "oversire-uishots")!)
    lazy var queue = WorkQueue(writes: writes, store: projectStore, agents: agentIndex)
    lazy var pilot = QueuePilot(writes: writes, store: projectStore, queue: queue, reviews: REVIEWS, agents: agentIndex, events: projectStore.events)
    lazy var queueLog: QueueLogBook = {
        let b = QueueLogBook()
        b.reads = false
        return b
    }()
    lazy var actions = AppActionCatalog(data: self)
    lazy var memory = ProjectMemory(writes: writes)
    lazy var prLanding = MainActor.assumeIsolated { PRLanding(store: projectStore, events: projectStore.events) }
    lazy var epicAutoClose = EpicAutoClose(path: nil, store: projectStore)
    lazy var updater = Updater()
    lazy var cloudSetup = UIShots.sampleSetup()
    lazy var repoCatalog = RepoCatalog(path: UIShots.tmp + "/repo-cache.json")
    lazy var projectCatalog = ProjectCatalog(trackers: ENV, path: UIShots.tmp + "/plane-cache.json")
    lazy var agentCatalog: AgentCatalog = {
        let c = AgentCatalog(home: { .failure(.homeOffline("mini")) })
        c.record = { _, _, _, _ in }
        c.machine = { "mba" }
        return c
    }()
    lazy var agentSecrets = AgentSecrets(device: "app-uishots") { .failure(.homeOffline("mini")) }
    lazy var testMaps = UIShots.testMapBook()
    var agentPlaces = AgentPlaces(this: "mbp", home: "mini", homeOnline: true, machines: [
        AgentPlace(name: "mbp"), AgentPlace(name: "mba", sessions: true), AgentPlace(name: "mini", home: true),
    ])
    lazy var areas = ItemAreaBook(writes: writes)
    lazy var bindings = WorktreeBindingBook(writes: writes)
    lazy var binder = WorktreeBinder(book: bindings, store: projectStore, events: projectStore.events, machine: { "mbp" },
                                     root: { _ in "/Users/fritz/Projects/oversire-workspace" })
    lazy var worktreeScan: WorktreeScanBook = {
        let b = WorktreeScanBook(sources: { [] }, bindings: bindings, binder: binder, known: { _ in false })
        b.reads = false
        return b
    }()
    lazy var suggestions = SuggestionBook(writes: writes)
    lazy var planner = PlannerBook(writes: writes)
    lazy var enhanceAgent = EnhanceAgent(store: projectStore, memory: memory, questions: questions, agents: agentIndex, actions: actions)
    lazy var groomAgent = GroomAgent(store: projectStore, memory: memory, questions: questions, agents: agentIndex, queue: queue,
                                     enhance: enhanceAgent, journal: GroomJournal(store: writes.store), actions: actions)
    lazy var attachments = MainActor.assumeIsolated { AttachmentBook(store: projectStore) }
    let descriptionDrafts = DescriptionDrafts()
    lazy var sessions = SessionNotes(path: UIShots.tmp + "/sessions.json", agents: agentIndex, store: projectStore,
                                     writeBack: PlaneWriteBack(path: UIShots.tmp + "/wb.json", store: projectStore, trackers: ENV))
    let busy = BusyTracker()
    lazy var ciAssist = CIAssist(path: UIShots.tmp + "/ci.json")
    lazy var ciJobs: CIJobsKeeper = MainActor.assumeIsolated {
        CIJobsKeeper(reader: NoCIReader(), quota: CIQuota(meter: RateMeter(), monitor: RateLimitMonitor(), live: { false }),
                     store: URL(fileURLWithPath: UIShots.tmp + "/ci-jobs.json"), touch: { _ in })
    }

    func ciRefresh(_ repo: String, done: @escaping (Bool) -> Void) { done(true) }
    lazy var questions = QuestionHub(agents: agentIndex, writes: writes)
    lazy var stats: WorkStats = {
        let s = WorkStats(path: UIShots.tmp + "/work-stats.json") { _ in nil }
        let week = WorkStats.week(Date(), calendar: .current)
        let repo = REPOS.first ?? "oversire/oversire"
        s.seed(hours: [3.5, 5, 2.2, 6.1, 4, 0, 0], merged: [0, 0, 1, 2, 2, 3, 4].enumerated().map { n, d in
            WorkStats.Merged(repo: repo, number: 200 + n, at: week[d].addingTimeInterval(36000)) })
        return s
    }()
    lazy var statusJob = StatusJob(path: UIShots.tmp + "/session-status.json", agents: agentIndex, queue: queue)
    /// Scripted engines and sample tools. Nil while a shot shows the panel with no assistant.
    lazy var shotAssistant = makeAssistant()
    var assistantOff = false
    var assistant: AssistantController? { assistantOff ? nil : shotAssistant }
    let relay = LiveSync(secrets: SecretStore(service: "com.oversire.app.cloud"), cursors: CursorStore(url: nil))
    private let dir: String
    /// The output folder, for a scene in another file.
    var outDir: String { dir }
    struct FixturePR: Decodable { let repo: String; let mine: Bool; let pr: ChangeRequest }

    private let paths: [String]
    private var window: AppWindow?
    var glance: NSWindow?
    private var snapPanel: ShotEditorPanel?
    private var basketPanel: BasketPanel?
    var sessionWindow: NSWindow?
    var logs: LogStore?

    init(dir: String, paths: [String]) {
        self.dir = dir
        self.paths = paths
        let tmp = UIShots.tmp
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        // Copies of the real files. A run never writes to ~/.config/oversire.
        for (src, name) in [(PROJECT_STATE_PATH, "state.json"), (PROJECT_ACTIVITY_PATH, "activity.jsonl"),
                            (QUEUE_PATH, "queue.json"), (STATUS_PATH, "session-status.json"),
                            (REPO_CACHE_PATH, "repo-cache.json"), (PROJECT_CACHE_PATH, "plane-cache.json")] {
            try? FileManager.default.removeItem(atPath: tmp + "/" + name)
            try? FileManager.default.copyItem(atPath: src, toPath: tmp + "/" + name)
        }
        // Sample queue and checks for screenshots, in place of the real ones.
        if let fx = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_FIXTURES"] {
            if FileManager.default.fileExists(atPath: fx + "/ci.json") {
                try? FileManager.default.removeItem(atPath: tmp + "/ci.json")
                try? FileManager.default.copyItem(atPath: fx + "/ci.json", toPath: tmp + "/ci.json")
            }
            for name in ["queue.json", "checks.json"] where FileManager.default.fileExists(atPath: fx + "/" + name) {
                try? FileManager.default.removeItem(atPath: tmp + "/" + name)
                try? FileManager.default.copyItem(atPath: fx + "/" + name, toPath: tmp + "/" + name)
            }
        }
        if UIShots.loading { try? FileManager.default.removeItem(atPath: tmp + "/state.json") }
        projectStore = ProjectStore(trackers: ENV, notifier: ProjectNotifier(),
                                    statePath: tmp + "/state.json", activityPath: tmp + "/activity.jsonl")
        super.init()
        projectStore.hold = UIShots.loading
        projectStore.busy = busy
        queue.areaBook = { [unowned self] in UIShots.cloud == true ? self.areas : nil }
        queue.planner = { [unowned self] in UIShots.cloud == true ? self.planner : nil }
        queue.plan = { [unowned self] in WorkQueue.plan(of: $0, store: self.projectStore) }
        if UIShots.loading { RunPage.source = NeverAnswers() }
    }

    func rerun(repo: String, runs: [Run], failedOnly: Bool) { log.info("uishots: re-run skipped") }
    func setIgnored(_ runs: [Run], ignored: Bool) { IGNORED.set(runs, ignored: ignored) }

    static let tmp = NSTemporaryDirectory() + "oversire-uishots"

    // OVERSIRE_UISHOTS_LOADING=1: no fetch ever ends, so each page shows its loading state.
    static let loading = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_LOADING"] == "1"
    // OVERSIRE_UISHOTS_CLOUD=0 or 1: the Cloud AI sections show without or with a cloud account.
    /// True in a `--uishots` run. Pages then keep view choices in memory, not in the user defaults.
    static var shooting = false
    static let cloud = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_CLOUD"].map { $0 == "1" }
    // OVERSIRE_UISHOTS_ALERTS=on, free, nocloud or paused: Settings › Notifications › Cloud alerts reads fakes (uishots_alerts.swift).
    static var alerts = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_ALERTS"]
    // OVERSIRE_UISHOTS_PLANNER=1: a vision, relations, areas, a queue lane and a plan change in the OVERSIRE project.
    static let planner = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_PLANNER"] == "1"
    // OVERSIRE_UISHOTS_SESSIONS=1: one OVERSIRE session in each state, a blocked checklist and a quiet check.
    static let sessions = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_SESSIONS"] == "1"
    // OVERSIRE_UISHOTS_SESSION_KEY: the item of the waiting sample session, in place of OVERSIRE-143.
    static let sessionKey = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_SESSION_KEY"] ?? "OVERSIRE-143"
    /// Finished items with leftovers, and OVERSIRE-205 as Done with open sub-items.
    static let cleanup = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_CLEANUP"] == "1"
    // OVERSIRE_UISHOTS_WORKTREES=1: worktree bindings, unlinked worktrees and a daemon that is too old (OVERSIRE-588).
    static let worktrees = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_WORKTREES"] == "1"
    // OVERSIRE_UISHOTS_LIVE=on or quota: Settings › Accounts and sync shows a connected cloud, or one near the write quota.
    static let live = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_LIVE"]
    // OVERSIRE_UISHOTS_BIGTIMER=live, connecting, retrying, refused or nostream: a Big Timer account with that stream state. In memory only.
    static let bigtimer = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_BIGTIMER"]
    // OVERSIRE_UISHOTS_STREAM=<ws url>: the chat: and stream: shots connect to this daemon stream, with no sample frames.
    static let stream = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_STREAM"].flatMap(URL.init(string:)).map { URLRequest(url: $0) }
    // OVERSIRE_UISHOTS_AI=on: Settings › AI shows a sample key that passed Test. No AI job runs.
    static let aiKey = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_AI"] == "on" ? "sk-ant-uishots-3f9a" : nil
    // OVERSIRE_UISHOTS_OVERRIDES=on: Settings › Notifications shows one muted project and one with custom notifications.
    static let overrides = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_OVERRIDES"] == "on"
    // OVERSIRE_UISHOTS_LOGS=1: sample log lines and two open problems. A partial Status on OVERSIRE-91.
    static let sampleLogs = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_LOGS"] == "1"
    // OVERSIRE_UISHOTS_FAILED=1, with OVERSIRE_UISHOTS_SESSIONS=1: a new session of FRITZ-17 did not start.
    static let failedStart = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_FAILED"] == "1"
    // OVERSIRE_UISHOTS_INTAKE=edit: the intake detail page opens its description in the editor.
    static let intakeEdit = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_INTAKE"] == "edit"
    // OVERSIRE_UISHOTS_DESCRIPTION=write, preview, conflict, unchecked, saving, saved, draft or title: the item page of FRITZ-17
    // shows the description editor (OVERSIRE-612) in that state. With spec, it shows a spec with a Mermaid diagram (OVERSIRE-817). The body is a sample with an OverSire block. No tracker call runs.
    static let description = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_DESCRIPTION"]
    // OVERSIRE_UISHOTS_ENHANCE=1: the item page of FRITZ-17 has an Enhance result to apply.
    static let enhanceTicket = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_ENHANCE"] == "1"
    // OVERSIRE_UISHOTS_GROOM=grooming, asking, ready, applied or failed: the TREBI project has a Groom run in that state.
    // The path groom:sheet opens the start sheet of TREBI.
    static let groom = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_GROOM"]
    // OVERSIRE_UISHOTS_FILES=folded or open: FRITZ-17 has four images and one PDF.
    static let files = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_FILES"]
    // OVERSIRE_UISHOTS_ARTIFACTS=1: the item page of FRITZ-17 has the five artifacts of the design page of OVERSIRE-702.
    static let artifacts = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_ARTIFACTS"] == "1"
    // OVERSIRE_UISHOTS_CLIENT=waiting, live or update: the pages show a client of mbp in that state. The data stays in memory.
    static let clientSeed: ClientLink? = {
        switch ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_CLIENT"] {
        case "waiting": return .waiting
        case "live": return .live(updated: UIShots.clientTime, items: 2140, repos: 38)
        case "update": return .needsUpdate(home: "mbp", version: "1.42")
        default: return clientState(ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_CLIENT"] ?? "")
        }
    }()
    static let clientTime = Date().addingTimeInterval(-120)
    /// The time of the data in the offline shots: 14:02 today.
    static let clientDataTime = Calendar.current.date(bySettingHour: 14, minute: 2, second: 0, of: Date()) ?? Date()

    /// offline, closed, nosource or moving (OVERSIRE-530): the state of a client of mbp. Others give nil.
    static func clientState(_ name: String) -> ClientLink? {
        switch name {
        case "offline": return .homeOffline(home: "mbp", since: Date().addingTimeInterval(-720), data: clientDataTime)
        case "closed": return .appClosed(home: "mbp", data: clientDataTime)
        case "nosource": return .noSource(home: "mbp")
        case "moving": return .moving(to: "box")
        default: return nil
        }
    }
    static let clientScenes = ["client-waiting", "client-live", "client-needs-update", "client-glance-waiting", "client-glance-live", "machines-client", "machines-client-waiting",
                               "client-offline", "client-app-closed", "client-no-source", "client-moving", "client-glance-offline", "machines-client-offline"]

    // OVERSIRE_UISHOTS_AUTO=away, away-closed or paused: the Queue page tells that autopilot runs on mbp, the home,
    // waits for OverSire on mbp, or waits for the home daemon.
    static let autoRole: AutomationRole? = {
        switch ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_AUTO"] {
        case "away": return .away(home: "mbp", holder: "mbp")
        case "away-closed": return .away(home: "mbp", holder: nil)
        case "paused": return .paused("devbox")
        default: return nil
        }
    }()

    static func sampleSetup() -> CloudSetup {
        let s = CloudSetup()
        s.trackedWorkspaces = { ["ocral"] }
        guard let live else { return s }
        let now = Date().timeIntervalSince1970 * 1000
        let json = """
        {"retentionHours": 168, "head": 9120, "events": 4210, "lastWebhookAt": \(now - 12_000), "rowsWrittenToday": \(live == "quota" ? 99_000 : 1_840),
         "devices": [{"id": "d1", "name": "Studio", "lag": 0, "connected": true}, {"id": "d2", "name": "MacBook Air", "lag": 3, "lastSeen": \(now - 7_200_000), "connected": false}],
         "hooks": [], "planeHooks": []}
        """
        var st = SetupState()
        st.joined = true
        st.version = CLOUD_MIN_VERSION
        st.health = try? JSONDecoder().decode(RelayHealth.self, from: Data(json.utf8))
        s.seed(st)
        for (i, r) in REPOS.enumerated() {
            s.hooks.setStatus(r, i == 1 ? .error("404 from GitHub") : i == 2 || i == 3 ? .unknown : .live("200 · 2m ago"))
        }
        s.hooks.setStatus(HookManager.planeKey("ocral"), .live("200 · 1m ago"))
        return s
    }

    static var heldOrders: [WorkOrder] {
        guard cloud == true, planner else { return [] }
        let item = { (key: String) in
            ItemRef(project: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE"),
                    id: key, key: key, url: URL(string: "https://app.plane.so/ocral/browse/\(key)/")!)
        }
        let order = { (id: String, key: String, hold: WorkOrderHold) in
            WorkOrder(id: id, runner: "D1", runtime: "orca", order: .start(LaunchRequest(repo: "/home/ada/src/oversire", item: item(key), agent: .claude,
                                                                                          prompt: "work on \(key)")),
                      suggestion: "s-\(id)", createdAt: Date().addingTimeInterval(-1800), expiresAt: Date().addingTimeInterval(86400 * 6),
                      state: .held, hold: hold)
        }
        return [order("o-h1", "OVERSIRE-85", WorkOrderHold(blockers: [item("OVERSIRE-84")], since: Date().addingTimeInterval(-1800))),
                order("o-h2", "OVERSIRE-90", WorkOrderHold(areas: ["contract"], since: Date().addingTimeInterval(-600)))]
    }

    private func seedSessions() {
        guard UIShots.sessions else { return }
        AGENTS.aiMode = .ask
        AI_CFG.agentChecks = true
        agentIndex.hold = true
        let now = Date()
        let ago = { (m: Double) in now.addingTimeInterval(-m * 60) }
        let blocked = """
        OVERSIRE-109 is released in v1.3.9. I need you for the manual check on a real Mac:
        - Turn on the Screen Recording permission.
        - Take a capture on the second display.
        - Send a capture to Plane.
        - Send a capture to Orca.
        Tell me when you have done it.
        """
        // key, phase, minutes since, live terminals, screen same for, counter moves, shells, message, limit
        let resets = now.addingTimeInterval(2 * 3600 + 48 * 60)
        let rows: [(String, AgentSession.Phase, Double, Int, Double, Bool, Int, String?, DaemonSession.Limit?)] = [
            (UIShots.sessionKey, .waiting, 3, 1, 3, false, 0, "Do you want the Inbox to show the blocked rows too, or only Sessions?", nil),
            ("OVERSIRE-109", .done, 26, 1, 26, false, 0, blocked, nil),
            ("OVERSIRE-142", .done, 27, 1, 2, false, 1, "The tests run in the background. I check the result when they end.", nil),
            ("OVERSIRE-91", .done, 44, 1, 44, false, 0, "The Planner page is merged into main. All tests pass.", nil),
            ("OVERSIRE-137", .working, 6, 2, 0.5, false, 0, nil, nil),
            ("OVERSIRE-141", .working, 52, 1, 41, true, 0, nil, nil),
            ("OVERSIRE-140", .working, 30, 1, 12, false, 0, nil, nil),
            ("OVERSIRE-144", .done, 90, 0, 90, false, 0, "Done.", nil),
            ("OVERSIRE-1036", .limited, 4, 1, 4, false, 0, "Usage limit reached for 5 hour. Your limit will reset at 2026-12-21 01:44:03",
             DaemonSession.Limit(provider: "zai-coding-plan", code: "1308",
                                 message: "Usage limit reached for 5 hour. Your limit will reset at 2026-12-21 01:44:03",
                                 resetsAt: resets, resume: .planned, resumeAt: resets.addingTimeInterval(60), inRow: 0, cap: 3)),
            ("OVERSIRE-1037", .limited, 8, 1, 8, false, 0, "You have reached your usage limit.",
             DaemonSession.Limit(provider: "openai", code: "rate_limit_exceeded", message: "You have reached your usage limit.",
                                 resume: .unknownReset, inRow: 0, cap: 3)),
        ]
        var cards: [Workspace] = []
        for (i, r) in rows.enumerated() {
            let (key, phase, since, live, same, ticking, shells, message, limit) = r
            let card = "uishots-card-\(i)"
            let a = AgentSession(phase: phase, since: ago(since), card: card, paneKey: "p\(i)", repo: "oversire", message: message,
                                 auto: limit == nil ? nil : DaemonSession.Auto(keepGoing: limit?.resume != .off, allowed: 0, answered: 0, inRow: 0),
                                 limit: limit, machine: limit == nil ? nil : "mbp")
            var w = SessionWatch(at: ago(same))
            w.fingerprint = "fp-\(key)"
            w.counter = ticking ? "41m 12s · ↓ 88.1k tokens" : nil
            w.ticking = ticking
            w.shells = shells
            w.readAt = ago(0.3)
            agentIndex.seed(key, a, watch: w)
            cards.append(Workspace(id: card, repo: "oversire", path: "/Users/ada/src/oversire/.wt/\(key.lowercased())", name: key.lowercased(),
                                   comment: nil, liveTerminals: live, lastActivity: ago(since), agents: [a]))
            guard phase == .done, live > 0 else { continue }
            let status = { (r: StatusReply, st: SessionState, at: Double) in
                SessionStatus(id: "status-\(key)", key: key, reply: r, ticks: r.needsYou.map { _ in false }, at: ago(at), trigger: .turnEnd,
                              byAI: true, phase: st, screen: w.fingerprint, message: a.messageHash, since: w.changedAt,
                              read: "Read 3 turns, 9 closing messages and the description")
            }
            if key == "OVERSIRE-109" {
                guard let r = BlockedText.read(message: blocked, turn: "", recap: nil, status: .progress, key: key) else { print("UISHOTS no steps"); continue }
                var e = status(StatusReply(state: .blocked, headline: "Released in v1.3.9. The manual check on a real Mac is open.",
                                           done: ["The capture code is merged.", "v1.3.9 is released."], needsYou: r.steps,
                                           blockedBy: ["OVERSIRE-117"]), .blocked, 25)
                for j in 0..<min(2, e.ticks.count) { e.ticks[j] = true }
                statusJob.seed(e)
                UIShots.expandBlocked = e.id
            } else if key == "OVERSIRE-91" {
                var s = status(StatusReply(state: .done, headline: "The Planner page is merged into main and all tests pass.",
                                           done: ["The Plan page shows the lanes.", "The tests pass."]), .done, 40)
                if UIShots.sampleLogs { s.partial = "The history read on mbp failed: python3 not found." }
                statusJob.seed(s)
            }
        }
        agentIndex.seed(cards: cards)
        if UIShots.failedStart {
            agentIndex.fail("FRITZ-17", "mbp refused the order: the repo /Users/ada/src/oversire is not in the allow list.")
        }
        statusJob.seed(SessionStatus(id: "uishots-quiet", key: "OVERSIRE-140",
                                     reply: StatusReply(state: .stuck, headline: "The tests fail in StatusJobTests and the agent does not go on.",
                                                        done: ["The status job is written."], next: ["Fix the failing tests."],
                                                        nudge: "The tests fail in StatusJobTests. Fix them, or tell me what blocks you."),
                                     ticks: [], at: ago(1), trigger: .idle, byAI: true, phase: .quiet, screen: "fp-OVERSIRE-140",
                                     message: agentIndex.agent("OVERSIRE-140")?.messageHash, since: ago(13),
                                     read: "Read 3 turns, 6 closing messages, the screen and the description"))
        seedQuestions(ago)
        guard let found = projectStore.item(key: "OVERSIRE-137") else { print("UISHOTS no OVERSIRE project"); return }
        let snap = found.snap, pk = snap.summary.ref.storeKey
        AGENTS.slots[pk] = 7
        for k in ["OVERSIRE-145", "OVERSIRE-139"] {
            if let f = projectStore.item(key: k), queue.lane(pk)?.entries.contains(where: { $0.key == k }) != true { queue.add(f.item, snap: snap) }
        }
    }

    /// No daemon answers: the sessions come from the seeds.
    struct Offline: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.cannotConnectToHost) }
    }

    /// A run of a user runbook (Plan, then Ship) on OVERSIRE-349: the plan passed its review in round 2, Implement works or waits at its gate.
    private func runbookSample(_ scene: String) -> String? {
        guard let found = projectStore.item(key: "OVERSIRE-349"), let ref = found.item.ref(in: found.snap.summary.ref) else { return nil }
        let full = Runbook.planAndShip(PROJECTS_CFG.runtime)
        let t0 = Date().addingTimeInterval(-3 * 3600)
        func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
        var n = 0
        func step(_ id: String, _ round: Int, _ state: StepRun.State, _ from: Double, _ to: Double?, _ note: String? = nil) -> StepRun {
            n += 1
            let ws = SessionRef(workspace: WorkspaceRef(account: AccountID(provider: "orca", id: "mba"), id: "wt-oversire-349"), id: "term_\(n)")
            return StepRun(step: id, round: round, state: state, session: ws, daemonSession: "tab1:leaf\(n)", terminal: ws.id, note: note,
                           started: at(from), ended: to.map(at))
        }
        var steps = [step("plan", 1, .done, 0, 27, "9 sub-items: contract, engine, routes, app model, tab, assistant, editor, cards, docs."),
                     step("review-plan", 1, .gaps, 28, 34, "352 has no test for a daemon restart in a live step."),
                     step("plan-fixes", 1, .done, 35, 46, "Added the restart test to 352."),
                     step("review-plan", 2, .pass, 47, 50, "Each sub-item has files, flow and tests.")]
        var state = RunbookRun.State.running
        var reason: String?
        var current = "implement"
        switch scene {
        case "gate":
            state = .gate
            steps.append(StepRun(step: "implement", state: .waits))
        case "paused", "needs":
            steps += [step("implement", 1, .done, 52, 140, "All 9 sub-items are in. Tests pass."),
                      step("review", 1, .gaps, 141, 150, "The Needs you card has no keyboard path."),
                      step("fixes", 1, .done, 151, 160, "Added the keyboard path."),
                      step("review", 2, .gaps, 161, 170, "The card still loses focus after a rebuild.")]
            state = .paused
            reason = "The review still finds gaps after 2 rounds."
            current = "review"
        default:
            steps.append(step("implement", 1, .working, 52, nil))
        }
        let agents = Dictionary(uniqueKeysWithValues: Set(full.steps.map(\.agent)).map {
            ($0, AgentLaunchSpec(cli: "claude", command: "claude -n OVERSIRE-349", model: $0 == "claude-max" ? "claude-opus-5-5" : nil, profile: $0))
        })
        let run = RunbookRun(id: "rb_uishots", item: ref, title: found.item.title, machine: "mba", runtime: "orca", repo: "/Users/fritz/Projects/oversire-workspace",
                             runbook: full, agents: agents, state: state, reason: reason, current: current, steps: steps, started: t0, updated: Date())
        RUNBOOKS.set([run])
        switch scene {
        case "needs":
            // Three cards in Needs you: this round limit, a gate and a step with no result.
            func copy(_ key: String, _ state: RunbookRun.State, _ cur: String, _ last: StepRun, reason: String? = nil) -> RunbookRun? {
                guard let f = projectStore.item(key: key), let r = f.item.ref(in: f.snap.summary.ref) else { return nil }
                var c = run
                c.id = RunbookRunID(rawValue: "rb_" + key.lowercased())
                c.item = r
                c.title = f.item.title
                c.state = state
                c.reason = reason
                c.current = cur
                c.steps = Array(steps.prefix(4)) + [last]
                return c
            }
            let open = found.snap.items.map(\.key).filter { $0 != found.item.key && !projectStore.isDone(key: $0) }
            guard open.count >= 2 else { print("UISHOTS needs two open OVERSIRE items"); break }
            RUNBOOKS.set([run] + [copy(open[0], .gate, "implement", StepRun(step: "implement", state: .waits)),
                                  copy(open[1], .paused, "implement", step("implement", 1, .ended, 52, 95), reason: "The session ended with no step done.")]
                .compactMap { $0 })
        case "lane":
            // The run holds a slot. One entry waits to start with Small.
            let pk = found.snap.summary.ref.storeKey
            for k in queue.lane(pk)?.entries.map(\.key) ?? [] { queue.remove(k) }
            if let next = found.snap.items.first(where: { $0.key != found.item.key && !projectStore.isDone(key: $0.key) }) {
                queue.add(next, snap: found.snap, runbook: "small")
            }
            RunbookTab.seed(run, pick: nil)
        case "history":
            let d = SessionDigest(harness: .claude, sessionId: "s-plan", source: .orcaTerminal, turns: 3,
                                  earlier: [.init(prompt: "Plan OVERSIRE-349 in worktree group .wt/oversire-349. Post a plan comment.",
                                                  closing: "I read the item and the code. The plan has 9 sub-items.")],
                                  last: [.init(prompt: "Make 352 also cover a daemon restart.",
                                               text: "I added a restart case to 352: the engine reads the run from disk and reuses the live session by its key.", tools: 4),
                                         .init(prompt: "Good. End the step.",
                                               text: "I ran oversire step done --verdict done with a one-line note.", tools: 1)])
            RunbookTab.seed(run, pick: "plan", histories: [steps[0]: d])
        case "rounds":
            let d = SessionDigest(harness: .claude, sessionId: "s-review", source: .orcaTerminal, turns: 1,
                                  last: [.init(prompt: "Review the plan of OVERSIRE-349 (round 1). Notes so far: 9 sub-items.",
                                               text: "The plan is good. One gap: 352 has no test for a daemon restart in a live step. Verdict: gaps.", tools: 6)])
            RunbookTab.seed(run, pick: "review-plan", round: 1, histories: [steps[1]: d])
        default: RunbookTab.seed(run, pick: nil)
        }
        return found.item.key
    }

    /// This Mac (mba) and mbp. OVERSIRE_UISHOTS_MACHINE=mbp: mbp runs the sessions. none: no daemon on this Mac.
    private func useSampleMachines() {
        let pick = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_MACHINE"]
        let hub = MachineHub(local: DaemonClient(base: DaemonClient.loopback, token: nil, http: Offline()), http: Offline(), cache: nil)
        hub.config = { MachinesConfig(sessions: pick == "mbp" ? "mbp" : nil) }
        let mbp = MachineLink(machine: "mbp", base: URL(string: "http://mbp:7690")!, token: "uishots", local: false)
        hub.use(pick == "none" ? [mbp] : [MachineLink(machine: "mba", base: DaemonClient.loopback, token: nil, local: true), mbp])
        hub.read = true
        machineHub = hub
        ENV.machines = hub
    }

    /// OVERSIRE-143 is bound with changes, FRITZ-17 is bound on mini, and mbp has three worktrees with no item.
    private func seedWorktrees() {
        guard UIShots.worktrees else { return }
        let root = "/Users/fritz/Projects/oversire-workspace"
        bindings.seed(WorktreeBinding(key: UIShots.sessionKey, machine: "mbp", root: root, group: WorktreeBinding.defaultGroup(UIShots.sessionKey),
                                      branch: UIShots.sessionKey.lowercased()))
        bindings.seed(WorktreeBinding(key: "FRITZ-17", machine: "mini", root: "/Users/fritz/Projects/fritz", group: ".wt/fritz-17", branch: "fritz-17"))
        let guess = projectStore.snapshot("OVERSIRE")?.items.first { $0.key != UIShots.sessionKey && bindings.binding($0.key) == nil }?.key ?? "OVERSIRE-402"
        let group = root + "/" + WorktreeBinding.defaultGroup(UIShots.sessionKey)
        let mbp = WorktreesPage(worktrees: [
            WorktreeInfo(path: group + "/oversire", repo: root + "/oversire", branch: UIShots.sessionKey.lowercased(), base: "main", uncommitted: 3, ahead: 2),
            WorktreeInfo(path: group + "/cli", repo: root + "/cli", branch: UIShots.sessionKey.lowercased(), base: "main", uncommitted: 1),
            WorktreeInfo(path: root + "/.claude/worktrees/quick-fix-3f2a", repo: root + "/oversire", branch: "quick-fix-3f2a", base: "main",
                         uncommitted: 4, ahead: 1, session: "claude:7f3c", guess: WorktreeGuess(key: guess, from: .prompt)),
            WorktreeInfo(path: "/Users/fritz/orca/workspaces/oversire/fix-menu", repo: root + "/oversire", branch: "fritz-12-menu", base: "main",
                         ahead: 2, guess: WorktreeGuess(key: "FRITZ-12", from: .branch)),
            WorktreeInfo(path: root + "/.claude/worktrees/spike", repo: root + "/cli", branch: "spike", base: "main", uncommitted: 7),
        ], at: Date())
        worktreeScan.set(["mbp": mbp])
        worktreeScan.seedOld(["mini"])
    }

    /// A spec with an Overview, a Mermaid diagram and a Technical plan (OVERSIRE-817).
    static let specBody = """
        ## Overview

        **Problem.** Ticket specs can hold Mermaid diagrams, but OverSire shows them as code.

        **Solution.** The Markdown view draws each `mermaid` block as a diagram, with the colors of the app.

        **Result.** The Overview shows a picture of the flow. The expand button opens it large.

        ```mermaid
        flowchart LR
          A[Description text] --> B[Markdown view]
          B --> C["Mermaid script<br/>in the app, no network"]
          C --> D[Diagram in the page]
        ```

        ---

        ## Technical plan

        ### Changes

        - Changed: the fence renderer draws `mermaid` blocks.
        - New: `diagrams.js` loads Mermaid on first use.
        - New: `DiagramWindow` shows one diagram large.

        ### Tests

        - `MarkdownRenderTests.testMermaidFenceDrawsSVG`: one SVG.
        - `MarkdownRenderTests.testTechnicalPlanFolds`: a closed `details`.

        \(OverSireBlock.start)

        - Status: working

        \(OverSireBlock.end)
        """

    /// The sample body of FRITZ-17 for the description editor shots. It ends with an OverSire block.
    static let sampleBody = """
        ## Goal

        Press ▶ on a Todo or Backlog item in the Cat Eye Projects tab. Cat Eye then starts a Claude agent in an Orca terminal on the Orca server (mbp), with this prompt:

        `work on https://app.plane.so/ocral/browse/TOWERTAIL-2/ in worktree group .wt/towertail-2`

        The row then shows the live agent state. The agent does the rest: it sets In progress, makes the worktree group, does the work, merges locally and closes the item through the Plane API.

        ## Decisions (approved)

        - **Worktree groups, made by the agent.** Cat Eye does not make worktrees. A shared skill holds the generic procedure. Each root [CLAUDE.md](#) holds only its special rules.
        - **The agent sets In progress.** ▶ does not change the Plane item.
        - **One terminal for each item.** A second ▶ opens the same terminal.

        \(OverSireBlock.start)

        - Status: done
        - Pull request: oversire/oversire#412 merged

        \(OverSireBlock.end)
        """

    private func seedDescription() {
        guard UIShots.description != nil, let found = projectStore.item(key: "FRITZ-17") else { return }
        let snap = found.snap
        let items = snap.items.map { i -> Item in
            guard i.id == found.item.id else { return i }
            var o = i
            o.body = UIShots.description == "spec" ? Self.specBody : Self.sampleBody
            return o
        }
        projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: items, fetchedAt: snap.fetchedAt,
                                          fields: snap.fields, me: snap.me, meId: snap.meId, index: snap.index, intake: snap.intake, epics: snap.epics))
    }

    private func seedCleanup() {
        guard UIShots.cleanup, let found = projectStore.item(key: "OVERSIRE-205") else { return }
        let snap = found.snap
        guard let done = snap.firstState(group: "completed", else: .done) else { return }
        // OVERSIRE-205 becomes Done in the copy. Its sub-items stay open.
        let items = snap.items.map { i -> Item in
            guard i.id == found.item.id, var o = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(i))) as? [String: Any] else { return i }
            o["statusOptionId"] = done.id
            return (try? JSONSerialization.data(withJSONObject: o)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) } ?? i
        }
        let copy = ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: items, fetchedAt: snap.fetchedAt,
                                   fields: snap.fields, me: snap.me, meId: snap.meId, index: snap.index, intake: snap.intake, epics: snap.epics)
        projectStore.seed(copy)

        // Three finished items: one safe, one with changes and an open PR, one with a live agent.
        let finished = copy.items.filter { copy.isFinished($0) && $0.parentId != found.item.id }.sorted { $0.updatedAt > $1.updatedAt }.prefix(3)
        guard finished.count == 3 else { print("UISHOTS cleanup needs 3 finished items"); return }
        let main = "/Users/ada/src/oversire", repo = "oversire/oversire"
        var f = CleanupFacts()
        f.bases[main] = "main"
        f.repos[main] = repo
        var cards: [Workspace] = []
        func pr(_ n: Int, _ state: String, head: String) -> ChangeRequest {
            ChangeRequest(number: n, title: "t", state: state, author: .init(login: "ada"), headRefName: head, baseRefName: "main",
                          url: "https://github.com/\(repo)/pull/\(n)", createdAt: "", updatedAt: "", reviewDecision: nil, additions: 0, deletions: 0,
                          isDraft: false, labels: [], body: nil)
        }
        for (n, item) in finished.enumerated() {
            let b = item.key.lowercased(), path = "/Users/ada/orca/\(b)"
            let live = n == 2 ? [AgentSession(phase: .waiting, since: Date().addingTimeInterval(-600), card: "uishots-clean-\(n)", paneKey: "c\(n)")] : []
            cards.append(Workspace(id: "uishots-clean-\(n)", repo: "oversire", path: path, name: b, comment: nil, liveTerminals: n == 2 ? 1 : 0,
                                   lastActivity: item.updatedAt, agents: live, branch: b))
            f.states[path] = CheckoutState(branch: b, dirty: n == 1 ? 3 : 0, ahead: 0, base: "main")
            f.remotes[main, default: []].insert(b)
            f.pulls["\(repo)|\(b)"] = [pr(300 + n, n == 1 ? "OPEN" : "MERGED", head: b)]
            if n == 0 { f.branches[main] = [GitBranch(name: b + "-spike", merged: true, checkedOut: false)] }
        }
        print("UISHOTS cleanup \(finished.map(\.key))")
        agentIndex.seed(cards: agentIndex.cards + cards)
        cleaner.load(f, records: [CleanupRecord(at: Date().addingTimeInterval(-1800), key: finished[finished.startIndex].key,
                                         text: "Removed worktree \(finished[finished.startIndex].key.lowercased()) (\(finished[finished.startIndex].key) finished 1 h ago)")])
    }

    /// One ask of OVERSIRE-143 (found by its terminal), one Orca form of OVERSIRE-140, one answer in Orca for OVERSIRE-142.
    private func seedQuestions(_ ago: @escaping (Double) -> Date) {
        let account = ENV.machines?.sessions?.account ?? AccountID(provider: .daemon, id: "mba")
        let s = { (id: String) in SessionRef(workspace: WorkspaceRef(account: account, id: "w-" + id), id: "term-" + id) }
        let store = QuestionItem(id: "q1", header: "Inbox", text: "Do you want the Inbox to show the blocked rows too?",
                                 why: "Sessions shows them now.", kind: .single,
                                 options: [.init(label: "Both"), .init(label: "Only Sessions")], allowsOther: true)
        let tests = QuestionItem(id: "q2", header: "Tests", text: "Which tests do you want?", kind: .multi,
                                 options: [.init(label: "Unit"), .init(label: "uishots")])
        let q = { (id: String, items: [QuestionItem], via: SessionQuestion.Via, at: Double) in
            SessionQuestion(id: QuestionID(rawValue: "daemon:mba:\(id)"), session: s(id), origin: .session, items: items, via: via, askedAt: ago(at))
        }
        let answer = QuestionAnswer(question: "daemon:mba:m3", items: [.init(id: "q1", choices: ["Both"])])
        let runner = SessionRef(workspace: WorkspaceRef(account: AccountID(provider: "oversire", id: "local"), id: "r1"), id: "s-1")
        let permission = SessionQuestion(id: "runner:s-1:p-1", session: runner, origin: .session,
                                         items: [.approve(id: "permission", header: "Bash", text: "npm test")], via: .permission,
                                         askedAt: ago(1), expiresAt: Date().addingTimeInterval(240))
        questions.seed([
            QuestionBoard.Entry(question: permission, state: .open, firstSeen: ago(1)),
            QuestionBoard.Entry(question: q("m1", [store, tests], .form, 3), state: .open, firstSeen: ago(3)),
            QuestionBoard.Entry(question: q("f2", [store], .form, 41), state: .open, firstSeen: ago(41)),
            QuestionBoard.Entry(question: q("m3", [store], .form, 9), state: .answeredElsewhere(answer, at: ago(2)), firstSeen: ago(9)),
            QuestionBoard.Entry(question: q("e1", [UIShots.enhanceAsk, tests], .form, 2), state: .open, firstSeen: ago(2)),
        ], keys: [runner: "OVERSIRE-137", s("m1"): UIShots.sessionKey, s("f2"): "OVERSIRE-140", s("m3"): "OVERSIRE-142"],
           intake: [s("e1"): UIShots.intakeRef])
        seedEnhance(ago)
        seedGroom(ago)
    }

    static let intakeRef = ItemRef(project: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p-trebi", key: "TREBI"),
                                   id: "w-471", key: "TREBI-471", url: URL(string: "https://app.plane.so/ocral/browse/TREBI-471/")!)
    static let enhanceAsk = QuestionItem(id: "q1", header: "Sync", text: "Which sync drops the labels: Plane to Trebi, or Trebi to Plane?",
                                         why: "Both paths write labels.", kind: .single,
                                         options: [.init(label: "Plane → Trebi"), .init(label: "Trebi → Plane")], allowsOther: true)

    /// A daemon that answers only the runtime list: Orca with session history. The Enhance buttons then show.
    struct Runtimes: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard request.url?.path == "/v1/runtimes" else { throw URLError(.cannotConnectToHost) }
            let page = DaemonRuntimesPage(runtimes: [DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: true,
                                                                   capabilities: ["sessionHistory", "sessionKey", "hostFiles"])])
            return (try JSONEncoder().encode(page), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func seedGroom(_ ago: @escaping (Double) -> Date) {
        let host = LocalMachineRuntime(machine: "mba", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: Runtimes()))
        groomAgent.host = { host }
        Task { [groomAgent] in
            _ = try? await host.refresh()
            await MainActor.run { NotificationCenter.default.post(name: GroomAgent.changed, object: groomAgent) }
        }
        guard let frame = UIShots.groom else { return }
        let account = ENV.machines?.sessions?.account ?? AccountID(provider: .daemon, id: "mba")
        let session = SessionRef(workspace: WorkspaceRef(account: account, id: "w-g1"), id: "term-g1")
        let project = UIShots.intakeRef.project
        let names = ["TREBI-402": "Intake: row jumps when the Enhance pill appears", "TREBI-398": "enhance pill flickers on mba",
                     "TREBI-329": "Intake list layout shifts while loading", "TREBI-288": "menu bar icon: add a red dot for failing runs",
                     "TREBI-241": "Remote Orca environment picker", "TREBI-371": "Live session: terminal scrolls to top on resize",
                     "TREBI-390": "Store: add the area field", "TREBI-356": "better insights", "TREBI-344": "Settings: Orca path field is not saved",
                     "TREBI-351": "orca path resets after restart"]
        var intake: [String: IntakeItem] = [:]
        for (i, (k, n)) in names.sorted(by: { $0.key < $1.key }).enumerated() {
            intake[k] = IntakeItem(id: "gi-\(i)", workItemId: "gw-\(i)", name: n, priority: nil, createdAt: ago(Double(i) * 1440), author: nil, source: nil)
        }
        typealias P = GroomResult.Proposal
        let result = GroomResult(proposals: [
            P(kind: .merge, keys: ["TREBI-402", "TREBI-398", "TREBI-329"], keep: "TREBI-402", title: "Intake row moves while it loads or when a pill appears",
              reason: "All three come from FeedLine: the badge column has no fixed width. You picked TREBI-402.", confidence: .sure,
              description: "## Problem\nAn intake row changes width when a pill shows or the list loads.\n\n## Done when\n1. The badge column has a fixed width."),
            P(kind: .merge, keys: ["TREBI-344", "TREBI-351"], keep: "TREBI-344", reason: "Same field, same steps.", confidence: .maybe),
            P(kind: .done, keys: ["TREBI-288"], reason: "The menu bar shows a red ring and a ✕ shape for a failing run. You said that is the same.",
              evidence: ["a41f9c2", "PR #219", "status_item.swift:58"], confidence: .sure),
            P(kind: .obsolete, keys: ["TREBI-241"], reason: "The app no longer talks to Orca. Each daemon drives its own Orca.", evidence: ["CLAUDE.md rule 8"], confidence: .sure),
            P(kind: .fold, keys: ["TREBI-371"], parent: "TREBI-402", reason: "Part of the row layout work.", confidence: .sure),
            P(kind: .relate, keys: ["TREBI-390"], relation: .init(kind: "blocked_by", key: "TREBI-402"), reason: "Both change FeedLine.", confidence: .maybe),
            P(kind: .vague, keys: ["TREBI-356"], reason: "No steps and no result. Only the title.", confidence: .sure),
        ], skipped: [], findings: [])
        let keys = names.keys.sorted()
        var run = GroomAgent.Run(key: StartKey.groom("TREBI"), session: session, pane: "tab-g1", project: project, keys: keys, intake: intake, open: 42,
                                 scope: .all, skipped: ["TREBI-466", "TREBI-471"], since: ago(6), seen: true)
        let review = GroomAgent.Review(result: result, keys: keys, intake: intake, open: 42, scope: .all, skipped: run.skipped, rounds: 2, worked: 14 * 60, at: ago(1))
        let state: GroomAgent.State?
        switch frame {
        case "starting": state = .starting("Reading 42 items…")
        case "grooming": state = .grooming(run)
        case "asking":
            run.askedAt = ago(1)
            let ask = QuestionItem(id: "q1", header: "Merge", text: "Merge the 3 \"Intake row moves\" items into TREBI-329?",
                                   why: "TREBI-402 has the clearest steps. TREBI-329 is the oldest.", kind: .single,
                                   options: [.init(label: "Keep TREBI-329"), .init(label: "Keep TREBI-402"), .init(label: "Do not merge")], allowsOther: true)
            questions.seed(questions.entries + [QuestionBoard.Entry(question: SessionQuestion(id: "daemon:mba:g1", session: session, origin: .intake(ItemRef(project: project, id: run.key, key: "TREBI", url: UIShots.intakeRef.url)),
                                                                                                    items: [ask], via: .form, askedAt: ago(1)), state: .open, firstSeen: ago(1))],
                           keys: [:], intake: [session: ItemRef(project: project, id: run.key, key: "TREBI", url: UIShots.intakeRef.url)])
            state = .asking(run, n: 1)
        case "ready": state = .ready(review, run)
        case "applied":
            let ids = review.changes.map(\.id)
            state = .applied(review, GroomOutcome(written: Array(ids.dropLast()), failed: [ids.last!: "Plane said 403 for this project"], vague: ["TREBI-356"]))
        case "failed": state = .failed("The agent sent no result that OverSire can read. Its text is below.", kept: "I read 42 items.\nI could not finish the JSON.")
        default: state = nil
        }
        groomAgent.sample = { [projectStore, groomAgent] pk in
            guard projectStore.snapshots[pk]?.summary.identifier.uppercased() == "TREBI" else { return nil }
            if case .ready(let r, _)? = state, groomAgent.selected[pk] == nil { groomAgent.preselect(pk, r) }
            if case .applied? = state { groomAgent.undoable.insert(pk) }
            return state
        }
    }

    /// The first intake rows of the shot get the Enhance states in this order.
    private func seedEnhance(_ ago: @escaping (Double) -> Date) {
        let host = LocalMachineRuntime(machine: "mba", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: Runtimes()))
        AGENTS.enhanceVague = false
        enhanceAgent.host = { host }
        Task { [enhanceAgent] in
            _ = try? await host.refresh()
            await MainActor.run { NotificationCenter.default.post(name: EnhanceAgent.changed, object: enhanceAgent) }
        }
        let account = ENV.machines?.sessions?.account ?? AccountID(provider: .daemon, id: "mba")
        let session = SessionRef(workspace: WorkspaceRef(account: account, id: "w-e1"), id: "term-e1")
        let run = { (n: String, at: Double, note: String) in
            EnhanceAgent.Run(key: "enhance:TREBI-" + n, session: n == "e1" ? session : nil, pane: "tab-" + n, item: UIShots.intakeRef,
                             original: note, since: ago(at), seen: true)
        }
        var asking = run("e1", 6, "labels get lost on sync")
        asking.askedAt = ago(2)
        let note = "label sync is broken again"
        let enhanced = EnhanceResult(verdict: .vague, description: """
            ## Problem
            The Plane to Trebi sync drops the labels of an item when the item has more than 10 labels.

            ## Steps
            1. Add 11 labels to a Plane item.
            2. Wait for the next sync.
            3. The Trebi item has no labels.

            ## Cause
            `LabelMapper.map` reads only the first page of the Plane labels.
            """, priority: "high", labels: ["bug", "sync"],
            relations: [.init(kind: "blocked_by", key: "TREBI-466", reason: "the new label API"),
                        .init(kind: "relates_to", key: "TREBI-402", reason: "the same mapper")],
            findings: ["The mapper reads one page of 10 labels.", "The user said: Plane to Trebi."])
        let states: [EnhanceAgent.State] = [
            .asking(asking, n: 2),
            .enhancing(run("e2", 2, "")),
            .ready(enhanced, run("e3", 14, note)),
            .ready(EnhanceResult(verdict: .clear, description: "## Goal\nAdd a dark icon.", priority: "low"), run("e4", 30, "dark icon")),
            .ready(EnhanceResult(verdict: .duplicate, description: "", relations: [.init(kind: "duplicate", key: "TREBI-388", reason: "same crash")]),
                   run("e5", 40, "crash on start")),
            .failed("The agent sent no result that OverSire can read. Its text is below.", kept: "I read the sync code.\nI could not finish the JSON."),
        ]
        let ticket = EnhanceResult(verdict: .reproduced, description: """
            ## Problem
            The menu bar icon stays gray after a CI run fails, until the next poll.

            ## Steps
            1. Push a commit that fails a test.
            2. Wait for the run to end.
            3. The icon is gray for up to 60 seconds.
            """, priority: "medium", labels: ["bug"],
            relations: [.init(kind: "relates_to", key: "FRITZ-12", reason: "the same poll timer")],
            findings: ["The status light reads the last poll, not the run event.", "I reproduced it with the fake CI."])
        var order: [String: Int] = [:]
        enhanceAgent.sample = { item in
            if case .item(let ref) = item {
                guard UIShots.enhanceTicket, ref.key == "FRITZ-17" else { return nil }
                return .ready(ticket, EnhanceAgent.Run(key: "enhance:" + ref.key, session: nil, item: ref, original: "icon is gray after a fail",
                                                      since: ago(9), seen: true))
            }
            if order[item.id] == nil { order[item.id] = order.count }
            return order[item.id].flatMap { $0 < states.count ? states[$0] : nil }
        }
    }

    /// The id of the blocked row that the Sessions shot opens.
    static var expandBlocked: String?

    @MainActor private func seedFiles() {
        guard let mode = UIShots.files, let found = projectStore.item(key: "FRITZ-17"),
              let ref = found.item.ref(in: found.snap.summary.ref) else { return }
        let book = attachments
        book.dir = URL(fileURLWithPath: UIShots.tmp).appendingPathComponent("attachments")
        let at = Date().addingTimeInterval(-3600)
        let colors: [NSColor] = [.systemBlue, .systemOrange, .systemTeal, .systemPurple]
        var files = colors.indices.map { n in
            ItemAttachment(id: "shot-\(n + 1)", name: "pasted-\(n + 1).png", size: 120_000 + n * 41_000, mimeType: "image/png", createdAt: at)
        }
        files.append(ItemAttachment(id: "shot-pdf", name: "consent-flow.pdf", size: 312_000, mimeType: "application/pdf", createdAt: at))
        // A window shape in each color, so the thumbnails look like screenshots.
        for (a, c) in zip(files, colors) {
            let img = NSImage(size: NSSize(width: 640, height: 400), flipped: false) { r in
                c.withAlphaComponent(0.18).setFill(); r.fill()
                NSColor.white.setFill(); NSBezierPath(roundedRect: r.insetBy(dx: 40, dy: 36), xRadius: 14, yRadius: 14).fill()
                c.setFill(); NSBezierPath(roundedRect: NSRect(x: 70, y: 290, width: 220, height: 28), xRadius: 6, yRadius: 6).fill()
                c.withAlphaComponent(0.35).setFill()
                for y in stride(from: 90, through: 240, by: 40) { NSBezierPath(roundedRect: NSRect(x: 70, y: y, width: 500, height: 18), xRadius: 5, yRadius: 5).fill() }
                return true
            }
            let u = book.path(a)
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) { try? png.write(to: u) }
        }
        book.sample = { $0.id == ref.id ? files : nil }
        if mode == "open" { book.toggle(ref) }
    }

    /// The five rows of the design page of OVERSIRE-702 on the item page of FRITZ-17, with no read. The rows show the
    /// four states of the session link (OVERSIRE-1124), and one row of a daemon before the link.
    @MainActor private func seedArtifacts() {
        guard UIShots.artifacts else { return }
        let at = Date().addingTimeInterval(-3600)
        func copy(_ target: String, _ state: ArtifactCopyState, _ v: Int, url: String? = nil, isStatic: Bool? = nil,
                  isPrivate: Bool? = nil, reason: String? = nil) -> ArtifactCopy {
            ArtifactCopy(target: target, state: state, version: v, url: url, isStatic: isStatic, isPrivate: isPrivate, reason: reason, at: at)
        }
        func link(_ state: ArtifactSessionState, _ title: String?) -> ArtifactSessionLink {
            ArtifactSessionLink(state: state, session: title.map { ArtifactSession(id: "tab-1:leaf-1", harness: "claude", title: $0, lastTurn: at) },
                                reason: state == .broken ? "The session ended." : nil, linkedAt: at, by: "claude", cause: "put")
        }
        func row(_ name: String, _ kind: String, _ target: String, _ copy: ArtifactCopy, comments: Int = 0,
                 session: ArtifactSessionLink? = nil) -> ArtifactRow {
            ArtifactRow(id: "fritz-17.\(name)", name: name, tickets: ["FRITZ-17"], machine: "mbp", kind: kind, tier: "A",
                        latest: copy.version, target: target, copy: copy,
                        local: "http://127.0.0.1:7690/artifacts/0123456789abcdef0123456789abcdef",
                        path: "/Users/fritz/.local/share/oversire/artifacts/store/fritz-17.\(name)/\(copy.version)", comments: comments, updatedAt: at,
                        session: session)
        }
        let rows = [
            row("ui-preview", "html", "claude:btd", copy("claude:btd", .published, 3, url: "https://claude.ai/public/artifacts/9f2c1a7e5b3d4c6a8e0f1b2c3d4e5f6a"), comments: 2,
                session: link(.live, "plan OVERSIRE-1012")),
            row("plan", "doc", "claude:btd", copy("claude:btd", .published, 2, url: "https://claude.ai/public/artifacts/77ab01c2d3e4f5a6b7c8d9e0f1a2b3c4", isStatic: true),
                session: link(.queued, "Add the daemon schema to the contract")),
            row("flow", "canvas", "claude:btd", copy("claude:btd", .waiting, 1, reason: "a Codex session saved it"),
                session: link(.broken, "Fix the export of a canvas")),
            row("export-dialog", "html", "claude:btd", copy("claude:btd", .published, 1, url: "https://claude.ai/public/artifacts/aa11bb22cc33dd44ee55ff6677889900", isPrivate: true),
                session: link(.none, nil)),
            row("notes", "doc", "mac", copy("mac", .published, 5, url: "http://127.0.0.1:7690/artifacts/0123456789abcdef0123456789abcdef")),
        ]
        ARTIFACTS.reads = false
        ARTIFACTS.set("FRITZ-17", ["mbp": rows])
        // The Recent rows of the Artifacts page (OVERSIRE-977): three machines, a draft, a row with no ticket, a refused
        // row, and one read error.
        let draftAt = Date().addingTimeInterval(-90)
        func recent(_ machine: String, _ name: String, _ kind: String, _ copy: ArtifactCopy?, draft: Date? = nil,
                    session: ArtifactSessionLink? = nil) -> ArtifactRow {
            ArtifactRow(id: "\(name)-7k2q", name: name, tickets: name == "login-flow" ? [] : ["FRITZ-17"], machine: machine, kind: kind, tier: "A",
                        latest: copy?.version ?? 0, target: copy?.target ?? "mac", copy: copy,
                        local: "http://127.0.0.1:7690/artifacts/0123456789abcdef0123456789abcdef",
                        path: "/Users/fritz/.local/share/oversire/artifacts/store/\(name)/\(copy?.version ?? 1)", comments: 0,
                        updatedAt: draftAt.addingTimeInterval(600),
                        draft: draft.map { ArtifactDraft(files: 3, bytes: 2048, at: $0) },
                        live: draft == nil ? nil : "http://127.0.0.1:7690/artifacts/0123456789abcdef0123456789abcdef",
                        session: session)
        }
        let recentRows: [String: [ArtifactRow]] = [
            "mbp": [recent("mbp", "ui-preview", "html", copy("claude:btd", .published, 3), session: link(.live, "plan OVERSIRE-1012")),
                    recent("mbp", "plan", "doc", copy("claude:btd", .published, 2, isStatic: true), session: link(.queued, "Fix the login form")),
                    recent("mbp", "board", "canvas", nil, draft: draftAt, session: link(.none, nil))],
            "mba": [recent("mba", "notes", "doc", copy("mac", .published, 5)),
                    recent("mba", "export-dialog", "html", copy("claude:btd", .published, 1, isPrivate: true), session: link(.broken, "Fix the export of a canvas"))],
            "mini": [recent("mini", "login-flow", "html", nil),
                     recent("mini", "report", "report", copy("claude:btd", .refused, 2, reason: "the target refused it")),
                     recent("mini", "onboarding", "doc", copy("mac", .published, 1))],
        ]
        ARTIFACTS.setRecent(recentRows, errors: ["mini": "The daemon is busy"])
        agentCatalog.accounts.set([AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)])
    }

    private func seedPlanner() {
        guard UIShots.planner else { return }
        func ref(_ k: String) -> ItemRef? { projectStore.item(key: k).flatMap { $0.item.ref(in: $0.snap.summary.ref) } }
        func rel(_ kind: RelationKind, _ k: String) -> ItemRelation? { ref(k).map { ItemRelation(kind: kind, item: $0) } }
        let rc = projectStore.relations
        rc.seed("OVERSIRE-82", [rel(.blockedBy, "OVERSIRE-67"), rel(.blockedBy, "OVERSIRE-80"), rel(.blocks, "OVERSIRE-88"),
                                rel(.relatesTo, "OVERSIRE-62")].compactMap { $0 })
        rc.seed("OVERSIRE-84", [rel(.blockedBy, "OVERSIRE-83")].compactMap { $0 })
        for k in ["OVERSIRE-83", "OVERSIRE-86", "OVERSIRE-87", "OVERSIRE-88", "OVERSIRE-89"] { rc.seed(k, []) }
        let now = Date()
        for (k, a) in [("OVERSIRE-82", ["queue", "app-ui"]), ("OVERSIRE-83", ["contract"]), ("OVERSIRE-84", ["queue"]),
                       ("OVERSIRE-86", ["contract", "cloud"]), ("OVERSIRE-87", ["app-ui"]), ("OVERSIRE-89", ["runner"])] {
            if let r = ref(k) { areas.seed(ItemAreas(item: r, areas: a, updatedAt: now)) }
        }
        agentIndex.seed("OVERSIRE-83", AgentSession(phase: .working, since: now.addingTimeInterval(-900), repo: "oversire"))
        guard let found = projectStore.item(key: "OVERSIRE-84") else { print("UISHOTS no OVERSIRE project"); return }
        let snap = found.snap, pk = snap.summary.ref.storeKey
        for k in queue.lane(pk)?.entries.map(\.key) ?? [] { queue.remove(k) }
        for k in ["OVERSIRE-84", "OVERSIRE-86", "OVERSIRE-87", "OVERSIRE-89"] {
            if let f = projectStore.item(key: k) { queue.add(f.item, snap: snap) }
        }
        try? memory.saveVision("A small, native macOS menu bar app that shows the state of developer work in one place. "
                               + "Minimal by default, accessible, no telemetry. Paid features need the server; each provider works without it.",
                               of: snap.summary.ref)
        let lane = pk
        planner.seed(PlannerSettings(project: lane, mode: .hourly, slots: 5, updatedAt: now))
        planner.seed(AreaCatalog(project: lane, areas: [
            AreaDef(name: "contract", kind: .core, rules: [AreaRule(glob: "Contract/**", source: .user)]),
            AreaDef(name: "cloud", kind: .core, rules: [AreaRule(glob: "src/**", source: .learned)]),
            AreaDef(name: "queue", kind: .feature, rules: [AreaRule(glob: "Sources/OverSireApp/queue*.swift", source: .user)]),
            AreaDef(name: "app-ui", kind: .feature, rules: [AreaRule(glob: "Sources/OverSireApp/*_page.swift", source: .graph)]),
            AreaDef(name: "runner", kind: .feature, rules: [AreaRule(glob: "runtime/**", source: .graph)]),
            AreaDef(name: "store", kind: .core, rules: [AreaRule(glob: "Sources/OverSireCore/Store*.swift", source: .graph)], proposed: true),
        ], updatedAt: now))
        guard let project = ref("OVERSIRE-84")?.project, let i84 = ref("OVERSIRE-84"), let i86 = ref("OVERSIRE-86"),
              let i83 = ref("OVERSIRE-83"), let i89 = ref("OVERSIRE-89") else { return }
        let draft = PlanDraft(
            order: [PlanDraft.OrderLine(item: i86, lane: lane, after: i89,
                                        reason: "OVERSIRE-86 and OVERSIRE-83 both change the core area contract. OVERSIRE-89 can run now.")],
            relations: [PlanDraft.RelationLine(item: i86, add: [ItemRelation(kind: .blockedBy, item: i83)],
                                               reason: "OVERSIRE-86 reads the contract records that OVERSIRE-83 adds.")],
            areas: [PlanDraft.AreaLine(item: i84, add: ["queue-page"], reason: "The diff of OVERSIRE-84 changes Sources/OverSireApp/queue_page.swift.")],
            triggers: [PlannerTrigger(kind: .queued, subject: .item(i89), at: now.addingTimeInterval(-1200))],
            overlaps: PlanDraft.Overlaps(before: 3, after: 0), kinds: ["queue-page": .feature])
        suggestions.seed(Suggestion(id: "s-uishots-plan", subject: .project(project), kind: .plan, title: "Plan change for OVERSIRE",
                                    body: "Start OVERSIRE-89 before OVERSIRE-86, so that two items do not change the core area contract.",
                                    proposal: .plan(draft), subjectVersion: "v1", createdAt: now.addingTimeInterval(-3600),
                                    expiresAt: now.addingTimeInterval(3 * 86400 + 600)))
    }

    static var billing: BillingState? {
        guard cloud == true else { return nil }
        return BillingState(plan: "cloud", periodStart: Date().addingTimeInterval(-20 * 86400), periodEnd: Date().addingTimeInterval(11 * 86400),
                            grantMicroUSD: 2_000_000, grantUsedMicroUSD: 1_684_000, balanceMicroUSD: 8_420_000, dailyCapMicroUSD: 500_000,
                            notice80Sent: true)
    }

    static var runners: [RunnerState] {
        guard cloud == true else { return [] }
        return [RunnerState(device: "D1", version: "0.1.0", contract: 1, runtimes: ["orca"], os: "darwin/arm64", online: true, lastSeen: Date())]
    }

    static var runnerSessions: [RunnerSession] {
        guard cloud == true else { return [] }
        let item = { (key: String) in
            ItemRef(project: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: String(key.split(separator: "-")[0])),
                    id: key, key: key, url: URL(string: "https://app.plane.so/ocral/browse/\(key)/")!)
        }
        let ref = { (ws: String, id: String) in
            SessionRef(workspace: WorkspaceRef(account: AccountID(provider: "oversire", id: "local"), id: ws), id: id)
        }
        return [
            RunnerSession(id: "s-7f3a", runner: "D1", session: ref("towertail-workspace/TOWERTAIL-2", "s-7f3a"), order: "o1", agent: "claude",
                          repo: "/home/ada/src/towertail-workspace", branch: "towertail-2", item: item("TOWERTAIL-2"), state: .waitingPermission,
                          summary: "Added the retry to the sync client. Wants to run the tests.",
                          permission: PermissionPrompt(id: "p-1", tool: "Bash", text: "npm test", expiresAt: Date().addingTimeInterval(540)),
                          startedAt: Date().addingTimeInterval(-1680), updatedAt: Date().addingTimeInterval(-60)),
            RunnerSession(id: "s-91c0", runner: "D1", session: ref("oversire/OVERSIRE-80", "s-91c0"), order: "o2", agent: "codex",
                          repo: "/home/ada/src/oversire", branch: "oversire-80", item: item("OVERSIRE-80"), state: .working,
                          summary: "Reads the store tests.", startedAt: Date().addingTimeInterval(-600), updatedAt: Date().addingTimeInterval(-20)),
            RunnerSession(id: "s-2b44", runner: "D1", session: ref("oversire/OVERSIRE-81", "s-2b44"), order: "o3", agent: "claude",
                          repo: "/home/ada/src/oversire", item: item("OVERSIRE-81"), state: .queued,
                          startedAt: Date().addingTimeInterval(-120), updatedAt: Date().addingTimeInterval(-120)),
            RunnerSession(id: "s-0d17", runner: "D1", session: ref("oversire/OVERSIRE-77", "s-0d17"), order: "o4", agent: "gemini",
                          repo: "/home/ada/src/oversire", branch: "oversire-77", item: item("OVERSIRE-77"), state: .failed,
                          error: "The worktree has changes that are not committed.", startedAt: Date().addingTimeInterval(-7200),
                          updatedAt: Date().addingTimeInterval(-6900)),
        ]
    }

    static func explainPhase(_ name: String) -> ExplainPopover.Phase {
        switch name {
        case "loading": return .loading("The AI reads the log")
        case "error": return .failed("Could not explain: the engine answered 429 (rate limit).")
        default:
            return .result(RunExplanation(cause: "StoreTests.testPut expects 3 rows, but the store keeps 2 after the new dedupe step in LocalStore.put.",
                                          fix: "Update the expected count in StoreTests, or keep duplicates when the ids differ.", confidence: "medium"))
        }
    }

    // `kit`: each settings control once, in a window of its own.
    static func kitSample() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 760, height: 820), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "Page kit"
        let page = PageScroll(maxWidth: 760)
        let root = Box(fill: Palette.bg, border: nil, radius: 0)
        root.addSubview(page)
        NSLayoutConstraint.activate([page.leadingAnchor.constraint(equalTo: root.leadingAnchor), page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                                     page.topAnchor.constraint(equalTo: root.topAnchor), page.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        w.contentView = root
        page.rebuild { col in
            col.addArrangedSubview(TabStrip(["Projects", "Repos", "Linking and write-back"], selected: 1, counts: [6, 51, nil]))
            let card = ListCard()
            card.add(FieldRow("Theme", Segmented(["Light", "Dark", "System"], selected: 1, label: "Theme") { _ in }))
            let chips = ChipGroup([.init("Runs", on: true) { _ in }, .init("Pull requests", on: true) { _ in }, .init("Insights", on: false) { _ in }],
                                  label: "Tabs")
            card.add(Row([NSTextField.text("Tabs", size: 13, weight: .medium), Spacer(), chips], height: 40))
            let off = ChipGroup([.init("Links", on: true) { _ in }, .init("Session labels", on: false) { _ in }], label: "Write back", enabled: false,
                                note: "Off: the chips do nothing.")
            card.add(Padded(off))
            col.addFull(card)
            let health = HealthCounts([.init(count: 48, kind: .ok, word: "live"), .init(count: 2, kind: .warning, word: "missing"),
                                       .init(count: 1, kind: .failure, word: "failed")])
            let hc = Card()
            hc.add(HealthBar(health, trailing: [ActionButton("Show in the repo list ›", style: .link)]))
            col.addFull(hc)
            let more = ListCard()
            let d = Disclosure("Advanced: event retention, reconcile poll, devices, log", id: "kit")
            if !d.isOpen { d.toggle() }
            d.add(FieldRow("Keep events for", NSTextField.text("7 days", size: 12.5)))
            d.add(FieldRow("Reconcile poll while live", NSTextField.text("10 min", size: 12.5)))
            more.add(d)
            col.addFull(more)
            col.addFull(CardGrid([
                ServiceCard(icon: ServiceCard.icon("P", color: .systemIndigo), name: "Plane", detail: "Tracker · ocral", status: Pill(.ok, text: "OK"),
                            actions: [ActionButton("Edit"), ActionButton("Add account", style: .link)]),
                ServiceCard(icon: ServiceCard.icon("GH", color: .darkGray), name: "GitHub", detail: "Code host and Actions · gh CLI",
                            status: Pill(.warning, text: "Check"), actions: [ActionButton("Test")]),
                ServiceCard(icon: ServiceCard.icon("+", color: nil), name: "Add a service", detail: "Linear, GitLab, Conductor …", status: nil,
                            actions: [], dashed: true),
            ]))
            let list = StickyListCard(header: NSStackView(h: [NSTextField.text("Filter, or type owner/repo to add", size: 12.5, color: Palette.dim), Spacer(),
                                                              ToggleChip("All 212", on: true) {}, ToggleChip("Problems 3", on: false) {}]), maxHeight: 220)
            for owner in ["flarco", "slingdata-io", "oversire"] {
                list.addGroup { Row([NSTextField.text(owner, size: 12, weight: .semibold), Spacer(), ActionButton("Track all", style: .link)], height: 32) }
                for r in 1...4 { list.add(Row([NSTextField.text("\(owner)-repo-\(r)", size: 12.5), Spacer(), Pill(.ok, text: "Webhook")], height: 34)) }
            }
            col.addFull(list)
        }
        w.orderFrontRegardless()
        page.layoutSubtreeIfNeeded()
        list(in: page)?.scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        return w
    }

    private static func list(in v: NSView) -> StickyListCard? { v.descendant { $0 is StickyListCard } as? StickyListCard }

    // A source that never answers.
    struct NeverAnswers: RunSource {
        func run(_ repo: String, id: String) async -> Run? { await wait(); return nil }
        func jobs(_ repo: String, runId: String) async -> [Job]? { await wait(); return nil }
        private func wait() async { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
    }

    // OVERSIRE_UISHOTS_RUNNING=1: the newest run of the first three repos shows as running, to check the live clock.
    static func running(_ g: [(String, [Run])]) -> [(String, [Run])] {
        var g = g
        var n = 0
        for i in g.indices where n < 3 {
            guard let r = g[i].1.first else { continue }
            let started = isoFmt.string(from: Date().addingTimeInterval(-[70, 900, 30][n]))
            g[i].1[0] = Run(id: r.id, name: r.name, displayTitle: r.displayTitle, status: "in_progress", conclusion: nil, headBranch: r.headBranch,
                            headSha: r.headSha, event: r.event, url: r.url, updatedAt: started, createdAt: started, startedAt: started,
                            number: r.number, workflowName: r.workflowName, actorLogin: r.actorLogin)
            n += 1
        }
        return g
    }

    // OVERSIRE_UISHOTS_STUCK=1: the repo trebi-ai/trebi-ui (else the first repo by name) gets two runs that a newer run replaced, queued for 15 h.
    static func stuck(_ g: [(String, [Run])]) -> [(String, [Run])] {
        var g = g
        guard let i = g.firstIndex(where: { $0.0 == "trebi-ai/trebi-ui" }) ?? g.indices.min(by: { g[$0].0 < g[$1].0 }) else { return g }
        let repo = g[i].0
        let now = Date()
        func at(_ h: Double) -> String { isoFmt.string(from: now.addingTimeInterval(-h * 3600)) }
        func run(_ id: String, _ n: Int, _ status: String, _ conclusion: String?, created: String, updated: String) -> Run {
            Run(id: id, name: "release", displayTitle: "Release \(n)", status: status, conclusion: conclusion, headBranch: "main", headSha: "4be1d07a2c19",
                event: "push", url: "https://github.com/\(repo)/actions/runs/\(id)", updatedAt: updated, createdAt: created, startedAt: created,
                number: n, workflowName: "release", actorLogin: "flarco", attempt: 1)
        }
        let stuck = [run("46932712312", 136, "completed", "success", created: at(15.2), updated: at(15.1)),
                     run("46932433787", 135, "queued", nil, created: at(15.25), updated: at(15.25)),
                     run("46930263764", 134, "queued", nil, created: at(15.5), updated: at(15.5))]
        g[i].1 = stuck + g[i].1.filter { $0.workflowName != "release" }
        return g
    }

    func refresh(force: Bool, completion: (() -> Void)?) {
        if UIShots.loading {
            _ = busy.begin("Refreshing runs and pull requests: \(REPOS.count) repos")
            completion?()
            return
        }
        let repos = REPOS
        Task {
            let (found, prs) = await GHActionsBar.fetch(repos, prs: true)
            var runs = found.map { ($0.0, $0.1 ?? []) }
            if ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_RUNNING"] == "1" { runs = UIShots.running(runs) }
            if ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_STUCK"] == "1" { runs = UIShots.stuck(runs) }
            DispatchQueue.main.async {
                self.grouped = runs; self.prGrouped = prs
                if let fx = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_FIXTURES"], let d = FileManager.default.contents(atPath: fx + "/prs.json"),
                   let list = try? JSONDecoder().decode([UIShots.FixturePR].self, from: d) {
                    self.prGrouped = Dictionary(grouping: list, by: \.repo).map { r, ps in (r, ps.map { var p = $0.pr; p.mine = $0.mine; return p }) }
                }
                self.firstLoad = false; self.lastUpdate = Date()
                self.workstreams.scan(cards: self.agentIndex.cards, roots: Array(PROJECTS_CFG.orca.roots.values),
                                      known: Set(self.projectStore.tracked.map { $0.identifier.uppercased() })) {
                    self.workstreams.rebuild(store: self.projectStore, agents: self.agentIndex, runs: self.grouped, prs: self.prGrouped)
                    for s in self.workstreams.streams.values.sorted(by: { $0.key < $1.key }) {
                        print("UISHOTS stream \(s.key) item=\(s.item != nil) agent=\(s.agent.map { "\($0.phase)" } ?? "-") checkouts=\(s.checkouts.map(\.branch)) runs=\(s.runs.map { "\($0.run.workflowName ?? "")#\($0.run.number):\($0.reason)" }.prefix(3)) prs=\(s.prs.map(\.pr.number))")
                    }
                    print("UISHOTS unlinked \(self.workstreams.unlinked.count) checkouts \(self.workstreams.checkouts.count)")
                    // Live write-back test for the items named in OVERSIRE_UISHOTS_WRITEBACK, for example "FRITZ-28".
                    if let keys = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_WRITEBACK"]?.split(separator: ",").map(String.init) {
                        let wb = PlaneWriteBack(path: UIShots.tmp + "/wb-live.json", store: self.projectStore, trackers: ENV)
                        wb.onError = { print("UISHOTS writeback error \($0)") }
                        wb.sync(keys.compactMap { self.workstreams.streams[$0] })
                    }
                    self.bus.post(DataChange(.all))
                }
                self.bus.post(DataChange(.all))
                completion?()
            }
        }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        loadConfig(save: false)
        if let fx = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_FIXTURES"], FileManager.default.fileExists(atPath: fx + "/ci.json") {
            AI_CFG.digest = true
        }
        REPOS = repoCatalog.resolve(picked: PICKED_REPOS, orgs: PICKED_ORGS)
        assignRepoColors(REPOS)
        projectStore.track(projectCatalog.resolve(PROJECTS_CFG), live: [])
        if let key = UIShots.aiKey {
            AI_CFG.format = .anthropic
            AI_CFG.baseURL = "https://api.anthropic.com"
            AI_CFG.model = "claude-haiku-5-5"
            AI_CFG.enabled = true
            AI_CFG.verified = AI_CFG.fingerprint(key: key)
        }
        // cli-half: the detection runs, and 3 CLIs have no result yet.
        if let e = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_ENGINE"], e.hasPrefix("cli") { Self.seedLocalCLI(half: e == "cli-half") }
        if UIShots.sampleLogs { seedLogs() }
        if UIShots.overrides {
            PROJECTS_CFG.settings["TREBI", default: ProjectLocalSettings()].muted = true
            var n = PROJECTS_CFG.notifications
            n.comment.any = true
            n.agentDone = false
            PROJECTS_CFG.settings["SLING", default: ProjectLocalSettings()].notifications = n
        }
        if let s = UIShots.bigtimer { seedBigTimer(s) }
        useSampleMachines()
        agentIndex.poll()
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        refresh(force: true) { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.shoot() } }
    }

    private func seedBigTimer(_ state: String) {
        let a = AccountID(provider: .bigtimer, id: "bt.example.com")
        ACCOUNTS.removeAll { $0.account.provider == .bigtimer }
        ACCOUNTS.append(AccountConfig(account: a, values: ["server": "https://bt.example.com"]))
        ENV.load(ACCOUNTS)
        ACCOUNT_DESK.seed(a, .success("Ada Lovelace"))
        let s: LiveFeedState
        switch state {
        case "connecting": s = .connecting
        case "retrying": s = .retrying(.transport("The connection dropped."))
        case "refused": s = .stopped(.unauthorized)
        case "nostream": s = .stopped(.notFound)
        default: s = .live
        }
        relay.seedFeed(a, s)
    }

    private func shoot() {
        UIShots.shooting = true
        RunsPage.defaults = UserDefaults(suiteName: "oversire-uishots")!
        seedPlanner()
        seedSessions()
        seedCleanup()
        seedDescription()
        seedWorktrees()
        seedEpics()
        MainActor.assumeIsolated { seedConductRuns() }
        seedInsights()
        // OVERSIRE_UISHOTS_FAVORITES=FRITZ-17,FRITZ-12: these items are favorites.
        if let f = ProcessInfo.processInfo.environment["OVERSIRE_UISHOTS_FAVORITES"] { FAVORITES.seed(f.split(separator: ",").map(String.init)) }
        Self.seedReviews()
        MainActor.assumeIsolated { seedFiles() }
        MainActor.assumeIsolated { seedArtifacts() }
        // The seeded sessions join their items.
        workstreams.rebuild(store: projectStore, agents: agentIndex, runs: grouped, prs: prGrouped)
        // The heuristics only: a shot never calls the AI.
        statusJob.ai = { nil }
        statusJob.tick(workstreams: workstreams, store: projectStore)
        let w = AppWindow(data: self)
        window = w
        w.window?.setFrameAutosaveName("")
        let env = ProcessInfo.processInfo.environment
        let width = env["OVERSIRE_UISHOTS_WIDTH"].flatMap(Double.init) ?? 1280
        let height = env["OVERSIRE_UISHOTS_HEIGHT"].flatMap(Double.init) ?? 860
        w.window?.setFrame(NSRect(x: 40, y: 40, width: width, height: height), display: true)
        if let side = env["OVERSIRE_UISHOTS_SIDEBAR"].flatMap(Double.init) { w.setSidebarWidth(side) }
        w.window?.orderFrontRegardless()
        let routes = paths.isEmpty ? Route.samples.map(\.path) + ["palette:item"] : paths
        var steps: [() -> Void] = []
        for theme in [Theme.dark, .light] {
            steps.append { NSApp.appearance = theme.appearance }
            for p in routes {
                if p.hasPrefix("wait:") {
                    let n = Int(p.dropFirst(5)) ?? 1
                    steps += Array(repeating: {}, count: n * 2)
                    continue
                }
                steps.append { self.shootStep(p, theme: theme, in: w) }
                // The chat views and the Markdown web views need time.
                if p.hasPrefix("assistant:") { steps += Array(repeating: {}, count: 4) }
                if p == "runbooks:assistant" { steps += Array(repeating: {}, count: 8) }
                if UIShots.description == "spec", p.hasPrefix("item/") { steps += Array(repeating: {}, count: 6) }
                if p.hasPrefix("artifact-viewer") { steps += Array(repeating: {}, count: 4) }
                if UIShots.stream != nil, p.hasPrefix("chat:") || p.hasPrefix("stream:") { steps += Array(repeating: {}, count: 6) }
                steps.append { self.capture(w, name: "\(theme.rawValue)-" + p.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "-")) }
                steps.append { self.shootReset(p, in: w) }
            }
        }
        run(steps, 0)
    }

    private func shootStep(_ p: String, theme: Theme, in w: AppWindow) {
        if p.hasPrefix("insights/findings/\(UIShots.progressID)") { seedFixRun() }
        if !p.hasPrefix("press:") { self.glance?.orderOut(nil); self.glance = nil }
        if p.hasPrefix("press:") {
            let spec = p.dropFirst(6).split(separator: "@", maxSplits: 1).map(String.init)
            if let root = (self.glance ?? PlanQueuePane.openSheet ?? w.window)?.contentView, !UIShots.press(spec[0], scope: spec.count > 1 ? spec[1] : nil, in: root) {
                print("UISHOTS no button \(p)")
            }
        } else if p.hasPrefix("sidebar:") {
            if !w.sidebar.reopen(title: String(p.dropFirst(8))) { print("UISHOTS no sidebar entry \(p)") }
        } else if p.hasPrefix("segment:") {
            // segment:<label>: picks the segment with that label in the first segmented control that has it.
            let label = String(p.dropFirst(8))
            if let root = w.window?.contentView, let seg = root.descendant({ s in
                guard let s = s as? NSSegmentedControl else { return false }
                return (0..<s.segmentCount).contains { s.label(forSegment: $0) == label }
            }) as? NSSegmentedControl, let i = (0..<seg.segmentCount).first(where: { seg.label(forSegment: $0) == label }) {
                seg.selectedSegment = i
                _ = seg.sendAction(seg.action, to: seg.target)
            } else { print("UISHOTS no segment \(p)") }
        } else if p.hasPrefix("toggle:") {
            let name = String(p.dropFirst(7))
            if let root = w.window?.contentView, let sw = root.descendant({ ($0 as? NSSwitch)?.accessibilityLabel() == name }) as? NSSwitch {
                sw.performClick(nil)
            } else { print("UISHOTS no switch \(p)") }
        } else if p.hasPrefix("type:") {
            // type:<label>=<text>, or type:<label>=<text>*<n> for the text n times.
            let spec = p.dropFirst(5).split(separator: "=", maxSplits: 1).map(String.init)
            var text = spec.count > 1 ? spec[1] : ""
            if let star = text.lastIndex(of: "*"), let n = Int(text[text.index(after: star)...]) { text = String(repeating: String(text[..<star]), count: n) }
            if let root = w.window?.contentView,
               let f = root.descendant({ ($0 as? NSTextField)?.accessibilityLabel() == spec[0] && ($0 as? NSTextField)?.isEditable == true }) as? NSTextField {
                f.stringValue = text
                f.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: f))
            } else { print("UISHOTS no field \(p)") }
        } else if p.hasPrefix("key:") {
            // key:down, key:up, key:return or key:escape: the key goes to the page, as from its key monitor.
            let codes: [String: UInt16] = ["down": 125, "up": 126, "return": 36, "escape": 53]
            if let code = codes[String(p.dropFirst(4))], let page = w.page as? InsightsPage, page.key(code) {} else { print("UISHOTS no key \(p)") }
        } else if p == "end" {
            w.page?.scroll.toEnd()
        } else if p.hasPrefix("down:"), let root = w.window?.contentView {
            // down:<points>: each tall scroll view (the page, a settings pane) shows its content from that offset.
            let to = Double(p.dropFirst(5)) ?? 600
            func walk(_ v: NSView) {
                if let s = v as? NSScrollView, s.bounds.height > 300, let doc = s.documentView {
                    let y = min(to, max(0, doc.frame.height - s.contentView.bounds.height))
                    s.contentView.scroll(to: NSPoint(x: 0, y: y))
                    s.reflectScrolledClipView(s.contentView)
                }
                v.subviews.forEach(walk)
            }
            walk(root)
        } else if p.hasPrefix("glance:") {
            GlanceVC.tab = GlanceVC.Tab.allCases.first { $0.title.lowercased() == p.dropFirst(7) } ?? .now
            let g = NSWindow(contentRect: NSRect(origin: NSPoint(x: 1360, y: 200), size: GlanceVC.size), styleMask: [.borderless], backing: .buffered, defer: false)
            g.contentViewController = GlanceVC(data: self) { print("UISHOTS glance open \($0.path)"); w.router.go($0) }
            g.orderFrontRegardless()
            self.glance = g
        } else if p.hasPrefix("explain:"), let root = w.window?.contentView {
            // explain:loading, explain:result or explain:error, at the first run row, else at the window center.
            let row = root.descendant { ($0 as? Row)?.menuItems != nil && ($0.accessibilityLabel() ?? "").contains("#") } ?? root
            ExplainPopover.sample(at: row, phase: UIShots.explainPhase(String(p.dropFirst(8))))
        } else if p.hasPrefix("hover:"), let root = w.window?.contentView {
            // hover:<text>: the summary of the first status pill whose label has the text.
            let text = String(p.dropFirst(6))
            if let pill = root.descendant({ ($0 as? StatusPill).map { text.isEmpty || $0.status.label.contains(text) } ?? false }) as? StatusPill {
                pill.hover?.show()
            } else { print("UISHOTS no status pill \(p)") }
        } else if p.hasPrefix("reveal:"), let root = w.window?.contentView {
            // reveal:<text>: the hover buttons of each row whose label has the text.
            let text = String(p.dropFirst(7))
            var rows: [Row] = []
            func walk(_ v: NSView) {
                if let r = v as? Row, r.accessibilityLabel()?.contains(text) == true { rows.append(r) }
                v.subviews.forEach(walk)
            }
            walk(root)
            if rows.isEmpty { print("UISHOTS no row \(p)") }
            rows.forEach { $0.reveal() }
        } else if p.hasPrefix("scroll:"), let root = w.window?.contentView {
            // scroll:<text>: the first row whose label has the text goes to the top.
            let text = String(p.dropFirst(7))
            if let row = root.descendant({ ($0 as? Row)?.accessibilityLabel()?.contains(text) == true }),
               let clip = row.enclosingScrollView?.contentView {
                clip.scroll(to: NSPoint(x: 0, y: clip.convert(row.bounds, from: row).minY - 60))
                row.enclosingScrollView?.reflectScrolledClipView(clip)
            } else { print("UISHOTS no row \(p)") }
        } else if p.hasPrefix("snap:") {
            self.snapPanel?.close()
            self.snapPanel = UIShots.snapSample(String(p.dropFirst(5)), shooting: w)
        } else if p.hasPrefix("basket:") {
            self.basketPanel?.orderOut(nil)
            self.basketPanel = UIShots.basketSample(String(p.dropFirst(7)), shooting: w)
            if p == "basket:send", let panel = self.basketPanel { self.shootMenu(of: panel, name: "\(theme.rawValue)-basket-send-menu") }
        } else if p.hasPrefix("session:") {
            self.sessionWindow?.orderOut(nil)
            self.sessionWindow = UIShots.sessionSample(String(p.dropFirst(8)), shooting: w)
            if p == "session:agentmenu", let root = self.sessionWindow?.contentView,
               let chip = root.descendant({ $0.accessibilityLabel()?.hasPrefix("Agent ") == true }) {
                let menu = NSMenu()
                AgentMenu.build(into: menu, picked: "claude-max", standard: "claude") { _ in }
                self.shootMenu(menu, under: chip, name: "\(theme.rawValue)-agentmenu")
            }
        } else if p.hasPrefix("startmenu:"), let found = self.projectStore.item(key: String(p.dropFirst(10))),
                  let more = w.window?.contentView.flatMap({ $0.descendant { $0.accessibilityLabel() == "Start in Orca with" } }) {
            // startmenu:<KEY>: the agent list of the item page split button.
            self.shootMenu(SessionStartMenu(self).agents(found.item, snap: found.snap, at: more), under: more, name: "\(theme.rawValue)-startmenu")
        } else if p.hasPrefix("start:") {
            // start:plan, ship or one: the Start dialog of an item in Backlog on its item page (OVERSIRE-1083).
            self.startDialogState(String(p.dropFirst(6)), in: w)
        } else if UIShots.runStartScenes.contains(p) {
            // conduct-start, conduct-start-dry-run, conduct-start-parent, epic-overview-run: the start dialog of a conductor run (OVERSIRE-1160).
            self.runStartScene(p, in: w)
        } else if p.hasPrefix("resize:") {
            // resize:<w>x<h>: a window resize between two shots.
            let v = p.dropFirst(7).split(separator: "x").compactMap { Double($0) }
            if v.count == 2, let f = w.window?.frame { w.window?.setFrame(NSRect(x: f.minX, y: f.minY, width: v[0], height: v[1]), display: true) }
        } else if p == "reload" {
            // reload: a config change, as after a save.
            self.bus.post(.config())
        } else if p == "pill" {
            // pill: an update waits while the person scrolls.
            w.gate.begin(.scroll)
            w.gate.submit {}
        } else if p.hasPrefix("live:") {
            // live:on, connecting, error or off: the connection line of the sidebar. "on" shows a burst just now.
            let state: LiveSync.State
            switch p.dropFirst(5) {
            case "on": state = .live
            case "connecting": state = .connecting
            case "error": state = .error("The hub did not answer.")
            default: state = .off
            }
            w.sidebar.live.set(LiveLineModel(state: state, lastBurst: state == .live ? Date() : nil, pollEvery: POLL_NORMAL,
                                             liveFeeds: UIShots.bigtimer == nil ? 0 : self.relay.liveFeedCount))
        } else if p == "popover" || p == "popover:offline" || p == "popover:autopilot" || p == "popover:all-paused" {
            // popover:offline: the footer of a Mac with no network path (OVERSIRE-431).
            // popover:autopilot and popover:all-paused: the footer with the autopilot line, from a pilot seeded in memory (OVERSIRE-1101).
            if p == "popover:offline" { NetworkPath.shared.update(satisfied: false) } else if NetworkPath.shared.offlineSince != nil {
                NetworkPath.shared.update(satisfied: true)
            }
            let line = p == "popover:autopilot" || p == "popover:all-paused" ? self.popoverAutopilotLine(allPaused: p == "popover:all-paused") : nil
            self.glance = self.popoverSample(autopilot: line)
        } else if p == "newitem" {
            // newitem: the New item sheet with the Worktree row (OVERSIRE-586).
            self.glance = self.newItemSample()
        } else if p == "groom:sheet", let win = w.window, let snap = self.projectStore.snapshot("TREBI") {
            let labels = Set(snap.items.flatMap(\.labels)).sorted()
            GroomSheet(agent: self.groomAgent, projectKey: snap.summary.ref.storeKey, identifier: snap.summary.identifier, labels: labels).present(over: win)
        } else if p == "menuicon" {
            self.glance = UIShots.menuIconSample()
        } else if p == "kit" {
            self.glance = UIShots.kitSample()
        } else if p.hasPrefix("chat:") {
            self.glance = UIShots.chatSample(String(p.dropFirst(5)))
        } else if p.hasPrefix("stream:") {
            self.glance = UIShots.streamSample(String(p.dropFirst(7)))
        } else if p.hasPrefix("questions:") {
            self.glance = UIShots.questionsSample(String(p.dropFirst(10)))
        } else if p.hasPrefix("palette:") {
            CommandPalette.show(over: w, query: String(p.dropFirst("palette:".count)))
        } else if p.hasPrefix("assistant:") {
            self.assistantState(String(p.dropFirst(10)), in: w)
        } else if p.hasPrefix("runbooks:") {
            self.runbooksState(String(p.dropFirst(9)), in: w)
        } else if p.hasPrefix("runbook:") {
            // runbook:working, history, rounds, gate, paused or needs: a run of Full on OVERSIRE-349 in that state.
            // runbook:needs: Home with three run cards. runbook:lane: Plan › Queue of OVERSIRE with a run in a slot (uishots_queue_index.swift).
            let scene = String(p.dropFirst(8))
            if scene == "lane" { self.queueLaneScene(in: w) }
            else if let k = self.runbookSample(scene) { w.router.go(scene == "needs" ? .home : .item(k, .runbook)) }
            else { print("UISHOTS no runbook sample \(p)") }
        } else if p.hasPrefix("journey:") {
            // journey:full, folded, noai (Status recap) or timeline, real, tip-mark, tip-bar, tip-cut: uishots_journey.swift.
            self.journeyState(String(p.dropFirst(8)), in: w)
        } else if p.hasPrefix("review:") {
            // review:list, changes, max, max-nofiles, split, wrap, plan, submit, approve, merge, conflict, stale, stale-list or empty: the samples of uishots_review.swift.
            self.reviewState(String(p.dropFirst(7)), in: w)
        } else if p.hasPrefix("run:") || p.hasPrefix("planner:") || UIShots.refreshScenes.contains(p) {
            // run:log-failed, planner:failed, planner:stale, intake:description-failed, work:plane-down or runs:gh-error:
            // a part that did not load (OVERSIRE-462, uishots_refresh.swift).
            self.refreshState(p, in: w)
        } else if p.hasPrefix("close-guard:") {
            // close-guard:<KEY>: the item page with the dialog of a close with 3 open sub-items (OVERSIRE-396).
            let k = String(p.dropFirst(12)).uppercased()
            w.router.go(.item(k, .overview))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                AlertConfirm.show(CloseGuard.spec(key: k, state: "Done", open: 3), in: w.window)
            }
        } else if p.hasPrefix("startup:") {
            self.startupState(String(p.dropFirst(8)), in: w)
        } else if p.hasPrefix("trail:") {
            self.trailState(String(p.dropFirst(6)), in: w)
        } else if p == "epicpicker" {
            // epicpicker: the picker of the epic chip on the open item page.
            if let page = w.page as? ItemPage { page.showEpicPicker() } else { print("UISHOTS no item page \(p)") }
        } else if p == "work-epics" {
            self.workEpicsState(in: w)
        } else if p == "work-queues" {
            // work-queues: Work › Queues, a run in a slot of OVERSIRE and a second project with entries (uishots_queue_index.swift).
            self.queueIndexScene(in: w)
        } else if p == "epic-overview-open" || p == "epic-overview-closed" {
            self.epicOverviewState(p, in: w)
        } else if p == "epic-timeline-items" {
            self.epicTimelineState(in: w)
        } else if p.hasPrefix("epic-changes") {
            self.epicChangesState(p, in: w)
        } else if p == "epic-steps" || p == "epic-steps-question" {
            self.epicStepsState(p, in: w)
        } else if p == "newepic", let snap = self.projectStore.snapshot("OVERSIRE") {
            NewEpicSheet.present(over: w.window, snap: snap, data: self)
        } else if p == "project-list-epics" || p == "project-list-epics-collapsed" || p == "plan-summary-hover" {
            self.epicListState(p, in: w)
        } else if p.hasPrefix("project-plan") {
            // project-plan-queue and project-plan-queue-settings: the Queue of the Plan tab (uishots_plan_queue.swift).
            // A scene with "autopilot" in its name seeds the pilot first (OVERSIRE-1101, uishots_plan.swift).
            if p.contains("-autopilot") { self.autopilotScene(p) }
            self.planState(p, in: w)
            if p.hasPrefix("project-plan-queue") { self.planQueueScene(p, in: w) }
            if p.contains("-autopilot") { self.autopilotQueueScene(p, theme: theme, in: w) }
        } else if p == "work-pause-all" || p == "work-all-paused" {
            // work-pause-all and work-all-paused: the header of Work › Items with "Pause all ▾", or the global pause.
            self.workAutopilotScene(p, in: w)
        } else if p == "project-settings-autopilot" {
            // project-settings-autopilot: Settings › Projects › OVERSIRE, the card "Autopilot".
            self.projectSettingsAutopilotScene(in: w)
        } else if p == "autopilot-confirm" {
            // autopilot-confirm: the sheet that asks you to turn autopilot on for an agent, over Plan › Queue.
            self.planQueueScene("project-plan-queue", in: w)
            self.planState("project-plan-queue", in: w)
            self.autopilotConfirmScene(in: w)
        } else if p.hasPrefix("projectreview:") {
            // projectreview:pr or local: Project settings › Review, with the setting seeded in memory.
            // projectreview:client and client-offline: a client of mbp. The home answers, or does not.
            if p.hasPrefix("projectreview:client") { self.projectReviewClient(offline: p.hasSuffix("offline"), in: w); return }
            var l = PROJECTS_CFG.local("OVERSIRE")
            l.review.mode = p.hasSuffix("local") ? .local : .pr
            l.review.bases = ["oversire": "main", "cli": "dev"]
            PROJECTS_CFG.setLocal("OVERSIRE", l)
            w.router.go(.projectSettings("OVERSIRE", .review))
        } else if p.hasPrefix("clicks:") {
            self.clicksScene(String(p.dropFirst(7)), in: w)
        } else if p.hasPrefix("link:") {
            self.linkScene(String(p.dropFirst(5)), theme: theme.rawValue, in: w)
        } else if UIShots.alertScenes.contains(p) {
            self.glance = self.alertsScene(p, in: w)
        } else if UIShots.usageScenes.contains(p) {
            self.usageScene(p, in: w)
        } else if p.hasPrefix("time:tie-sheet") {
            self.glance = self.timeTieSheet(p, in: w)
        } else if UIShots.timeScenes.contains(p) {
            self.timeScene(p, in: w)
        } else if UIShots.insightsUsageScenes.contains(p) {
            self.insightsUsageScene(p, in: w)
        } else if UIShots.limitScenes.contains(p) {
            self.glance = self.limitsScene(p, in: w)
        } else if UIShots.approvalScenes.contains(p) {
            self.glance = self.approvalsScene(p, in: w)
        } else if UIShots.agentScenes.contains(p) {
            self.agentsScene(p, in: w)
        } else if UIShots.settingsClientScenes.contains(p) {
            self.settingsClientScene(p, in: w)
        } else if UIShots.vendorScenes.contains(p) {
            self.vendorsScene(p, in: w)
        } else if UIShots.clientScenes.contains(p) {
            self.clientScene(p, in: w)
        } else if MachinesSnapshot.scenes.contains(p) {
            UIShots.machines(p, in: w)
        } else if p.hasPrefix("artifact-viewer") {
            self.artifactViewerScene(saved: p.hasSuffix("-saved"))
        } else if p == "settings/runbooks" {
            // The sample route shows the default runbooks, whatever the scene before changed.
            self.runbooksState("list", in: w)
        } else if UIShots.runScenes.contains(p) {
            // conduct-run-parked: the run page of the board "Run page, workers parked". run/conduct/<UIShots.runID>, a route sample:
            // "Run page, pace holds". Each scene sets the pace of its board (uishots_runs.swift).
            MainActor.assumeIsolated { self.conductRunScene(parked: p == "conduct-run-parked", in: w) }
        } else if let r = Route(path: p) {
            w.router.go(r)
        } else {
            print("UISHOTS bad path \(p)")
        }
    }

    private func shootReset(_ p: String, in w: AppWindow) {
        w.gate.end(.scroll)
        w.gate.flushNow()
        CommandPalette.dismiss()
        ExplainPopover.dismiss()
        EpicPicker.dismiss()
        HoverSummary.dismiss()
        snapPanel?.close()
        snapPanel = nil
        MachineSheets.open?.dismiss()
        GroomSheet.open?.close()
        RunStartDialog.open?.close()
        if UIShots.runStartScenes.contains(p) { self.endRunStartScene() }
        if p.hasPrefix("start:") {
            self.restoreStrongAgent()
            if let c = Self.beforeStart { PROJECTS_CFG = c; Self.beforeStart = nil }
        }
        if p.hasPrefix("close-guard:") || p == "machines-mode-confirm" || p == "autopilot-confirm", let s = w.window?.attachedSheet { w.window?.endSheet(s) }
        // The scenes of autopilot seed the pilot in memory (OVERSIRE-1101), and so does limits-pace for the footer of the popover. The next scene starts with no switch on.
        if UIShots.autopilotScenes.contains(p) || p.contains("-autopilot") || p.hasPrefix("limits-pace") { self.endAutopilotScene() }
        if p.hasPrefix("insights/findings/\(UIShots.progressID)") { RUNBOOKS.set([]) }
        if p == "press:Ignore…", let page = w.page { page.presentedViewControllers?.forEach { page.dismiss($0) } }
        if p.hasPrefix("artifact-viewer") { self.glance?.close(); self.glance = nil }
        if p.hasPrefix("machines-") {
            MODE = .full
            ClientMode.supported = false
            KEPT_ACCOUNTS = []
            if !UIShots.clientScenes.contains(p) { clientLink = UIShots.clientSeed }
        }
        if UIShots.clientScenes.contains(p) {
            clientLink = UIShots.clientSeed
            if clientLink == nil {
                actions.forward = nil
                actions.linkState = { nil }
            }
            MachinesController.shared.link = { nil }
        }
        if UIShots.settingsClientScenes.contains(p) || p == "vendors:client" {
            MODE = .full
            KEPT_ACCOUNTS = []
            ClientSettings.shared.reset()
            clientLink = UIShots.clientSeed
        }
        if p.hasPrefix("startup:") { UIShots.endStartup() }
        if UIShots.limitScenes.contains(p) { endLimits() }
        if UIShots.runScenes.contains(p) { endLimits() }
        if UIShots.usageScenes.contains(p) { endUsage() }
        if UIShots.timeScenes.contains(p) { endTime() }
        if UIShots.insightsUsageScenes.contains(p) { endInsightsUsage() }
        if UIShots.approvalScenes.contains(p) { endApprovals() }
        if UIShots.agentScenes.contains(p) {
            if let s = w.window?.attachedSheet { w.window?.endSheet(s) }
            endAgentsScenes()
        }
        if p.hasPrefix("clicks:") || p.hasPrefix("projectreview:client") { endClicks() }
        basketPanel?.orderOut(nil)
        basketPanel = nil
        sessionWindow?.orderOut(nil)
        sessionWindow = nil
    }

    private func run(_ steps: [() -> Void], _ i: Int) {
        guard i < steps.count else { print("UISHOTS DONE \(dir)"); exit(0) }
        steps[i]()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.run(steps, i + 1) }
    }

    // Presses the first button whose title starts with `title`, inside the first view whose
    // accessibility label contains `scope`. The title "row" presses the row itself.
    static func press(_ title: String, scope: String?, in root: NSView) -> Bool {
        var base = root
        if title == "row", let scope {
            guard let r = root.descendant({ ($0 as? Row)?.onClick != nil && ($0.accessibilityLabel() ?? "").contains(scope) }) as? Row else { return false }
            r.onClick?()
            return true
        }
        if let scope {
            guard let s = root.descendant({ ($0.accessibilityLabel() ?? "").contains(scope) }) else { return false }
            base = s
        }
        if let c = base.descendant({ ($0 as? Chiplet)?.onClick != nil && $0.accessibilityLabel()?.hasPrefix(title) == true }) as? Chiplet {
            c.onClick?()
            return true
        }
        guard let b = base.descendant({ ($0 as? NSButton)?.title.hasPrefix(title) == true }) as? NSButton else { return false }
        if let a = b as? ActionButton, let run = a.onClick { run() } else { b.performClick(nil) }
        return true
    }

    private func capture(_ w: AppWindow, name: String) {
        guard let num = w.window?.windowNumber else { return }
        let out = (dir as NSString).appendingPathComponent(name + ".png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        let panel: Int? = snapPanel?.windowNumber ?? basketPanel?.windowNumber ?? sessionWindow?.windowNumber ?? glance?.windowNumber
        let popup: Int? = PlanQueuePane.windowNumber ?? GroomSheet.windowNumber ?? MachineSheets.windowNumber ?? CommandPalette.windowNumber
        let tip: Int? = HoverSummary.windowNumber ?? ExplainPopover.windowNumber ?? EpicPicker.windowNumber ?? QueueSettingsPopover.windowNumber
        p.arguments = ["-x", "-o", "-l", "\(panel ?? popup ?? tip ?? num)", out]
        try? p.run()
        p.waitUntilExit()
        print("UISHOTS \(out) sidebar=\(Int(w.sidebar.view.frame.width)) page=\(Int(w.page?.view.frame.width ?? 0))")
    }
}

// MARK: Snap editor samples

extension UIShots {
    /// snap:<frame>: the shot editor on a shot of the app window. Frames: new, marks, crop, mismatch, confirm, edit.
    static func snapSample(_ frame: String, shooting w: AppWindow) -> ShotEditorPanel? {
        guard let view = w.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let img = rep.cgImage else { return nil }
        let projects = [SnapProjectChoice(key: "OVERSIRE", title: "OverSire"), SnapProjectChoice(key: "SLING", title: "Sling Platform"),
                        SnapProjectChoice(key: "TREBI", title: "Trebi"), SnapProjectChoice(key: "FRITZ", title: "Fritz")]
        let shot = SnapShot(project: frame == "new" ? "" : "SLING", kind: .window, app: "OverSire", windowTitle: "Runs",
                            pixelSize: CGSize(width: img.width, height: img.height), scale: Double(rep.size.width > 0 ? CGFloat(img.width) / rep.size.width : 2))
        let existing = frame == "edit"
        let basket: String? = frame == "new" ? nil : frame == "mismatch" ? "OVERSIRE" : "SLING"
        var m = SnapEditorModel(shot: shot, existing: existing, basketProject: basket, basketCount: frame == "new" ? 0 : 2, lastProject: nil)
        if frame != "new" {
            let W = Double(img.width), H = Double(img.height)
            m.addMark(SnapRect(x: W * 0.04, y: H * 0.12, w: W * 0.2, h: H * 0.3))
            m.shot.marks[0].note = "This list shows 3 runs. The repo has 4."
            m.addMark(SnapRect(x: W * 0.62, y: H * 0.05, w: W * 0.03, h: H * 0.04))
            m.shot.marks[1].note = "Icon is cut off at 125% zoom."
            m.shot.note = "The runs page is out of date after a re-run."
            m.selected = 1
        }
        if frame == "crop" { m.startCrop(); m.crop = SnapRect(x: 0, y: 0, w: Double(img.width) * 0.7, h: Double(img.height) * 0.6) }
        if frame == "mismatch" { m.pick("SLING") }
        if frame == "confirm" { m.confirming = true }
        let p = ShotEditorPanel(model: m, image: img, projects: projects, near: nil, actions: .init())
        p.setFrame(NSRect(x: 60, y: 60, width: 1000, height: 600), display: true)
        p.present()
        return p
    }
}

// MARK: New session samples

extension UIShots {
    /// Three claude agents, codex at Medium and one terminal-only agent. The model lists come with no daemon call.
    static func seedAgents() {
        var r = PROJECTS_CFG.runtime
        r.setProfile("claude", AgentProfile(cli: "claude", model: "claude-opus-5-5", effort: "high"))
        r.duplicate("claude", as: "claude-max")
        r.setProfile("claude-max", AgentProfile(cli: "claude", model: "claude-opus-5-5", effort: "max"))
        r.add("claude-fast", cli: "claude")
        r.setProfile("claude-fast", AgentProfile(cli: "claude", model: "claude-sonnet-5-5", effort: "low"))
        r.setProfile("codex", AgentProfile(cli: "codex", model: "gpt-5.5", effort: "medium"))
        r.add("gemini-work", cli: nil)
        PROJECTS_CFG.runtime = r
        var lists: [String: AgentModelBook.Entry] = [:]
        for cli in RuntimeConfig.baseCLIs { lists[cli] = .init(models: [], warning: nil) }
        lists["claude"] = .init(models: [AgentModel(id: "claude-opus-5-5", name: "Opus 5.5", isDefault: true),
                                         AgentModel(id: "claude-sonnet-5-5", name: "Sonnet 5.5"),
                                         AgentModel(id: "claude-haiku-5-5", name: "Haiku 5.5")], warning: nil)
        lists["codex"] = .init(models: [AgentModel(id: "gpt-5.5", name: "gpt-5.5"), AgentModel(id: "gpt-5.5-mini", name: "gpt-5.5-mini")],
                               warning: "mbp cannot list the models: the daemon is older than 0.9. The list is from this Mac.")
        AgentModelBook.shared.seed(lists)
    }

    /// session:<frame>: the New panel. Frames: empty, list, files, direct, listening, noworkspace, failed, toast, intake, intakeoff, item, itemtoast,
    /// agent, agentmenu, agentwarn, agentterm (the agent chip).
    static func sessionSample(_ frame: String, shooting w: AppWindow) -> NSWindow? {
        let c = NewSessionController(projects: { [] }, filing: .catalog(w.data.actions, store: w.data.projectStore))
        let choices = [NewSessionModel.Choice(key: "OVERSIRE", name: "OverSire", store: "plane:ocral/OVERSIRE", root: NSHomeDirectory() + "/Projects/oversire"),
                       NewSessionModel.Choice(key: "SLING", name: "Sling Platform", store: "plane:ocral/SLING", root: NSHomeDirectory() + "/Projects/sling"),
                       NewSessionModel.Choice(key: "TREBI", name: "Trebi", store: "plane:ocral/TREBI", root: nil,
                                              states: [StatusOption(id: "b", name: "Backlog", color: "#999", group: "backlog"),
                                                       StatusOption(id: "t", name: "Todo", color: "#999", group: "unstarted"),
                                                       StatusOption(id: "p", name: "In Progress", color: "#999", group: "started")]),
                       NewSessionModel.Choice(key: "FRITZ", name: "Fritz", store: "plane:ocral/FRITZ", root: NSHomeDirectory() + "/notes")]
        var cfg = SessionConfig()
        cfg.lastProject = ["noworkspace", "intake", "intakeoff", "item"].contains(frame) ? "plane:ocral/TREBI" : "plane:ocral/OVERSIRE"
        cfg.mode = frame.hasPrefix("intake") ? .intake : frame == "item" ? .item : .session
        cfg.intake = frame != "direct"
        var m = NewSessionModel(choices: choices, cfg: cfg, agent: "claude")
        if ["agent", "agentmenu", "agentwarn", "agentterm"].contains(frame) {
            seedAgents()
            m.text = "The runs page is out of date after a re-run."
            m.pickAgent(frame == "agentwarn" ? "codex" : frame == "agentterm" ? "gemini-work" : "claude-max")
        }
        if frame == "toast" {
            let s = SessionRef(workspace: WorkspaceRef(account: AccountID(provider: .daemon, id: "mba"), id: "path:/x"), id: "t1")
            let item = ItemRef(project: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE"), id: "i1", key: "OVERSIRE-153", url: URL(string: "https://app.plane.so")!)
            c.showToast(SessionStarter.Result(session: s, item: item, paths: [], missing: [], terminal: "claude-the-runs-page"),
                        agent: "claude", root: choices[0].root ?? "", files: 2)
            return c.toast
        }
        if frame == "itemtoast" {
            let item = ItemRef(project: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "TREBI"), id: "i1", key: "TREBI-42", url: URL(string: "https://app.plane.so/ocral/browse/TREBI-42")!)
            c.showToast(SessionStarter.Made(item: item, missing: []), mode: .item, files: 1)
            return c.toast
        }
        if frame == "list" { m.type("s") }
        if frame == "intakeoff" { m.intakeOff = ["plane:ocral/TREBI"] }
        if frame.hasPrefix("intake") { m.text = "Steps:\n1. Sign in with Google.\n2. The redirect lands on /callback and the page is blank." }
        if frame == "item" { m.titleText = "Add a retry to the OAuth callback"; m.text = "The token exchange fails on a slow network."; m.priority = "medium" }
        if ["files", "direct", "failed", "intake", "item"].contains(frame) {
            if m.text.isEmpty { m.text = "The runs page is out of date after a re-run.\nFix the refresh and add a test." }
            if let view = w.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                let png = rep.representation(using: .png, properties: [:]) ?? Data()
                m.add([.init(name: "pasted-1.png", data: png, isImage: true), .init(name: "runs.png", data: png + Data([0]), isImage: true),
                       .init(name: "sync.log", data: Data(repeating: 65, count: 48_000))])
            }
        }
        if frame == "listening" { m.text = "Why is the sync slow"; m.phase = .listening }
        if frame == "wide" { m.text = "When I scroll down tables I want to see the top and the columns." }
        if frame == "failed" { m.intake = false; m.phase = .failed(SessionStartError.hostFiles("runs.png did not arrive whole on the sessions machine.").localizedDescription) }
        let p = c.present(m, near: nil)
        p.promptView.string = m.text
        p.titleField.stringValue = m.titleText
        p.setPhase(m.phase, hostFiles: frame == "failed")
        if frame == "wide" { p.resize(from: p.frameSaved, dx: 180, dy: 90) }
        return p
    }
}

// MARK: Basket panel samples

extension UIShots {
    /// basket:<frame>: the basket panel with 3 shots of the app window. Frames: collapsed, open, remove, send, discard, two.
    static func basketSample(_ frame: String, shooting w: AppWindow) -> BasketPanel? {
        guard let view = w.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let img = rep.cgImage else { return nil }
        let dir = URL(fileURLWithPath: UIShots.tmp + "/captures-\(UUID().uuidString)")
        let store = SnapStore(dir: dir)
        let W = Double(img.width), H = Double(img.height)
        let notes = [("The runs page is out of date after a re-run.", SnapRect(x: 0, y: 0, w: W * 0.5, h: H * 0.5), 2),
                     ("", SnapRect(x: W * 0.3, y: H * 0.2, w: W * 0.4, h: H * 0.3), 0),
                     ("The queue count does not match the list.", SnapRect(x: W * 0.5, y: 0, w: W * 0.5, h: H * 0.6), 1)]
        var ids: [UUID] = []
        for (i, (note, crop, marks)) in notes.enumerated() {
            let m = (0..<marks).map { k in SnapMark(rect: SnapRect(x: crop.x + crop.w * (0.1 + 0.4 * Double(k)), y: crop.y + crop.h * 0.2,
                                                                 w: crop.w * 0.3, h: crop.h * 0.3), note: "") }
            let s = SnapShot(project: "SLING", kind: i == 1 ? .area : .window, app: "OverSire", windowTitle: "Runs",
                             pixelSize: CGSize(width: img.width, height: img.height), scale: 2, crop: crop, note: note, marks: m)
            try? store.add(s, png: rep.representation(using: .png, properties: [:]) ?? Data())
            ids.append(s.id)
        }
        if frame == "two" {
            try? store.add(SnapShot(project: "TREBI", kind: .window, app: "OverSire", windowTitle: "Home",
                                    pixelSize: CGSize(width: img.width, height: img.height), scale: 2), png: rep.representation(using: .png, properties: [:]) ?? Data())
        }
        let projects = [SnapProjectChoice(key: "SLING", title: "Sling Platform"), SnapProjectChoice(key: "TREBI", title: "Trebi")]
        let p = BasketPanel(store: store, projects: { projects }, actions: .init())
        var st = SnapBasketState(baskets: store.openBaskets, project: "SLING")
        st.open = !["collapsed", "send", "sending"].contains(frame)
        if frame == "remove" { st.confirmShot = ids[1] }
        if frame == "discard" { st.confirmAll = true }
        if frame == "sending" { st.sending = st.current?.id }
        if frame == "sent" {
            st = SnapBasketState(baskets: [], project: "SLING")
            st.notice = .init(text: "Created SLING-412 with 3 shots.", link: URL(string: "https://plane.so"))
        }
        if frame == "failed" {
            st.open = false
            st.notice = .init(text: SnapSendError.noAttachments.localizedDescription, bad: true, copy: st.current?.id)
        }
        p.present(st)
        return p
    }

    /// Opens the Send menu, shoots the panel and the menu as one screen area, then closes the menu.
    /// The menu blocks the default run loop mode, so the timer runs in the common modes.
    /// Opens `menu` under `v` and shoots the area around it.
    func shootMenu(_ menu: NSMenu, under v: NSView, name: String) {
        guard let win = v.window else { return }
        let out = (dir as NSString).appendingPathComponent(name + ".png")
        let f = win.convertToScreen(v.convert(v.bounds, to: nil))
        let t = Timer(timeInterval: 0.8, repeats: false) { _ in
            let top = NSScreen.screens[0].frame.maxY
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-R", "\(Int(f.minX) - 300),\(Int(top - f.maxY) - 40),560,340", out]
            try? p.run()
            p.waitUntilExit()
            print("UISHOTS \(out)")
            menu.cancelTracking()
        }
        RunLoop.main.add(t, forMode: .common)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.height + 2), in: v)
    }

    func shootMenu(of panel: BasketPanel, name: String) {
        guard let menu = panel.popSendMenu() else { return }
        let out = (dir as NSString).appendingPathComponent(name + ".png")
        let t = Timer(timeInterval: 0.8, repeats: false) { _ in
            let f = panel.frame
            let top = NSScreen.screens[0].frame.maxY
            let r = "\(Int(f.minX) - 10),\(Int(top - f.maxY) - 260),\(Int(f.width) + 240),\(Int(f.height) + 270)"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-R", r, out]
            try? p.run()
            p.waitUntilExit()
            print("UISHOTS \(out)")
            menu.cancelTracking()
        }
        RunLoop.main.add(t, forMode: .common)
    }
}

// The Local CLI table from fixed detections, with no probe.
extension UIShots {
    // The lines of the Logs design board, in a temp folder.
    private func seedLogs() {
        let dir = UIShots.tmp + "/logs"
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] { try? FileManager.default.removeItem(atPath: dir + "/" + f) }
        try? FileManager.default.removeItem(atPath: UIShots.tmp + "/problems.json")
        let store = LogStore(dir: dir, problems: ProblemTracker(path: UIShots.tmp + "/problems.json"))
        self.logs = store
        let now = Date()
        func line(_ min: Double, _ level: LogLevel, _ area: LogArea, _ job: String, _ subject: String?, _ host: String?, _ msg: String, _ ms: Int?,
                  _ fill: (inout LogEntry) -> Void = { _ in }) {
            var e = LogEntry(at: now.addingTimeInterval(-min * 60), level: level, area: area, job: job, subject: subject, host: host, message: msg, ms: ms)
            fill(&e)
            store.write(e)
        }
        line(31, .ok, .sync, "GitHub poll", nil, "gh", "4 repos · no change", 1300)
        line(19, .ok, .ai, "CI cause", "oversire #812", "local-cli", "Test timeout in LiveSyncTests", 3200) {
            $0.engine = "local-cli"; $0.model = "claude"; $0.output = "cause: LiveSyncTests waited 30 s for a fake event."
        }
        line(12, .ok, .runner, "Work order", "OVERSIRE-149", "mbp", "The runner has it", nil)
        line(11.9, .ok, .sync, "Plane poll", "OVERSIRE", "ocral", "3 items changed", 800)
        line(11.5, .ok, .ai, "Status", "OVERSIRE-148", "local-cli", "Working · idle 10 min", 5900)
        for m in [29.0, 20, 11] {
            line(m, .warn, .sessions, "History read", "TOWERTAIL-61", "mbp", "Used the screen only: python3 not found on mbp.", 1100) {
                $0.exit = 127; $0.outputTail = "bash: python3: command not found\n(no OVERSIRE-DIGEST-END marker)"
            }
        }
        // OVERSIRE-432: three timeouts of one daemon route open a net problem.
        for m in [8.0, 6, 4] {
            line(m, .warn, .net, "HTTP", "GET /v1/workspaces", "127.0.0.1:7690", "GET /v1/workspaces id=7c1e09ab: The request timed out.", 30_000)
        }
        line(3, .ok, .ai, "Summary", "OVERSIRE-150", "local-cli", "Done", 4800) {
            $0.engine = "local-cli"; $0.model = "claude"; $0.reason = "Auto: updated in the last 7 days"; $0.tokensIn = 1020; $0.tokensOut = 188
            $0.output = "gist: Logs page and problem marks for background jobs."
        }
        line(0.9, .error, .ai, "Summary", "OVERSIRE-152", "api-key", "401 Unauthorized: invalid x-api-key", 400) {
            $0.engine = "api-key"; $0.model = "deepseek"; $0.reason = "Description changed"
            $0.output = #"{"error":{"type":"authentication_error","message":"invalid x-api-key"}}"#
        }
        line(0.5, .ok, .ai, "Status", "OVERSIRE-137", "local-cli", "Done", 6200) {
            $0.engine = "local-cli"; $0.model = "claude-haiku-5-5"; $0.reason = "Turn end (Orca: done)"; $0.tokensIn = 2864; $0.tokensOut = 612; $0.stop = "end_turn"
            $0.input = "Item OVERSIRE-137: Status card\nLast turns: 3 · closing messages: 2 · description: yes"
            $0.output = "state: blocked\nheadline: Shipped in v1.3.13; a live test of \"Tell the agent\" still needs you.\nneedsYou: Install v1.3.13"
        }
        LogListView.model = LogListModel()
        LogListView.open = store.entries.first
    }

    // The footer of the popover with the problem line, in a plain window.
    private func newItemSample() -> NSWindow {
        let projects = projectCatalog.resolve(PROJECTS_CFG).filter { projectStore.snapshots[$0.ref.storeKey] != nil }
        var s: NewItemSheet!
        (NSApp.appearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
            s = NewItemSheet(store: projectStore, actions: actions, projects: projects, target: projects.first?.identifier,
                             prefill: "Add quick capture to the menu", w: POP_W, machine: "mbp")
        }
        s.frame = NSRect(x: 0, y: 0, width: POP_W, height: s.cardHeight)
        let g = NSWindow(contentRect: NSRect(x: 1360, y: 200, width: POP_W, height: s.cardHeight), styleMask: [.borderless], backing: .buffered, defer: false)
        g.appearance = NSApp.appearance
        g.contentView = s
        s.onResize = { [weak s, weak g] in
            guard let s, let g else { return }
            g.setContentSize(NSSize(width: POP_W, height: s.cardHeight))
            s.frame.size.height = s.cardHeight
        }
        g.orderFrontRegardless()
        return g
    }

    /// The footer of the popover in a plain window, with the problem line and the autopilot line when there is one.
    private func popoverSample(autopilot: AutopilotPauseAll.Line? = nil) -> NSWindow {
        let f = Footer(POP_W, updated: Date(), problems: openProblems, autopilot: autopilot)
        let g = NSWindow(contentRect: NSRect(x: 1360, y: 200, width: POP_W, height: f.frame.height), styleMask: [.borderless], backing: .buffered, defer: false)
        g.appearance = NSApp.appearance
        g.contentView = f
        g.orderFrontRegardless()
        return g
    }

    // The menu bar icon at 4x: no problem, a problem, a problem on a failed run, stuck runs (the dot, no pulse), Verify waits
    // and an agent account at High (with the dot) or Reached.
    static func menuIconSample() -> NSWindow {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let g = NSWindow(contentRect: NSRect(x: 1360, y: 200, width: 940, height: 150), styleMask: [.borderless], backing: .buffered, defer: false)
        let bg = Box(fill: dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.92, alpha: 1), border: nil, radius: 0)
        let cells: [(String, NSColor, String, Bool, Bool, Bool, AgentLimitLevel?)] = [
            ("No problem", C_SUCCESS, "checkmark", false, false, false, nil), ("Problem open", C_SUCCESS, "checkmark", true, false, false, nil),
            ("Failed run and problem", C_FAILURE, "xmark", true, false, false, nil), ("Stuck runs", C_SUCCESS, "checkmark", false, true, false, nil),
            ("Tests wait", C_SUCCESS, "checkmark", false, false, true, nil), ("Limits high", C_SUCCESS, "checkmark", false, true, false, .high),
            ("Limits reached", C_FAILURE, "xmark", false, false, false, .reached),
        ]
        let views = cells.map { title, color, badge, mark, dot, wait, limit -> NSView in
            let img = NSImageView(image: statusBadgedIcon(loadGHIcon(), color: color, badge: badge, dot: dot, problem: mark, wait: wait, limit: limit))
            img.imageScaling = .scaleProportionallyUpOrDown
            img.widthAnchor.constraint(equalToConstant: 72).isActive = true
            img.heightAnchor.constraint(equalToConstant: 72).isActive = true
            let v = NSStackView(v: [img, NSTextField.text(title, size: 11.5, color: Palette.mut)], spacing: 8)
            v.alignment = .centerX
            return v
        }
        let row = NSStackView(h: views, spacing: 40)
        bg.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([row.centerXAnchor.constraint(equalTo: bg.centerXAnchor), row.centerYAnchor.constraint(equalTo: bg.centerYAnchor)])
        g.contentView = bg
        g.orderFrontRegardless()
        return g
    }

    static func seedLocalCLI(half: Bool = false) {
        AI_CFG.engine = .localCLI
        AI_CFG.cliHarness = "claude"
        AI_CFG.cliModel = "claude-haiku-5-5"
        AI_CFG.cliEffort = "low"
        AI_CFG.enabled = true
        AI_CFG.cliVerified = AI_CFG.cliFingerprint
        let week = Date().addingTimeInterval(3 * 86400)
        let five = Date().addingTimeInterval(2 * 3600)
        let limits = Limits(plan: "max", windows: [LimitWindow(key: .fiveHour, minutes: 300, usedPercent: 18, resetsAt: five),
                                                   LimitWindow(key: .weekly, minutes: 10080, usedPercent: 41, resetsAt: week)])
        let bin = URL(fileURLWithPath: "/opt/homebrew/bin/x")
        let all = [
            Detection(harness: .claude, path: bin, version: "2.3.1 (Claude Code)", supported: true, ready: true, auth: .ok, authDetail: "flarco@…"),
            Detection(harness: .codex, path: bin, version: "codex-cli 0.98.0", supported: true, ready: true, auth: .ok, authDetail: "ChatGPT Plus"),
            Detection(harness: .opencode, path: bin, version: "1.4.2", supported: true, ready: true, auth: .ok, authDetail: "2 providers"),
            Detection(harness: .gemini, path: bin, version: "0.21.0", supported: true, auth: .missing),
            Detection(harness: .cursor, detail: .notInstalled),
            Detection(harness: .copilot, detail: .notInstalled),
        ]
        let pending: [Harness] = half ? [.gemini, .cursor, .copilot] : []
        LocalCLI.shared.seed(all.filter { !pending.contains($0.harness) }, plans: ["claude": limits, "codex": Limits(plan: "plus")],
           models: ["claude": [ModelInfo(id: "claude-haiku-5-5", name: "Haiku 5.5"), ModelInfo(id: "claude-sonnet-5-5", name: "Sonnet 5.5", isDefault: true)]],
           limits: limits, pending: pending)
    }
}


// MARK: Question card samples

extension UIShots {
    /// questions:open, questions:closed or questions:pauses: the question card in each state, in two columns.
    static func questionsSample(_ set: String) -> NSWindow {
        let now = Date()
        let ago = { (m: Double) in now.addingTimeInterval(-m * 60) }
        let account = AccountID(provider: .daemon, id: "mba")
        let project = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE")
        let item = { (k: String) in ItemRef(project: project, id: k, key: k, url: URL(string: "https://app.plane.so/ocral/browse/\(k)/")!) }
        let session = SessionRef(workspace: WorkspaceRef(account: account, id: "w1"), id: "term_1")
        let store = QuestionItem(id: "q1", header: "Store", text: "Where does the board keep the answered questions?",
                                 why: "Two stores exist. The cloud store is paid.", kind: .single,
                                 options: [.init(label: "Local JSON files", detail: "~/.config/oversire/store"), .init(label: "Cloud store")],
                                 allowsOther: true)
        let tests = QuestionItem(id: "q2", header: "Tests", text: "Which tests do you want for the card?", kind: .multi,
                                 options: [.init(label: "Unit"), .init(label: "uishots"), .init(label: "Live")])
        let free = QuestionItem(id: "q1", text: "What name do you want for the new setting?", kind: .free)
        let q = { (id: String, items: [QuestionItem], via: SessionQuestion.Via, at: Double, origin: SessionQuestion.Origin) in
            SessionQuestion(id: QuestionID(rawValue: "daemon:mba:\(id)"), session: session, origin: origin, items: items, via: via, askedAt: ago(at),
                            expiresAt: via == .permission ? now.addingTimeInterval(240) : nil)
        }
        let e = { (q: SessionQuestion, s: QuestionState) in QuestionBoard.Entry(question: q, state: s, firstSeen: q.askedAt) }
        let here = QuestionPlace(runtime: "OverSire daemon", host: "this Mac")
        let remote = QuestionPlace(runtime: "OverSire daemon", host: "remote: studio", local: false)
        let runner = QuestionPlace(runtime: "OverSire runner", host: "mba", local: false)
        let work = SessionQuestion.Origin.work(item("OVERSIRE-186"))
        let answer = QuestionAnswer(question: "daemon:mba:m1", items: [.init(id: "q1", choices: ["Local JSON files"]), .init(id: "q2", choices: ["Unit", "uishots"])])
        var acts = QuestionCard.Actions()
        acts.reveal = {}
        let cards: [[(QuestionBoard.Entry, QuestionPlace, QuestionCard.Actions, ((QuestionCard) -> Void)?)]]
        let bash = QuestionItem(id: "q1", header: "Bash", text: "git push origin oversire-237", why: "Do you want to proceed?", kind: .single,
                                options: ["Yes", "Yes, and don’t ask again for: git push *", "No"].map { .init(label: $0) }, allowsOther: true)
        let plan = QuestionItem(id: "q1", header: "Plan", text: "Append \"world\" to notes.md",
                                why: "Claude has written up a plan and is ready to execute. Would you like to proceed?", kind: .single,
                                options: ["Yes, and use auto mode", "Yes, manually approve edits", "Tell Claude what to change"].map { .init(label: $0) },
                                allowsOther: true)
        let turn = QuestionItem(id: "q1", text: "Do you want me to add a third line?",
                                why: "The file notes.md has two lines: hello and world.\n\nDo you want me to add a third line?", kind: .free)
        let wait = QuestionItem(id: "q1", text: "The session waits for you. OverSire cannot read the prompt.", kind: .free)
        let review = QuestionItem(id: "review", header: "Review", text: "Ready to submit your answers?",
                                  why: "Which store? → JSON\nWhich tests? → Unit, perf", kind: .single,
                                  options: [.init(label: "Submit answers"), .init(label: "Cancel")])
        let pause = { (id: String, item: QuestionItem, at: Double) in
            e(SessionQuestion(id: QuestionID(rawValue: "daemon:mba:form:\(id)"), session: session, origin: work, items: [item], via: .permission,
                              askedAt: ago(at)), .open)
        }
        if set == "pauses" {
            cards = [
                [(pause("t1", bash, 1), here, acts, nil), (pause("t2", plan, 2), here, acts, nil)],
                [(e(SessionQuestion(id: "daemon:mba:turn:term_1:1", session: session, origin: work, items: [turn], via: .turn, askedAt: ago(3)), .open),
                  here, acts, nil),
                 (e(SessionQuestion(id: "daemon:mba:wait:term_1:1", session: session, origin: work, items: [wait], via: .waiting, askedAt: ago(5)), .open),
                  here, acts, nil),
                 (e(SessionQuestion(id: "daemon:mbp:form:term_1:1", session: session, origin: work, items: [review], via: .form, askedAt: ago(6)), .open),
                  here, acts, nil)],
            ]
        } else if set == "closed" {
            let two = q("m1", [store, tests], .form, 6, work)
            cards = [
                [(e(two, .answeredHere(answer, at: ago(1))), here, acts, nil),
                 (e(two, .answeredElsewhere(answer, at: ago(2))), here, acts, nil),
                 (e(two, .answeredElsewhere(nil, at: ago(2))), remote, acts, nil)],
                [(e(two, .raced(at: ago(1))), here, acts, nil),
                 (e(two, .gone(at: ago(3))), here, acts, nil),
                 (e(q("p1", [.approve(id: "q1", header: "Bash", text: "npm test")], .permission, 1, .work(item("TOWERTAIL-2"))), .open), runner, acts, nil),
                 (e(two, .answeredHere(answer, at: ago(1))), QuestionPlace(runtime: "OverSire runner", host: "mba", local: false, offline: true), acts, nil)],
            ]
        } else {
            var enhance = acts
            enhance.stop = {}
            var failed = e(q("m4", [free], .runnerInput, 3, work), .open)
            failed.error = "the runner is offline"
            cards = [
                [(e(q("m1", [store, tests], .form, 4, work), .open), here, acts, { c in c.pick(0, of: "q1"); c.pick(1, of: "q2") }),
                 (e(q("m2", [free], .form, 2, work), .sending), here, acts, { c in c.write("Ask about questions", in: "q1") }),
                 (failed, runner, acts, nil)],
                [(e(q("f1", [store, tests], .form, 52, work), .open), here, acts, nil),
                 (e(SessionQuestion(id: "daemon:studio:m5", session: session, origin: .intake(item("TREBI-471")), round: 2, items: [tests], via: .form,
                                    askedAt: ago(1)), .open), remote, enhance, nil)],
            ]
        }
        let columns = cards.map { col -> NSView in
            let v = NSStackView(v: [], spacing: 14)
            for (entry, place, actions, prep) in col {
                let c = QuestionCard(entry, place: place, checkedAt: now.addingTimeInterval(-8), now: { now }, actions: actions)
                prep?(c)
                v.addFull(c)
            }
            v.widthAnchor.constraint(equalToConstant: 600).isActive = true
            // The shorter column takes the free height here, not in a card.
            let fill = NSView()
            fill.setContentHuggingPriority(.init(1), for: .vertical)
            v.addArrangedSubview(fill)
            return v
        }
        let w = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1280, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "Question card"
        let page = PageScroll(maxWidth: 1280)
        let root = Box(fill: Palette.bg, border: nil, radius: 0)
        root.addSubview(page)
        NSLayoutConstraint.activate([page.leadingAnchor.constraint(equalTo: root.leadingAnchor), page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                                     page.topAnchor.constraint(equalTo: root.topAnchor), page.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        w.contentView = root
        page.rebuild { col in col.addArrangedSubview(NSStackView(h: columns, spacing: 20, align: .top)) }
        w.orderFrontRegardless()
        return w
    }
}

// MARK: Machines samples

extension MachinesSnapshot {
    static let scenes: Set<String> = ["machines-loading", "machines-empty", "machines-found", "machines-group", "join-waiting", "approve-dialog", "add-machine",
                                         "machines-auto-owner", "machines-auto-other", "machines-auto-home-closed", "machines-auto-paused", "machines-app-only",
                                         "machines-mode-full", "machines-mode-disabled", "machines-mode-confirm", "machines-mode-client",
                                         "machines-auto-client", "machines-auto-client-none", "machines-client-offline", "machines-two-clients",
                                         "machines-verify", "machines-verify-full", "machines-verify-hooks", "machines-stale-copy", "machines-update-failed",
                                         "machines-devices", "machines-arbor"]

    /// The scenes where this Mac is a client of mbp, as mba.
    static let clientScenes: Set<String> = ["machines-mode-client", "machines-auto-client", "machines-auto-client-none", "machines-client-offline"]

    /// The scenes where this Mac is mba in Full mode, a worker of the home mbp. Only the app on mbp runs the automations (OVERSIRE-1023).
    static let workerScenes: Set<String> = ["machines-auto-other", "machines-auto-home-closed"]

    /// mbp is this Mac. mba and devbox are members, or found on the tailnet when this Mac is alone.
    static func sample(_ scene: String, now: Date = Date()) -> MachinesSnapshot {
        var s = MachinesSnapshot()
        s.installed = scene != "machines-empty" && scene != "machines-app-only"
        s.onPath = scene != "machines-found" && scene != "machines-stale-copy"
        if scene == "machines-stale-copy" { s.staleCopy = "/usr/local/bin/oversire" }
        s.latest = scene == "machines-found" ? "0.5.0" : "0.4.0"
        guard scene != "machines-empty" else { return s }
        if scene == "machines-app-only" {
            // mba has no daemon: the cache of the group gives the members (OVERSIRE-431).
            func member(_ m: MachineName, _ ip: String, seen: TimeInterval) -> GroupMember {
                GroupMember(machine: m, host: m.rawValue, addrs: [ip], port: 7690, roles: ["serve"], joinedAt: now.addingTimeInterval(-86400 * 9),
                            lastSeen: now.addingTimeInterval(-seen), version: "0.4.0")
            }
            s.group = Group(id: "g-mbp", name: "My machines", home: "mbp", version: 4,
                            members: [member("mbp", "100.97.81.23", seen: 0), member("devbox", "100.88.20.3", seen: 7300)], devices: [])
            s.health = ["mbp": .live, "devbox": .failed("no answer")]
            return s
        }
        func info(_ m: MachineName, _ ip: String, roles: [String]) -> DaemonInfo {
            DaemonInfo(machine: m, version: "0.4.0", contract: 1, roles: roles, runtimes: ["orca"], harnesses: [],
                       listen: .init(loopback: "127.0.0.1:7690", tailscale: ip + ":7690"))
        }
        func member(_ m: MachineName, _ ip: String, roles: [String], seen: TimeInterval, version: String = "0.4.0") -> GroupMember {
            GroupMember(machine: m, host: m.rawValue, addrs: [ip], port: 7690, roles: roles, joinedAt: now.addingTimeInterval(-86400 * 9),
                        lastSeen: now.addingTimeInterval(-seen), version: version)
        }
        s.info = info("mbp", "100.97.81.23", roles: ["serve", "runner"])
        s.hookSettings = HookSettings(ciRedirect: true)
        s.hooks = [HarnessHooks(name: "claude", hooks: .installed), HarnessHooks(name: "codex", hooks: .untrusted),
                   HarnessHooks(name: "opencode", hooks: .installed),
                   HarnessHooks(name: "omp", hooks: .missing, problem: .removed)]
        func session(_ n: Int, _ state: DaemonSession.State, on m: MachineName) -> DaemonSession {
            DaemonSession(id: "s-\(m)-\(n)", machine: m, runtime: "orca", harness: "claude", cwd: "/src", state: state,
                          stateSince: now, updatedAt: now, sources: ["hook"])
        }
        s.sessions["mbp"] = [session(1, .working, on: "mbp"), session(2, .working, on: "mbp"), session(3, .waiting, on: "mbp")]
        if scene == "machines-found" || scene == "join-waiting" {
            s.group = Group(id: "g-mbp", name: "My machines", home: "mbp", version: 1,
                            members: [member("mbp", "100.97.81.23", roles: ["serve", "runner"], seen: 0)], devices: [])
            s.peers = [info("mba", "100.71.4.12", roles: ["serve"]), info("devbox", "100.88.20.3", roles: ["serve", "runner"])]
            return s
        }
        s.group = Group(id: "g-mbp", name: "My machines", home: "mbp", version: 4,
                        members: [member("mbp", "100.97.81.23", roles: ["serve", "runner"], seen: 0),
                                  member("mba", "100.71.4.12", roles: ["serve"], seen: 20, version: "0.3.2"),
                                  member("devbox", "100.88.20.3", roles: ["serve", "runner"], seen: 7300)], devices: [])
        s.health = ["mba": .live, "devbox": .failed("no answer")]
        if scene == "machines-two-clients" {
            // mbp is home. mba and mini read its mirror (OVERSIRE-530).
            s.group?.members = [member("mbp", "100.97.81.23", roles: ["serve", "runner"], seen: 0), member("mba", "100.71.4.12", roles: ["serve"], seen: 0),
                                member("mini", "100.64.9.7", roles: ["serve"], seen: 0)]
            s.health = ["mba": .live, "mini": .live]
            s.features = ["mba": [DaemonInfo.mirror, DaemonInfo.memberCalls], "mini": [DaemonInfo.mirror, DaemonInfo.memberCalls]]
            let ready = [DaemonInfo.mirror, DaemonInfo.memberCalls]
            s.info?.features = ready
            s.readers = [MirrorPeer(machine: "mba", name: "OverSire on mba", head: 40, seenAt: now.addingTimeInterval(-20)),
                         MirrorPeer(machine: "mini", name: "OverSire on mini", head: 40, seenAt: now.addingTimeInterval(-180))]
            s.sessions["mba"] = []
            s.sessions["mini"] = []
            return s
        }
        s.info?.features = [DaemonInfo.launchEnv, DaemonInfo.agentSecrets]
        s.features["mba"] = []
        s.latest = "0.4.1"
        s.info?.update = DaemonUpdate(checkedAt: now.addingTimeInterval(-7200), latest: "0.4.1",
                                      error: "update: no write access to /usr/local/bin. Give your user write access to it, or remove /usr/local/bin/oversire and install the CLI again from the OverSire app")
        s.sessions["mba"] = []
        let caps = ["sessionInput", "sessionTail", "sessionStream"]
        s.runtimes["mbp"] = [
            DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: true, version: "1.4.223", capabilities: caps,
                          stream: RuntimeStream(state: .textOnly, reason: "Pair Orca to see the live terminal: in Orca, open Settings and make a runtime pairing link for this computer only.",
                                                pairable: true)),
            DaemonRuntime(id: "oversire", name: "OverSire", installed: true, reachable: true, capabilities: caps, stream: RuntimeStream(state: .live)),
        ]
        s.runtimes["mba"] = [DaemonRuntime(id: "orca", name: "Orca", installed: true, reachable: false, error: "Orca is not running.")]
        if scene.hasPrefix("machines-mode-") || Self.clientScenes.contains(scene) || Self.workerScenes.contains(scene) {
            // This Mac is mba, a worker of the home mbp. The app on mbp runs the automations, or it is closed.
            let old = [DaemonInfo.launchEnv, DaemonInfo.agentSecrets]
            let ready = scene != "machines-mode-disabled" ? old + [DaemonInfo.appCalls, DaemonInfo.mirror, DaemonInfo.memberCalls] : old
            s.info = info("mba", "100.71.4.12", roles: ["serve"])
            s.info?.features = ready
            s.features = ["mbp": ready]
            s.latest = "0.4.0"
            s.group = Group(id: "g-mbp", name: "My machines", home: "mbp", version: 4,
                            members: [member("mbp", "100.97.81.23", roles: ["serve", "runner"], seen: scene == "machines-client-offline" ? 720 : 0),
                                      member("mba", "100.71.4.12", roles: ["serve"], seen: 0), member("devbox", "100.88.20.3", roles: ["serve", "runner"], seen: 7300)], devices: [])
            s.health = ["mbp": scene == "machines-client-offline" ? .failed("no answer") : .live, "devbox": .failed("no answer")]
            s.sessions["mba"] = []
            switch scene {
            // The app on the home is closed: the automations pause.
            case "machines-auto-client-none", "machines-auto-home-closed": s.automations = .away(home: "mbp", holder: nil)
            default: s.automations = .away(home: "mbp", holder: "mbp")
            }
            return s
        }
        if scene.hasPrefix("machines-verify") { s.addVerify(full: scene == "machines-verify-full", hooks: scene == "machines-verify-hooks", now: now) }
        switch scene {
        case "machines-auto-owner":
            // This Mac is mbp, the home. Its app holds the lease.
            s.automations = .owner(Lease(name: AutomationOwner.leaseName, holder: "app-mbp", holderName: "mbp", epoch: 3, until: now.addingTimeInterval(60)))
        case "machines-auto-paused":
            s.group?.home = "devbox"
            s.automations = .paused("devbox")
        case "machines-update-failed":
            // This Mac and mini cannot write in their binary folders (fix: move). This Mac moves; mini needs its own app.
            s.info?.update = DaemonUpdate(checkedAt: now.addingTimeInterval(-600), latest: "0.4.1",
                                          error: "update: no write access to /usr/local/bin", fix: .move)
            s.group?.members.insert(GroupMember(machine: "mini", host: "mini", addrs: ["100.84.12.40"], port: 7690, roles: ["serve", "runner"],
                                                joinedAt: now.addingTimeInterval(-86400 * 9), lastSeen: now, version: "0.3.43"), at: 1)
            s.health["mini"] = .live
            s.sessions["mini"] = []
            s.features["mini"] = []
            s.updates["mini"] = DaemonUpdate(checkedAt: now.addingTimeInterval(-600), latest: "0.4.1", error: "update: no write access to /usr/local/bin", fix: .move)
        case "machines-arbor":
            // This Mac mbp and the linked machine mba run Arbor.
            s.info?.arbor = ArborInfo(state: .running, version: "0.3.0", loopback: "http://127.0.0.1:7691", tailnet: "http://mbp.tail1234.ts.net:7691")
            s.arbor["mba"] = ArborInfo(state: .running, version: "0.3.0", loopback: "http://127.0.0.1:7691", tailnet: "http://mba.tail1234.ts.net:7691")
        case "machines-devices":
            // mba has no daemon: its app and its CLI pair with mbp (OVERSIRE-932).
            s.group?.members.removeAll { $0.machine == "mba" }
            s.health["mba"] = nil
            s.sessions["mba"] = nil
            s.runtimes["mba"] = nil
            func device(_ id: String, _ name: String, _ kind: DeviceKind, _ m: MachineName, paired: TimeInterval, seen: TimeInterval?) -> GroupDevice {
                GroupDevice(deviceId: id, name: name, kind: kind, machine: m, issuedBy: "mbp", issuedAt: now.addingTimeInterval(-86400 * paired),
                            lastSeen: seen.map { now.addingTimeInterval(-$0) })
            }
            s.group?.devices = [device("d-mbp", "mbp", .daemon, "mbp", paired: 9, seen: 0), device("d-devbox", "devbox", .daemon, "devbox", paired: 9, seen: 7300),
                                device("d-mba-app", "OverSire on mba", .app, "mba", paired: 6, seen: 180),
                                device("d-mba-cli", "oversire CLI on mba", .cli, "mba", paired: 1, seen: 20)]
        default: break
        }
        return s
    }
}

extension MachinesSnapshot {
    /// OVERSIRE-703: mini joins the group. The order is mini, mbp, mba. mini is full, or all machines are full.
    /// hooks: the gate does not run on mini (no hook calls) and on mba (a missing binary).
    mutating func addVerify(full: Bool, hooks: Bool = false, now: Date) {
        group?.members.insert(GroupMember(machine: "mini", host: "mini", addrs: ["100.84.12.40"], port: 7690, roles: ["serve", "runner"],
                                          joinedAt: now.addingTimeInterval(-86400 * 9), lastSeen: now, version: "0.4.0"), at: 1)
        health["mini"] = .live
        sessions["mini"] = []
        let feature = [DaemonInfo.verify, DaemonInfo.verifyPlacement]
        let own = info?.features ?? []
        info?.features = own + feature
        features["mba"] = feature
        features["mini"] = feature
        // machine: (slots, running, queued, takes runs)
        let sizes: [String: (Int, Int, Int, Bool)] = full
            ? ["mini": (4, 4, 1, true), "mbp": (3, 3, 0, true), "mba": (2, 2, 2, true)]
            : ["mini": (4, 3, 1, true), "mbp": (3, 1, 0, true), "mba": (2, 0, 0, false)]
        for (m, z) in sizes {
            verify[m] = VerifyMachineSettings(slots: z.0, takeRemote: z.3)
            loads[m] = VerifyLoad(machine: m, slots: z.0, running: z.1, queued: z.2, takeRemote: z.3)
        }
        placement = VerifyPlacement(order: ["mini", "mbp", "mba"], place: .all, updatedAt: now.addingTimeInterval(-600), updatedBy: "mbp")
        placementHome = "mbp"
        if hooks {
            harnesses["mini"] = [HarnessHooks(name: "claude", hooks: .installed, problem: .stale, lastCall: now.addingTimeInterval(-3600))]
            harnesses["mba"] = [HarnessHooks(name: "claude", hooks: .outdated, problem: .exeMissing,
                                             exe: "/private/var/folders/T/TestServeFeatures/001/oversire")]
        }
    }
}

extension UIShots {
    /// clicks:<frame>: the clicks of a client of mbp (OVERSIRE-528). Frames: busy, toast-done, toast-closed, toast-timeout,
    /// toast-busy, toast-offline, failed, loading, event, projects, projects-refreshing. The data stays in memory. A hung or failed call replaces the source app.
    func clicksScene(_ frame: String, in w: AppWindow) {
        ClientWords.source = { "mbp" }
        actions.sourceName = { "mbp" }
        clientLink = .live(updated: UIShots.clientTime, items: 2140, repos: 38)
        let hang: @Sendable (MemberCallRequest) async throws -> AppCallResult = { _ in
            try await Task.sleep(nanoseconds: 3_600_000_000_000)
            throw ProviderError.transport("")
        }
        func fails(_ text: String) -> @Sendable (MemberCallRequest) async throws -> AppCallResult {
            { _ in throw ProviderError.vendor(code: "member-call", message: text) }
        }
        let toasts: [String: @Sendable (MemberCallRequest) async throws -> AppCallResult] = [
            "toast-done": { r in AppCallResult(id: "c1", status: .ok, summary: "OVERSIRE-490 is Done.") },
            "toast-closed": fails("The OverSire app on mbp is not open."),
            "toast-timeout": fails("mbp did not answer. Try again."),
            "toast-busy": fails("mbp is busy. Try again."),
            "toast-offline": { _ in throw ProviderError.transport("offline") },
        ]
        switch frame {
        case "busy":
            actions.forward = hang
            let status = ActionButton("Approve", style: .primary, action: "status.approve", ["id": .string("s1")])
            let hold = ActionButton("Hold", action: "status.hold", ["id": .string("s1")])
            let row = NSStackView(h: [status, hold], spacing: 8)
            row.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
            glance = clicksWindow(row)
            status.onClick?()
        case _ where toasts[frame] != nil:
            actions.forward = toasts[frame]
            actions.click("status.approve", ["id": .string("s1")], in: w.window)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.glance = ClickToast.current }
        case "loading", "failed":
            projectStore.remote = { _, _ in
                if frame == "loading" { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
                throw ProviderError.vendor(code: "member-call", message: "mbp did not answer. Try again.")
            }
            w.router.go(.item("FRITZ-17", .activity))
        case "projects", "projects-refreshing":
            let ref = { (n: Int) in ProjectRef(account: AccountID(provider: "plane", id: "big-time-data"), id: "p\(n)", key: "P\(n)") }
            let list = [(1, "Big Timer"), (2, "Website"), (3, "Billing")].map {
                ProjectSummary(ref: ref($0.0), identifier: ["BTD", "WEB", "BILL"][$0.0 - 1], title: $0.1, url: "", closed: false)
            }
            PROJECTS_CFG.allOf = []
            PROJECTS_CFG.picked = [list[0].ref.storeKey]
            projectCatalog.mirrored = ClientCatalog(projects: [CatalogProject(summary: list[0], capabilities: [])], capabilities: [:],
                                                    trackers: ["big-time-data"],
                                                    workspaces: [CatalogWorkspace(id: "big-time-data", projects: list, fetchedAt: Date())])
            // The home answers at once, but not in the refreshing frame.
            projectCatalog.forwardRefresh = { _, done in if frame == "projects" { done(nil) } }
            MODE = .client
            projectCatalog.refresh("big-time-data", force: true)
            Disclosure.expand("track-project")
            w.router.go(.settings(.general))   // a fresh page
            w.router.go(.settings(.projects))
        case "projects-artifacts":
            // OVERSIRE-700: the "Artifacts go to" popup with two defined accounts of Claude.
            let ref = { (n: Int) in ProjectRef(account: AccountID(provider: "plane", id: "big-time-data"), id: "p\(n)", key: "P\(n)") }
            let list = [(1, "Big Timer", "BTD"), (2, "Website", "WEB")].map {
                ProjectSummary(ref: ref($0.0), identifier: $0.2, title: $0.1, url: "", closed: false)
            }
            PROJECTS_CFG.allOf = []
            PROJECTS_CFG.picked = list.map(\.ref.storeKey)
            var btd = PROJECTS_CFG.local("BTD")
            btd.artifacts = "claude:btd"
            PROJECTS_CFG.setLocal("BTD", btd)
            agentCatalog.accounts.set([AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth),
                                       AgentAccountDef(id: "claude:personal", harness: "claude", provider: .anthropic, login: .oauth)])
            projectCatalog.mirrored = ClientCatalog(projects: list.map { CatalogProject(summary: $0, capabilities: []) }, capabilities: [:],
                                                    trackers: ["big-time-data"],
                                                    workspaces: [CatalogWorkspace(id: "big-time-data", projects: list, fetchedAt: Date())])
            w.router.go(.settings(.general))   // a fresh page
            w.router.go(.settings(.projects))
        case "event":
            let e = Event(seq: 1, seenAt: Date(), draft: EventDraft(
                id: "app:status-1", at: Date().addingTimeInterval(-300), kind: .itemStateChanged, item: "OVERSIRE-490", project: "OVERSIRE",
                machine: "mbp", provider: "plane", actorType: .human, actor: "fritz", via: "app@mba", summary: "Status set to Done on OVERSIRE-490"))
            let card = EventDetailCard(e, pageKey: "OVERSIRE-490", body: nil, mode: .payload, markdown: MarkdownView(width: 600),
                                       go: { _ in }, onMode: { _ in }, onClose: {})
            card.widthAnchor.constraint(equalToConstant: 560).isActive = true
            let box = NSStackView(v: [card], spacing: 0)
            box.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
            glance = clicksWindow(box)
        default: print("UISHOTS bad clicks frame \(frame)")
        }
    }

    private func clicksWindow(_ content: NSView) -> NSWindow {
        content.translatesAutoresizingMaskIntoConstraints = false
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let g = NSWindow(contentRect: NSRect(origin: NSPoint(x: 400, y: 300), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        let root = Box(fill: Palette.bg, border: Palette.line, radius: 0)
        g.contentView = root
        root.addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo: root.leadingAnchor), content.topAnchor.constraint(equalTo: root.topAnchor),
                                     content.trailingAnchor.constraint(equalTo: root.trailingAnchor), content.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        g.setContentSize(size)
        g.orderFrontRegardless()
        return g
    }

    /// projectreview:client and projectreview:client-offline: Project settings › Review on a client. The data stays in memory.
    func projectReviewClient(offline: Bool, in w: AppWindow) {
        ClientWords.source = { "mbp" }
        actions.sourceName = { "mbp" }
        clientLink = .live(updated: UIShots.clientTime, items: 2140, repos: 38)
        var r = ProjectReview(project: "OVERSIRE", mode: .pr, effective: .pr, detected: "The folder has a GitHub remote.",
                              root: "~/Projects/oversire-workspace/oversire",
                              repos: [.init(folder: "oversire", repo: "oversire/oversire", base: "main", githubDefault: "main")],
                              line: "")
        r.line = ReviewLine.render(r)
        let answer = AppCallResult(id: "r1", status: .ok, summary: r.line, data: ProjectActions.reviewData(r))
        actions.forward = { _ in
            if offline { throw ProviderError.transport("offline") }
            return answer
        }
        w.router.go(.projectSettings("OVERSIRE", .appearance))   // a fresh page
        w.router.go(.projectSettings("OVERSIRE", .review))
    }

    func endClicks() {
        glance?.orderOut(nil)
        glance = nil
        ClickToast.current?.orderOut(nil)
        ClientWords.source = nil
        actions.forward = nil
        projectStore.remote = nil
        projectCatalog.mirrored = nil
        projectCatalog.forwardRefresh = nil
        MODE = .full
        clientLink = UIShots.clientSeed
    }

    /// The client scenes: the pages, the popover and Settings › Machines of a client of mbp.
    func clientScene(_ scene: String, in w: AppWindow) {
        let link: ClientLink
        switch scene {
        case _ where scene.hasSuffix("waiting"): link = .waiting
        case "client-needs-update": link = .needsUpdate(home: "mbp", version: "1.42")
        case "client-offline", "client-glance-offline", "machines-client-offline": link = UIShots.clientState("offline") ?? .waiting
        case "client-app-closed": link = UIShots.clientState("closed") ?? .waiting
        case "client-no-source": link = UIShots.clientState("nosource") ?? .waiting
        case "client-moving": link = UIShots.clientState("moving") ?? .waiting
        default: link = .live(updated: UIShots.clientTime, items: 2140, repos: 38)
        }
        clientLink = link
        bus.post(DataChange(.connection, origin: .event))
        if scene.hasPrefix("client-glance") {
            GlanceVC.tab = .now
            let g = NSWindow(contentRect: NSRect(origin: NSPoint(x: 1360, y: 200), size: GlanceVC.size), styleMask: [.borderless], backing: .buffered, defer: false)
            g.contentViewController = GlanceVC(data: self) { w.router.go($0) }
            g.orderFrontRegardless()
            glance = g
        } else if scene.hasPrefix("machines-") {
            MachinesController.shared.link = { link }
            UIShots.machines(scene == "machines-client-offline" ? scene : "machines-mode-client", in: w)
        } else {
            w.router.go(.work(.items))
        }
    }

    /// OVERSIRE-529: the shared settings of a client of mbp. The state stays in memory: no scene saves the config.
    /// accounts-client: Accounts and sync. The others show Agents with the header and the banner of that state.
    static let settingsClientScenes = ["accounts-client", "settings-client", "settings-client-saving", "settings-client-conflict", "settings-client-failed", "settings-client-offline"]

    func settingsClientScene(_ scene: String, in w: AppWindow) {
        MODE = .client
        KEPT_ACCOUNTS = []
        var home = homeSettings(from: currentConfig())
        home.accounts = [
            AccountSummary(kind: "tracker", provider: "plane", displayName: "Plane", detail: "ocral, big-time-data", status: "ok", features: []),
            AccountSummary(kind: "codeHost", provider: "github", displayName: "GitHub", detail: "Big-Time-Data, flarco", status: "ok", features: []),
            AccountSummary(kind: "ci", provider: "githubActions", displayName: "GitHub Actions", detail: "Big-Time-Data, flarco", status: "ok", features: []),
            AccountSummary(kind: "tracker", provider: "bigtimer", displayName: "Big Timer", detail: "bt.bigtimedata.io", status: "ok", features: []),
        ]
        let state: ClientSettings.SaveState
        switch scene {
        case "settings-client-saving": state = .saving
        case "settings-client-conflict": state = .conflict
        case "settings-client-failed": state = .failed(ClientSettings.noAnswer("mbp"))
        default: state = .idle
        }
        if scene == "settings-client-offline" { clientLink = UIShots.clientState("offline") }
        ClientSettings.shared.seed(home, state: state)
        w.router.go(.settings(.general))   // a fresh page
        w.router.go(scene == "accounts-client" ? .settings(.accounts) : .settings(.agents))
    }

    /// OVERSIRE-583: Settings › Accounts and sync › Vendor CLIs. Fake closures: no scene calls the network or writes a file.
    static let vendorScenes = ["vendors:mixed", "vendors:busy", "vendors:failed", "vendors:empty", "vendors:client"]

    func vendorsScene(_ scene: String, in w: AppWindow) {
        let own = NSHomeDirectory() + "/.config/oversire/vendors"
        func plane(_ version: String?, source: VendorSource?, state: VendorState, path: String?, ownVersion: String? = nil, job: VendorJob? = nil) -> VendorCLIRow {
            VendorCLIRow(provider: "plane", vendor: "Plane", binary: "plane-cli", path: path, version: version, minVersion: "0.2.0",
                         source: source, state: state, accounts: ["plane:ocral"], projects: ["OVERSIRE"], ownVersion: ownVersion, job: job)
        }
        func bigtimer(_ version: String?, source: VendorSource?, state: VendorState, path: String?, ownVersion: String? = nil, job: VendorJob? = nil) -> VendorCLIRow {
            VendorCLIRow(provider: "bigtimer", vendor: "Big Timer", binary: "big-timer-cli", path: path, version: version, minVersion: "1.0.12",
                         source: source, state: state, accounts: ["bigtimer:bt.bigtimedata.io"], projects: [], ownVersion: ownVersion, job: job)
        }
        func gh(_ installed: Bool) -> VendorCLIRow {
            VendorCLIRow(provider: "github", vendor: "GitHub", binary: "gh", path: installed ? "/opt/homebrew/bin/gh" : nil,
                         version: installed ? "2.102.0" : nil, source: installed ? .path : nil, state: installed ? .ok : .missing,
                         accounts: ["github:flarco"], projects: [])
        }
        let ownPlane = plane("0.2.2", source: .oversire, state: .ok, path: own + "/plane/0.2.2/plane-cli", ownVersion: "0.2.2")
        let offers = ["plane": "0.2.3", "bigtimer": "1.0.12"]
        let checked = Date().addingTimeInterval(-300)
        var rows: [VendorCLIRow] = []
        let c = VendorsController.shared
        switch scene {
        case "vendors:mixed":
            rows = [ownPlane, bigtimer("1.0.11", source: .path, state: .old, path: "/opt/homebrew/bin/big-timer-cli"), gh(true)]
            c.seed(rows: rows, offers: offers, checkedAt: checked)
        case "vendors:busy":
            rows = [ownPlane,
                    bigtimer("1.0.12", source: .oversire, state: .ok, path: own + "/bigtimer/1.0.12/big-timer-cli", ownVersion: "1.0.12", job: .removing),
                    gh(true)]
            c.seed(rows: rows, offers: offers, busy: ["plane": .installing], checkedAt: checked)
        case "vendors:failed":
            rows = [ownPlane, bigtimer(nil, source: nil, state: .missing, path: nil), gh(false)]
            c.seed(rows: rows, offers: ["plane": "0.2.3"],
                   offerError: VendorInstallError.rateLimited.description,
                   errors: ["plane": VendorsModel.Failure(job: .installing, text: VendorInstallError.badDigest(archive: "plane-cli_darwin_arm64.tar.gz").description)],
                   checkedAt: checked)
        default:
            c.seed(rows: [], checkedAt: nil)
        }
        let fixed = rows
        c.list = { fixed }
        c.offer = { id in offers[id].map { .success($0) } ?? .failure(.failed(VendorInstallError.rateLimited.description)) }
        c.installCall = { _ in VendorOutcome(status: .failed, summary: "The uishots make no install.", change: nil) }
        c.removeCall = { _ in VendorOutcome(status: .failed, summary: "The uishots make no remove.", change: nil) }
        c.pathCopy = { _ in nil }
        if scene == "vendors:client" {
            settingsClientScene("accounts-client", in: w)
        } else {
            w.router.go(.settings(.general))   // a fresh page
        }
        w.router.go(.settings(.accounts, anchor: "vendors"))
    }

    /// Settings › Machines with sample data, and its dialogs.
    static func machines(_ scene: String, in w: AppWindow) {
        let c = MachinesController.shared
        c.frozen = true
        ClientMode.supported = scene.hasPrefix("machines-mode-") || scene == "machines-two-clients"
        MODE = MachinesSnapshot.clientScenes.contains(scene) ? .client : .full
        let account = AccountConfig(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"))
        KEPT_ACCOUNTS = MODE == .client ? [account, AccountConfig(account: AccountID(provider: ProviderID(rawValue: "github"), id: "ocral")),
                                           AccountConfig(account: AccountID(provider: ProviderID(rawValue: "github"), id: "flarco"))] : []
        c.config = { MachinesConfig(sessions: "mbp", hooksConsent: true) }
        c.owner = { nil }
        c.installed = { scene != "machines-empty" && scene != "machines-app-only" }
        c.use(MachinesSnapshot.sample(scene), loaded: scene != "machines-loading")
        w.router.go(.settings(.general))   // a fresh page, so the pane takes the new height
        w.router.go(scene.hasPrefix("machines-verify") ? SettingsAnchor.verify.route : scene == "machines-devices" ? SettingsAnchor.devices.route : .settings(.machines))
        let now = Date()
        let r = JoinRequestFrame(request: "r-1", machine: "mba", host: "100.71.4.12", confirm: "4821", expiresAt: now.addingTimeInterval(292))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            MainActor.assumeIsolated {
                switch scene {
                case "join-waiting":
                    MachineSheets.waiting(over: w.window, phase: .waiting(confirm: "4821", host: "mbp"), expires: now.addingTimeInterval(292)) {}
                case "approve-dialog":
                    MachineSheets.approve(r, group: "My machines", over: w.window) { _ in }
                case "machines-mode-confirm":
                    let k = c.model.mode
                    AlertConfirm.show(AlertConfirm.Spec(title: k.confirmTitle(to: .client), info: k.confirmInfo(to: .client),
                                                        buttons: [k.confirmButton(to: .client), "Cancel"]), in: w.window)
                case "add-machine":
                    MachineSheets.add(over: w.window, invite: GroupInvite(code: "K7Q2-M9XD", via: "mbp", expiresAt: now.addingTimeInterval(581)))
                default: break
                }
            }
        }
    }
}

// MARK: Assistant samples

/// A chat engine for the shots. A script belongs to one user text and has one step list for each turn.
final class ShotChatEngine: ChatEngine, @unchecked Sendable {
    enum Step {
        case event(ChatEvent)
        case wait(Double)
        case fail(AIError)
    }

    let id: EngineID
    private let lock = NSLock()
    private var scripts: [String: [[Step]]] = [:]
    private var turns: [String: Int] = [:]

    init(id: EngineID) { self.id = id }

    func script(_ user: String, _ turns: [[Step]]) { lock.withLock { scripts[user] = turns } }

    func available() async -> Bool { true }

    func turn(_ r: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        let user = r.messages.last { $0.role == .user }?.parts.compactMap { p -> String? in
            if case .text(let t) = p { return t }
            return nil
        }.joined() ?? ""
        let steps: [Step] = lock.withLock {
            let key = r.thread + "|" + user
            let n = turns[key, default: 0]
            turns[key] = n + 1
            guard let list = scripts[user], n < list.count else { return [.event(.textDelta("Done.")), .event(.end(.done))] }
            return list[n]
        }
        return AsyncThrowingStream { out in
            let task = Task {
                for s in steps {
                    switch s {
                    case .event(let e): out.yield(e)
                    case .wait(let d): try? await Task.sleep(for: .seconds(d))
                    case .fail(let e): out.finish(throwing: e); return
                    }
                }
                out.finish()
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

extension UIShots {
    static let assistantPrompts = [
        "working": "Why is the CI of #212 red, and is OVERSIRE-141 stuck?",
        "nav": "Show me the session of FRITZ-17.",
        "approve": "Merge #212 when CI is green.",
        "machines": "What does the agent on studio-mini do now?",
        "problems": "Rerun the Linux tests of SLING-88 on studio-mini.",
        "runbooks": "Add a step after Implement that writes the missing tests with codex.",
        "finding": "Why does trebi run so many second attempts? Propose a fix.",
    ]

    func makeAssistant() -> AssistantController? {
        let dir = URL(fileURLWithPath: UIShots.tmp + "/assistant")
        try? FileManager.default.removeItem(at: dir)
        let store = ThreadStore(store: LocalStore(dir: dir.appendingPathComponent("store")), blobDir: dir.appendingPathComponent("blobs"))
        let cli = ShotChatEngine(id: .localCLI)
        let key = ShotChatEngine(id: .apiKey)
        Self.script(cli, key)
        let loop = AssistantLoop(router: ChatRouter(engines: [cli, key]), catalog: ActionList(Self.shotActions()),
                                 policy: RuleConfirmPolicy(), store: store, system: { _, _ in "You are the OverSire assistant." })
        return MainActor.assumeIsolated {
            AssistantController(loop: loop, engines: [AssistantEngine(id: .localCLI, label: "Claude Code · this Mac"),
                                                      AssistantEngine(id: .apiKey, label: "API key · Anthropic")],
                                page: { [weak self] in self?.window?.pageContext })
        }
    }

    private static func shotActions() -> [ActionSpec] {
        func spec(_ id: String, _ title: String, _ kind: ActionKind, _ perform: @escaping @Sendable (ActionArgs) async -> ActionResult) -> ActionSpec {
            ActionSpec(id: id, title: title, help: title, kind: kind, perform: perform)
        }
        return [
            spec("item.context", "Read the item", .read) { a in .ok(summary: "\(a.string("key") ?? "Item") · In progress · 3 comments") },
            spec("pr.status", "Read the PR", .read) { _ in .ok(summary: "#212 · CI green · 2 approvals") },
            spec("run.log", "Read the CI log", .read) { _ in .ok(summary: "swift test failed: 2 tests in RouterTests") },
            spec("session.tail", "Read the session", .read) { a in
                if a.string("machine") == "studio-mini" { return .ok(summary: "SLING-88 · Claude Code · runs the tests") }
                try? await Task.sleep(for: .seconds(600))
                return .ok(summary: "The agent runs swift test again")
            },
            spec("machine.sessions", "List the sessions", .read) { a in .ok(summary: "\(a.string("machine") ?? "This Mac") · 2 sessions") },
            spec("machine.status", "Read the machine", .read) { a in .failed("\(a.string("machine") ?? "The Mac") does not answer.") },
            spec("queue.list", "Read the queue", .read) { _ in .ok(summary: "4 items wait") },
            spec("pr.merge", "Merge the PR", .outward) { _ in .ok(summary: "#212 is merged") },
            spec("finding.get", "Read CI finding", .read) { _ in .ok(summary: "Many second attempts · trebi-ai/trebi · 43 of 114 runs") },
            spec("ci.jobs", "CI jobs", .read) { _ in .ok(summary: "43 runs of dispatch · notify-pro failed in 38") },
            // A shot never runs it: the card waits for the approval.
            spec("finding.fix", "Fix CI finding", .outward) { _ in .ok(summary: "TREBI-412 · Fix runbook started") },
            // Read kind: the shot shows the change, not the approval card.
            spec("runbook.update", "Change runbook", .read) { a in
                await MainActor.run {
                    let step = RunbookStep(id: "tests", name: "Write Tests", agent: "codex",
                                           prompt: "Write the missing tests for {key} in {group}. Then run {done} --verdict done --note \"<one line>\".")
                    RUNBOOK_UNDO.change("Change Ship") { c in
                        guard let i = c.runtime.runbooks.firstIndex(where: { $0.id == a.string("id") }) else { return }
                        c.runtime.runbooks[i].steps.insert(step, at: 1)
                    }
                }
                return .ok(summary: "Ship is saved: Implement → Write Tests → Review Implementation → Implement Fixes.")
            },
            spec("ui.show", "Show a page", .read) { a in
                let route = a.string("route") ?? "home"
                return .ok(summary: "Shows \(route)", parts: [.navigation(route: route, focus: nil, from: "home")])
            },
        ]
    }

    private static func script(_ cli: ShotChatEngine, _ key: ShotChatEngine) {
        typealias S = ShotChatEngine.Step
        func call(_ id: String, _ tool: String, _ args: [String: JSONValue] = [:]) -> S { .event(.toolCall(ToolCall(id: id, tool: tool, args: .object(args)))) }
        func text(_ t: String) -> S { .event(.textDelta(t)) }
        let end: S = .event(.end(.done))
        let usage: S = .event(.usage(AIUsage(input: 4200, output: 380)))
        let p = assistantPrompts
        cli.script(p["working"]!, [[
            .event(.thoughtDelta("The user asks two things. First I read the PR and its failed run. Then I look at the session of the item.", signature: nil)),
            text("I read the PR, the failed run and the session."),
            call("w1", "item_context", ["key": .string("OVERSIRE-141")]),
            call("w2", "pr_status", ["number": .int(212)]),
            call("w3", "run_log", ["run": .string("9123")]),
            call("w4", "session_tail", ["key": .string("OVERSIRE-141")]),
            call("w5", "queue_list"),
            usage, end,
        ]])
        cli.script(p["nav"]!, [
            [call("n1", "ui_show", ["route": .string("item/FRITZ-17/session")]), usage, end],
            [text("This is the session of **FRITZ-17**. The agent waits for your answer about the test plan.\n\nReplies: Answer it | Open the terminal"), usage, end],
        ])
        cli.script(p["approve"]!, [
            [call("a1", "pr_status", ["number": .int(212)]), usage, end],
            [text("CI is green and #212 has 2 approvals. I merge it with a squash."),
             call("a2", "pr_merge", ["number": .int(212), "method": .string("squash")]), usage, end],
        ])
        cli.script(p["machines"]!, [
            [call("m1", "machine_sessions", ["machine": .string("studio-mini")]),
             call("m2", "session_tail", ["machine": .string("studio-mini")]), usage, end],
            [text("On **studio-mini**, Claude Code works on SLING-88. It runs the Linux tests again after a fix in the parser.\n\n"
                  + "- Started 12 min ago\n- 3 of 5 steps done\n\nReplies: Show the session | Ask it for a status"), usage, end],
        ])
        cli.script(p["finding"]!, [
            [call("f1", "finding_get", ["id": .string(UIShots.rerunsID)]),
             call("f2", "ci_jobs", ["repo": .string("trebi-ai/trebi"), "workflow": .string("dispatch")]), usage, end],
            [text("Most second attempts are manual reruns of `dispatch` after the `notify-pro` job fails with HTTP 502 from the GitHub API. "
                  + "The code passes each time. The job has no retry.\n\nI propose a retry with backoff in `notify-pro`, and a limit: "
                  + "send the dispatch only when `go.mod` or `api/` changed. The limit also stops many trebi-pro runs."),
             call("f3", "finding_fix", ["id": .string(UIShots.rerunsID), "project": .string("TREBI"), "mode": .string("session")]), usage, end],
        ])
        cli.script(p["runbooks"]!, [
            [call("r1", "runbook_update", ["id": .string("ship"), "patch": .array([.object([
                "op": .string("add"), "after": .string("implement"),
                "step": .object(["name": .string("Write Tests"), "agent": .string("codex")]),
            ])])]), usage, end],
            [text("I added **Write Tests** as step 2, after Implement. It runs codex. The check is green: 4 steps.\n\nUndo on the page reverts it."), usage, end],
        ])
        cli.script(p["problems"]!, [[.fail(.unavailable("Claude Code reached its usage limit."))]])
        key.script(p["problems"]!, [
            [text("First I check that studio-mini is on."),
             call("p1", "machine_status", ["machine": .string("studio-mini")]), usage, end],
            [.event(.error(code: "offline", message: "studio-mini does not answer.")), end],
        ])
    }

    /// The agent claude-max of the config, while a scene hides it (`runbooks:fix`, `start:*`).
    private static var hiddenStrong: (command: String?, profile: AgentProfile?, def: AgentDef?)?

    /// Puts the agent claude-max back after a scene that hid it.
    private func restoreStrongAgent() {
        guard let kept = Self.hiddenStrong else { return }
        PROJECTS_CFG.runtime.commands[Runbook.strongAgent] = kept.command
        PROJECTS_CFG.runtime.profiles[Runbook.strongAgent] = kept.profile
        RuntimeConfig.shared.defs[Runbook.strongAgent] = kept.def
        Self.hiddenStrong = nil
    }

    /// Hides the agent claude-max: a step that names it runs the default agent.
    private func hideStrongAgent() {
        restoreStrongAgent()
        Self.hiddenStrong = (PROJECTS_CFG.runtime.commands[Runbook.strongAgent], PROJECTS_CFG.runtime.profiles[Runbook.strongAgent],
                             RuntimeConfig.shared.defs[Runbook.strongAgent])
        PROJECTS_CFG.runtime.remove(Runbook.strongAgent)
        RuntimeConfig.shared.defs[Runbook.strongAgent] = nil
    }

    /// runbooks:<state>: list, open (the Implement step), problem (an error and a warning on the check line), fix (unknown agent
    /// names with Fix buttons) or assistant (an assistant change). Each state starts from the default runbooks.
    func runbooksState(_ state: String, in w: AppWindow) {
        if state != "fix" { restoreStrongAgent() }
        PROJECTS_CFG.runtime.runbooks = PROJECTS_CFG.runtime.defaultRunbooks
        let e = SettingsPage.runbookEditor
        e.orcaAgents = { nil }
        e.select(Runbook.shipID)
        switch state {
        case "list":
            break
        case "open":
            e.open = "implement"
        case "problem":
            // An agent that does not exist (a warning) and a fix step before its review (an error).
            e.open = "review"
            var c = PROJECTS_CFG
            if let i = c.runtime.runbooks.firstIndex(where: { $0.id == Runbook.shipID }) {
                c.runtime.runbooks[i].steps[0].agent = "gpt-max"
                c.runtime.runbooks[i].steps[1].review?.fix = "plan-fixes"
            }
            PROJECTS_CFG = c
        case "fix":
            // No claude-max agent: Plan step 1 and Ship steps 3 and 4 run the default agent. Ship step 1 has a typo.
            hideStrongAgent()
            var c = PROJECTS_CFG
            if let i = c.runtime.runbooks.firstIndex(where: { $0.id == Runbook.planID }) { c.runtime.runbooks[i].steps[0].agent = Runbook.strongAgent }
            if let i = c.runtime.runbooks.firstIndex(where: { $0.id == Runbook.shipID }) {
                c.runtime.runbooks[i].steps.insert(RunbookStep(id: "tests", name: "Write Tests", agent: "codex", prompt: Runbook.Prompt.implement), at: 1)
                c.runtime.runbooks[i].steps[0].agent = "clause-sonnet"
                c.runtime.runbooks[i].steps[2].agent = Runbook.strongAgent
                c.runtime.runbooks[i].steps[3].agent = Runbook.strongAgent
            }
            PROJECTS_CFG = c
            e.orcaAgents = { ["claude", "opencode", "omp"] }
        case "assistant":
            break
        default:
            print("UISHOTS bad runbooks state \(state)")
        }
        w.router.go(.settings(.runbooks))
        bus.post(.config())
        w.gate.flushNow()
        guard state == "assistant" else { w.hideAssistant(); return }
        w.showAssistant()
        guard let p = w.assistantPanel, p.controller != nil else { return }
        p.composer.clear()
        p.newChat()
        p.composer.textView.string = Self.assistantPrompts["runbooks"]!
        p.composer.submit()
    }

    /// The config before a `start:*` scene changed it. `shootReset` puts it back.
    private static var beforeStart: ProjectsConfig?

    /// start:<run>: plan, ship or one. The Start dialog of the fake item CAR-901 in Backlog (OVERSIRE-1083), open on its item page.
    /// The key is high, so no real item of the project has it: the page is the fake one.
    /// Plan step 1 names claude-max and no agent claude-max exists, so its row shows ▲ and the agent that runs in its place.
    /// The config changes in memory only: a shot never saves config.json.
    func startDialogState(_ run: String, in w: AppWindow) {
        guard let pick = StartDialogModel.Run(rawValue: run) else { print("UISHOTS bad start state \(run)"); return }
        restoreStrongAgent()
        Self.beforeStart = PROJECTS_CFG
        // The agents and the model lists of the pickers of One session, with no daemon call.
        if pick == .one { Self.seedAgents() }
        hideStrongAgent()
        var c = PROJECTS_CFG
        if let i = c.runtime.runbooks.firstIndex(where: { $0.id == Runbook.planID }) { c.runtime.runbooks[i].steps[0].agent = Runbook.strongAgent }
        PROJECTS_CFG = c
        // A fake project with one item in Backlog, in one epic. The tab of the epic is the tab of the session.
        let ref = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p-start", key: "CAR")
        let car = ProjectSummary(ref: ref, identifier: "CAR", title: "Carromator", url: "", closed: false)
        let epic = Epic(id: "e-dis", key: "DIS", title: "Discovery v0", state: .active, url: "", project: ref)
        let item = Item(id: "i-901", key: "CAR-901", title: "Add a Start dialog for one item", url: "https://app.plane.so/ocral/browse/CAR-901/",
                        statusOptionId: "backlog", fields: [:], assignees: ["flarco"], labels: ["ui"], author: "flarco", updatedBy: "flarco",
                        updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false, epicId: epic.id)
        let snap = ProjectSnapshot(summary: car, statusOptions: [StatusOption(id: "backlog", name: "Backlog", color: "#94A3B8", group: "backlog"),
                                                                  StatusOption(id: "todo", name: "Todo", color: "#3B82F6", group: "unstarted")],
                                   items: [item], fetchedAt: Date(), epics: [epic])
        projectStore.seed(snap)
        // The folder of the project: the first call names it.
        PROJECTS_CFG.setOrcaRoot(car, "/Users/fritz/Projects/carromator")
        w.router.go(.item(item.key, .overview))
        StartDialog(data: self, item: item, snap: snap, run: pick).show(in: w.window)
    }

    /// assistant:<state>: closed, setup, new, attach, working, nav, approve, machines, chats, problems.
    func assistantState(_ state: String, in w: AppWindow) {
        assistantOff = state == "setup"
        if let p = w.assistantPanel, (p.controller == nil) != assistantOff { w.resetAssistant() }
        if state == "closed" { w.hideAssistant(); return }
        let route: Route = state == "finding" ? .insights(.findings, focus: UIShots.rerunsID) : .home
        if w.router.current != route { w.router.go(route) }
        w.showAssistant()
        guard let p = w.assistantPanel, let c = p.controller else { return }
        MainActor.assumeIsolated { if c.isRunning { c.stop() } }
        p.composer.clear()
        p.composer.showDrop(false)
        p.newChat()
        switch state {
        case "new":
            break
        case "attach":
            p.composer.textView.string = "The page is blank after the sign-in. Compare it with the log."
            p.composer.add(AssistantAttachment(kind: .image(Self.sampleImage())))
            p.composer.add(AssistantAttachment(kind: .file(name: "callback.log", data: Data(repeating: 65, count: 18_400))))
            if let found = projectStore.item(key: "FRITZ-17"), let ref = found.item.ref(in: found.snap.summary.ref) {
                p.composer.add(AssistantAttachment(kind: .mention(.item(ref), key: ref.key)))
            }
            p.composer.showDrop(true)
        case "finding":
            // The flow of "Ask the assistant", then the question.
            guard let f = insights.findings.first(where: { $0.id == UIShots.rerunsID }) else { return }
            w.ask(about: f)
            p.composer.textView.string = Self.assistantPrompts[state]!
            p.composer.submit()
        case "chats":
            let store = c.loop.store
            Task { @MainActor in
                for t in Self.sampleThreads() { try? await store.save(t) }
                p.showChats(true)
            }
        default:
            guard let text = Self.assistantPrompts[state] else { print("UISHOTS bad assistant state \(state)"); return }
            p.composer.textView.string = text
            p.composer.submit()
        }
    }

    private static func sampleThreads() -> [AssistantThread] {
        let now = Date()
        let day: TimeInterval = 86_400
        let plane = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "SLING")
        let item = ItemRef(project: plane, id: "i88", key: "SLING-88", url: URL(string: "https://plane.so/ocral/SLING-88")!)
        return [
            AssistantThread(title: "Release checklist for v1.4", createdAt: now - 6 * day, updatedAt: now - 2 * day, engine: .localCLI, pinned: true),
            AssistantThread(title: "Why do the Linux tests of SLING-88 fail?", createdAt: now - day - 3600, updatedAt: now - day,
                            engine: .localCLI, subjects: [.item(item)], machines: ["studio-mini"]),
            AssistantThread(title: "Sort the intake of this week", createdAt: now - day - 7200, updatedAt: now - day - 5000, engine: .apiKey),
            AssistantThread(title: "Plan the cloud relay work", createdAt: now - 9 * day, updatedAt: now - 8 * day, engine: .localCLI),
        ]
    }

    /// A small screenshot for the image chip.
    private static func sampleImage() -> Data {
        let img = NSImage(size: NSSize(width: 320, height: 200), flipped: false) { r in
            NSColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1).setFill()
            r.fill()
            NSColor(srgbRed: 0.34, green: 0.71, blue: 0.91, alpha: 1).setFill()
            NSRect(x: 0, y: 170, width: 320, height: 30).fill()
            NSColor(srgbRed: 0.8, green: 0.8, blue: 0.84, alpha: 1).setFill()
            for i in 0..<4 { NSRect(x: 24, y: 120 - CGFloat(i) * 26, width: CGFloat(220 - i * 30), height: 12).fill() }
            return true
        }
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return Data() }
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
}

// MARK: Live terminal samples

/// A connector that never connects: the sample feeds the card its events.
private struct NoSockets: WebSocketConnecting {
    func connect(_ request: URLRequest) async throws -> any WebSocketConnection {
        try await Task.sleep(for: .seconds(3600))
        throw CancellationError()
    }
}

extension UIShots {
    /// stream:<frame>: the live terminal card. Frames: live, control, poll, lost, ended, handover.
    static func streamSample(_ frame: String) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 900, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "Session"
        let page = PageScroll(maxWidth: 900)
        let root = Box(fill: Palette.bg, border: nil, radius: 0)
        root.addSubview(page)
        NSLayoutConstraint.activate([page.leadingAnchor.constraint(equalTo: root.leadingAnchor), page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                                     page.topAnchor.constraint(equalTo: root.topAnchor), page.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        w.contentView = root
        let request = stream ?? URLRequest(url: URL(string: "ws://127.0.0.1:7690/v1/sessions/s-1/stream")!)
        let socket: any WebSocketConnecting = stream == nil ? NoSockets() : URLSessionWebSockets()
        let poll = frame == "poll", place = poll || frame == "control" ? "mini" : "this Mac"
        // handover: an oversire session that moved to the terminal of the daemon.
        let own = frame == "handover", runtime = own ? "OverSire" : "Orca"
        var trailing: [NSView] = [ActionButton("Pop out", symbol: "macwindow")]
        if own {
            trailing.append(ActionButton("Back to chat", symbol: "bubble.left.and.bubble.right"))
        } else if place == "this Mac" {
            trailing.append(ActionButton("Open in Orca ↗"))
        }
        let card = LiveTerminalCard(sessionID: "s-1", stream: SessionStream(request: request, view: .terminal, socket: socket),
                                    runtime: runtime, place: place, trailing: trailing)
        card.onDetails = {}
        card.onRetry = {}
        let since = Date().addingTimeInterval(-22 * 60)
        card.setHead(own ? [Chiplet("claude · terminal"), Chiplet("OverSire runner · mba")] : [Chiplet("claude"), Chiplet("Orca · \(place)")], since: since)
        page.rebuild { col in col.addFull(card) }
        if stream != nil { w.orderFrontRegardless(); return w }
        // The live frame is wider than the card: the font shrinks to fit.
        let a = StreamAttached(source: poll ? .poll : .stream, cols: frame == "live" ? 132 : 96, rows: 22, writable: true, resizable: !poll,
                               reason: poll ? "Orca does not let the daemon pair. The view polls the screen." : nil)
        card.handle(.attached(a))
        card.handle(.snapshot(Data(sampleScreen.utf8)))
        switch frame {
        case "control": card.takeControl(auto: false)
        case "lost": card.handle(.disconnected("The daemon did not answer.", stopped: false))
        case "ended": card.handle(.ended(reason: "exited"))
        case "live": card.handle(.lease(.desktop))
        default: break
        }
        w.orderFrontRegardless()
        return w
    }

    /// chat:<frame>: the chat card of an oversire runtime session. Frames: live, lost, ended, empty.
    static func chatSample(_ frame: String) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 900, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "Session"
        let page = PageScroll(maxWidth: 900)
        let root = Box(fill: Palette.bg, border: nil, radius: 0)
        root.addSubview(page)
        NSLayoutConstraint.activate([page.leadingAnchor.constraint(equalTo: root.leadingAnchor), page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                                     page.topAnchor.constraint(equalTo: root.topAnchor), page.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        w.contentView = root
        let request = stream ?? URLRequest(url: URL(string: "ws://127.0.0.1:7690/v1/sessions/s-1/stream")!)
        let socket: any WebSocketConnecting = stream == nil ? NoSockets() : URLSessionWebSockets()
        let card = SessionChatCard(sessionID: "s-1", agent: "claude", stream: SessionStream(request: request, view: .chat, socket: socket),
                                   trailing: [ActionButton("Open in a terminal", symbol: "terminal"), ActionButton("Stop session", style: .link)])
        let since = Date().addingTimeInterval(-9 * 60)
        card.setHead([Chiplet("claude · agent-wire"), Chiplet("OverSire runner · mba")], since: nil)
        page.rebuild { col in col.addFull(card) }
        if stream != nil { w.orderFrontRegardless(); return w }
        card.handle(.attached(StreamAttached(source: .wire, cols: 0, rows: 0, writable: true, resizable: false)))
        let at = { (m: Double) in since.addingTimeInterval(m * 60) }
        let tool = { (seq: Int, name: String, st: TurnTool.Status, input: String, out: String?) in
            SessionTurn(seq: seq, role: .tool, at: at(Double(seq)), text: "", tool: TurnTool(name: name, status: st, input: input, summary: out))
        }
        let turns: [SessionTurn] = [
            SessionTurn(seq: 1, role: .user, at: at(0), text: "Add a retry to the OAuth callback. The token exchange fails on a slow network."),
            tool(2, "Read", .done, "src/auth/callback.ts", "Read 142 lines"),
            tool(3, "Grep", .done, "exchangeToken", "3 matches in 2 files"),
            SessionTurn(seq: 4, role: .assistant, at: at(2), text: "The exchange runs once. I add a retry with **backoff**:\n\n- 3 tries, 0.5 s then 1 s then 2 s\n- only on a network error or a 5xx\n\nThen I add a test."),
            tool(5, "Edit", .done, "src/auth/callback.ts", "+18 −2"),
            tool(6, "Bash", .failed, "npm test -- callback", "1 failed: retries on 503"),
            tool(7, "Bash", .running, "npm test -- callback", nil),
        ]
        if frame != "empty" { card.handle(.turns(turns)) }
        switch frame {
        case "lost": card.handle(.disconnected("The daemon did not answer.", stopped: false))
        case "ended":
            card.handle(.turns([tool(7, "Bash", .done, "npm test -- callback", "12 passed"),
                                SessionTurn(seq: 8, role: .assistant, at: at(6), text: "The tests pass. The callback now tries 3 times."),
                                SessionTurn(seq: 9, role: .system, at: at(6), text: "The session ended.")]))
            card.handle(.ended(reason: "exited"))
        default: break
        }
        w.orderFrontRegardless()
        return w
    }

    private static let sampleScreen = [
        "\u{1b}[1;38;5;173m✻ Claude Code\u{1b}[0m  \u{1b}[2m~/Projects/oversire-workspace/.wt/oversire-192/cli\u{1b}[0m",
        "",
        "\u{1b}[1m>\u{1b}[0m Run the tests of the turn log",
        "",
        "\u{1b}[32m●\u{1b}[0m \u{1b}[1mBash\u{1b}[0m(go test ./runtime/oversire/...)",
        "  ⎿  ok   github.com/oversire/cli/runtime/oversire  4.211s",
        "",
        "\u{1b}[32m●\u{1b}[0m \u{1b}[1mRead\u{1b}[0m(runtime/oversire/turns.go)",
        "  ⎿  Read 305 lines",
        "",
        "\u{1b}[33m●\u{1b}[0m \u{1b}[1mBash\u{1b}[0m(go vet ./...)",
        "  ⎿  \u{1b}[2mRunning…\u{1b}[0m",
        "",
        "\u{1b}[38;5;173m✶\u{1b}[0m Checking the feed queue… \u{1b}[2m(esc to interrupt)\u{1b}[0m",
        "",
        "\u{1b}[2m╭──────────────────────────────────────────────────────────────────────────────╮\u{1b}[0m",
        "\u{1b}[2m│\u{1b}[0m > \u{1b}[7m \u{1b}[0m                                                                           \u{1b}[2m│\u{1b}[0m",
        "\u{1b}[2m╰──────────────────────────────────────────────────────────────────────────────╯\u{1b}[0m",
        "  \u{1b}[2m⏵⏵ accept edits on\u{1b}[0m",
    ].joined(separator: "\r\n")
}

/// A CI reader with no data, for the fixed screenshots.
struct NoCIReader: CIDetailReading {
    func run(_ repo: String, id: String) async -> Run? { nil }
    func jobs(_ repo: String, runId: String) async -> [Job]? { nil }
    func failures(_ repo: String, runId: String, jobs: [Job]) async -> [Failure] { [] }
    func rawLog(_ repo: String, jobId: String) async -> String? { nil }
    func checks(_ repo: String, sha: String) async -> [CICheck]? { nil }
}

extension UIShots {
    /// link:<frame>: the Copy link menu and the toast of a link open (OVERSIRE-593). Frames: menu, menu-old (no web base),
    /// toast-cli, toast-web, toast-update (a route that this app does not know).
    func linkScene(_ frame: String, theme: String, in w: AppWindow) {
        let base = URL(string: "http://mbp.tail8ed2.ts.net:7690")
        switch frame {
        case "menu", "menu-old":
            WebLink.base = { frame == "menu" ? base : nil }
            w.router.go(.item("FRITZ-17", .changes))
            guard let b = w.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "copy" })?.view else {
                return print("UISHOTS no copy link button")
            }
            let menu = w.copyLinkMenu()
            menu.removeItem(at: 0)
            shootMenu(menu, under: b, name: "\(theme)-link-\(frame)-open")
        case "toast-cli", "toast-web", "toast-update":
            let o = OpenRoute(id: "o-7c2d91", path: frame == "toast-update" ? "galaxy/FRITZ-17" : "item/FRITZ-17", focus: nil,
                              source: frame == "toast-web" ? .web : .cli, daemon: "mbp")
            let l = LinkOpen(open: o)
            if let t = l.target { w.router.go(t.route) }
            MainActor.assumeIsolated { ClickToast.show(l.toast.text, bad: l.toast.bad) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.glance = ClickToast.current }
        default: print("UISHOTS bad link frame \(frame)")
        }
    }
}
