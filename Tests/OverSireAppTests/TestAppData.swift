import AppKit
import OverSireCore
import OverSireSync
@testable import OverSireApp

extension ProjectStore {
    /// Tracks the projects with a home daemon: a read takes each project from its tracker and gives one delta, as the mirror does.
    /// It reads one time, as the first poll does.
    @MainActor func trackByDaemon(_ projects: [ProjectSummary], trackers: TrackerDirectory) {
        daemonRead = { [weak self] r in
            var failed: [VendorFailure] = []
            for ref in r.projects ?? [] {
                guard let self, let p = self.tracked.first(where: { $0.ref.storeKey == ref.storeKey }) else { continue }
                do {
                    guard let t = trackers.tracker(ref.account.id) else { throw ProviderError.unauthorized }
                    let snap = try await UIShots.snapshot(t, p)
                    var d = MirrorDelta()
                    d.reset = true
                    d.projects[ref.storeKey] = ProjectStore.withItems(snap, [])
                    d.items[ref.storeKey] = snap.items
                    self.received(d)
                } catch {
                    failed.append(VendorFailure(place: ref.storeKey, error: (error as? ProviderError)?.message ?? error.localizedDescription))
                }
            }
            return VendorRefreshAnswer(done: true, failed: failed)
        }
        track(projects, live: [])
        refresh(projects.map(\.ref.storeKey))
    }
}

/// A manual clock for the bus and the gate. `run()` fires the due calls.
final class ManualSchedule {
    private var calls: [(at: TimeInterval, f: () -> Void)] = []
    private(set) var now: TimeInterval = 0

    func schedule(_ t: TimeInterval, _ f: @escaping () -> Void) { calls.append((now + t, f)) }

    func advance(_ t: TimeInterval) {
        now += t
        while let i = calls.firstIndex(where: { $0.at <= now }) { calls.remove(at: i).f() }
    }
}

