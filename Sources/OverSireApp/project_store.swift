import Cocoa
import OverSireCore
import OverSireSync

struct NewItem {
    var projectKey: String
    var title: String
    var body: String                        // Markdown
    var fieldOptions: [String: String]      // field id ("state", "priority") → option id
    var labels: [String] = []               // label ids
    var parent: String?                     // item id
    var epic: EpicID? = nil
    var startDate: String? = nil            // "YYYY-MM-DD"
    var dueDate: String? = nil
    var estimate: String? = nil
    var labelNames: [String] = []           // the names of `labels`, for the stub
}

/// What `create` made. `epicError` is nil when there is no epic step or the step worked.
struct MadeItem {
    let ref: ItemRef
    let epicError: String?
}

/// One field change of an item that the tracker took and that no read shows yet.
enum LocalChange: Equatable {
    case status(String)        // status option id
    case title(String)
    case body(String)          // Markdown
    case priority(String?)     // name as in fields["Priority"]; nil removes it
    case parent(String?)       // parent item id; nil removes it
    case epic(EpicID?)
    case labels([String])      // label names as in Item.labels
    case field(name: String, value: String?)   // fields[name]; nil removes it
}

/// One finished tracker write. It lives until a read that started after it, or until it expires.
struct LocalWrite {
    let id = UUID()
    let project: String               // store key
    let at: Date                      // when the tracker call ended
    let marks: [String]               // item or epic ids marked in writeActors
    let items: [String: [LocalChange]]
    let epics: [Epic]                 // created or changed epics
    var actor = EventActor.user       // `record` sets it
}

/// A comment event: the project, and the item when the event names it.
struct CommentHint: Equatable {
    let workspace: String
    let project: String
    let item: String?
}

/// The tracker accounts. AppEnvironment gives the real ones. Tests give fakes.
protocol TrackerDirectory: AnyObject {
    /// The tracker account ids, for example the Plane workspace slugs.
    var trackerIds: [String] { get }
    func tracker(_ id: String) -> (any Tracker)?
    /// Why `tracker(id)` is nil, when the directory knows.
    func trackerError(_ id: String) -> String?
}

extension TrackerDirectory {
    func trackerError(_ id: String) -> String? { nil }
}

/// Optional tracker features that the store uses when a tracker has them.
protocol MemberListing: Tracker { func memberNames() async -> [String: String] }
protocol SelfAssigning: Tracker { func assignMe(_ i: ItemRef) async throws }
protocol StatusTimeline: Tracker { func timeline(_ i: ItemRef, statuses: [StatusOption], current: String?) async throws -> [ActivityEntry] }
protocol IntakeKeying: Tracker { func intakeSequences(_ p: ProjectRef) async throws -> [String: Int] }
/// The intake items with a status other than pending, for example snoozed ones.
protocol IntakeStatusListing: Tracker { func intake(_ p: ProjectRef, statuses: Set<IntakeStatus>) async throws -> [IntakeItem] }
/// All pending intake bodies in one listing. Work item id → detail.
protocol IntakeListing: Tracker { func intakeDetails(_ p: ProjectRef) async throws -> [String: IntakeDetail] }
/// One item without comments and links, for a read that needs only the fields.
protocol ItemReading: Tracker { func item(_ i: ItemRef) async throws -> Item }
/// A tracker whose Markdown names uploaded files by id.
protocol AssetLinking: AssetResolving { func assetIds(in markdown: String) -> Set<String> }

// Last snapshots, the activity feed, and unread state. Fetches run off the main
// queue. The first snapshot of a project creates no activity, so launch is quiet.

final class ProjectStore {
    static let changed = Notification.Name("ProjectStoreChanged")

    private(set) var snapshots: [String: ProjectSnapshot] = [:] { didSet { keyIndex = nil; stubIndex = nil } }
    /// Upper-case item key → the project and the position in its items. Built on the first lookup after a write.
    private var keyIndex: [String: (project: String, at: Int)]?
    /// Upper-case item key → the project and the position in its index stubs. Built on the first lookup.
    private var stubIndex: [String: (project: String, at: Int)]?
    /// The keys that a refresh holds. A refresh lets each key go when its read ends.
    var refreshing: Set<String> { Set(owner.keys) }
    /// Key → the refresh that holds it, and the lane of that refresh.
    private var owner: [String: Hold] = [:]
    /// Key → the read in flight.
    private var reads: [String: Read] = [:]
    private var lastRefresh = 0
    private(set) var lastError: String?
    /// The waits before the retries of a failed read after a write.
    var writeRetryWaits: [TimeInterval] = [5, 15, 45]
    /// Key → the retry plan of the last write, and the number of retries it started.
    private var writeRetry: [String: (plan: Int, next: Int, lane: CallPriority)] = [:]
    private var writeRetryPlans = 0
    /// Item id → a stub of an item that `create` made and no read holds yet. `rebuild` and `absorb` put it in the view.
    private var madeItems: [String: (project: String, item: Item, at: Date)] = [:]
    var madeKeep: TimeInterval = 300
    /// Key → the last tracker read, only while the key has open local writes. `snapshots` then holds the view.
    private var polled: [String: ProjectSnapshot] = [:]
    private var localWrites: [LocalWrite] = []
    /// Id → the number of open writes that mark it in `writeActors`.
    private var markCounts: [String: Int] = [:]
    var localWriteKeep: TimeInterval = 300
    private var expiryAt: Date?
    /// The last fetch error of each project, by store key. A good fetch clears it.
    private(set) var errors: [String: String] = [:]
    private(set) var tracked: [ProjectSummary] = [] { didSet { keyIndex = nil; stubIndex = nil } }
    /// True on a client: the mirror gives the data, and the store reads no tracker.
    var client = MODE == .client
    /// The catalog of the home. A client reads the capabilities of a project from it.
    var catalog: ClientCatalog?
    /// Set on a client. It asks the source app for the reads that need a live tracker. `what` is "comments", "timeline",
    /// "options", "intakeDetail", "labels", "links", "projectSettings", "attachments", "attachmentLink", "intakeKeys",
    /// "images", "intakeDetails", "item" or "groomChanged". It gives the `data` of the answer.
    var remote: ((_ what: String, _ args: JSONValue) async throws -> JSONValue)?
    /// Items that came before their project doc, by store key.
    private var orphans: [String: [Item]] = [:]
    /// The ids of the items that left before their project doc came, by store key. Only `received` fills it.
    private var orphanGone: [String: Set<String>] = [:]
    /// Set on a home whose daemon reads the trackers. The store then asks the daemon and reads no tracker.
    var daemonRead: (@MainActor (VendorRefresh) async -> VendorRefreshAnswer)?
    private(set) var liveKeys: Set<String> = []
    private(set) var intakeKeys: [String: Int] = [:]   // work item id → number, for keys such as TREBI-264
    private var loadingKeys: Set<String> = []
    private var askedKeys: Set<String> = []   // intake work item ids that Plane gave no number for

    private let trackers: TrackerDirectory
    private let notifier: ProjectNotifier
    private let statePath: String
    private let saveDelay: TimeInterval
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private var saveDue = false
    /// Owns the encode and the write of the state file. It holds no store state.
    private let writer = DispatchQueue(label: "oversire.project-state", qos: .utility)
    /// The digest of `snapshots[key]`. A missing entry means not known yet. Drop an entry when its snapshot changes.
    private var digests: [String: Data] = [:]
    private let activityPath: String
    private var timer: Timer?
    private var readActivity = Set<String>() { didSet { unread = nil } }
    private var readItems: [String] = []   // the marks of an older app, kept in the state file for a roll back
    /// The read marks and the last looks of the items.
    let marks: ReadMarks
    private var activityCache: [ActivityEntry] = [] { didSet { unread = nil } }   // newest first
    /// The kept entries, newest first. The mirror reads them.
    var activityEntries: [ActivityEntry] { activityCache }
    private var unread: (count: Int, items: Set<String>)?
    // Each item that was in a snapshot. An item that comes back over the item limit is not new.
    private var seenItems = Set<String>()
    private var timelineCache: [String: (stamp: String, entries: [ActivityEntry])] = [:]
    private var optionCache: [String: (options: ItemOptions, at: Date)] = [:]
    /// The projects whose member list a `memberName` miss asked for.
    private var membersAsked: Set<String> = []
    private var timelineWaiters: [String: [(Result<[ActivityEntry], ProviderError>) -> Void]] = [:]
    private var suppressNotify = Set<String>()
    /// The item ids and epic ids that this app changed, and who changed them. The next poll names that actor in the rows of the change.
    private(set) var writeActors: [String: EventActor] = [:]
    /// Item id → the agent that posted a comment, until the comment read names it in the comment row.
    private var commentActors: [String: (actor: EventActor, until: Date)] = [:]
    /// How long an agent comment waits for its comment read.
    var commentMarkTTL: TimeInterval = 300
    /// Takes the epic rows. Tests set their own desk.
    var events: EventDesk = EVENTS
    /// An intake item became a work item. The binder binds its worktree.
    var onAccepted: ((_ key: String, _ title: String, _ project: String, _ actor: EventActor) -> Void)?
    private var assetCache: [String: (url: String, at: Date)] = [:]
    private(set) lazy var relations = RelationCache(
        tracker: { [weak self] in self?.trackers.tracker($0.project.workspace) as? any RelationManaging },
        ref: { [weak self] key in self?.item(key: key).flatMap { $0.item.ref(in: $0.snap.summary.ref) } },
        disk: RelationDisk(folder: URL(fileURLWithPath: (statePath as NSString).deletingLastPathComponent).appendingPathComponent("relations")),
        project: { [weak self] in self?.item(key: $0)?.key },
        updatedAt: { [weak self] in self?.item(key: $0)?.item.updatedAt })
    var relayIsLive: () -> Bool = { false }
    /// True while the live feed of the account is up (Big Timer).
    var feedIsLive: (AccountID) -> Bool = { _ in false }
    /// True on the Mac that leads the automations. The other Mac refreshes later on cloud events.
    var leads: () -> Bool = { true }
    var now: () -> Date = Date.init
    /// Runs the block on the main queue after `seconds`. `wall` counts the time of a sleep. Tests replace it.
    var after: (TimeInterval, Bool, @escaping () -> Void) -> Void = { seconds, wall, block in
        if wall {
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: block)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: block)
        }
    }
    /// A forced refresh of a key during its refresh runs once more after it. The callers wait for that run.
    private var again: [String: [(Bool) -> Void]] = [:]
    private var againUser: Set<String> = []
    /// Workspace → the end of the pause after a rate limit.
    private(set) var cooldown: [String: Date] = [:]
    /// Keys that wait for a pause or a delay, by the time of their refresh.
    private var waiting: [Date: Set<String>] = [:]
    /// The shortest pause after a rate limit, and the wait of the Mac that does not lead.
    var cooldownMin: TimeInterval = 60
    /// A live project polls when its snapshot is older than this, also while the relay is live.
    var liveMaxAge: TimeInterval = 1800
    /// A page view reads a project whose snapshot is older than this.
    var viewMaxAge: TimeInterval = 60
    /// A read that runs longer than this lets its key go.
    var maxRead: TimeInterval = 180
    /// The snapshot limit of the last refresh. A new limit forces a refresh.
    private var limitUsed: Int?
    var otherMacDelay: TimeInterval = 60
    var onChange: ((DataChange) -> Void)?
    var busy: BusyTracker?
    var hold = false   // `--uishots` loading mode: fetches never end
    /// The most items that one comment read takes.
    var commentCap = 20
    /// After a break longer than this, a read writes one feed line for the project and reads no comments.
    var awayAfter: TimeInterval = 86400
    /// Store key → the item ids that comment events name.
    private var commentWant: [String: Set<String>] = [:]
    /// Store key → the time of the oldest comment event that names no item.
    private var commentAny: [String: Date] = [:]
    /// Store key → the item ids that wait for a comment read, and the order of the keys.
    private var commentQueue: [String: Set<String>] = [:]
    private var commentOrder: [String] = []
    /// The comment read that runs now. `releaseStuckReads` stops it after `maxRead`.
    private var commentRun: (id: Int, key: String, started: Date, task: Task<Void, Never>)?
    private var commentRuns = 0

    static let noToken = "Add a token for this account in Settings › Accounts and sync."

    /// `saveDelay`: close saves merge into one background write. `schedule` runs the merged write.
    init(trackers: TrackerDirectory, notifier: ProjectNotifier, statePath: String, activityPath: String,
         marks: ReadMarks = ReadMarks(writes: nil), saveDelay: TimeInterval = 1,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = ChangeBus.mainAfter) {
        self.trackers = trackers
        self.notifier = notifier
        self.statePath = statePath
        self.activityPath = activityPath
        self.marks = marks
        self.saveDelay = saveDelay
        self.schedule = schedule
        load()
        marks.onRemote = { [weak self] in
            self?.unread = nil
            self?.publish(DataChange(.projects, origin: .event))
        }
    }

    func track(_ projects: [ProjectSummary], live: Set<String>) {
        let changed = Set(tracked.map(\.ref.storeKey)) != Set(projects.map(\.ref.storeKey))
        tracked = projects
        liveKeys = live
        PROJECT_ICONS.track(projects)
        var pruned = false
        if !client {
            restartTimer()
            let keys = projects.map { $0.ref.storeKey }
            pruned = prune(keeping: Set(keys))
            refresh(keys, force: limitUsed != nil && limitUsed != snapshotLimit) { _ in }
        }
        if changed || pruned { publish(DataChange(.projects, origin: .event)) }
    }

    /// Removes the snapshots and the derived state of untracked projects. An empty list prunes nothing. True when it removed a key.
    private func prune(keeping keys: Set<String>) -> Bool {
        guard !keys.isEmpty else { return false }
        let stale = Set(snapshots.keys).union(polled.keys).subtracting(keys)
        guard !stale.isEmpty else { return false }
        for key in stale {
            snapshots[key] = nil
            polled[key] = nil
            digests[key] = nil
            errors[key] = nil
            writeRetry[key] = nil
            commentWant[key] = nil
            commentAny[key] = nil
            commentQueue[key] = nil
            commentOrder.removeAll { $0 == key }
            drop(localWrites.filter { $0.project == key }, rebuild: false)
        }
        madeItems = madeItems.filter { !stale.contains($0.value.project) }
        save()
        var e = LogEntry(level: .ok, area: .sync, job: "Prune projects", subject: nil, host: nil,
                         message: "Removed \(stale.sorted().joined(separator: ", "))")
        e.verbose = true
        APP_LOG.write(e)
        return true
    }

    func restartTimer() {
        timer?.invalidate()
        timer = nil
        // The daemon has its own times.
        guard daemonRead == nil else { return }
        let minutes = min(30, max(2, PROJECTS_CFG.pollMinutes))
        let interval = TimeInterval(minutes * 60)
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = interval * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func poll() {
        guard !client else { return }
        releaseStuckReads()
        expireLocalWrites()
        let keys = tracked.map(\.ref.storeKey).filter { key in
            // A live project waits for its events, unless its last refresh failed or is old.
            if isLive(key) {
                guard errors[key] == nil, let at = snapshots[key]?.fetchedAt else { return true }
                return now().timeIntervalSince(at) > liveMaxAge
            }
            return true
        }
        refresh(keys, force: false) { _ in }
    }

    /// The tracker read of the keys, for the toolbar menu and the page notes. A tracker polls on its own timer: no retry plan.
    func part(_ keys: [String]) -> PagePart {
        let named = keys.count == 1 ? tracked.first { $0.ref.storeKey == keys[0] }?.identifier ?? keys[0] : nil
        let name = keys.count == 1 ? tracked.first { $0.ref.storeKey == keys[0] }.map { ENV.trackerName($0.ref.account) } ?? ENV.trackerNames() : ENV.trackerNames()
        let title = named.map { "\(name) project \($0)" } ?? "\(name) projects"
        let at = keys.compactMap { snapshots[$0]?.fetchedAt }.min()
        let state: ReadState
        let why = keys.compactMap { errors[$0] }.first
        // With no data, the failure stays while Plane polls again, so the page does not say "no items".
        if at == nil, let why {
            state = .failed(why)
        } else if keys.contains(where: refreshing.contains) {
            state = .busy(shows: at)
        } else if let why {
            state = at.map { .stale($0, error: why) } ?? .failed(why)
        } else {
            state = at.map(ReadState.fresh) ?? .idle
        }
        return PagePart(id: "plane", title: title, state: state, retry: nil,
                        refresh: { [weak self] in self?.refresh(keys, force: true, priority: .user) { _ in } }, auto: false)
    }

    /// The Plane read of all tracked projects.
    var plane: PagePart { part(tracked.map(\.ref.storeKey)) }

    /// One refresh of a project at a time. A forced refresh of a running project runs once more after it.
    /// A forced user refresh takes a key that a running refresh did not read yet, so a write does not wait for the other projects.
    /// A workspace in its rate limit pause refreshes after the pause.
    /// A refresh that joins a running refresh keeps the lane of the running one. Its rerun uses the lane of the last caller.
    func refresh(_ keys: [String], force: Bool, priority: CallPriority = .background, done: @escaping (Bool) -> Void) {
        // A client has no tracker. The mirror pull gives the data.
        guard !client else { done(true); return }
        if daemonRead != nil {
            // With no force, the call is a poll: the daemon polls by itself.
            if force { refreshByDaemon(keys, done: done) } else { done(true) }
            return
        }
        let takes = force && priority == .user
        let running = keys.filter { owner[$0] != nil && (!takes || reads[$0]?.lane == .user) }
        var todo = keys.filter { !running.contains($0) }
        var done = done
        // The new refresh reads a taken key after their call, so the callers that wait for a rerun of it wait for this refresh.
        // A background read of a taken key stops.
        let taken = todo.filter { owner[$0] != nil }
        for k in taken where reads[k] != nil { abandon(k, .taken) }
        let moved = taken.flatMap { again.removeValue(forKey: $0) ?? [] }
        againUser.subtract(taken)
        if !moved.isEmpty {
            let first = done
            done = { ok in first(ok); moved.forEach { $0(ok) } }
        }
        if force, let first = running.first {
            for k in running where again[k] == nil { again[k] = [] }
            if priority == .user { againUser.formUnion(running) }
            again[first]?.append(done)
            done = { _ in }
        }
        let paused = todo.filter { k in workspace(of: k).flatMap { cooldown[$0] }.map { $0 > now() } ?? false }
        if !paused.isEmpty {
            todo.removeAll { paused.contains($0) }
            for k in paused { later(k, at: cooldown[workspace(of: k)!]!) }
        }
        guard !todo.isEmpty else { done(paused.isEmpty); return }
        lastRefresh += 1
        let id = lastRefresh
        for k in todo { owner[k] = Hold(run: id, lane: priority) }
        for at in waiting.keys { waiting[at]?.subtract(todo) }
        publish(force ? DataChange(.projects, projects: Set(todo), origin: .user) : nil)
        let jobs = ProjectStore.oldestFirst(tracked.filter { todo.contains($0.ref.storeKey) }, snapshots: snapshots).map { p in
            (p, trackers.tracker(p.ref.workspace), snapshots[p.ref.storeKey].map(ProjectStore.withoutPending))
        }
        let limit = snapshotLimit, minPause = cooldownMin
        limitUsed = limit
        let label = { (n: Int) in jobs.count == 1 ? "Loading \(jobs[0].0.identifier)" : "Loading projects: \(n) of \(jobs.count)" }
        let token = busy?.begin(label(0))
        if hold { return }
        CallPriority.task(priority) { [weak self] in
            guard let self = self else { return }
            var error: String?
            var limited: [String: TimeInterval] = [:]   // workspace → the pause
            for (n, (p, client, previous)) in jobs.enumerated() {
                let key = p.ref.storeKey
                guard await MainActor.run(body: { self.owner[key]?.run == id }) else { continue }
                if n > 0, let token { await MainActor.run { self.busy?.update(token, label(n)) } }
                guard limited[p.ref.workspace] == nil else {
                    await MainActor.run { self.endRead(key, .skipped, by: id, force: force, started: nil) }
                    continue
                }
                let r: ProjectRead? = await withCheckedContinuation { (c: CheckedContinuation<ProjectRead?, Never>) in
                    DispatchQueue.main.async {
                        let noClient = client == nil
                            ? self.trackers.trackerError(p.ref.workspace).map { "\(ProjectStore.noToken) (\($0))" } ?? ProjectStore.noToken : ""
                        let started = self.startRead(key, by: id, lane: priority, force: force, resume: { c.resume(returning: $0) }) {
                            await ProjectStore.read(client, p, previous: previous, limit: limit, minPause: minPause, noClient: noClient)
                        }
                        if !started { c.resume(returning: nil) }
                    }
                }
                switch r {
                case .failed(let why):
                    error = "\(p.ref.workspace): " + why
                case .limited(let why, let pause):
                    limited[p.ref.workspace] = pause
                    error = "\(p.ref.workspace): " + why
                case nil, .taken, .timedOut, .fresh, .skipped:
                    break
                }
            }
            DispatchQueue.main.async {
                if let token { self.busy?.end(token) }
                self.lastError = error
                done(error == nil)
            }
        }
    }

    /// The refs of the tracked projects in `keys`, for a request to the daemon.
    func refs(_ keys: [String]) -> [ProjectRef] {
        tracked.filter { keys.contains($0.ref.storeKey) }.map { p in
            var ref = p.ref
            ref.key = p.identifier
            return ref
        }
    }

    /// One forced read by the daemon. The data comes later, in a delta of the mirror.
    private func refreshByDaemon(_ keys: [String], done: @escaping (Bool) -> Void) {
        let projects = refs(keys)
        guard let daemonRead, !projects.isEmpty else { done(true); return }
        let request = VendorRefresh(projects: projects, wait: 20, marks: projects.flatMap { writeMarks($0.storeKey) })
        Task { @MainActor in
            let answer = await daemonRead(request)
            DispatchQueue.main.async {
                let failed = Dictionary(answer.failed.map { ($0.place, $0.error) }, uniquingKeysWith: { a, _ in a })
                for p in projects { self.errors[p.storeKey] = failed[p.storeKey] }
                let ok = answer.done && !projects.contains { failed[$0.storeKey] != nil }
                self.lastError = projects.compactMap { p in failed[p.storeKey].map { "\(p.account.id): \($0)" } }.first
                self.publish(DataChange(.projects, projects: Set(projects.map(\.storeKey)), origin: .user))
                done(ok)
            }
        }
    }

    /// The error of the account that the daemon reads, on each of its projects. Nil clears it.
    func accountError(_ account: AccountID, _ error: String?) {
        let changed = tracked.filter { $0.ref.account == account }.map(\.ref.storeKey).filter { errors[$0] != error }
        guard !changed.isEmpty else { return }
        for k in changed { errors[k] = error }
        publish(DataChange(.projects, projects: Set(changed), origin: .poll))
    }

    /// True while a list read or a comment read runs.
    var reading: Bool { !owner.isEmpty || commentRun != nil }

    /// The actors of the open writes and agent comments of a project. The daemon puts them in its event rows.
    func writeMarks(_ key: String) -> [VendorMark] {
        var out: [String: VendorMark] = [:]
        let snap = snapshots[key]
        for w in localWrites where w.project == key {
            let epics = Set(w.epics.map(\.id.rawValue) + (snap?.epics ?? []).map(\.id.rawValue))
            for id in w.marks {
                out[id] = VendorMark(kind: epics.contains(id) ? .epic : .item, id: id, status: out[id]?.status, actor: w.actor)
            }
            for (id, changes) in w.items {
                for case .status(let status) in changes { out[id] = VendorMark(kind: .item, id: id, status: status, actor: w.actor) }
            }
        }
        let ids = Set((snap?.items ?? []).map(\.id))
        for (id, c) in commentActors where c.until > now() && ids.contains(id) {
            out[id] = VendorMark(kind: .item, id: id, status: out[id]?.status, actor: c.actor)
        }
        return out.values.sorted { $0.id < $1.id }
    }

    /// Forced refresh after a write. A failed read runs again after each wait of `writeRetryWaits`.
    /// A new write of the key starts a new plan. `done` gets the result of the first read only.
    func refreshAfterWrite(_ key: String, priority: CallPriority = .user, done: @escaping (Bool) -> Void = { _ in }) {
        // The daemon does the retries.
        if daemonRead != nil { refresh([key], force: true, priority: priority, done: done); return }
        writeRetryPlans += 1
        let plan = writeRetryPlans
        writeRetry[key] = (plan, 0, priority)
        refresh([key], force: true, priority: priority) { [weak self] ok in
            done(ok)
            self?.retryWriteRefresh(key, plan: plan)
        }
    }

    private func retryWriteRefresh(_ key: String, plan: Int) {
        guard let state = writeRetry[key], state.plan == plan else { return }
        let ws = workspace(of: key)
        let paused = ws.flatMap { cooldown[$0] }.map { $0 > now() } ?? false
        guard errors[key] != nil, !paused, let ws, !client, trackers.tracker(ws) != nil, state.next < writeRetryWaits.count else {
            writeRetry[key] = nil
            return
        }
        let wait = writeRetryWaits[state.next]
        writeRetry[key] = (plan, state.next + 1, state.lane)
        let p = tracked.first { $0.ref.storeKey == key }
        let name = p.map { ENV.trackerName($0.ref.account) } ?? "the tracker"
        APP_LOG.write(LogEntry(level: .warn, area: .sync, job: "\(name) poll", subject: p?.identifier ?? key, host: ws,
                               message: "The read after a write failed. Try \(state.next + 1) of \(writeRetryWaits.count) in \(Int(wait)) s."))
        after(wait, true) { [weak self] in
            guard let self, self.writeRetry[key]?.plan == plan, self.errors[key] != nil else { return }
            self.refresh([key], force: true, priority: state.lane) { [weak self] _ in self?.retryWriteRefresh(key, plan: plan) }
        }
    }

    private struct Hold { let run: Int; let lane: CallPriority }

    private struct Read {
        let run: Int
        let lane: CallPriority
        let force: Bool
        let started: Date
        let task: Task<Void, Never>
        /// Lets the loop of the refresh go on.
        let resume: (ProjectRead?) -> Void
    }

    /// The end of the read of one project in a refresh.
    private enum ProjectRead {
        case fresh(ProjectSnapshot, gone: Set<String>)
        case failed(String)
        case limited(String, pause: TimeInterval)
        /// The read did not run: an other project of the workspace hit the rate limit.
        case skipped
        /// A user refresh took the key during the read.
        case taken
        /// The watchdog let the key go.
        case timedOut
    }

    /// One read of a project: the snapshot, the gone items and the log line. A cancelled read writes no line.
    private static func read(_ client: (any Tracker)?, _ p: ProjectSummary, previous: ProjectSnapshot?, limit: Int,
                             minPause: TimeInterval, noClient: String) async -> ProjectRead {
        let started = Date()
        let line = { (level: LogLevel, msg: String) in
            guard !Task.isCancelled else { return }
            var e = LogEntry(level: level, area: .sync, job: "\(ENV.trackerName(p.ref.account)) poll", subject: p.identifier, host: p.ref.workspace,
                             message: msg, ms: Int(Date().timeIntervalSince(started) * 1000))
            e.verbose = level == .ok ? true : nil
            APP_LOG.write(e)
        }
        guard let client else {
            line(.error, noClient)
            return .failed(noClient)
        }
        switch await Result(awaiting: { try await ProjectStore.snapshot(client, p, limit: limit, previous: previous) }) {
        case .success(let s):
            line(.ok, "\(s.items.count) items")
            return .fresh(s, gone: await ProjectStore.gone(client, previous, s))
        case .failure(let e):
            line(.error, e.message)
            if case .rateLimited(let after) = e {
                return .limited(e.message, pause: max(minPause, after.map { Double($0.components.seconds) } ?? 0))
            }
            return .failed(e.message)
        }
    }

    /// Starts the read of a key in its own task. False when a forced refresh took the key.
    private func startRead(_ key: String, by id: Int, lane: CallPriority, force: Bool, resume: @escaping (ProjectRead?) -> Void,
                           read: @escaping @Sendable () async -> ProjectRead) -> Bool {
        guard owner[key]?.run == id else { return false }
        let task = CallPriority.task(lane) { [self] in
            let r = await read()
            await MainActor.run { self.finishRead(key, by: id, r) }
        }
        reads[key] = Read(run: id, lane: lane, force: force, started: now(), task: task, resume: resume)
        after(maxRead + 1, true) { [weak self] in self?.releaseStuckReads() }
        return true
    }

    /// Ends the read, then lets the loop go on. The answer of a read that was taken or timed out is stale: ignore it.
    private func finishRead(_ key: String, by id: Int, _ r: ProjectRead) {
        guard let read = reads[key], read.run == id else { return }
        reads[key] = nil
        endRead(key, r, by: id, force: read.force, started: read.started)
        read.resume(r)
    }

    /// Cancels the read of a key and lets the loop go on at once. The cancelled task may end later: `finishRead` ignores it.
    private func abandon(_ key: String, _ why: ProjectRead) {
        guard let read = reads.removeValue(forKey: key) else { return }
        read.task.cancel()
        read.resume(why)
    }

    /// Lets go of each key whose read runs longer than `maxRead`.
    func releaseStuckReads() {
        expireLocalWrites()
        let stuck = reads.filter { now().timeIntervalSince($0.value.started) > maxRead }
        for (key, read) in stuck {
            let seconds = Int(now().timeIntervalSince(read.started))
            abandon(key, .timedOut)
            owner[key] = nil
            let p = tracked.first { $0.ref.storeKey == key }
            let name = p.map { ENV.trackerName($0.ref.account) } ?? "the tracker"
            let message = "No answer from \(name) after \(seconds) s. OverSire stopped the read and reads the project again later."
            APP_LOG.write(LogEntry(level: .warn, area: .sync, job: p == nil ? "Tracker poll" : "\(name) poll", subject: p?.identifier ?? key, host: p?.ref.workspace,
                                   message: message, ms: seconds * 1000))
            errors[key] = "No answer from \(name) after \(seconds) s."
            publish(DataChange(.projects, projects: [key]))
            runAgain([key])
        }
        if let run = commentRun, now().timeIntervalSince(run.started) > maxRead {
            let seconds = Int(now().timeIntervalSince(run.started))
            run.task.cancel()
            commentRun = nil
            let p = tracked.first { $0.ref.storeKey == run.key }
            let name = p.map { "\(ENV.trackerName($0.ref.account)) comments" } ?? "Tracker comments"
            APP_LOG.write(LogEntry(level: .warn, area: .sync, job: name, subject: p?.identifier ?? run.key, host: p?.ref.workspace,
                                   message: "No answer from \(p.map { ENV.trackerName($0.ref.account) } ?? "the tracker") after \(seconds) s. OverSire stopped the comment read.", ms: seconds * 1000))
        }
        pumpComments()
    }

    /// A page shows this project. A snapshot older than `viewMaxAge` is read again as a user call.
    func viewed(_ key: String) {
        releaseStuckReads()
        guard tracked.contains(where: { $0.ref.storeKey == key }) else { return }
        if owner[key]?.lane == .user || againUser.contains(key) { return }
        let age = snapshots[key].map { now().timeIntervalSince($0.fetchedAt) } ?? .infinity
        guard age > viewMaxAge else { return }
        refresh([key], force: true, priority: .user) { _ in }
    }

    /// The Mac woke and the network is up. The project in view reads first as a user call, then all the others in the background.
    func wake(first: String?) {
        releaseStuckReads()
        if let first, tracked.contains(where: { $0.ref.storeKey == first }) {
            refresh([first], force: true, priority: .user) { _ in }
        }
        refresh(tracked.map(\.ref.storeKey), force: false) { _ in }
    }

    /// The store key of the tracked project with this identifier.
    func key(identifier: String) -> String? {
        tracked.first { $0.identifier.uppercased() == identifier.uppercased() }?.ref.storeKey
    }

    /// A snapshot by store key or by identifier. A tracked project wins: it gives nil while it loads.
    /// With no tracked project of that identifier, the newest snapshot wins.
    func snapshot(_ key: String) -> ProjectSnapshot? {
        if let exact = snapshots[key] { return exact }
        if let tracked = self.key(identifier: key) { return snapshots[tracked] }
        return snapshots.filter { $0.value.summary.identifier.caseInsensitiveCompare(key) == .orderedSame }
            .max { ($0.value.fetchedAt, $0.key) < ($1.value.fetchedAt, $1.key) }?.value
    }

    /// The projects by the age of their snapshot, the oldest first. A project with no snapshot goes first. Ties keep the order.
    static func oldestFirst(_ projects: [ProjectSummary], snapshots: [String: ProjectSnapshot]) -> [ProjectSummary] {
        projects.enumerated().sorted { a, b in
            let x = snapshots[a.element.ref.storeKey]?.fetchedAt ?? .distantPast
            let y = snapshots[b.element.ref.storeKey]?.fetchedAt ?? .distantPast
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
    }

    /// Keeps the read, lets the key go and runs the forced refreshes that came during the read.
    private func endRead(_ key: String, _ read: ProjectRead, by id: Int, force: Bool, started: Date?) {
        guard owner[key]?.run == id else { return }
        owner[key] = nil
        reads[key] = nil
        var projects: Set<String> = force ? [key] : []
        var changed = Set<String>(), changedIds = Set<String>()
        switch read {
        case .fresh(var snap, let gone):
            // A prune can come while the read runs.
            guard tracked.contains(where: { $0.ref.storeKey == key }) else { break }
            let prior = snapshots[key]
            snap = ProjectStore.carried(snap, from: prior)
            let covered = started.map { s in localWrites.filter { $0.project == key && $0.at <= s } } ?? []
            let kept = keep(key, snap, after: prior, gone: gone, covered: covered, rows: true)
            changed = kept.keys
            changedIds = kept.ids
            if kept.drew { projects.insert(key) }
            let away = kept.away
            queueComments(key, prior: away ? nil : prior, started: started)
        case .failed(let why):
            errors[key] = why
        case .limited(let why, let pause):
            errors[key] = why
            if let ws = workspace(of: key) { cooldown[ws] = now().addingTimeInterval(pause) }
            fallthrough
        case .skipped:
            if let end = workspace(of: key).flatMap({ cooldown[$0] }) { later(key, at: end) }
        case .taken, .timedOut:
            break
        }
        relations.refresh(changed: changed, ids: changedIds)
        publish(projects.isEmpty ? nil : DataChange([.projects, .intake], projects: projects, origin: force ? .user : .poll))
        runAgain([key])
        pumpComments()
    }

    /// Keeps a new read of a tracked project, from the tracker or from the daemon. `base` is the read before it, and `covered`
    /// are the writes that this read shows. `keys` and `ids` name the items that moved. `drew`: the view changed.
    private func keep(_ key: String, _ snap: ProjectSnapshot, after base: ProjectSnapshot?, gone: Set<String>, covered: [LocalWrite],
                      rows: Bool) -> (drew: Bool, keys: Set<String>, ids: Set<String>, away: Bool) {
        errors[key] = nil
        let old = Dictionary((base?.items ?? []).map { ($0.id, $0.activityAt) }, uniquingKeysWith: { a, _ in a })
        let moved = snap.items.filter { old[$0.id] != $0.activityAt }
        let ids = Set(moved.map(\.id))
        let away = base.map { now().timeIntervalSince($0.fetchedAt) > awayAfter } ?? false
        let snap = away ? ProjectStore.settled(snap) : snap
        let before = digest(of: key)
        absorb(snap, gone: gone, away: away ? ids : nil, rows: rows)
        drop(covered)
        relations.forget(project: key, keeping: Set(snap.items.map { $0.key.uppercased() } + (snap.index ?? []).compactMap { $0.key?.uppercased() }))
        save()
        return (before != digest(of: key), Set(moved.map(\.key)), ids, away)
    }

    /// True while comment reads wait or run.
    var commentsPending: Bool { commentRun != nil || !commentOrder.isEmpty }

    /// Picks the items for the comment read after a list read. A first read and a read after a long break pick none.
    private func queueComments(_ key: String, prior: ProjectSnapshot?, started: Date?) {
        guard let prior, let snap = snapshots[key] else {
            commentWant[key] = nil
            commentAny[key] = nil
            commentQueue[key] = nil
            return
        }
        let live = isLive(key)
        let named = commentWant.removeValue(forKey: key) ?? []
        var anyComment = false
        if let at = commentAny[key], let started, at <= started {
            anyComment = true
            commentAny[key] = nil
        }
        let t = ProjectStore.commentTargets(old: prior, new: snap, live: live, named: named, anyComment: anyComment, cap: commentCap)
        if !t.read.isEmpty {
            commentQueue[key, default: []].formUnion(t.read)
            if !commentOrder.contains(key) { commentOrder.append(key) }
        }
        if live && !t.rest.isEmpty { commentWant[key] = Set(t.rest) }
    }

    /// Reads the comments of the queued items, one project at a time, when no list read holds a key.
    private func pumpComments() {
        guard commentRun == nil, owner.isEmpty, !hold, daemonRead == nil else { return }
        while !commentOrder.isEmpty {
            let key = commentOrder.removeFirst()
            guard let ids = commentQueue.removeValue(forKey: key), let snap = snapshots[key],
                  tracked.contains(where: { $0.ref.storeKey == key }),
                  let client = trackers.tracker(snap.summary.ref.workspace) else { continue }
            let live = isLive(key)
            let targets = snap.items.filter { ids.contains($0.id) && (live || $0.commentsDue) }
                .sorted { $0.activityAt > $1.activityAt }.prefix(commentCap)
                .compactMap { i in i.ref(in: snap.summary.ref).map { (id: i.id, at: i.activityAt, ref: $0) } }
            if targets.isEmpty { continue }
            let summary = snap.summary
            commentRuns += 1
            let id = commentRuns
            let task = CallPriority.task(.background) { [weak self] in
                guard let self = self else { return }
                let r = await ProjectStore.readComments(client, summary, targets)
                await MainActor.run {
                    guard self.commentRun?.id == id else { return }
                    self.commentRun = nil
                    self.mergeComments(key, r)
                    self.pumpComments()
                }
            }
            commentRun = (id, key, now(), task)
            after(maxRead + 1, true) { [weak self] in self?.releaseStuckReads() }
            return
        }
    }

    /// One comment call for each item. A failed call leaves its item due. A rate limit stops the read.
    private static func readComments(_ t: any Tracker, _ p: ProjectSummary,
                                     _ targets: [(id: String, at: Date, ref: ItemRef)]) async -> [String: (at: Date, comments: [Comment])] {
        let started = Date()
        var out: [String: (at: Date, comments: [Comment])] = [:]
        var limited = false
        for target in targets {
            guard !Task.isCancelled else { break }
            do { out[target.id] = (target.at, try await t.comments(target.ref)) } catch ProviderError.rateLimited {
                limited = true
                break
            } catch {}
        }
        var e = LogEntry(level: limited ? .warn : .ok, area: .sync, job: "\(ENV.trackerName(p.ref.account)) comments", subject: p.identifier, host: p.ref.workspace,
                         message: limited ? "\(ENV.trackerName(p.ref.account)) limits the rate. Read \(out.count) of \(targets.count) items."
                                          : "\(out.count) of \(targets.count) items",
                         ms: Int(Date().timeIntervalSince(started) * 1000))
        e.verbose = limited ? nil : true
        APP_LOG.write(e)
        return out
    }

    /// Applies a comment read to the current snapshot. The change goes through `absorb`: feed lines, notifications and event rows.
    private func mergeComments(_ key: String, _ read: [String: (at: Date, comments: [Comment])]) {
        guard tracked.contains(where: { $0.ref.storeKey == key }), let cur = polled[key] ?? snapshots[key],
              let merged = ProjectStore.merged(cur, read) else { return }
        let before = digest(of: key)
        absorb(merged)
        read.keys.forEach { commentActors[$0] = nil }
        save()
        if before != digest(of: key) { publish(DataChange(.projects, projects: [key], origin: .poll)) }
    }

    /// The forced refreshes that came during the refresh of `keys`: one more run for all of them.
    private func runAgain(_ keys: [String]) {
        let next = keys.filter { again[$0] != nil }
        guard !next.isEmpty else { return }
        let waiters = next.flatMap { again.removeValue(forKey: $0) ?? [] }
        let lane: CallPriority = next.contains { againUser.contains($0) } ? .user : .background
        againUser.subtract(next)
        refresh(next, force: true, priority: lane) { ok in waiters.forEach { $0(ok) } }
    }

    private func workspace(of key: String) -> String? { tracked.first { $0.ref.storeKey == key }?.ref.workspace }

    private func account(of key: String) -> AccountID? { tracked.first { $0.ref.storeKey == key }?.ref.account }

    /// Events reach the project: the cloud pushes its webhooks, or its account has a live feed. Then it does not poll.
    func isLive(_ key: String) -> Bool {
        (liveKeys.contains(key) && relayIsLive()) || account(of: key).map(feedIsLive) == true
    }

    /// For the header chip. It keeps the Plane chip as it is.
    func showsLive(_ key: String) -> Bool {
        liveKeys.contains(key) || account(of: key).map(feedIsLive) == true
    }

    /// A feed went up or down: the headers draw again.
    func feedLiveChanged() { publish(DataChange(.projects, origin: .event)) }

    /// Refreshes the key at `at`. Keys with the same time share one refresh.
    private func later(_ key: String, at: Date) {
        if waiting.values.contains(where: { $0.contains(key) }) { return }
        if waiting[at] != nil { waiting[at]?.insert(key); return }
        waiting[at] = [key]
        after(max(0, at.timeIntervalSince(now())), true) { [weak self] in
            guard let self, let keys = self.waiting.removeValue(forKey: at) else { return }
            self.refresh(Array(keys), force: false) { _ in }
        }
    }

    // A nil project means all tracked projects of the workspace. No events means all.
    func refreshForEvents(_ events: [(workspace: String, project: String?)], comments: [CommentHint] = [],
                          done: @escaping (Bool) -> Void) {
        let keys = tracked.map(\.ref).filter { ref in
            events.isEmpty || events.contains { $0.workspace == ref.workspace && ($0.project == nil || $0.project == ref.id) }
        }.map(\.storeKey)
        if keys.isEmpty { done(true); return }
        if let daemonRead {
            let request = VendorRefresh(projects: refs(keys), hint: true)
            Task { @MainActor in
                _ = await daemonRead(request)
                DispatchQueue.main.async { done(true) }
            }
            return
        }
        for hint in comments {
            for ref in tracked.map(\.ref) where ref.workspace == hint.workspace && ref.id == hint.project {
                if let item = hint.item { commentWant[ref.storeKey, default: []].insert(item) } else if commentAny[ref.storeKey] == nil {
                    commentAny[ref.storeKey] = now()
                }
            }
        }
        // Both Macs get the same cloud events. The Mac that does not lead waits, so the two do not load at once.
        guard leads() else {
            let at = now().addingTimeInterval(otherMacDelay)
            for k in keys { later(k, at: at) }
            done(true)
            return
        }
        refresh(keys, force: true, done: done)
    }

    /// The comments of an item from its tracker, on the main thread.
    func comments(key: String, done: @escaping (Result<[Comment], ProviderError>) -> Void) {
        if remote != nil {
            remoteRead("comments", ["item": .string(key)], done: done)
            return
        }
        guard let found = item(key: key), let client = trackers.tracker(found.snap.summary.ref.workspace),
              let ref = found.item.ref(in: found.snap.summary.ref) else {
            done(.failure(.notFound))
            return
        }
        CallPriority.task(.user) {
            let r = await Result(awaiting: { try await client.comments(ref) })
            DispatchQueue.main.async { done(r) }
        }
    }

    func timeline(itemId: String, done: @escaping ([ActivityEntry]) -> Void) {
        timelineRead(itemId: itemId) { done((try? $0.get()) ?? []) }
    }

    /// The timeline of an item. A failure comes only from the source app of a client. A local failure gives no entries.
    func timelineRead(itemId: String, done: @escaping (Result<[ActivityEntry], ProviderError>) -> Void) {
        guard let found = item(itemId) else { done(.success([])); return }
        let client = trackers.tracker(found.snap.summary.ref.workspace)
        guard client != nil || remote != nil else { done(.success([])); return }
        let stamp = isoFmt.string(from: found.item.activityAt)
        let cacheKey = itemId + "|" + stamp
        if let hit = timelineCache[cacheKey] { done(.success(hit.entries)); return }
        guard let ref = found.item.ref(in: found.snap.summary.ref) else { done(.success([])); return }
        if timelineWaiters[cacheKey] != nil { timelineWaiters[cacheKey]?.append(done); return }
        timelineWaiters[cacheKey] = [done]
        let projectKey = found.key
        let states = found.snap.statusOptions
        let current = found.snap.option(found.item.statusOptionId)?.name
        let remote = self.remote
        CallPriority.task(.user) { [weak self] in
            let result: Result<[ActivityEntry], ProviderError>
            if remote != nil {
                result = await self?.remoteRows("timeline", ["item": .string(itemId)]) ?? .failure(.notFound)
            } else if let client {
                result = await Result(awaiting: { try await ProjectStore.timeline(client, ref, statuses: states, current: current) })
            } else {
                result = .success([])
            }
            guard let self else { return }
            DispatchQueue.main.async {
                let waiters = self.timelineWaiters.removeValue(forKey: cacheKey) ?? []
                let out: Result<[ActivityEntry], ProviderError>
                if case .success(let list) = result {
                    let entries: [ActivityEntry] = list.suffix(200).map { e in
                        var c = e
                        c.projectKey = projectKey
                        c.itemId = itemId
                        c.unread = self.isUnread(c)
                        return c
                    }
                    self.timelineCache[cacheKey] = (stamp, entries)
                    out = .success(entries)
                } else if remote != nil, case .failure(let e) = result {
                    out = .failure(e)
                } else {
                    out = .success([])
                }
                waiters.forEach { $0(out) }
                if case .success = out { self.publish(DataChange(.projects, projects: [projectKey])) }
            }
        }
    }

    /// Asks the source app for a read. The source gives `{"rows": …}`. `done` runs on the main thread.
    private func remoteRead<T: Codable & Sendable>(_ what: String, _ args: [String: JSONValue], done: @escaping (Result<T, ProviderError>) -> Void) {
        Task { [weak self] in
            let r: Result<T, ProviderError> = await self?.remoteRows(what, args) ?? .failure(.notFound)
            await MainActor.run { done(r) }
        }
    }

    func remoteRows<T: Codable & Sendable>(_ what: String, _ args: [String: JSONValue]) async -> Result<T, ProviderError> {
        guard let remote else { return .failure(.notFound) }
        do {
            let data = try await remote(what, .object(args))
            return .success(try MirrorCodec.value(MirrorRows<T>.self, from: data).rows)
        } catch let e as ProviderError {
            return .failure(e)
        } catch {
            return .failure(.vendor(code: "remote", message: error.localizedDescription))
        }
    }

    func activity(limit: Int, project: String?) -> [ActivityEntry] {
        Array(activityCache.lazy.filter { project == nil || $0.projectKey == project }.prefix(limit).map { e in
            var c = e
            c.unread = self.isUnread(e)
            return c
        })
    }

    // The menu icon and each list row ask this, so it must be cheap.
    private func unreadRows() -> (count: Int, items: Set<String>) {
        if let unread { return unread }
        var n = 0, items = Set<String>()
        for e in activityCache.prefix(500) where isUnread(e) && !e.itemId.isEmpty {
            n += 1
            items.insert(e.itemId)
        }
        unread = (n, items)
        return (n, items)
    }

    private func isUnread(_ e: ActivityEntry) -> Bool {
        !readActivity.contains(e.id) && !(key(of: e).map(marks.isRead) ?? false)
    }

    private func key(of e: ActivityEntry) -> String? { e.itemKey ?? ActivityEntry.key(inURL: e.url) ?? item(e.itemId)?.item.key }

    func unreadCount() -> Int { unreadRows().count }

    func isUnread(itemId: String) -> Bool { unreadRows().items.contains(itemId) }

    /// The user opened or read an item. Its notices go.
    var onSeen: ((_ itemId: String?, _ key: String?) -> Void)?

    func seen(key: String) {
        let found = item(key: key)?.item
        onSeen?(found?.id, found?.key ?? key)
    }

    func seen(itemId: String) { onSeen?(itemId, item(itemId)?.item.key) }

    func markRead(itemId: String) {
        guard !itemId.isEmpty else { return }
        // An item that is read already also clears its notices.
        seen(itemId: itemId)
        let key = item(itemId)?.item.key ?? activityCache.first { $0.itemId == itemId }.flatMap(key(of:))
        guard let key, marks.read(key, at: now()) else { return }
        unread = nil
        publish(DataChange(.projects, origin: .user))
    }

    func markActivityRead(_ id: String) {
        guard readActivity.insert(id).inserted else { return }
        save()
        publish(DataChange(.projects, origin: .user))
    }

    /// Refuses to close a parent with open sub-items, unless `force` (OVERSIRE-396).
    func setStatus(itemId: String, optionId: String, force: Bool = false, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        if !force, refusesClose(itemId, to: optionId) { done(false); return }
        let before = item(itemId)
        let done = { [events] (ok: Bool) in
            if ok, let b = before { events.stateSet(b.item, in: b.snap, to: optionId, actor: actor) }
            done(ok)
        }
        write(itemId, by: actor, failure: "Could not change the status", patch: [.status(optionId)], done: done) { c, ref in
            try await c.update(ref, ItemPatch(status: optionId))
        }
    }

    func tracker(of p: ProjectRef) -> (any Tracker)? { trackers.tracker(p.workspace) }

    /// The web page of the intake of a project. A client reads it from the catalog. The page of the project is the fallback.
    func intakeURL(of snap: ProjectSnapshot) -> String {
        let ref = snap.summary.ref
        if let catalog {
            return catalog.projects.first { $0.summary.ref.storeKey == ref.storeKey }?.intakeURL ?? snap.summary.url
        }
        return (tracker(of: ref) as? any IntakePage)?.intakeURL(ref) ?? snap.summary.url
    }

    /// `labelNames`: the names of `patch.labels`. The view shows them until the next read.
    func update(itemId: String, _ patch: ItemPatch, failure: String, by actor: EventActor = .user, labelNames: [String]? = nil,
                done: @escaping (Bool) -> Void) {
        if refusesClose(itemId, to: patch.status) { done(false); return }
        var local = item(itemId).map { ProjectStore.localChanges(patch, in: $0.snap) } ?? []
        if let labelNames { local.append(.labels(labelNames)) }
        write(itemId, by: actor, failure: failure, patch: local, done: done) { c, ref in
            try await c.update(ref, patch)
        }
    }

    // The labels of the project and the members of the workspace, for the item window menus.
    func options(projectKey: String, done: @escaping (ItemOptions) -> Void) {
        if let hit = optionCache[projectKey], -hit.at.timeIntervalSinceNow < 600 { done(hit.options); return }
        if remote != nil {
            remoteRead("options", ["project": .string(projectKey)]) { [weak self] (r: Result<ItemOptions, ProviderError>) in
                guard case .success(let o) = r else { done(ItemOptions(labels: [], members: [])); return }
                self?.optionCache[projectKey] = (o, Date())
                done(o)
            }
            return
        }
        guard let snap = snapshots[projectKey], let client = trackers.tracker(snap.summary.ref.workspace) else {
            done(ItemOptions(labels: [], members: []))
            return
        }
        let project = snap.summary.ref
        CallPriority.task(.user) { [weak self] in
            let labels = (try? await (client as? any LabelManaging)?.labels(project)) ?? []
            let names = await (client as? any MemberListing)?.memberNames() ?? [:]
            let members = names.map { StatusOption(id: $0.key, name: $0.value, color: "") }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            let options = ItemOptions(labels: labels, members: members)
            DispatchQueue.main.async {
                self?.optionCache[projectKey] = (options, Date())
                done(options)
            }
        }
    }

    /// The name of a person id. It reads the cached member list and makes no call. A miss gives nil,
    /// reads the list one time, then posts a change for the project.
    func memberName(_ id: String, projectKey: String) -> String? {
        if let snap = snapshots[projectKey], snap.meId == id, let me = snap.me { return me }
        if let hit = optionCache[projectKey] { return hit.options.members.first { $0.id == id }?.name }
        guard membersAsked.insert(projectKey).inserted else { return nil }
        options(projectKey: projectKey) { [weak self] _ in self?.publish(DataChange(.projects, projects: [projectKey])) }
        return nil
    }

    func comment(itemId: String, body: String, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        // The comment row comes later, from the comment read. The mark waits for it.
        if actor.type != .human { commentActors[itemId] = (actor, now().addingTimeInterval(commentMarkTTL)) }
        let done = { [weak self] (ok: Bool) in
            if !ok { self?.commentActors[itemId] = nil }
            done(ok)
        }
        write(itemId, by: actor, failure: "Could not post the comment", done: done) { c, ref in
            try await c.comment(ref, markdown: body)
        }
    }

    /// One write for the title, the body, the dates and the estimate of the patch.
    func edit(itemId: String, _ patch: ItemPatch, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        let before = item(itemId)
        let local = before.map { ProjectStore.localChanges(patch, in: $0.snap) } ?? []
        let done = { [events] (ok: Bool) in
            if ok, let b = before { events.edited(b.item, in: b.snap, patch: patch, by: actor) }
            done(ok)
        }
        write(itemId, by: actor, failure: nil, patch: local, done: done) { c, ref in
            try await c.update(ref, patch)
        }
    }

    /// The fields of one item from the tracker, not from the snapshot. The editor reads it before a save.
    /// A loaded item, or an index stub past the item limit. A stub uses the project URL: the tracker reads by id.
    private func readTarget(_ key: String) -> (ProjectSnapshot, ItemRef)? {
        if let found = item(key: key) { return found.item.ref(in: found.snap.summary.ref).map { (found.snap, $0) } }
        let k = key.uppercased()
        for snap in snapshots.values {
            guard let s = snap.index?.first(where: { $0.key?.uppercased() == k }), let url = URL(string: snap.summary.url) else { continue }
            return (snap, ItemRef(project: snap.summary.ref, id: s.id, key: s.key ?? key, url: url))
        }
        return nil
    }

    func readItem(key: String, done: @escaping (Result<Item, ProviderError>) -> Void) {
        if remote != nil {
            remoteRead("item", ["item": .string(key)], done: done)
            return
        }
        guard let (snap, ref) = readTarget(key), let client = trackers.tracker(snap.summary.ref.workspace) else { done(.failure(.notFound)); return }
        CallPriority.task(.user) {
            let r = await Result(awaiting: { try await Self.item(client, ref) })
            DispatchQueue.main.async { done(r) }
        }
    }

    func relate(itemId: String, _ patch: RelationPatch, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        write(itemId, by: actor, failure: nil, done: done) { c, ref in
            guard let r = c as? any RelationManaging else { throw ProviderError.unsupported(.relations) }
            try await r.apply(patch, to: ref)
        }
    }

    /// Adds a link to the item. A failure sets `lastError` to the message of the tracker.
    func addLink(itemId: String, url: URL, title: String, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        write(itemId, by: actor, failure: nil, done: done) { c, ref in
            guard let l = c as? any LinkManaging else { throw ProviderError.unsupported(.links) }
            try await l.addLink(ref, url: url, title: title)
        }
    }

    /// Uploads a file to the item and gives the attachment id. It does not refresh the project.
    func attach(itemId: String, _ file: AttachmentUpload, done: @escaping (Result<String, ProviderError>) -> Void) {
        guard let found = item(itemId), let ref = found.item.ref(in: found.snap.summary.ref) else { done(.failure(.notFound)); return }
        attach(file, to: ref, done: done)
    }

    /// Uploads a file to an item that the store may not hold yet, for example a new intake item. Home only.
    func attach(_ file: AttachmentUpload, to ref: ItemRef, done: @escaping (Result<String, ProviderError>) -> Void) {
        guard let client = trackers.tracker(ref.project.workspace) else { done(.failure(.notFound)); return }
        CallPriority.task(.user) {
            let r = await Result(awaiting: {
                guard let a = client as? any AttachmentUploading else { throw ProviderError.unsupported(.attachments) }
                return try await a.attach(file, to: ref)
            })
            DispatchQueue.main.async { done(r) }
        }
    }

    /// Makes an intake item. The poll shows it. Home only: a client runs `intake.create`.
    func createIntake(_ d: ItemDraft, projectKey: String, by actor: EventActor = .user,
                      done: @escaping (Result<(item: ItemRef, intake: IntakeItem), ProviderError>) -> Void) {
        guard let snap = snapshot(projectKey), let client = trackers.tracker(snap.summary.ref.workspace) else { done(.failure(.notFound)); return }
        let project = snap.summary.ref
        CallPriority.task(.user) {
            let r = await Result(awaiting: {
                guard let t = client as? any IntakeCreating else { throw ProviderError.unsupported(.intakeCreate) }
                return try await t.createIntake(d, in: project)
            })
            DispatchQueue.main.async {
                if actor.type != .human, case .success(let made) = r {
                    self.record(LocalWrite(project: project.storeKey, at: self.now(), marks: [made.item.id], items: [:], epics: []), by: actor)
                }
                done(r)
            }
        }
    }

    /// The labels of a project.
    func labels(projectKey: String, done: @escaping (Result<[StatusOption], ProviderError>) -> Void) {
        if remote != nil { remoteRead("labels", ["project": .string(projectKey)], done: done); return }
        guard let snap = snapshot(projectKey), let client = trackers.tracker(snap.summary.ref.workspace) else { done(.failure(.notFound)); return }
        let project = snap.summary.ref
        CallPriority.task(.user) {
            let r = await Result(awaiting: {
                guard let l = client as? any LabelManaging else { throw ProviderError.unsupported(.labels) }
                return try await l.labels(project)
            })
            DispatchQueue.main.async { done(r) }
        }
    }

    /// The links of an item. A tracker with no links, or a failed read, gives none.
    func links(itemId: String, done: @escaping ([URL]) -> Void) {
        if remote != nil {
            remoteRead("links", ["item": .string(itemId)]) { (r: Result<[URL], ProviderError>) in done((try? r.get()) ?? []) }
            return
        }
        guard let found = item(itemId), let client = trackers.tracker(found.snap.summary.ref.workspace) as? any LinkManaging,
              let ref = found.item.ref(in: found.snap.summary.ref) else { done([]); return }
        CallPriority.task(.user) {
            let urls = (try? await client.links(ref)) ?? []
            DispatchQueue.main.async { done(urls) }
        }
    }

    /// The tracker settings of a project, and the fields that the tracker can change.
    func projectSettings(projectKey: String, done: @escaping (Result<ProjectSettingsRead, ProviderError>) -> Void) {
        if remote != nil { remoteRead("projectSettings", ["project": .string(projectKey)], done: done); return }
        guard let snap = snapshot(projectKey), let client = trackers.tracker(snap.summary.ref.workspace) else { done(.failure(.notFound)); return }
        let project = snap.summary.ref
        CallPriority.task(.user) {
            let r = await Result(awaiting: {
                guard let t = client as? any ProjectSettingsReading else { throw ProviderError.unsupported(.projectSettings) }
                let editable = (t as? any ProjectSettingsEditing)?.editableSettings ?? []
                return ProjectSettingsRead(settings: try await t.settings(project), editable: editable)
            })
            DispatchQueue.main.async { done(r) }
        }
    }

    /// The uploaded files of an item.
    func attachments(of ref: ItemRef, done: @escaping (Result<[ItemAttachment], ProviderError>) -> Void) {
        if remote != nil {
            remoteRead("attachments", ["ref": (try? MirrorCodec.body(ref)) ?? .null], done: done)
            return
        }
        guard let t = attachmentReader(ref) else { done(.failure(.unsupported(.attachmentsRead))); return }
        CallPriority.task(.user) {
            let r = await Result(awaiting: { try await t.attachments(of: ref) })
            DispatchQueue.main.async { done(r) }
        }
    }

    /// A signed download link of an uploaded file.
    func attachmentLink(_ a: ItemAttachment, of ref: ItemRef, done: @escaping (Result<URL, ProviderError>) -> Void) {
        if remote != nil {
            let args: [String: JSONValue] = ["ref": (try? MirrorCodec.body(ref)) ?? .null, "attachment": (try? MirrorCodec.body(a)) ?? .null]
            remoteRead("attachmentLink", args) { (r: Result<String, ProviderError>) in
                done(r.flatMap { s in URL(string: s).map { .success($0) } ?? .failure(.decoding("The link of the file is not a URL.")) })
            }
            return
        }
        guard let t = attachmentReader(ref) else { done(.failure(.unsupported(.attachmentsRead))); return }
        CallPriority.task(.user) {
            let r = await Result(awaiting: { try await t.attachmentURL(a, of: ref) })
            DispatchQueue.main.async { done(r) }
        }
    }

    private func attachmentReader(_ ref: ItemRef) -> (any AttachmentReading)? {
        guard let t = tracker(of: ref.project), t.capabilities.contains(.attachmentsRead) else { return nil }
        return t as? any AttachmentReading
    }

    /// True when the tracker of the project has the capability.
    func has(_ c: Capability, in snap: ProjectSnapshot) -> Bool {
        if let catalog {
            return catalog.projects.first { $0.summary.ref.storeKey == snap.summary.ref.storeKey }?.capabilities.contains(c) ?? false
        }
        return tracker(of: snap.summary.ref)?.capabilities.contains(c) ?? false
    }

    /// A nil epic removes the item from its epic.
    func setEpic(_ epic: EpicID?, itemId: String, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        write(itemId, by: actor, markHuman: true, failure: nil, patch: [.epic(epic)], done: done) { c, ref in
            guard let t = c as? any EpicTracking else { throw ProviderError.unsupported(.epics) }
            try await t.setEpic(epic, for: ref)
        }
    }

    func createEpic(_ d: EpicDraft, projectKey: String, by actor: EventActor = .user, done: @escaping (Result<Epic, ProviderError>) -> Void) {
        epicCall(projectKey, actor: actor, done: done) { t, snap in try await t.createEpic(d, in: snap.summary.ref) }
    }

    func updateEpic(_ e: Epic, _ patch: EpicPatch, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        epicCall(e.project.storeKey, actor: actor, done: { done($0.isOk) }) { t, _ in try await t.updateEpic(e, patch) }
    }

    /// Posts an epic update. The result keeps the new health on the epic until the refresh.
    func postEpicUpdate(_ e: Epic, health: EpicHealth?, note: String, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        epicCall(e.project.storeKey, actor: actor, done: { done($0.isOk) }) { t, _ in
            guard let u = t as? any EpicUpdating else { throw ProviderError.unsupported(.epicHealth) }
            try await u.postUpdate(e, health: health, markdown: note)
            var out = e
            if let health { out.health = health }
            return out
        }
    }

    /// One epic write. It answers when the tracker answers. A user refresh follows and names `actor` in the epic rows.
    /// A failure sets `lastError`.
    private func epicCall(_ key: String, actor: EventActor, done: @escaping (Result<Epic, ProviderError>) -> Void,
                          _ op: @escaping @Sendable (any EpicTracking, ProjectSnapshot) async throws -> Epic) {
        guard let snap = snapshots[key], let client = trackers.tracker(snap.summary.ref.workspace) else {
            lastError = "OverSire has no loaded project \(key)."
            done(.failure(.unauthorized))
            return
        }
        CallPriority.task(.user) { [weak self] in
            let result = await Result(awaiting: {
                guard let t = client as? any EpicTracking else { throw ProviderError.unsupported(.epics) }
                return try await op(t, snap)
            })
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let epic):
                    self.record(LocalWrite(project: key, at: self.now(), marks: [epic.id.rawValue], items: [:], epics: [epic]), by: actor)
                case .failure(let e):
                    self.lastError = e.message
                }
                done(result)
                self.refreshAfterWrite(key)
            }
        }
    }

    /// An epic of a project, by store key or identifier.
    func epic(_ projectKey: String, _ id: EpicID) -> (snap: ProjectSnapshot, epic: Epic)? {
        guard let snap = snapshot(projectKey), let epic = snap.epic(id) else { return nil }
        return (snap, epic)
    }

    /// All epics of all loaded projects.
    var allEpics: [(snap: ProjectSnapshot, epic: Epic)] {
        snapshots.values.sorted { $0.summary.identifier < $1.summary.identifier }.flatMap { s in (s.epics ?? []).map { (s, $0) } }
    }

    /// The short IDs of all loaded epics. One short ID means one epic on this Mac.
    var epicShortIDs: EpicShortIDs { EpicShortIDs(allEpics.map(\.epic)) }

    func assignMe(itemId: String, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        write(itemId, by: actor, failure: "Could not assign the item", done: done) { c, ref in try await ProjectStore.assignMe(c, ref) }
    }

    // The first "in progress" state, plus assign me. A project without such a state only assigns.
    func start(itemId: String, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        guard let found = item(itemId) else { done(false); return }
        let progress = found.snap.statusOptions.first { $0.category == .progress }
        let current = found.item.statusOptionId
        let done = { [events] (ok: Bool) in
            if ok, let progress, current != progress.id { events.stateSet(found.item, in: found.snap, to: progress.id, actor: actor) }
            done(ok)
        }
        let patch: [LocalChange] = progress.flatMap { current != $0.id ? [.status($0.id)] : nil } ?? []
        write(itemId, by: actor, failure: nil, patch: patch, done: done) { c, ref in
            if let progress, current != progress.id { try await c.update(ref, ItemPatch(status: progress.id)) }
            try await ProjectStore.assignMe(c, ref)
        }
    }

    // Sets each sub-item to the first completed state, with a comment. It answers, then reloads once.
    // A sub-item that is not loaded uses the parent URL: the tracker writes by id.
    func closeSubItems(_ ids: [String], parentId: String, done: @escaping (Bool) -> Void) {
        guard let found = item(parentId), let client = trackers.tracker(found.snap.summary.ref.workspace),
              let parent = found.item.ref(in: found.snap.summary.ref),
              let state = found.snap.firstState(group: "completed", else: .done) else { done(false); return }
        let snap = found.snap
        let refs = ids.map { id in
            snap.items.first { $0.id == id }?.ref(in: snap.summary.ref)
                ?? ItemRef(project: snap.summary.ref, id: id, key: "", url: parent.url)
        }
        let body = "OverSire closed this sub-item with its parent \(found.item.key)."
        ids.forEach { suppressNotify.insert($0) }
        CallPriority.task(.user) { [weak self] in
            var failed = 0
            var worked: [String] = []
            for ref in refs {
                do {
                    try await client.update(ref, ItemPatch(status: state.id))
                    worked.append(ref.id)
                    try? await client.comment(ref, markdown: body)
                } catch { failed += 1 }
            }
            let closed = worked
            DispatchQueue.main.async {
                guard let self = self else { return }
                if failed > 0 { self.lastError = "Could not close \(failed) of \(refs.count) sub-items" }
                self.record(LocalWrite(project: found.key, at: self.now(), marks: [], items: Dictionary(uniqueKeysWithValues: closed.map { ($0, [.status(state.id)]) }), epics: []))
                done(failed == 0)
                self.refreshAfterWrite(found.key)
            }
        }
    }

    // Sets the item and its open sub-items at all levels to the status. It answers, then reloads once (OVERSIRE-372).
    // A sub-item that is not loaded uses the parent URL: the tracker writes by id.
    // row: false leaves the item.state_changed row to the caller.
    func setStatusWithSubItems(itemId: String, optionId: String, by actor: EventActor = .user, row: Bool = true, done: @escaping (Bool) -> Void) {
        guard let found = item(itemId), let client = trackers.tracker(found.snap.summary.ref.workspace),
              let parent = found.item.ref(in: found.snap.summary.ref),
              let state = found.snap.option(optionId) else { done(false); return }
        let snap = found.snap
        let ids = [found.item.id] + snap.openDescendants(of: found.item.id)
        let refs = ids.map { id in
            snap.items.first { $0.id == id }?.ref(in: snap.summary.ref) ?? ItemRef(project: snap.summary.ref, id: id, key: "", url: parent.url)
        }
        ids.forEach { suppressNotify.insert($0) }
        CallPriority.task(.user) { [weak self] in
            var failed = 0
            var worked: [String] = []
            for ref in refs {
                do {
                    try await client.update(ref, ItemPatch(status: optionId))
                    worked.append(ref.id)
                } catch { failed += 1 }
            }
            let changed = worked
            DispatchQueue.main.async {
                guard let self = self else { return }
                if failed > 0 { self.lastError = "Could not set \(failed) of \(refs.count) items to \(state.name)" }
                else if row { self.events.stateSet(found.item, in: snap, to: optionId, actor: actor) }
                self.record(LocalWrite(project: found.key, at: self.now(), marks: [], items: Dictionary(uniqueKeysWithValues: changed.map { ($0, [.status(optionId)]) }), epics: []), by: actor)
                done(failed == 0)
                self.refreshAfterWrite(found.key)
            }
        }
    }

    // Moves a Done parent back to the first started state.
    func reopen(itemId: String, by actor: EventActor = .user, done: @escaping (Bool) -> Void) {
        guard let found = item(itemId), let state = found.snap.firstState(group: "started", else: .progress) else { done(false); return }
        let done = { [events] (ok: Bool) in
            if ok { events.stateSet(found.item, in: found.snap, to: state.id, actor: actor) }
            done(ok)
        }
        update(itemId: itemId, ItemPatch(status: state.id), failure: "Could not reopen the item", by: actor, done: done)
    }

    /// For `--uishots`: a changed copy of a snapshot. The next refresh replaces it.
    func seed(_ snap: ProjectSnapshot) {
        let key = snap.summary.ref.storeKey
        drop(localWrites.filter { $0.project == key }, rebuild: false)
        madeItems = madeItems.filter { $0.value.project != key }
        polled[key] = nil
        snapshots[key] = snap
        digests[key] = nil
        publish(DataChange(.projects, projects: [key]))
    }

    /// For `--uishots`: Plane is down and no snapshot is left. The next refresh replaces this.
    func seedDown(_ why: String) {
        drop(localWrites, rebuild: false)
        madeItems = [:]
        polled = [:]
        snapshots = [:]
        digests = [:]
        for p in tracked { errors[p.ref.storeKey] = why }
        lastError = why
        publish(DataChange([.projects, .intake], origin: .event))
    }

    /// Answers when the tracker has made the item. The view holds a stub of it. The refresh runs after the answer.
    func create(_ new: NewItem, by actor: EventActor = .user, done: @escaping (Result<MadeItem, ProviderError>) -> Void) {
        guard let snap = snapshots[new.projectKey], let client = trackers.tracker(snap.summary.ref.workspace) else {
            done(.failure(.vendor(code: "store", message: "The project is not loaded yet"))); return
        }
        let draft = ItemDraft(title: new.title, bodyMarkdown: new.body.trimmingCharacters(in: .whitespacesAndNewlines),
                              status: new.fieldOptions[ProjectSnapshot.statusFieldId],
                              priority: snap.hasPriority ? new.fieldOptions[ProjectSnapshot.priorityFieldId] : nil,
                              labels: new.labels, parent: new.parent, startDate: new.startDate, dueDate: new.dueDate, estimate: new.estimate)
        let project = snap.summary.ref
        CallPriority.task(.user) { [weak self] in
            let added = await Result(awaiting: { () async throws -> MadeItem in
                let ref = try await client.create(draft, in: project)
                guard let epic = new.epic else { return MadeItem(ref: ref, epicError: nil) }
                do {
                    guard let t = client as? any EpicTracking else { throw ProviderError.unsupported(.epics) }
                    try await t.setEpic(epic, for: ref)
                    return MadeItem(ref: ref, epicError: nil)
                } catch {
                    return MadeItem(ref: ref, epicError: (error as? ProviderError)?.message ?? error.localizedDescription)
                }
            })
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch added {
                case .failure(let e):
                    self.lastError = e.message
                    done(.failure(e))
                case .success(let made):
                    let id = made.ref.id
                    self.suppressNotify.insert(id)
                    let marked = actor.type != .human || new.epic != nil
                    if marked { self.record(LocalWrite(project: new.projectKey, at: self.now(), marks: [id], items: [:], epics: []), by: actor) }
                    self.madeItems[id] = (new.projectKey, self.stub(of: new, made, in: snap), self.now())
                    self.rebuild(new.projectKey)
                    self.publish(DataChange(.projects, projects: [new.projectKey], origin: .user))
                    self.scheduleExpiry()
                    done(.success(made))
                    self.refreshAfterWrite(new.projectKey)
                }
            }
        }
    }

    /// The item as the view shows it until a read holds it.
    private func stub(of new: NewItem, _ made: MadeItem, in snap: ProjectSnapshot) -> Item {
        let at = now()
        var fields: [String: String] = [:]
        if snap.hasPriority, let id = new.fieldOptions[ProjectSnapshot.priorityFieldId], id != "none",
           let o = StatusOption.priorities.first(where: { $0.id == id }) { fields["Priority"] = o.name }
        for (name, value) in [(Item.startField, new.startDate), (Item.dueField, new.dueDate), (Item.estimateField, new.estimate)] {
            if let value { fields[name] = value }
        }
        return Item(id: made.ref.id, key: made.ref.key, title: new.title, url: made.ref.url.absoluteString,
                    statusOptionId: new.fieldOptions[ProjectSnapshot.statusFieldId], fields: fields, assignees: [], labels: new.labelNames,
                    author: snap.me, updatedBy: nil, updatedAt: at, activityAt: at, commentCount: 0, lastComment: nil, mentionsMe: false,
                    body: new.body, parentId: new.parent, epicId: made.epicError == nil ? new.epic : nil, createdAt: at, pending: true)
    }

    // Runs one change off the main queue, then reloads the project. A change made here is not news.
    /// True, with `lastError` set, when the state closes an item that has open sub-items.
    private func refusesClose(_ itemId: String, to stateId: String?) -> Bool {
        guard let stateId, let found = item(itemId) else { return false }
        let n = found.snap.blockingSubItems(found.item, to: stateId)
        guard n > 0 else { return false }
        lastError = Self.openSubItemsReason(found.item.key, n)
        return true
    }

    static func openSubItemsReason(_ key: String, _ n: Int) -> String {
        "\(key) has \(n) open sub-item\(n == 1 ? "" : "s"). Close \(n == 1 ? "it" : "them") first."
    }

    /// Answers when the tracker call ends, then starts the refresh. `actor`: an agent or the system is named in the poll rows
    /// of the write. `markHuman` names a human too. The mark ends with the first read that started after the write.
    /// `patch`: what the view shows until that read.
    private func write(_ itemId: String, by actor: EventActor = .user, markHuman: Bool = false, failure: String?,
                       patch: [LocalChange] = [], done: @escaping (Bool) -> Void,
                       _ op: @escaping @Sendable (any Tracker, ItemRef) async throws -> Void) {
        guard let found = item(itemId), let client = trackers.tracker(found.snap.summary.ref.workspace),
              let ref = found.item.ref(in: found.snap.summary.ref) else { done(false); return }
        suppressNotify.insert(itemId)
        let marked = actor.type != .human || markHuman
        CallPriority.task(.user) { [weak self] in
            let result = await Result(awaiting: { try await op(client, ref) })
            DispatchQueue.main.async {
                guard let self = self else { return }
                var items: [String: [LocalChange]] = [:]
                if case .failure(let e) = result {
                    self.suppressNotify.remove(itemId)
                    self.lastError = failure ?? e.message
                } else if !patch.isEmpty {
                    items[itemId] = patch
                }
                self.timelineCache = self.timelineCache.filter { !$0.key.hasPrefix(itemId) }
                // A failed call can leave a part of the change in the tracker: keep the mark.
                if marked || !items.isEmpty {
                    self.record(LocalWrite(project: found.key, at: self.now(), marks: marked ? [itemId] : [], items: items, epics: []), by: actor)
                }
                done(result.isOk)
                self.refreshAfterWrite(found.key)
            }
        }
    }

    // MARK: Local writes

    /// Keeps a finished write in the view until a read that started after it ends.
    private func record(_ w: LocalWrite, by actor: EventActor = .user) {
        var w = w
        w.actor = actor
        localWrites.append(w)
        for id in w.marks { mark(id, actor) }
        if polled[w.project] == nil, let cur = snapshots[w.project] { polled[w.project] = cur }
        if polled[w.project] != nil {
            rebuild(w.project)
            publish(DataChange(.projects, projects: [w.project], origin: .user))
        }
        scheduleExpiry()
    }

    private func mark(_ id: String, _ actor: EventActor) {
        writeActors[id] = actor
        markCounts[id, default: 0] += 1
    }

    private func unmark(_ id: String) {
        let n = (markCounts[id] ?? 0) - 1
        if n > 0 { markCounts[id] = n } else {
            markCounts[id] = nil
            writeActors[id] = nil
        }
    }

    private func stubs(of key: String) -> [Item] { madeItems.values.filter { $0.project == key }.map(\.item) }

    /// Sets the view of a key: the base, the open writes and the stubs of the key.
    private func rebuild(_ key: String) {
        guard let base = polled[key] ?? snapshots[key] else { return }
        let open = localWrites.filter { $0.project == key }
        let made = stubs(of: key)
        polled[key] = open.isEmpty && made.isEmpty ? nil : base
        snapshots[key] = open.isEmpty && made.isEmpty ? base : ProjectStore.patched(base, open, made: made)
        digests[key] = nil
    }

    /// Removes the writes, unmarks them and shows the new view of their keys.
    private func drop(_ ws: [LocalWrite], rebuild show: Bool = true) {
        guard !ws.isEmpty else { return }
        let ids = Set(ws.map(\.id))
        localWrites.removeAll { ids.contains($0.id) }
        for w in ws { w.marks.forEach(unmark) }
        if show { Set(ws.map(\.project)).forEach(rebuild) }
    }

    private func expireLocalWrites() {
        let cutoff = now().addingTimeInterval(-localWriteKeep)
        // With a daemon read, a write ends only when the copy covers it: a blocked daemon must not undo a click.
        let old = daemonRead == nil ? localWrites.filter { $0.at <= cutoff } : []
        let stale = madeItems.filter { now().timeIntervalSince($0.value.at) >= madeKeep }
        var keys = Set(old.map(\.project))
        if !old.isEmpty { drop(old, rebuild: false) }
        if !stale.isEmpty {
            stale.keys.forEach { madeItems[$0] = nil }
            keys.formUnion(stale.values.map(\.project))
        }
        if !keys.isEmpty {
            keys.forEach(rebuild)
            publish(DataChange(.projects, projects: keys, origin: .event))
        }
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        let writes = daemonRead == nil ? localWrites : []
        let due = writes.map { $0.at.addingTimeInterval(localWriteKeep) } + madeItems.values.map { $0.at.addingTimeInterval(madeKeep) }
        guard let first = due.min() else { return }
        if let at = expiryAt, at <= first { return }
        expiryAt = first
        after(max(0.01, first.timeIntervalSince(now())), false) { [weak self] in
            guard let self, self.expiryAt == first else { return }
            self.expiryAt = nil
            self.expireLocalWrites()
        }
    }

    /// The open changes of one item, in write order.
    private func localChanges(of id: String) -> [LocalChange] { localWrites.flatMap { $0.items[id] ?? [] } }

    // MARK: Intake

    func intakeDetail(projectKey: String, item: IntakeItem, priority: CallPriority = .user, done: @escaping (Result<IntakeDetail, ProviderError>) -> Void) {
        if remote != nil {
            let intake = (try? MirrorCodec.body(item)) ?? .object([:])
            remoteRead("intakeDetail", ["project": .string(projectKey), "intake": intake], done: done)
            return
        }
        guard let snap = snapshots[projectKey], let client = trackers.tracker(snap.summary.ref.workspace) else {
            done(.failure(.unauthorized)); return
        }
        let project = snap.summary.ref
        CallPriority.task(priority) {
            let r = await Result(awaiting: {
                guard let t = client as? any IntakeTriaging else { throw ProviderError.unsupported(.intake) }
                return try await t.intakeDetail(item, in: project)
            })
            DispatchQueue.main.async { done(r) }
        }
    }

    /// The intake items of a project with one of the statuses. A pending read uses the snapshot.
    func intakeItems(projectKey: String, statuses: Set<IntakeStatus>, done: @escaping (Result<[IntakeItem], ProviderError>) -> Void) {
        guard let snap = snapshots[projectKey], let client = trackers.tracker(snap.summary.ref.workspace) else { done(.failure(.notFound)); return }
        if statuses == [.pending] {
            done(snap.intake.map { .success($0) } ?? .failure(.unsupported(.intake)))
            return
        }
        let project = snap.summary.ref
        CallPriority.task(.user) {
            let r = await Result(awaiting: {
                guard let t = client as? any IntakeStatusListing else { throw ProviderError.unsupported(.intake) }
                return try await t.intake(project, statuses: statuses)
            })
            DispatchQueue.main.async { done(r) }
        }
    }

    /// The key of an intake item, such as OVERSIRE-12. Nil until the number is loaded.
    func intakeKey(of item: IntakeItem, in snap: ProjectSnapshot) -> String? {
        intakeKeys[item.workItemId].map { "\(snap.summary.identifier)-\($0)" }
    }

    /// Loads the numbers of the items that have none. `done` runs on the main queue.
    func fillIntakeKeys(projectKey: String, for items: [IntakeItem], done: @escaping () -> Void) {
        guard items.contains(where: { intakeKeys[$0.workItemId] == nil }), let snap = snapshots[projectKey],
              let client = trackers.tracker(snap.summary.ref.workspace) as? any IntakeKeying else { done(); return }
        let project = snap.summary.ref
        CallPriority.task(.user) {
            let r = await Result(awaiting: { try await client.intakeSequences(project) })
            DispatchQueue.main.async {
                if case .success(let found) = r { self.intakeKeys.merge(found) { $1 } }
                done()
            }
        }
    }

    /// An intake item by intake id, work item id or key. It looks in the pending items, then in the other statuses.
    /// `.notFound` when no item matches.
    func findIntake(_ ref: String, projectKey: String, statuses: Set<IntakeStatus> = [.pending, .snoozed],
                    done: @escaping (Result<(item: IntakeItem, key: String?), ProviderError>) -> Void) {
        guard let snap = snapshots[projectKey], let pending = snap.intake else { done(.failure(.unsupported(.intake))); return }
        let want = ref.trimmingCharacters(in: .whitespaces)
        let number = Self.sequence(of: want, identifier: snap.summary.identifier)
        func look(_ items: [IntakeItem]) -> IntakeItem? {
            items.first { $0.id == want || $0.workItemId == want } ?? number.flatMap { n in items.first { intakeKeys[$0.workItemId] == n } }
        }
        func found(_ item: IntakeItem) { done(.success((item, intakeKey(of: item, in: snapshots[projectKey] ?? snap)))) }
        let open = statuses.contains(.pending) ? pending : []
        if let hit = look(open) { found(hit); return }
        let others = statuses.subtracting([.pending])
        // A key needs the numbers. An id of another status needs the tracker list.
        fillIntakeKeys(projectKey: projectKey, for: number == nil ? [] : open) { [self] in
            if let hit = look(open) { found(hit); return }
            guard !others.isEmpty else { done(.failure(.notFound)); return }
            intakeItems(projectKey: projectKey, statuses: others) { r in
                guard case .success(let rest) = r else {
                    if case .failure(let e) = r { done(.failure(e)) }
                    return
                }
                fillIntakeKeys(projectKey: projectKey, for: number == nil ? [] : rest) {
                    if let hit = look(rest) { found(hit) } else { done(.failure(.notFound)) }
                }
            }
        }
    }

    /// The number of `OVERSIRE-12` for the identifier OVERSIRE. Nil for any other text.
    static func sequence(of key: String, identifier: String) -> Int? {
        let parts = key.uppercased().split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == identifier.uppercased() else { return nil }
        return Int(parts[1])
    }

    /// The bodies and labels of intake items. Work item id → detail. Items that the tracker cannot read are left out.
    func intakeDetails(projectKey: String, items: [IntakeItem], done: @escaping ([String: IntakeDetail]) -> Void) {
        guard let snap = snapshots[projectKey], let client = trackers.tracker(snap.summary.ref.workspace) as? any IntakeTriaging else { done([:]); return }
        let project = snap.summary.ref
        CallPriority.task(.user) {
            var out = (try? await (client as? any IntakeListing)?.intakeDetails(project)) ?? [:]
            for i in items.filter({ out[$0.workItemId] == nil }).prefix(50) {
                if let d = try? await client.intakeDetail(i, in: project) { out[i.workItemId] = d }
            }
            DispatchQueue.main.async { done(out) }
        }
    }

    /// A comment goes first. When it fails, the item stays as it is.
    /// The refresh then moves an accepted item into the list. A row names the actor.
    func triage(projectKey: String, item: IntakeItem, action: IntakeAction, comment: String? = nil, by actor: EventActor = .user,
                done: @escaping (Bool) -> Void) {
        guard let snap = snapshots[projectKey], let client = trackers.tracker(snap.summary.ref.workspace) else { done(false); return }
        suppressNotify.insert(item.workItemId)
        let project = snap.summary.ref
        let key = intakeKey(of: item, in: snap)
        let trimmed = comment?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = trimmed?.isEmpty == false ? trimmed : nil
        let target = ItemRef(project: project, id: item.workItemId, key: key ?? "", url: URL(string: snap.summary.url) ?? URL(fileURLWithPath: "/"))
        CallPriority.task(.user) { [weak self] in
            if let text {
                let c = await Result(awaiting: { try await client.comment(target, markdown: text) })
                if case .failure(let e) = c {
                    DispatchQueue.main.async {
                        self?.suppressNotify.remove(item.workItemId)
                        self?.lastError = "Could not comment: " + e.message
                        done(false)
                    }
                    return
                }
            }
            let r = await Result(awaiting: {
                guard let t = client as? any IntakeTriaging else { throw ProviderError.unsupported(.intake) }
                try await t.triage(item, in: project, action)
            })
            DispatchQueue.main.async {
                guard let self else { return }
                if case .failure(let e) = r {
                    self.suppressNotify.remove(item.workItemId)
                    self.lastError = action.failure + e.message
                } else {
                    self.triaged(item, action, key: key, project: snap.summary.identifier, commented: text != nil, by: actor)
                }
                self.refreshAfterWrite(projectKey) { done($0 && r.isOk) }
            }
        }
    }

    /// The event row of a triage that worked. A put back to pending writes none.
    private func triaged(_ item: IntakeItem, _ action: IntakeAction, key: String?, project: String, commented: Bool, by actor: EventActor) {
        var payload: [String: JSONValue] = ["intake": .string(item.id), "title": .string(item.name)]
        let kind: Event.Kind
        switch action {
        case .accept:
            kind = .intakeAccepted
            payload["commented"] = .bool(commented)
            if let key { onAccepted?(key, item.name, project, actor) }
        case .decline: kind = .intakeDeclined; payload["commented"] = .bool(commented)
        case .snooze(let until): kind = .intakeSnoozed; payload["until"] = .string(isoFmt.string(from: until))
        case .duplicate(let of): kind = .intakeDuplicated; payload["of"] = .string(of)
        case .delete: kind = .intakeDeleted
        case .update(let e): kind = .intakeUpdated; payload["fields"] = .array(e.fieldNames.map(JSONValue.string))
        case .pending: return
        }
        events.action(kind, item: key, project: project, verb: "intake:\(item.id)", item.name, payload: payload,
                      actorType: actor.type, actor: actor.name, via: actor.via)
    }

    /// The intake numbers of a project, from the tracker. The home answers a client with this.
    func intakeSequences(projectKey: String) async -> Result<[String: Int], ProviderError> {
        guard let snap = snapshot(projectKey), let client = trackers.tracker(snap.summary.ref.workspace) else { return .failure(.notFound) }
        let project = snap.summary.ref
        return await Result(awaiting: {
            guard let t = client as? any IntakeKeying else { throw ProviderError.unsupported(.intake) }
            return try await t.intakeSequences(project)
        })
    }

    // The numbers do not change, so one load per new item is enough.
    func loadIntakeKeys(projectKey: String, done: @escaping () -> Void) {
        guard let snap = snapshots[projectKey], let intake = snap.intake,
              intake.contains(where: { intakeKeys[$0.workItemId] == nil && !askedKeys.contains($0.workItemId) }), !loadingKeys.contains(projectKey) else { return }
        let read: @Sendable () async -> Result<[String: Int], ProviderError>
        if remote != nil {
            read = { [weak self] in await self?.remoteRows("intakeKeys", ["project": .string(projectKey)]) ?? .failure(.notFound) }
        } else {
            guard let client = trackers.tracker(snap.summary.ref.workspace) as? any IntakeKeying else { return }
            let project = snap.summary.ref
            read = { await Result(awaiting: { try await client.intakeSequences(project) }) }
        }
        loadingKeys.insert(projectKey)
        let asked = intake.map(\.workItemId)
        CallPriority.task(.user) { [weak self] in
            let r = await read()
            DispatchQueue.main.async {
                guard let self else { return }
                self.loadingKeys.remove(projectKey)
                guard case .success(let found) = r else { return }
                // An id with no number stays asked. Without this, each page build asks again and builds again.
                self.askedKeys.formUnion(asked)
                let before = self.intakeKeys.count
                self.intakeKeys.merge(found) { $1 }
                if self.intakeKeys.count != before { done() }
            }
        }
    }

    // Plane images have an asset id as src. This puts signed download links in their place.
    func resolveImages(_ markdown: String, projectKey: String, done: @escaping (String) -> Void) {
        if remote != nil {
            Task { [weak self] in
                let r: Result<String, ProviderError>? = await self?.remoteRows("images", ["project": .string(projectKey), "markdown": .string(markdown)])
                await MainActor.run { done((try? r?.get()) ?? markdown) }
            }
            return
        }
        let linker = snapshots[projectKey].flatMap { trackers.tracker($0.summary.ref.workspace) as? any AssetLinking }
        let ids = linker?.assetIds(in: markdown) ?? []
        let todo = ids.filter { id in assetCache[id].map { -$0.at.timeIntervalSinceNow > 3000 } ?? true }
        func apply() -> String {
            var out = markdown
            for id in ids { if let u = assetCache[id]?.url { out = out.replacingOccurrences(of: "](\(id))", with: "](\(u))") } }
            return out
        }
        guard !todo.isEmpty, let client = linker else {
            done(apply()); return
        }
        CallPriority.task(.user) { [weak self] in
            var found: [(String, String)] = []
            for id in todo { if let u = try? await client.assetURL(id) { found.append((id, u.absoluteString)) } }
            DispatchQueue.main.async {
                guard let self else { return }
                for (id, u) in found { self.assetCache[id] = (u, Date()) }
                done(apply())
            }
        }
    }

    // New, changed and closed intake items. A closed item is accepted when it is now in the list.
    // A new item reads its body first, at most 5 for each poll.
    private func notifyIntake(old: ProjectSnapshot?, new snap: ProjectSnapshot) {
        guard PROJECTS_CFG.notifications(for: snap.summary.identifier)?.intake == true, let before = old?.intake, let after = snap.intake else { return }
        let was = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var reads = 0
        for i in after where !suppressNotify.contains(i.workItemId) {
            if let prev = was[i.id] {
                if prev.name != i.name || prev.priority != i.priority { notifier.intake(i, .changed, body: nil, in: snap) }
            } else if reads < 5 {
                reads += 1
                intakeDetail(projectKey: snap.summary.ref.storeKey, item: i, priority: .background) { [weak self] r in
                    self?.notifier.intake(i, .new, body: try? r.get().body, in: snap)
                }
            } else {
                notifier.intake(i, .new, body: nil, in: snap)
            }
        }
        for i in before where now[i.id] == nil {
            if suppressNotify.remove(i.workItemId) != nil { continue }
            let key = snap.items.first { $0.id == i.workItemId }?.key
            notifier.intake(i, key.map { .accepted(key: $0) } ?? .declined, body: nil, in: snap)
        }
    }

    func item(_ id: String) -> (key: String, snap: ProjectSnapshot, item: Item)? {
        for (key, snap) in snapshots {
            if let item = snap.items.first(where: { $0.id == id }) { return (key, snap, item) }
        }
        return nil
    }

    func item(key: String) -> (key: String, snap: ProjectSnapshot, item: Item)? {
        if keyIndex == nil {
            var index: [String: (project: String, at: Int)] = [:]
            let tracked = Set(self.tracked.map(\.ref.storeKey))
            let order = snapshots.keys.sorted { (tracked.contains($0) ? 0 : 1, $0) < (tracked.contains($1) ? 0 : 1, $1) }
            for pk in order {
                for (i, item) in (snapshots[pk]?.items ?? []).enumerated() where index[item.key.uppercased()] == nil {
                    index[item.key.uppercased()] = (pk, i)
                }
            }
            keyIndex = index
        }
        if let hit = keyIndex?[key.uppercased()], let snap = snapshots[hit.project] { return (hit.project, snap, snap.items[hit.at]) }
        return nil
    }

    /// Finished: closed, and all sub-items closed. A Done blocker with open sub-items still blocks.
    /// Nil when no loaded item or index stub of a watched project has the key.
    func doneState(key: String) -> Bool? {
        if let (_, snap, item) = item(key: key) { return snap.isFinished(item) }
        let upper = key.uppercased()
        if stubIndex == nil {
            var index: [String: (project: String, at: Int)] = [:]
            let tracked = Set(self.tracked.map(\.ref.storeKey))
            let order = snapshots.keys.sorted { (tracked.contains($0) ? 0 : 1, $0) < (tracked.contains($1) ? 0 : 1, $1) }
            for pk in order {
                for (i, stub) in (snapshots[pk]?.index ?? []).enumerated() {
                    guard let k = stub.key?.uppercased(), index[k] == nil else { continue }
                    index[k] = (pk, i)
                }
            }
            stubIndex = index
        }
        guard let hit = stubIndex?[upper], let snap = snapshots[hit.project],
              let stub = snap.index?[hit.at] else { return nil }
        return snap.isClosed(stub.stateId) && snap.openSubItems(of: stub.id) == 0
    }

    func isDone(key: String) -> Bool { doneState(key: key) ?? false }

    /// Finds one item of the workspace by its key at the tracker of `item`.
    func ref(forKey key: String, near item: ItemRef, done: @escaping (Result<ItemRef?, ProviderError>) -> Void) {
        if client { done(.success(nil)); return }
        guard let t = trackers.tracker(item.project.workspace), t.capabilities.contains(.itemKeys),
              let k = t as? any ItemKeyResolving else { done(.success(nil)); return }
        CallPriority.task(.user) {
            let r = await Result(awaiting: { try await k.ref(forKey: key) })
            DispatchQueue.main.async { done(r) }
        }
    }

    /// The keys whose relations the plan reads (`PlanGraph.scopeKeys`): the open items with an epic and the parents that fold
    /// into their leaves, in epic order, then the items with no epic. Only loaded items count: an item that is only in the
    /// index has no ref.
    func planKeys(_ project: String) -> [String] {
        guard let snap = snapshots[project] else { return [] }
        return PlanGraph.scopeKeys(snap, epics: snap.epics ?? [])
    }

    /// Loads the plan relations when a plan key has no read. Cheap when each key has one.
    func ensurePlan(_ project: String) {
        guard !relations.unread(planKeys(project)).isEmpty else { return }
        loadPlan(project)
    }

    /// Shows the disk relations of the plan keys, then loads the missing and stale keys.
    /// `project` is a store key or an identifier, so an untracked disk snapshot loads too.
    func loadPlan(_ project: String) {
        guard let snap = snapshot(project) else { return }
        let at = Dictionary(snap.items.map { ($0.key.uppercased(), $0.updatedAt) }, uniquingKeysWith: { a, _ in a })
        relations.loadPlan(planKeys(snap.summary.ref.storeKey), updatedAt: { at[$0.uppercased()] })
    }

    /// The open blocker keys of an item, from the relation cache.
    func blockers(of key: String) -> [String] { relations.blockers(of: key) { isDone(key: $0) } }

    /// The window of items by newest activity. Closed items outside it do not load. Open items always load.
    var snapshotLimit: Int { Self.snapshotLimit(itemsPerProject: PROJECTS_CFG.itemsPerProject) }

    static func snapshotLimit(itemsPerProject n: Int) -> Int { min(300, max(100, n == 0 ? 200 : n)) }

    // MARK: Diff

    static func diff(_ old: ProjectSnapshot?, _ new: ProjectSnapshot) -> [(itemId: String, ItemChange)] {
        guard let old = old else { return [] }
        var out: [(String, ItemChange)] = []
        let oldById = Dictionary(old.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newIds = Set(new.items.map(\.id))
        for item in new.items {
            guard let prev = oldById[item.id] else {
                out.append((item.id, .added))
                if item.mentionsMe { out.append((item.id, .mention)) }
                continue
            }
            if prev.statusOptionId != item.statusOptionId {
                out.append((item.id, .status(from: old.statusName(prev.statusOptionId), to: new.statusName(item.statusOptionId))))
            }
            let wasDone = old.option(prev.statusOptionId)?.category == .done
            let isDone = new.option(item.statusOptionId)?.category == .done
            if isDone && !wasDone { out.append((item.id, .closed)) }
            if wasDone && !isDone { out.append((item.id, .reopened)) }
            let names = Set(prev.fields.keys).union(item.fields.keys).subtracting(["Status"])
            for name in names.sorted() where prev.fields[name] != item.fields[name] {
                out.append((item.id, .field(name: name, from: prev.fields[name], to: item.fields[name])))
            }
            let oldA = Set(prev.assignees), newA = Set(item.assignees)
            for a in newA.subtracting(oldA).sorted() { out.append((item.id, .assigned(a))) }
            for a in oldA.subtracting(newA).sorted() { out.append((item.id, .unassigned(a))) }
            // A comment that the stamp already covers is not news.
            if let last = item.lastComment, last.id != prev.lastComment?.id, last.createdAt > (prev.commentsAt ?? old.fetchedAt) {
                let n = prev.lastComment == nil ? 1 : max(1, item.commentCount - prev.commentCount)
                out.append((item.id, .comments(new: n, last: last)))
                if item.mentionsMe { out.append((item.id, .mention)) }
            }
        }
        for item in old.items where !newIds.contains(item.id) {
            out.append((item.id, .removed))
        }
        return out
    }

    // MARK: Private

    // Applies the status categories that the user set in the project settings.
    static func localized(_ snap: ProjectSnapshot, cfg: ProjectsConfig = PROJECTS_CFG) -> ProjectSnapshot {
        var s = snap
        s.statusOptions = s.statusOptions.map { o in
            var o = o
            o.localCategory = cfg.local(snap.summary.identifier).categories[o.id]
            return o
        }
        return s
    }

    // Applies changed status categories to the snapshots in memory.
    func applyLocalSettings() {
        snapshots = snapshots.mapValues { ProjectStore.localized($0) }
        polled = polled.mapValues { ProjectStore.localized($0) }
        digests = [:]
        publish(DataChange(.projects, origin: .user))
    }

    /// The items that left the snapshot and that the tracker does not find. Other items only fell out of the item limit.
    /// A tracker with an index: an item that is not in the index is gone, with no call. With no index, nothing is gone.
    /// Else only a "not found" reply counts as removed; at most 20 checks for each poll.
    static func gone(_ client: Tracker, _ old: ProjectSnapshot?, _ new: ProjectSnapshot) async -> Set<String> {
        guard let old else { return [] }
        let ids = Set(new.items.map(\.id))
        if client is any ItemIndexing {
            guard let index = new.index else { return [] }
            let all = Set(index.map(\.id))
            return Set(old.items.filter { !ids.contains($0.id) && !all.contains($0.id) }.map(\.id))
        }
        var out = Set<String>()
        for item in old.items.filter({ !ids.contains($0.id) }).prefix(20) {
            guard let ref = item.ref(in: new.summary.ref) else { continue }
            do { _ = try await client.detail(ref) } catch ProviderError.notFound { out.insert(item.id) } catch {}
        }
        return out
    }

    /// `away`: the ids of the items that changed during a long break. They get one feed line in place of one line each.
    /// `rows`: false for a read of the daemon. The daemon writes the event rows, the item links and the feed lines.
    func absorb(_ snap: ProjectSnapshot, gone: Set<String> = [], away: Set<String>? = nil, rows: Bool = true) {
        let key = snap.summary.ref.storeKey
        let old = polled[key] ?? snapshots[key]
        let all = ProjectStore.diff(old, snap)
        // An item that was in the index only joined the snapshot. It is not new.
        let known = Set(old?.index?.map(\.id) ?? [])
        let back = Set(all.compactMap { c -> String? in
            if case .added = c.1, seenItems.contains(c.itemId) || known.contains(c.itemId) { return c.itemId }
            return nil
        })
        let changes = all.filter { c in
            if case .removed = c.1 { return gone.contains(c.itemId) }
            return !back.contains(c.itemId)
        }
        seenItems.formUnion(snap.items.map(\.id))
        madeItems = madeItems.filter { _, m in m.project != key || !snap.items.contains { $0.id == m.item.id } }
        let snap = ProjectStore.localized(snap)
        let open = localWrites.filter { $0.project == key }
        let made = stubs(of: key)
        polled[key] = open.isEmpty && made.isEmpty ? nil : snap
        snapshots[key] = open.isEmpty && made.isEmpty ? snap : ProjectStore.patched(snap, open, made: made)
        digests[key] = nil
        notifyIntake(old: old, new: snap)
        commentActors = commentActors.filter { $0.value.until > now() }
        if rows {
            events.tracker(changes, old: old, new: snap, skipState: suppressNotify, actors: writeActors.merging(commentActors.mapValues(\.actor)) { a, _ in a })
            events.epics(old: old, new: snap, actors: writeActors)
        }
        if let away, old != nil {
            let n = away.subtracting(back).count
            if n > 0, rows {
                append([ActivityEntry.make(projectKey: key, itemId: "", change: .away(items: n), actor: nil, url: snap.summary.url,
                                           at: snap.fetchedAt, itemKey: nil, title: snap.summary.title)])
            }
            suppressNotify.subtract(changes.map(\.itemId))
            return
        }
        guard old != nil, !changes.isEmpty else { return }
        let at = snap.fetchedAt
        let me = snap.me?.lowercased()
        var own = Set<String>()
        let entries = changes.map { pair -> ActivityEntry in
            let item = snap.items.first { $0.id == pair.itemId } ?? old?.items.first { $0.id == pair.itemId }
            let actor: String?
            switch pair.1 {
            case .added: actor = item?.author
            case .comments(_, let last): actor = last.author
            case .mention: actor = item?.lastComment?.author ?? item?.author
            default: actor = item?.updatedBy
            }
            let e = ActivityEntry.make(projectKey: key, itemId: pair.itemId, change: pair.1, actor: actor,
                                       url: item?.url ?? snap.summary.url, at: at, itemKey: item?.key, title: item?.title)
            // Changes made in OverSire or by me are not news.
            if suppressNotify.contains(pair.itemId) || (me != nil && actor?.lowercased() == me) { own.insert(e.id) }
            return e
        }
        if rows { append(entries) }
        readActivity.formUnion(own)
        let filtered = zip(changes, entries).filter { !own.contains($1.id) }.map(\.0)
        suppressNotify.subtract(changes.map(\.itemId))
        guard let n = PROJECTS_CFG.notifications(for: snap.summary.identifier) else { return }
        notifier.handle(filtered, in: snap, settings: n)
    }

    private func append(_ entries: [ActivityEntry]) {
        let known = Set(activityCache.map(\.id))
        let fresh = entries.filter { !known.contains($0.id) }
        guard !fresh.isEmpty else { return }
        let cutoff = Date().addingTimeInterval(-14 * 86400)
        activityCache = (fresh + activityCache).filter { $0.at >= cutoff }.sorted { $0.at > $1.at }
        writeActivity()
    }

    // Oldest first in the file.
    private func writeActivity() {
        let enc = JSONEncoder()
        let text = activityCache.reversed().compactMap { e -> String? in
            guard let d = try? enc.encode(e) else { return nil }
            return String(data: d, encoding: .utf8)
        }.joined(separator: "\n") + "\n"
        try? FileManager.default.createDirectory(atPath: (activityPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? text.write(toFile: activityPath, atomically: true, encoding: .utf8)
    }

    /// Drops the rows of items that only moved across the item limit: an "added" after an older row,
    /// and a "removed" before a newer row of the same item. Newest first, in and out.
    static func withoutChurn(_ rows: [ActivityEntry]) -> [ActivityEntry] {
        var oldest: [String: String] = [:]
        for e in rows { oldest[e.itemId] = e.id }
        var newer = Set<String>()
        return rows.filter { e in
            defer { newer.insert(e.itemId) }
            switch e.change {
            case .added: return oldest[e.itemId] == e.id
            case .removed: return !newer.contains(e.itemId)
            default: return true
            }
        }
    }

    private struct Disk: Codable, Sendable {
        var snapshots: [String: ProjectSnapshot]
        var readActivity: [String]
        var readItems: [String]
        var seenItems: [String]?
    }

    private func load() {
        if let data = FileManager.default.contents(atPath: statePath),
           let disk = try? JSONDecoder().decode(Disk.self, from: data) {
            snapshots = disk.snapshots.mapValues { ProjectStore.localized($0) }
            digests = [:]
            readActivity = Set(disk.readActivity)
            readItems = disk.readItems
            seenItems = Set(disk.seenItems ?? [])
        }
        let raw = (try? String(contentsOfFile: activityPath, encoding: .utf8)) ?? ""
        let dec = JSONDecoder()
        let rows = raw.split(separator: "\n").compactMap { line -> ActivityEntry? in
            guard let d = line.data(using: .utf8) else { return nil }
            return try? dec.decode(ActivityEntry.self, from: d)
        }.sorted { $0.at > $1.at }
        activityCache = ProjectStore.withoutChurn(rows)
        if activityCache.count < rows.count { writeActivity() }
        if seenItems.isEmpty {
            seenItems = Set(snapshots.values.flatMap { $0.items.map(\.id) } + activityCache.map(\.itemId))
        }
        // An item with no loaded key does not move: it is unread one time more.
        marks.move(read: readItems.compactMap { id in item(id)?.item.key ?? activityCache.first { $0.itemId == id }.flatMap(key(of:)) }, at: now())
    }

    /// Marks the state due. Saves in the delay merge into one background write.
    private func save() {
        guard !saveDue else { return }
        saveDue = true
        schedule(saveDelay) { [weak self] in self?.writeState() }
    }

    private func writeState() {
        guard saveDue else { return }
        let disk = takeDisk()
        let path = statePath
        writer.async { disk.write(atPath: path, makeDir: true) }
    }

    /// Writes the due state now and waits for the write in flight. For a quit.
    func flush() {
        guard saveDue else { writer.sync {}; return }
        let disk = takeDisk()
        let path = statePath
        writer.sync { disk.write(atPath: path, makeDir: true) }
    }

    private func takeDisk() -> Disk {
        saveDue = false
        return Disk(snapshots: snapshots.merging(polled) { _, base in base }, readActivity: Array(readActivity), readItems: readItems, seenItems: Array(seenItems))
    }

    /// The digest of `snapshots[key]`, kept until the snapshot changes.
    private func digest(of key: String) -> Data? {
        if let d = digests[key] { return d }
        guard let s = snapshots[key] else { return nil }
        let d = ProjectStore.digest(s)
        digests[key] = d
        return d
    }

    /// A nil change tells the store observers only. The pages get no update.
    private func publish(_ c: DataChange?) {
        if let c { onChange?(c) }
        NotificationCenter.default.post(name: ProjectStore.changed, object: self)
    }

    private static let digestEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }()

    /// The bytes of a snapshot without its fetch time, to find a fetch that changed nothing.
    static func digest(_ s: ProjectSnapshot) -> Data {
        let bare = ProjectSnapshot(summary: s.summary, statusOptions: s.statusOptions, items: s.items, fetchedAt: .distantPast,
                                   fields: s.fields, me: s.me, meId: s.meId, index: s.index, intake: s.intake, epics: s.epics)
        return (try? digestEncoder.encode(bare)) ?? Data()
    }
}

extension ProjectStore {
    /// The list of a project. It makes no comment calls: the comment fields come from `previous`, and the stamp tells which items are due.
    static func snapshot(_ t: any Tracker, _ summary: ProjectSummary, limit: Int,
                         previous: ProjectSnapshot?) async throws -> ProjectSnapshot {
        var ref = summary.ref
        ref.key = summary.identifier
        let me = try await t.probe().person
        let states = try await t.statuses(ref)
        // Before the items: the tracker then knows the pending intake items and does not load them as parents.
        let intake = try? await (t as? any IntakeTriaging)?.intake(ref)
        // Before the items too: the adapter then has a fresh member cache. A failure hides the epics and keeps the snapshot.
        let epics = t.capabilities.contains(.epics) ? try? await (t as? any EpicTracking)?.epics(in: ref) : nil
        let prevById = Dictionary((previous?.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // An item that only joins the snapshot has no news, as in a first snapshot.
        let indexed = Set(previous?.index?.map(\.id) ?? [])
        var items: [Item] = []
        for var item in try await t.items(ref, since: nil, limit: limit) {
            if let prev = prevById[item.id] {
                item.commentCount = prev.commentCount
                item.lastComment = prev.lastComment
                item.mentionsMe = prev.mentionsMe
                item.commentsAt = prev.commentsAt ?? prev.activityAt
            } else if let previous, !indexed.contains(item.id) {
                // A new item: its comments are news from the last read. The body is in the list.
                item.commentsAt = previous.fetchedAt
                item.mentionsMe = (item.body ?? "").localizedCaseInsensitiveContains("@" + me.name)
            } else {
                item.commentsAt = item.activityAt
            }
            items.append(item)
        }
        var fields = [ProjectField(id: ProjectSnapshot.statusFieldId, name: "Status", options: states)]
        if t.capabilities.contains(.priority) {
            fields.append(ProjectField(id: ProjectSnapshot.priorityFieldId, name: "Priority",
                                       options: StatusOption.priorities.filter { $0.id != "none" }))
        }
        let index = try? await (t as? any ItemIndexing)?.index(ref)
        // With no index, the list holds only the newest items and no epic members. It must not replace a full list.
        if t is any ItemIndexing, previous?.index != nil, index == nil {
            throw ProviderError.transport("The item index did not load. OverSire keeps the last list.")
        }
        return ProjectSnapshot(summary: summary, statusOptions: states, items: items, fetchedAt: Date(),
                               fields: fields, me: me.name, meId: me.id, index: index,
                               intake: intake, epics: epics)
    }
}

extension ProjectStore {
    /// The base with the stubs and the writes of its project applied in order. An item that the base does not hold is skipped.
    /// A base item wins over a stub with the same id.
    static func patched(_ base: ProjectSnapshot, _ writes: [LocalWrite], made: [Item] = []) -> ProjectSnapshot {
        let key = base.summary.ref.storeKey
        var changes: [String: [LocalChange]] = [:]
        var epics = base.epics
        for w in writes where w.project == key {
            for (id, list) in w.items { changes[id, default: []] += list }
            for e in w.epics {
                var all = epics ?? []
                if let n = all.firstIndex(where: { $0.id == e.id }) { all[n] = e } else { all.append(e) }
                epics = all
            }
        }
        let held = Set(base.items.map(\.id))
        let items = base.items + made.filter { !held.contains($0.id) }
        var out = withItems(base, items.map { i in changes[i.id].map { patched(i, $0) } ?? i })
        out.epics = epics
        // An item that only the index holds still counts for its parent.
        if let index = base.index {
            out.index = index.map { stub in
                guard let c = changes[stub.id] else { return stub }
                var state = stub.stateId, parent = stub.parentId, epic = stub.epicId
                for change in c {
                    switch change {
                    case .status(let s): state = s
                    case .parent(let p): parent = p
                    case .epic(let e): epic = e
                    default: break
                    }
                }
                return ItemStub(id: stub.id, parentId: parent, stateId: state, activityAt: stub.activityAt, epicId: epic, key: stub.key)
            }
        }
        return out
    }

    /// A copy of the item with the changes applied in order.
    static func patched(_ item: Item, _ changes: [LocalChange]) -> Item {
        guard !changes.isEmpty else { return item }
        var status = item.statusOptionId, title = item.title, fields = item.fields, labels = item.labels
        var out = item
        for c in changes {
            switch c {
            case .status(let s): status = s
            case .title(let t): title = t
            case .body(let b): out.body = b
            case .priority(let p): fields["Priority"] = p
            case .parent(let p): out.parentId = p
            case .epic(let e):
                out.epicId = e
                out.otherEpicIds = nil
            case .labels(let l): labels = l
            case .field(let name, let value): fields[name] = value
            }
        }
        var copy = Item(id: item.id, key: item.key, title: title, url: item.url, statusOptionId: status, fields: fields,
                        assignees: item.assignees, labels: labels, author: item.author, updatedBy: item.updatedBy,
                        updatedAt: item.updatedAt, activityAt: item.activityAt, commentCount: out.commentCount,
                        lastComment: out.lastComment, mentionsMe: out.mentionsMe, body: out.body, parentId: out.parentId,
                        epicId: out.epicId, otherEpicIds: out.otherEpicIds, createdAt: item.createdAt)
        copy.commentsAt = out.commentsAt
        copy.pending = item.pending
        return copy
    }

    /// The local changes of an item patch. Labels and assignees are left to the next read.
    static func localChanges(_ p: ItemPatch, in snap: ProjectSnapshot) -> [LocalChange] {
        var out: [LocalChange] = []
        if let t = p.title { out.append(.title(t)) }
        if let b = p.bodyMarkdown { out.append(.body(b)) }
        if let s = p.status { out.append(.status(s)) }
        if let id = p.priority, let o = StatusOption.priorities.first(where: { $0.id == id }) {
            out.append(.priority(id == "none" ? nil : o.name))
        }
        if let parent = p.parent { out.append(.parent(parent.isEmpty ? nil : parent)) }
        for (name, value) in [(Item.startField, p.startDate), (Item.dueField, p.dueDate), (Item.estimateField, p.estimate)] {
            if let value { out.append(.field(name: name, value: value.isEmpty ? nil : value)) }
        }
        return out
    }

    static func withItems(_ s: ProjectSnapshot, _ items: [Item]) -> ProjectSnapshot {
        ProjectSnapshot(summary: s.summary, statusOptions: s.statusOptions, items: items, fetchedAt: s.fetchedAt,
                        fields: s.fields, me: s.me, meId: s.meId, index: s.index, intake: s.intake, epics: s.epics)
    }

    /// Copies the comment fields of `cur` to the items that both snapshots have. A merge that landed during a list read stays.
    static func carried(_ snap: ProjectSnapshot, from cur: ProjectSnapshot?) -> ProjectSnapshot {
        guard let cur else { return snap }
        let byId = Dictionary(cur.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return withItems(snap, snap.items.map { i in
            guard let c = byId[i.id], c.pending != true else { return i }
            var i = i
            i.commentCount = c.commentCount
            i.lastComment = c.lastComment
            i.mentionsMe = c.mentionsMe
            i.commentsAt = c.commentsAt ?? c.activityAt
            return i
        })
    }

    /// Marks the due items as read, with no news. For a read after a long break.
    static func settled(_ snap: ProjectSnapshot) -> ProjectSnapshot {
        withItems(snap, snap.items.map { i in
            guard i.commentsDue else { return i }
            var i = i
            i.commentsAt = i.activityAt
            i.mentionsMe = false
            return i
        })
    }

    /// Applies a comment read to the items whose activity is still the one that was read. Nil when no item applies.
    static func merged(_ cur: ProjectSnapshot, _ read: [String: (at: Date, comments: [Comment])]) -> ProjectSnapshot? {
        var applied = false
        let name = cur.me ?? ""
        let items = cur.items.map { i -> Item in
            guard let r = read[i.id], r.at == i.activityAt else { return i }
            applied = true
            var i = i
            let since = i.commentsAt ?? cur.fetchedAt
            i.commentCount = r.comments.count
            i.lastComment = r.comments.last
            i.mentionsMe = !name.isEmpty && r.comments.contains {
                $0.createdAt > since && ($0.body ?? "").localizedCaseInsensitiveContains("@" + name)
            }
            i.commentsAt = i.activityAt
            return i
        }
        return applied ? withItems(cur, items) : nil
    }

    /// The items for the next comment read, newest activity first. `rest` holds the items beyond `cap`.
    /// Live: the items that comment events name, and all changed items when an event names none. Polling: my due items.
    static func commentTargets(old: ProjectSnapshot, new: ProjectSnapshot, live: Bool, named: Set<String>, anyComment: Bool,
                               cap: Int) -> (read: [String], rest: [String]) {
        let before = Dictionary(old.items.map { ($0.id, $0.activityAt) }, uniquingKeysWith: { a, _ in a })
        let picked = new.items.filter { i in
            if live { return named.contains(i.id) || (anyComment && before[i.id] != i.activityAt) }
            return i.commentsDue && i.isMine(new.me)
        }.sorted { $0.activityAt > $1.activityAt }.map(\.id)
        return (Array(picked.prefix(cap)), Array(picked.dropFirst(cap)))
    }
}

extension ProjectStore {
    static func timeline(_ t: any Tracker, _ i: ItemRef, statuses: [StatusOption], current: String?) async throws -> [ActivityEntry] {
        if let t = t as? any StatusTimeline { return try await t.timeline(i, statuses: statuses, current: current) }
        return try await (t as? any TimelineReading)?.timeline(i) ?? []
    }

    /// The fields of one item. A tracker with ItemReading loads no comments and no links.
    static func item(_ t: any Tracker, _ i: ItemRef) async throws -> Item {
        if let r = t as? any ItemReading { return try await r.item(i) }
        return try await t.detail(i).item
    }

    /// Adds me and keeps the other assignees.
    static func assignMe(_ t: any Tracker, _ i: ItemRef) async throws {
        if let t = t as? any SelfAssigning { return try await t.assignMe(i) }
        let me = try await t.probe().person.id
        let now = try await t.detail(i).item.assignees
        if !now.contains(me) { try await t.update(i, ItemPatch(assignees: now + [me])) }
    }
}

extension Result {
    var isOk: Bool { if case .success = self { return true }; return false }
}

extension Result where Failure == ProviderError {
    init(awaiting op: () async throws -> Success) async {
        do { self = .success(try await op()) }
        catch let e as ProviderError { self = .failure(e) }
        catch { self = .failure(.transport(error.localizedDescription)) }
    }
}

// MARK: Mirror

extension ProjectStore {
    /// Applies the delta of a pull of the mirror feed (OVERSIRE-527). It writes no event row and no feed line:
    /// the source writes them. It tells the user of new items and changes, as a poll does.
    func mirrored(_ d: MirrorDelta) {
        var touched = Set<String>()
        if d.reset {
            for key in snapshots.keys where d.projects[key] == nil { snapshots[key] = nil; digests[key] = nil; touched.insert(key) }
            orphans = [:]
        }
        for key in d.removedProjects where snapshots.removeValue(forKey: key) != nil { digests[key] = nil; touched.insert(key) }
        let keys = Set(d.projects.keys).union(d.items.keys).union(d.removedItems.keys).subtracting(d.removedProjects)
        for key in keys.sorted() {
            let prior = snapshots[key]
            let upserts = (orphans.removeValue(forKey: key) ?? []) + (d.items[key] ?? [])
            guard let base = d.projects[key] ?? prior else { orphans[key] = upserts; continue }
            let items = ProjectStore.upserted(d.reset ? [] : (prior?.items ?? []), upserts, removing: Set(d.removedItems[key] ?? []))
            let snap = ProjectStore.localized(ProjectStore.withItems(base, items))
            snapshots[key] = snap
            digests[key] = nil
            touched.insert(key)
            if let prior, now().timeIntervalSince(prior.fetchedAt) <= awayAfter { notifyMirrored(old: ProjectStore.withoutPending(prior), new: ProjectStore.withoutPending(snap)) }
            seenItems.formUnion(items.filter { $0.pending != true }.map(\.id))
        }
        if !d.activity.isEmpty {
            // The first read is quiet, as the first snapshot of a poll is.
            if d.reset, activityCache.isEmpty { readActivity.formUnion(d.activity.map(\.id)) }
            append(d.activity)
        }
        guard !touched.isEmpty || !d.activity.isEmpty || d.reset else { return }
        save()
        publish(DataChange([.projects, .intake], projects: touched, origin: .poll))
    }

    /// Applies the delta of a pull on the home. The daemon reads the trackers and writes the rows, so each project is taken
    /// as a poll takes it, with the last read as its base. An open click stays until a read that started after it.
    func received(_ d: MirrorDelta) {
        if d.reset { orphans = [:]; orphanGone = [:] }
        var touched = Set<String>()
        let keys = Set(d.projects.keys).union(d.items.keys).union(d.removedItems.keys)
        for key in keys.sorted() where tracked.contains(where: { $0.ref.storeKey == key }) {
            let new = d.items[key] ?? [], left = Set(d.removedItems[key] ?? [])
            let removed = (orphanGone[key] ?? []).subtracting(new.map(\.id)).union(left)
            let upserts = ProjectStore.upserted(orphans[key] ?? [], new, removing: removed)
            // The daemon writes the project doc last in each good read.
            guard let doc = d.projects[key] else {
                orphans[key] = upserts
                orphanGone[key] = removed
                continue
            }
            orphans[key] = nil
            orphanGone[key] = nil
            let base = polled[key] ?? snapshots[key]
            let items = ProjectStore.upserted(d.reset ? [] : (base?.items ?? []), upserts, removing: removed)
            let index = doc.index.map { Set($0.map(\.id)) }
            let gone = index.map { all in Set((base?.items ?? []).map(\.id)).subtracting(all) } ?? []
            let covered = localWrites.filter { $0.project == key && $0.at <= doc.fetchedAt }
            let failed = errors[key] != nil
            let kept = keep(key, ProjectStore.withItems(doc, items), after: base, gone: gone, covered: covered, rows: false)
            relations.refresh(changed: kept.keys, ids: kept.ids)
            if kept.drew || failed { touched.insert(key) }
        }
        if !d.activity.isEmpty {
            // Each start of the home reader is a reset. With no feed yet, it is quiet.
            if d.reset, activityCache.isEmpty { readActivity.formUnion(d.activity.map(\.id)) }
            append(d.activity)
            save()
        }
        guard !keys.isEmpty || !d.activity.isEmpty else { return }
        publish(touched.isEmpty && d.activity.isEmpty ? nil : DataChange([.projects, .intake], projects: touched, origin: .poll))
    }

    /// `items` with the upserts applied by id, then without the removed ids.
    private static func upserted(_ items: [Item], _ upserts: [Item], removing: Set<String>) -> [Item] {
        var out = items
        var at = Dictionary(out.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in upserts {
            if let n = at[i.id] { out[n] = i } else { at[i.id] = out.count; out.append(i) }
        }
        if !removing.isEmpty { out.removeAll { removing.contains($0.id) } }
        return out
    }

    /// A copy of the snapshot without its stubs.
    static func withoutPending(_ s: ProjectSnapshot) -> ProjectSnapshot {
        s.items.contains { $0.pending == true } ? withItems(s, s.items.filter { $0.pending != true }) : s
    }

    private func notifyMirrored(old: ProjectSnapshot, new snap: ProjectSnapshot) {
        let all = ProjectStore.diff(old, snap)
        let known = Set(old.index?.map(\.id) ?? [])
        let back = Set(all.compactMap { c -> String? in
            if case .added = c.1, seenItems.contains(c.itemId) || known.contains(c.itemId) { return c.itemId }
            return nil
        })
        let changes = all.filter { c in
            if case .removed = c.1 { return false }
            return !back.contains(c.itemId)
        }
        notifyIntake(old: old, new: snap)
        guard !changes.isEmpty, let n = PROJECTS_CFG.notifications(for: snap.summary.identifier) else { return }
        notifier.handle(changes, in: snap, settings: n)
    }
}