/// App data for page tests. Files go to a fresh temporary folder.
final class TestAppData: AppData {
    var grouped: [(String, [Run])] = []
    var prGrouped: [(String, [ChangeRequest])] = []
    var lastUpdate = Date()
    var firstLoad = false
    let clock = ManualSchedule()
    lazy var bus = ChangeBus(schedule: clock.schedule)
    let tmp = NSTemporaryDirectory() + "oversire-tests-" + UUID().uuidString
    lazy var writes = StoreWrites(store: LocalStore(dir: URL(fileURLWithPath: tmp + "/store")))
    /// The trackers of the project store. Nil: the global ENV.
    let trackers: TrackerDirectory?
    lazy var projectStore = ProjectStore(trackers: trackers ?? ENV, notifier: ProjectNotifier(),
                                         statePath: tmp + "/state.json", activityPath: tmp + "/activity.jsonl")
    lazy var agentIndex = AgentIndex(writes: writes)
    let workstreams = WorkstreamIndex()
    let cleaner = Cleaner(defaults: UserDefaults(suiteName: "oversire-tests")!)
    lazy var queue = WorkQueue(writes: writes, store: projectStore, agents: agentIndex)
    lazy var reviews = ReviewBook(sources: { [] }, bus: bus)
    lazy var pilot = QueuePilot(writes: writes, store: projectStore, queue: queue, reviews: reviews, agents: agentIndex, events: projectStore.events)
    lazy var queueLog: QueueLogBook = {
        let b = QueueLogBook(bus: bus)
        b.reads = false
        return b
    }()
    lazy var memory = ProjectMemory(writes: writes)
    lazy var prLanding = MainActor.assumeIsolated { PRLanding(store: projectStore, events: projectStore.events) }
    lazy var epicAutoClose = EpicAutoClose(path: nil, store: projectStore)
    lazy var updater = Updater()
    lazy var cloudSetup = CloudSetup()
    lazy var repoCatalog = RepoCatalog(path: tmp + "/repo-cache.json")
    lazy var projectCatalog = ProjectCatalog(trackers: trackers ?? ENV, path: tmp + "/plane-cache.json")
    lazy var agentCatalog: AgentCatalog = {
        let c = AgentCatalog(home: { .failure(.noHome) })
        c.record = { _, _, _, _ in }
        return c
    }()
    lazy var agentSecrets = AgentSecrets(device: "app-tests") { .failure(.noHome) }
    lazy var testMaps = TestMapBook(home: { nil }, local: { nil }, ai: { nil })
    var agentPlaces = AgentPlaces(this: "mbp")
    lazy var areas = ItemAreaBook(writes: writes)
    lazy var bindings = WorktreeBindingBook(writes: writes)
    /// The sessions machine and the root of each project for the binder.
    var bindMachine: String? = "mbp"
    var bindRoot: String? = "/w"
    lazy var binder = WorktreeBinder(book: bindings, store: projectStore, events: projectStore.events,
                                     machine: { [unowned self] in self.bindMachine }, root: { [unowned self] _ in self.bindRoot })
    lazy var worktreeScan: WorktreeScanBook = {
        let b = WorktreeScanBook(sources: { [] }, bindings: bindings, binder: binder, known: { [unowned self] in self.projectStore.item(key: $0) != nil })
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
    lazy var sessions = SessionNotes(path: tmp + "/sessions.json", agents: agentIndex, store: projectStore,
                                     writeBack: PlaneWriteBack(path: tmp + "/wb.json", store: projectStore, trackers: ENV))
    let busy = BusyTracker()
    lazy var ciAssist = CIAssist(path: tmp + "/ci.json")
    lazy var questions = QuestionHub(agents: agentIndex, writes: writes)
    lazy var stats = WorkStats(path: tmp + "/work-stats.json") { _ in nil }
    lazy var statusJob = StatusJob(path: tmp + "/session-status.json", agents: agentIndex, queue: queue)
    let relay = LiveSync(secrets: SecretStore(service: "com.oversire.app.tests"), cursors: CursorStore(url: nil))
    var logs: LogStore? { nil }
    var caps: Set<Capability> = []
    lazy var actions = AppActionCatalog(data: self)
    let ciReader = FakeCIReader()
    lazy var ciJobs: CIJobsKeeper = MainActor.assumeIsolated {
        CIJobsKeeper(reader: ciReader, store: URL(fileURLWithPath: tmp + "/ci-jobs.json"), saveDelay: 0)
    }
    /// The repos that `ciRefresh` got.
    var ciRefreshed: [String] = []
    func ciRefresh(_ repo: String, done: @escaping (Bool) -> Void) {
        ciRefreshed.append(repo)
        done(true)
    }
    lazy var verify = VerifyBook(bus: bus)
    var insights: InsightsData { verify }

    init(trackers: TrackerDirectory? = nil) {
        self.trackers = trackers
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(atPath: tmp) }

    func has(_ c: Capability) -> Bool { caps.contains(c) }
    func rerun(repo: String, runs: [Run], failedOnly: Bool) {}
    func setIgnored(_ runs: [Run], ignored: Bool) {}
    /// The count of forced data refreshes.
    var forcedRefreshes = 0
    func refresh(force: Bool, completion: (() -> Void)?) {
        if force { forcedRefreshes += 1 }
        completion?()
    }

    /// Posts a change and lets the burst end.
    func post(_ c: DataChange) {
        bus.post(c)
        clock.advance(1)
    }
}

extension Run {
    static func sample(_ id: Int, status: String = "completed", conclusion: String? = "success", updated: String = "2026-10-20T10:00:00Z") -> Run {
        Run(id: "\(id)", name: "CI", displayTitle: "Run \(id)", status: status, conclusion: conclusion, headBranch: "main", headSha: "abc\(id)",
            event: "push", url: "https://github.com/o/r/actions/runs/\(id)", updatedAt: updated, createdAt: "2026-10-20T09:00:00Z",
            startedAt: "2026-10-20T09:00:00Z", number: id, workflowName: "CI", actorLogin: nil)
    }
}
