import Cocoa
import OverSireCore
import OverSireAssistant

// What the window pages read and do. The app delegate implements it.
protocol AppData: AnyObject {
    var grouped: [(String, [Run])] { get }
    var prGrouped: [(String, [ChangeRequest])] { get }
    var lastUpdate: Date { get }
    var firstLoad: Bool { get }
    var projectStore: ProjectStore { get }
    var agentIndex: AgentIndex { get }
    var relay: LiveSync { get }
    var workstreams: WorkstreamIndex { get }
    var cleaner: Cleaner { get }
    var queue: WorkQueue { get }
    /// The autopilot engine of each project (OVERSIRE-1099).
    var pilot: QueuePilot { get }
    /// The event rows of today of each project, for the Queue page.
    var queueLog: QueueLogBook { get }
    var memory: ProjectMemory { get }
    var prLanding: PRLanding { get }
    var areas: ItemAreaBook { get }
    var bindings: WorktreeBindingBook { get }
    var binder: WorktreeBinder { get }
    var worktreeScan: WorktreeScanBook { get }
    var suggestions: SuggestionBook { get }
    var planner: PlannerBook { get }
    var statusJob: StatusJob { get }
    var enhanceAgent: EnhanceAgent { get }
    var groomAgent: GroomAgent { get }
    var attachments: AttachmentBook { get }
    /// Unsaved descriptions of items and intake items, in memory.
    var descriptionDrafts: DescriptionDrafts { get }
    var sessions: SessionNotes { get }
    var questions: QuestionHub { get }
    var ciAssist: CIAssist { get }
    var epicAutoClose: EpicAutoClose { get }
    var ciJobs: CIJobsKeeper { get }
    /// Fetches the runs and the PRs of one repo once. `done` gets false when the fetch failed.
    func ciRefresh(_ repo: String, done: @escaping (Bool) -> Void)
    var stats: WorkStats { get }
    var busy: BusyTracker { get }
    var updater: Updater { get }
    var cloudSetup: CloudSetup { get }
    var repoCatalog: RepoCatalog { get }
    var projectCatalog: ProjectCatalog { get }
    var agentCatalog: AgentCatalog { get }
    var agentSecrets: AgentSecrets { get }
    var testMaps: TestMapBook { get }
    /// The machines of the agents and the home of the secrets.
    var agentPlaces: AgentPlaces { get }
    /// Nil in tests: only the app writes logs.
    var logs: LogStore? { get }
    /// The changes of the data. Pages and windows observe it.
    var bus: ChangeBus { get }
    var actions: AppActionCatalog { get }
    /// The main window. Nil in tests.
    var pages: AppWindow? { get }
    /// Nil: the assistant is not set up. The panel then links to Settings › AI.
    var assistant: AssistantController? { get }
    func rerun(repo: String, runs: [Run], failedOnly: Bool)
    func setIgnored(_ runs: [Run], ignored: Bool)
    func refresh(force: Bool, completion: (() -> Void)?)
    /// True when an account has the feature. Pages hide what no account has.
    func has(_ c: Capability) -> Bool
    /// What a client knows about its data. Nil in Full mode.
    var clientLink: ClientLink? { get }
    /// The name of the machine that gives the data of a client.
    var clientName: String { get }
    /// The items and repos that a client holds.
    var clientCounts: (items: Int, repos: Int) { get }
    /// The findings, the Verify runs and the stats of the home.
    var insights: InsightsData { get }
}

extension AppData {
    var pages: AppWindow? { nil }
    var clientLink: ClientLink? { nil }
    var clientName: String { "home" }
    var clientCounts: (items: Int, repos: Int) { (0, 0) }
    var insights: InsightsData { VERIFY }
    func has(_ c: Capability) -> Bool { ENV.has(c) }

    /// The problems for the marks. Empty when the Logs settings turn the mark off.
    var openProblems: [Problem] { LOGS_CFG.menuMark ? logs?.problems.open ?? [] : [] }
}

// One page of the window. A page gives its rows from the data. A change updates only the rows that changed.
// Pages that override `sections()` update in place. The others (settings) build all views again.
class Page: NSViewController {
    let data: AppData
    let router: Router
    private(set) var route: Route
    private(set) lazy var scroll = PageScroll(maxWidth: pageWidth)
    // The widest column of the page.
    var pageWidth: CGFloat { 1100 }
    private let bar = PageBar()
    private var busyToken: BusyTracker.Token?

    // True while the page waits on its own fetch. It shows the page bar and the toolbar spinner.
    var pageBusy = false {
        didSet {
            guard pageBusy != oldValue else { return }
            bar.isHidden = !pageBusy
            if pageBusy { busyToken = data.busy.begin("Loading \(route.title)") } else if let t = busyToken { data.busy.end(t); busyToken = nil }
        }
    }

    init(_ route: Route, data: AppData, router: Router) {
        self.route = route
        self.data = data
        self.router = router
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = Box(fill: Palette.bg, border: nil, radius: 0)
        v.addSubview(scroll.head)
        v.addSubview(scroll)
        v.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            bar.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor),
            scroll.head.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.head.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.head.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: scroll.head.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        view = v
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        reload(reason: "open")
    }

    // False while the page waits in the window cache. A change then only marks the page stale.
    private(set) var isShown = true
    private(set) var stale = false
    private var built = false
    // The fingerprint of the last build. A change with the same fingerprint does not build.
    private var builtPrint: Int?

    /// The builds of this page, and why the last one ran. The self-test and the tests read them.
    private(set) var buildCount = 0
    private(set) var lastBuildReason: String?
    /// The rows that the last build changed.
    private(set) var lastResult: RowReconciler.Result?

    // A table page: the page does not scroll. Its title and tabs stay at the top, and the table takes the free height.
    var fillsHeight: Bool { false }

    // Pages with long lists show a skeleton first and build on the next turn, so a click shows at once.
    var buildsLater: Bool { false }
    static var deferBuilds = true

    // MARK: What the page shows

    /// The data that this page shows. A change outside it does not touch the page.
    var watches: DataDomains { DataDomains.all.subtracting([.logs, .connection]) }
    /// The repos, store keys and item keys that the page shows. Nil: all of them.
    var shownRepos: Set<String>? { nil }
    var shownProjects: Set<String>? { nil }
    var shownItems: Set<String>? { nil }

    /// A title bar from the data of the page. Nil keeps the title and crumbs of the route.
    var titleBar: (title: String, subtitle: String)? { nil }
    /// Set by the window. The page calls it after each build.
    var titleBarChanged: (() -> Void)?

    /// The rows of the page. Nil: the page builds all its views in `build(_:)`.
    func sections() -> [PageSection]? { nil }

    /// The parts of the page that read their own data, for the toolbar menu and ⌘R.
    var parts: [PagePart] { [] }

    /// Refreshes the part with this id, or each part when `part` is nil.
    func refresh(_ part: String?) {
        for p in parts where part == nil || p.id == part { p.refresh() }
    }

    /// A hash of only the data that this page shows. The page builds when it changes. Nil: no hash, each change builds.
    /// A page with no `sections()` can give its own hash.
    func fingerprint() -> Int? { sections().map(PageSection.fingerprint) }

    /// Called by the window for each coalesced change.
    func receive(_ c: DataChange) {
        guard c.touches(watches, repos: shownRepos, projects: shownProjects, items: shownItems) else { return }
        guard isShown, isViewLoaded else { stale = true; return }
        guard wants(c) else { return }
        reload(reason: "data: " + c.reason)
    }

    /// True when the change touches the shown data, and that data differs from the last build.
    func wants(_ c: DataChange) -> Bool {
        guard c.touches(watches, repos: shownRepos, projects: shownProjects, items: shownItems) else { return false }
        if c.domains.contains(.config) && c.origin == .user { return true }
        if let print = sections().map(PageSection.fingerprint) ?? fingerprint() { return print != builtPrint }
        return !watches.isSubset(of: .config)
    }

    // MARK: Builds

    // A new tab or filter of the same page.
    func show(_ r: Route) {
        let tabChanged = r != route
        route = r
        if tabChanged { pendingFocus = nil }
        if tabChanged { scroll.toTop() }
        reload(reason: "route")
        if tabChanged { scroll.toTop() }
    }

    func reload() { reload(reason: "page") }

    func reload(reason: String) {
        guard isShown else { stale = true; return }
        if !built, buildsLater, Self.deferBuilds {
            built = true
            if sections() == nil { scroll.rebuild { skeleton($0) } } else { scroll.apply(skeletonRows(), fills: false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.reload(reason: reason) }
            return
        }
        built = true
        stale = false
        buildCount += 1
        lastBuildReason = reason
        let start = Date()
        if let rows = sections() {
            builtPrint = PageSection.fingerprint(rows)
            lastResult = scroll.apply(rows, fills: fillsHeight)
        } else {
            builtPrint = fingerprint()
            lastResult = nil
            scroll.rebuild(fills: fillsHeight) { build($0) }
        }
        logBuild(reason, ms: Int(Date().timeIntervalSince(start) * 1000))
        titleBarChanged?()
        if let f = pendingFocus, reveal(f) { pendingFocus = nil }
    }

    // MARK: Focus

    // A row id that the next build shows, when the row is not there yet.
    private(set) var pendingFocus: String?

    /// Scrolls the row into view and flashes it. A row that is not built yet shows after the next build.
    func focus(_ id: String) {
        pendingFocus = reveal(id) ? nil : id
    }

    /// What the page shows: the assistant sends it with each message.
    var context: PageContext {
        var rows: [PageContext.Row] = []
        func inView(_ v: NSView) -> Bool {
            guard let s = v.enclosingScrollView, let doc = s.documentView else { return true }
            return v.convert(v.bounds, to: doc).intersects(s.documentVisibleRect)
        }
        for (id, v) in scroll.rows where rows.count < 40 && !v.isHiddenOrHasHiddenAncestor && inView(v) {
            let line = v.oneLine
            if !line.isEmpty { rows.append(PageContext.Row(id: id, text: line)) }
        }
        return PageContext(route: route.path, title: route.title, rows: rows, selection: selection)
    }

    /// The row ids that the user picked. Most pages have no selection.
    var selection: [String] { [] }

    /// Shows the row with this id, or a row id after its section. False when the page has no such row.
    @discardableResult
    func reveal(_ id: String) -> Bool {
        guard let v = scroll.row(id) else { return false }
        v.enclosingScrollView?.reveal(v)
        v.flash()
        return true
    }

    private func logBuild(_ reason: String, ms: Int) {
        let rows = lastResult.map { " · \($0.changed) rows changed, \($0.kept) kept" } ?? " · full build"
        var e = LogEntry(level: .ok, area: .ui, job: "Page build", subject: route.title, message: reason + rows, ms: ms)
        e.verbose = true
        APP_LOG.write(e)
    }

    // One build for many async answers that come close together, for example account probes.
    func reloadSoon() {
        guard !reloadQueued else { return }
        reloadQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.reloadQueued = false
            self?.reload(reason: "page")
        }
    }
    private var reloadQueued = false

    // The window shows the page again. It builds only when its data changed while it waited.
    func attach() {
        isShown = true
        guard stale else { return }
        if let print = sections().map(PageSection.fingerprint) ?? fingerprint(), print == builtPrint { stale = false; return }
        reload(reason: "attach stale")
    }

    func detach() { isShown = false }

    /// The page is now in front of the person. A page that reads its own data can refresh it here.
    func viewed() {}

    // The data changed while the page was in the cache.
    func markStale() { stale = true }

    // The first view of a page that builds later.
    func skeleton(_ col: NSStackView) {
        col.addFull(PageHeader(route.title, caption: "Loading…"))
        col.addFull(LoadingNote("Loading \(route.title)", height: 240))
    }

    private func skeletonRows() -> [PageSection] {
        [PageSection("skeleton", rows: [PageRow("header", route.title) { [route] in PageHeader(route.title, caption: "Loading…") },
                                        PageRow("loading", route.title) { [route] in LoadingNote("Loading \(route.title)", height: 240) }])]
    }

    // Pages with no `sections()` add their views to the page column.
    func build(_ col: NSStackView) {}

    // Pages that edit text return true, so a data change waits.
    var isEditing: Bool { view.window?.firstResponder is NSTextView }

    /// Text that the user did not save. The window asks before it leaves the page.
    var hasDraft: Bool { false }
    func dropDraft() {}

    func go(_ r: Route) { router.go(r) }
    private(set) lazy var commands = RowCommander(data: data) { [weak self] in self?.go($0) }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        pageBusy = false
    }
}

// The desktop window: sidebar, toolbar with back and forward, and the page.
final class AppWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let data: AppData
    let router = Router()
    private let split = NSSplitViewController()
    let sidebar = SidebarVC()
    private let host = NSViewController()
    private(set) var page: Page?
    // Pages that the window showed last, newest first. Back and forward show them without a new build.
    private var cache: [Page] = []
    private static let cacheSize = 6
    private var navItem: NSToolbarItemGroup?
    private var refreshButton: RefreshButton?
    private var changedWhileHidden = false
    // The change that waits for the gate or for the window to show.
    private var held: DataChange?
    /// Holds page updates while the person scrolls, clicks, uses a menu or edits.
    let gate = UpdateGate()
    let pill = HeldUpdatesPill()
    private var busObservation: ChangeBus.Observation?
    private var observers: [Any] = []
    private var monitor: Any?
    private var wheelEnd: DispatchWorkItem?
    private var holdCheck: Timer?
    private var popovers = Set<ObjectIdentifier>()
    private let makePage: (Route, AppData, Router) -> Page
    private var assistantItem: NSSplitViewItem?
    private(set) var assistantPanel: AssistantPanel?
    private var askButton: NSButton?

    init(data: AppData, makePage: @escaping (Route, AppData, Router) -> Page = PageFactory.make) {
        self.data = data
        self.makePage = makePage
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 820, height: 520)
        win.titleVisibility = .visible
        win.toolbarStyle = .unified
        win.tabbingMode = .disallowed
        win.center()
        win.setFrameAutosaveName("OverSireAppWindow")
        super.init(window: win)
        win.delegate = self

        host.view = Box(fill: Palette.bg, border: nil, radius: 0)
        host.view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: host.view.centerXAnchor),
            pill.topAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.topAnchor, constant: 10),
        ])
        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 200
        side.maximumThickness = 320
        side.canCollapse = true
        // Pages do not push the divider (PageScroll), but a stray constraint below 485 must not move it either.
        // Below a divider drag (490), so the user can still drag it.
        side.holdingPriority = .init(485)
        side.isCollapsed = GENERAL.sidebarCollapsed
        split.addSplitViewItem(side)
        let main = NSSplitViewItem(viewController: host)
        main.minimumThickness = 520
        split.addSplitViewItem(main)
        split.splitView.autosaveName = "OverSireSplit"
        win.contentViewController = split
        win.setContentSize(NSSize(width: 1180, height: 780))

        let tb = NSToolbar(identifier: "OverSireToolbar")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = false
        win.toolbar = tb

        sidebar.onPick = { [weak self] r in if self?.router.current != r { self?.router.go(r) } }
        sidebar.commander = RowCommander(data: data) { [weak self] in self?.router.go($0) }
        sidebar.onLive = { [weak self] in self?.router.go(.activity) }
        router.onChange = { [weak self] r in
            UILog.shown(r.title)
            if case .item(let k, let t) = r {
                EVENTS.viewed(k, page: t.rawValue)
                self?.data.projectStore.seen(key: k)
            }
            self?.display(r)
        }
        router.holdLeave = { [weak self] _, proceed in
            guard let page = self?.page, page.hasDraft else { return false }
            AlertConfirm.show(.init(title: "Leave without saving?", info: "The page has text that is not saved. It goes when you leave.",
                                    buttons: ["Leave", "Stay"], destructive: true), in: self?.window) {
                guard $0.button == 0 else { return }
                page.dropDraft()
                proceed()
            }
            return true
        }
        busObservation = data.bus.observe { [weak self] c in self?.dataChanged(c) }
        gate.onHeldChange = { [weak self] on in
            self?.pill.set(held: on)
            self?.watchHold(on)
        }
        pill.onShow = { [weak self] in self?.gate.flushNow() }
        observers.append(NotificationCenter.default.addObserver(forName: NewSessionController.changed, object: nil, queue: .main) { [weak self] n in
            self?.newSessionButton?.state = (n.object as? NewSessionController)?.isOpen == true ? .on : .off
        })
        observers.append(NotificationCenter.default.addObserver(forName: BusyTracker.changed, object: data.busy, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.syncRefresh()
        })
        observers.append(NotificationCenter.default.addObserver(forName: Updater.changed, object: data.updater, queue: .main) { [weak self] _ in
            self?.syncUpdateItem()
        })
        installSignals()
        display(router.current)
        syncUpdateItem()
        sidebar.live.show(data.relay, client: data.clientLink, name: data.clientName)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        monitor.map(NSEvent.removeMonitor)
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    var isVisible: Bool { window?.isVisible == true }

    /// The window state that a click on the menu bar icon reads. A full-screen app is a Space of its own.
    var iconClickState: IconClick.Window {
        guard let w = window else { return .closed }
        if w.isMiniaturized { return .minimized }
        guard w.isVisible else { return .closed }
        if !w.isOnActiveSpace { return .elsewhere }
        return NSApp.isActive && w.isKeyWindow ? .front : .background
    }

    /// Moves to the route without a focus change of the app. A hidden window shows.
    func go(_ route: Route, focus: String? = nil) {
        guard window?.isVisible == true else { show(route, focus: focus); return }
        router.go(route)
        if let focus { page?.focus(focus) }
    }

    /// The window of another app that was in front of this window, and the app that was in front, before `activateBehind`.
    private var behind: (window: Int, app: NSRunningApplication?)?

    /// Activates the app, but keeps the window behind the window of another app that was in front of it.
    func activateBehind() {
        guard let w = window, w.isVisible, !w.isMiniaturized, !NSApp.isActive, let above = Self.windowAbove(w.windowNumber) else {
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        behind = (above, NSWorkspace.shared.frontmostApplication)
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            token.map(NotificationCenter.default.removeObserver)
            if self?.behind?.window == above { w.order(.below, relativeTo: above) }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Undoes `activateBehind` when the panel closes. AppKit makes the window key and brings it to the front.
    func returnBehind() {
        guard let b = behind else { return }
        behind = nil
        guard let w = window, w.isVisible, !w.isMiniaturized else { return }
        w.order(.below, relativeTo: b.window)
        if NSApp.isActive { b.app?.activate(options: []) }
    }

    /// The normal window of another app directly in front of the window `n`.
    private static func windowAbove(_ n: Int) -> Int? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], CGWindowID(n)) as? [[String: Any]] ?? []
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        return list.last { $0[kCGWindowLayer as String] as? Int == 0 && $0[kCGWindowOwnerPID as String] as? Int != pid }?[kCGWindowNumber as String] as? Int
    }

    func show(_ route: Route? = nil, focus: String? = nil) {
        behind = nil
        if let route { router.go(route) }
        if let focus { page?.focus(focus) }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        // macOS 14+ can refuse the activation, for example for a link opened from a terminal.
        window?.orderFrontRegardless()
    }

    // MARK: Pages

    private func display(_ r: Route) {
        // A route change never waits. The held change is in the new build, or marks the old page stale.
        if held != nil, let page, !page.route.samePage(r) { page.markStale() }
        held = nil
        gate.flushNow()
        if let page, page.route.samePage(r) {
            page.show(r)
        } else {
            page?.view.removeFromSuperview()
            page?.removeFromParent()
            page?.detach()
            let cached = cache.first { $0.route.samePage(r) }
            let p = cached ?? makePage(r, data, router)
            cache.removeAll { $0 === p }
            cache.insert(p, at: 0)
            if cache.count > Self.cacheSize { cache.removeLast(cache.count - Self.cacheSize) }
            host.addChild(p)
            p.view.translatesAutoresizingMaskIntoConstraints = false
            host.view.addSubview(p.view, positioned: .below, relativeTo: pill)
            NSLayoutConstraint.activate([
                p.view.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
                p.view.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
                p.view.topAnchor.constraint(equalTo: host.view.topAnchor),
                p.view.bottomAnchor.constraint(equalTo: host.view.bottomAnchor),
            ])
            page = p
            p.titleBarChanged = { [weak self, weak p] in
                guard let self, let p, self.page === p else { return }
                self.applyTitle()
            }
            p.attach()
            if cached != nil, p.route != r { p.show(r) }
        }
        applyTitle()
        updateNav()
        reloadSidebar()
        syncRefresh()
        if isVisible { page?.viewed() }
    }

    private func applyTitle() {
        guard let page else { return }
        let bar = page.titleBar ?? (page.route.title, page.route.crumbs.joined(separator: " › "))
        window?.title = bar.title
        window?.subtitle = bar.subtitle
        window?.setAccessibilityTitle("OverSire, \(bar.title)")
    }

    func windowDidBecomeKey(_ notification: Notification) { page?.viewed() }

    /// The identifier of the project page in front, when the window shows it.
    var frontProject: String? {
        guard let w = window, w.isVisible, !w.isMiniaturized, case .project(let id)? = page?.route else { return nil }
        return id
    }

    // The bus gives one change for each burst. Pages that do not show the changed data drop it.
    // The shown page updates through the gate, so it does not change under the cursor.
    private func dataChanged(_ c: DataChange) {
        defer { syncRefresh() }
        if c.domains.contains(.connection) { sidebar.live.show(data.relay, client: data.clientLink, name: data.clientName) }
        for p in cache where p !== page { p.receive(c) }
        // A window behind other windows builds when it shows again. A build blocks the main thread and the menu bar panel.
        // It holds the change with no `wants` check: that check builds the sections of the page.
        guard isOnScreen else {
            if held == nil { held = c } else { held?.merge(c) }
            changedWhileHidden = true
            return
        }
        if page?.wants(c) == true { if held == nil { held = c } else { held?.merge(c) } }
        reloadSidebar()
        if held != nil { gate.submit { [weak self] in self?.applyHeld() } }
    }

    private func applyHeld() {
        guard let c = held else { return }
        held = nil
        page?.receive(c)
    }

    private var isOnScreen: Bool { isVisible && window?.occlusionState.contains(.visible) == true }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard changedWhileHidden, isOnScreen else { return }
        changedWhileHidden = false
        reloadSidebar()
        if let c = held, page?.wants(c) != true { held = nil }
        if held != nil { gate.submit { [weak self] in self?.applyHeld() } }
    }

    func windowDidUpdate(_ notification: Notification) {
        if page?.isEditing == true { gate.begin(.editing) } else { gate.end(.editing) }
    }

    // MARK: Update gate

    // The signals that hold a page update: a scroll, a mouse press, a menu, a sheet or popover, text editing.
    private func installSignals() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]) { [weak self] e in
            self?.signal(e)
            return e
        }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.gate.begin(.menu)
        })
        observers.append(nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            // A menu takes the mouse up of the press that opened it.
            self?.gate.end(.mouse)
            self?.gate.end(.menu)
        })
        observers.append(nc.addObserver(forName: NSWindow.willBeginSheetNotification, object: window, queue: .main) { [weak self] _ in
            self?.gate.begin(.sheet)
        })
        observers.append(nc.addObserver(forName: NSWindow.didEndSheetNotification, object: window, queue: .main) { [weak self] _ in
            self?.gate.end(.sheet)
        })
        observers.append(nc.addObserver(forName: NSPopover.didShowNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let p = n.object as? NSPopover, p.contentViewController?.view.window?.parent === self.window else { return }
            self.popovers.insert(ObjectIdentifier(p))
            self.gate.begin(.sheet)
        })
        observers.append(nc.addObserver(forName: NSPopover.didCloseNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let p = n.object as? NSPopover, self.popovers.remove(ObjectIdentifier(p)) != nil, self.popovers.isEmpty else { return }
            self.gate.end(.sheet)
        })
    }

    private func signal(_ e: NSEvent) {
        guard e.window === window else { return }
        switch e.type {
        case .scrollWheel:
            // A wheel has no end event. The scroll ends 0.3 s after the last wheel event, momentum included.
            gate.begin(.scroll)
            wheelEnd?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.gate.end(.scroll) }
            wheelEnd = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        case .leftMouseDown, .rightMouseDown: gate.begin(.mouse)
        case .leftMouseUp, .rightMouseUp: gate.end(.mouse)
        default: break
        }
    }

    // While an update waits, a lost mouse up must not hold it for ever.
    private func watchHold(_ on: Bool) {
        holdCheck?.invalidate()
        holdCheck = nil
        guard on else { return }
        holdCheck = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            if NSEvent.pressedMouseButtons == 0 { self?.gate.end(.mouse) }
        }
    }

    func reloadSidebar() {
        sidebar.set(SidebarModel(data: data).lines(), selected: router.current.sidebarKey)
    }

    func windowWillClose(_ notification: Notification) {
        GENERAL.sidebarCollapsed = split.splitViewItems.first?.isCollapsed ?? false
        saveConfig()
    }

    // MARK: Toolbar

    private let navId = NSToolbarItem.Identifier("nav")
    private let paletteId = NSToolbarItem.Identifier("palette")
    private let refreshId = NSToolbarItem.Identifier("refresh")
    private let settingsId = NSToolbarItem.Identifier("settings")
    private let copyId = NSToolbarItem.Identifier("copy")
    private let newSessionId = NSToolbarItem.Identifier("newSession")
    private let updateId = NSToolbarItem.Identifier("update")
    private let askId = NSToolbarItem.Identifier("ask")
    private var newSessionButton: NSButton?

    // apple.terminal with a small plus at the bottom right. SF Symbols has no such symbol.
    private static let newSessionImage: NSImage = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let term = NSImage(systemSymbolName: "apple.terminal", accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
        let plus = NSImage(systemSymbolName: "plus.circle.fill", accessibilityDescription: nil)!
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .bold))!
        let size = NSSize(width: term.size.width + 4, height: term.size.height + 3)
        let img = NSImage(size: size, flipped: false) { _ in
            term.draw(in: NSRect(x: 0, y: 3, width: term.size.width, height: term.size.height))
            plus.draw(in: NSRect(x: size.width - plus.size.width, y: 0, width: plus.size.width, height: plus.size.height))
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "New session"
        return img
    }()

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace, navId, newSessionId, .sidebarTrackingSeparator, .flexibleSpace, paletteId, askId, copyId, refreshId, settingsId]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) + [updateId] }

    // The "Update ready" chip shows only while a downloaded update waits for a click.
    private func syncUpdateItem() {
        guard let tb = window?.toolbar else { return }
        let at = tb.items.firstIndex { $0.itemIdentifier == updateId }
        if let at { tb.removeItem(at: at) }
        guard data.updater.readyVersion != nil, let p = tb.items.firstIndex(where: { $0.itemIdentifier == paletteId }) else { return }
        tb.insertItem(withItemIdentifier: updateId, at: p)
    }

    @objc private func openUpdates() { router.go(.settings(.general, anchor: SettingsAnchor.startup.rawValue)) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case navId:
            let g = NSToolbarItemGroup(itemIdentifier: id, images: [
                NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward")!,
            ], selectionMode: .momentary, labels: ["Back", "Forward"], target: self, action: #selector(navClicked(_:)))
            g.controlRepresentation = .expanded
            g.label = "Back and forward"
            navItem = g
            return g
        case newSessionId:
            let i = NSToolbarItem(itemIdentifier: id)
            let b = NSButton(image: Self.newSessionImage, target: self, action: #selector(openNewSession(_:)))
            b.bezelStyle = .texturedRounded
            b.setButtonType(.pushOnPushOff)
            b.widthAnchor.constraint(equalToConstant: 32).isActive = true
            b.toolTip = "New session (⌃⌥⌘N)"
            b.setAccessibilityLabel("New session, Control Option Command N")
            newSessionButton = b
            i.view = b
            i.label = "New session"
            return i
        case paletteId:
            let i = NSToolbarItem(itemIdentifier: id)
            let b = NSButton(title: "Search or jump to…  ⌘K", target: self, action: #selector(openPalette))
            b.bezelStyle = .texturedRounded
            b.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.setAccessibilityLabel("Search or jump to, Command K")
            i.view = b
            i.label = "Search"
            return i
        case askId:
            let i = NSToolbarItem(itemIdentifier: id)
            let b = NSButton(title: "Ask  ⌘J", target: self, action: #selector(toggleAssistant(_:)))
            b.bezelStyle = .texturedRounded
            b.setButtonType(.pushOnPushOff)
            b.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.contentTintColor = AI_COLOR
            b.toolTip = "Ask the assistant (⌘J)"
            b.setAccessibilityLabel("Ask the assistant, Command J")
            b.state = assistantShown ? .on : .off
            askButton = b
            i.view = b
            i.label = "Ask"
            return i
        case refreshId:
            let i = NSToolbarItem(itemIdentifier: id)
            let b = RefreshButton(target: self, action: #selector(refreshNow))
            refreshButton = b
            b.show(data.busy, parts: page?.parts ?? [])
            let more = IconButton("chevron.down", label: "Parts of the page", tip: "The parts of this page, one by one") { [weak self, weak b] in
                self?.showPartsMenu(from: b)
            }
            more.widthAnchor.constraint(equalToConstant: 18).isActive = true
            i.view = NSStackView(h: [b, more], spacing: 0)
            i.label = "Refresh"
            return i
        case copyId:
            let i = NSToolbarItem(itemIdentifier: id)
            let b = NSPopUpButton(frame: .zero, pullsDown: true)
            b.bezelStyle = .texturedRounded
            b.menu = copyLinkMenu()
            b.widthAnchor.constraint(equalToConstant: 44).isActive = true
            b.toolTip = "Copy the link of this page"
            b.setAccessibilityLabel("Copy link menu")
            i.view = b
            i.label = "Copy link"
            return i
        case updateId:
            let i = NSToolbarItem(itemIdentifier: id)
            let v = data.updater.readyVersion ?? ""
            let b = NSButton(title: "Update ready · v\(v)", target: self, action: #selector(openUpdates))
            b.bezelStyle = .texturedRounded
            b.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.contentTintColor = Palette.ok
            b.toolTip = "v\(v) is downloaded and verified. Open Settings › General to install."
            b.setAccessibilityLabel("Update ready, version \(v). Open the update settings")
            i.view = b
            i.label = "Update ready"
            return i
        case settingsId:
            let i = NSToolbarItem(itemIdentifier: id)
            let b = NSButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")!, target: self,
                             action: #selector(openSettings))
            b.bezelStyle = .texturedRounded
            b.widthAnchor.constraint(equalToConstant: 32).isActive = true
            b.toolTip = "Settings (⌘,)"
            i.view = b
            i.label = "Settings"
            return i
        default:
            return nil
        }
    }

    private func updateNav() {
        navItem?.subitems.first?.isEnabled = router.canGoBack
        navItem?.subitems.last?.isEnabled = router.canGoForward
    }

    @objc private func navClicked(_ g: NSToolbarItemGroup) {
        if g.selectedIndex == 0 { router.back() } else { router.forward() }
    }

    @objc func goBack(_ sender: Any?) { router.back() }
    @objc func goForward(_ sender: Any?) { router.forward() }
    // The first item of a pull-down menu is its title.
    func copyLinkMenu() -> NSMenu {
        let m = NSMenu()
        let head = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        head.image = NSImage(systemSymbolName: "link", accessibilityDescription: "Copy link menu")
        m.addItem(head)
        for (title, action) in [("Copy app link", #selector(copyAppLink)), ("Copy web link", #selector(copyWebLink)),
                                ("Copy Markdown link", #selector(copyMarkdownLink))] {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = self
            m.addItem(it)
        }
        return m
    }

    // Page has no focus value to read, so a copied link has no focus.
    private var copyTarget: Target { Target(router.current) }

    @objc func copyAppLink() { RowActions.copy(copyTarget.url.absoluteString) }

    @objc func copyWebLink() {
        guard let base = WebLink.base() else { return }
        RowActions.copy(WebLink.url(copyTarget, base: base).absoluteString)
    }

    @objc func copyMarkdownLink() {
        let r = router.current
        var title = r.title
        if case .item(let k, _) = r, let t = data.projectStore.item(key: k)?.item.title { title = "\(k) \(t)" }
        RowActions.copy(WebLink.markdown(copyTarget, title: title, base: WebLink.base()))
    }
    /// ⌘R: the app data and the parts of the page. An ⌥-click does everything.
    @objc func refreshNow() {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true { return refreshEverything() }
        data.refresh(force: true, completion: nil)
        page?.refresh(nil)
    }

    /// ⌥⌘R: the page, Plane, the reviews, the daemons.
    @objc func refreshEverything() {
        data.refresh(force: true, completion: nil)
        page?.refresh(nil)
        data.projectStore.refresh(data.projectStore.tracked.map(\.ref.storeKey), force: true, priority: .user) { _ in }
        Task { await REVIEWS.refresh() }
        ENV.machines?.refresh(probe: true)
        AgentModelBook.shared.reloadFailed()
    }

    private func syncRefresh() {
        refreshButton?.show(data.busy, parts: page?.parts ?? [])
    }

    private func showPartsMenu(from b: NSView?) {
        guard let b else { return }
        let menu = RefreshButton.menu(for: page?.parts ?? [], page: { [weak self] in self?.refreshNow() },
                                      everything: { [weak self] in self?.refreshEverything() })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }
    @objc func toggleSidebarNow(_ sender: Any?) { split.toggleSidebar(sender) }
    func setSidebarWidth(_ w: CGFloat) { split.splitView.setPosition(w, ofDividerAt: 0) }
    @objc func openPalette() { CommandPalette.show(over: self) }

    // MARK: Assistant

    static let assistantWidth: CGFloat = 404

    var assistantShown: Bool { assistantItem?.isCollapsed == false }

    /// ⌘J and the Ask button.
    @objc func toggleAssistant(_ sender: Any?) {
        if assistantShown { hideAssistant() } else { showAssistant() }
    }

    func showAssistant() {
        if assistantItem == nil {
            let p = AssistantPanel(controller: data.assistant, owner: self)
            p.onClose = { [weak self] in self?.hideAssistant() }
            let item = NSSplitViewItem(viewController: p)
            item.minimumThickness = 320
            item.maximumThickness = 560
            item.canCollapse = true
            item.isCollapsed = true
            // The page gives way first when the window gets smaller.
            item.holdingPriority = .init(260)
            split.addSplitViewItem(item)
            assistantItem = item
            assistantPanel = p
        }
        guard let item = assistantItem, let win = window else { return }
        if item.isCollapsed {
            // The window grows when the page would get too narrow.
            let side = split.splitViewItems.first?.isCollapsed == false ? sidebar.view.frame.width : 0
            let need = side + 520 + Self.assistantWidth + 2
            if win.frame.width < need, let screen = win.screen?.visibleFrame {
                var f = win.frame
                f.size.width = min(need, screen.width)
                f.origin.x = max(screen.minX, min(f.origin.x, screen.maxX - f.width))
                win.setFrame(f, display: true)
            }
            item.isCollapsed = false
            split.splitView.layoutSubtreeIfNeeded()
            let w = item.viewController.view.frame.width
            if w < item.minimumThickness || w > item.maximumThickness || abs(w - Self.assistantWidth) > 1 && !assistantSized {
                split.splitView.setPosition(split.splitView.bounds.width - Self.assistantWidth - split.splitView.dividerThickness,
                                            ofDividerAt: split.splitViewItems.count - 2)
            }
            assistantSized = true
        }
        askButton?.state = .on
        assistantPanel?.render()
        assistantPanel?.focusComposer()
    }

    private var assistantSized = false

    /// Removes the panel. The next show makes it again from data.assistant, for example after a change in Settings › AI.
    func resetAssistant() {
        guard let item = assistantItem else { return }
        let shown = assistantShown
        split.removeSplitViewItem(item)
        assistantItem = nil
        assistantPanel = nil
        assistantSized = false
        askButton?.state = .off
        if shown { showAssistant() }
    }

    func hideAssistant() {
        assistantItem?.isCollapsed = true
        askButton?.state = .off
        window?.makeFirstResponder(page?.view)
    }

    /// What the assistant sees: the route, the title and the rows in view.
    var pageContext: PageContext {
        page?.context ?? PageContext(route: router.current.path, title: router.current.title)
    }
    @objc func openNewSession(_ sender: NSButton) {
        guard let s = (NSApp.delegate as? GHActionsBar)?.newSession else { return }
        if s.isOpen { s.panel?.cancelOperation(nil) } else { s.show(near: sender) }
        sender.state = s.isOpen ? .on : .off
    }
    @objc func openSettings() { if case .settings = router.current { return }; router.go(.settings(.general)) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(goBack(_:)): return router.canGoBack
        case #selector(goForward(_:)): return router.canGoForward
        case #selector(copyAppLink): item.toolTip = copyTarget.url.absoluteString; return true
        case #selector(copyWebLink):
            let base = WebLink.base()
            item.toolTip = base.map { WebLink.url(copyTarget, base: $0).absoluteString } ?? "No daemon gives web links. Update oversire on the home Mac."
            return base != nil
        default: return true
        }
    }
}

// The sidebar lines and their counts.
struct SidebarModel {
    let data: AppData

    func lines() -> [SidebarLine] {
        let store = data.projectStore
        let running = activeRuns(data.grouped).count
        let failing = failingRuns(data.grouped).count
        let agents = data.agentIndex.agents.values
        let waiting = agents.filter { $0.phase == .waiting }.count
        let mine = store.snapshots.values.reduce(0) { n, s in
            n + s.rootItems.filter { $0.isMine(s.me) && !s.isFinished($0) }.count
        }
        let prs = data.prGrouped.reduce(0) { $0 + $1.1.count }
        let intake = store.snapshots.values.reduce(0) { $0 + ($1.intake?.count ?? 0) }

        func e(_ r: Route, _ title: String, _ symbol: String, badge: Int? = nil, alert: Int = 0, tone: NSColor? = nil,
               what: String = "") -> SidebarLine {
            var text: String?
            if alert > 0 { text = "\(alert)" } else if let badge, badge > 0 { text = "\(badge)" }
            let label = text.map { _ in (alert > 0 ? "\(alert) \(what), " : "") + (badge.map { "\($0) total" } ?? "") }
            return .entry(SidebarEntry(key: r.sidebarKey, route: r, title: title, symbol: symbol, badge: text,
                                       badgeTone: alert > 0 ? tone : nil, badgeLabel: label))
        }

        var out: [SidebarLine] = [
            e(.home, "Home", "house", alert: NeedsYou.collect(data).count, tone: Palette.bad, what: "need you"),
            e(.work(.items), "Work", "person.crop.circle", badge: mine, alert: waiting, tone: Palette.warn, what: "need input"),
            e(.runs(.all), "Runs", "play.circle", badge: running, alert: failing, tone: Palette.bad, what: "failing"),
            e(.prs, "Pull requests", "arrow.triangle.pull", badge: prs),
            e(.artifacts(nil), "Artifacts", "square.on.square"),
            e(.insights(.overview), "Insights", "chart.bar", alert: data.insights.newCount, tone: Palette.warn, what: "new findings"),
        ]
        // Intake needs a tracker with intake.
        if data.has(.intake) { out.insert(e(.intake(nil), "Intake", "tray.and.arrow.down", badge: intake, alert: intake, tone: Palette.intake, what: "wait for triage"), at: 2) }
        let projects = PROJECTS_CFG.sorted(store.tracked).filter { !PROJECTS_CFG.local($0.identifier).hidden }
        if !projects.isEmpty {
            out.append(.header("Projects"))
            for p in projects {
                let open = store.snapshots[p.ref.storeKey].map { $0.notDoneCount($0.rootItems) } ?? 0
                let r = Route.project(p.identifier.uppercased())
                out.append(.entry(SidebarEntry(key: r.sidebarKey, route: r, title: p.title, symbol: "folder",
                                               badge: open > 0 ? "\(open)" : nil, badgeTone: nil,
                                               badgeLabel: "\(open) open",
                                               initial: (String(p.identifier.prefix(1)), repoColor(p.identifier)))))
            }
        }
        out.append(.header("Views"))
        out.append(e(.activity, "Activity", "clock.arrow.circlepath"))
        out.append(e(.runs(.failed), "Failing runs", "xmark.octagon", badge: failing))
        out.append(e(.runs(.unlinked), "Unlinked runs", "link.badge.plus"))
        return out
    }
}

// Makes the page for a route.
enum PageFactory {
    static func make(_ r: Route, data: AppData, router: Router) -> Page {
        switch r {
        case .home: return HomePage(r, data: data, router: router)
        case .intake: return IntakeListPage(r, data: data, router: router)
        case .intakeItem: return IntakeDetailPage(r, data: data, router: router)
        case .activity: return ActivityPage(r, data: data, router: router)
        case .work(.items): return WorkPage(r, data: data, router: router)
        case .work(.epics): return EpicsPage(r, data: data, router: router)
        case .work(.review): return ReviewPage(r, data: data, router: router)
        case .work(.worktrees): return AgentsPage(r, data: data, router: router)
        case .work(.lanes): return QueueIndexPage(r, data: data, router: router)
        case .project: return ProjectPage(r, data: data, router: router)
        case .projectSettings: return ProjectSettingsPage(r, data: data, router: router)
        case .item: return ItemPage(r, data: data, router: router)
        case .epic: return EpicPage(r, data: data, router: router)
        case .runs: return RunsPage(r, data: data, router: router)
        case .run: return RunPage(r, data: data, router: router)
        case .verifyRun: return VerifyRunPage(r, data: data, router: router)
        case .conductRun: return ConductRunPage(r, data: data, router: router)
        case .settings: return SettingsPage(r, data: data, router: router)
        case .prs: return PRsPage(r, data: data, router: router)
        case .artifacts(let f): return ArtifactsListPage(f, data: data, router: router)
        case .insights: return InsightsPage(r, data: data, router: router)
        }
    }
}

// The toolbar refresh button. It shows a spinner while OverSire loads, and the tooltip names the work.
// A dot says that a part of the page did not load. Each state has words in the tooltip and the label.
final class RefreshButton: NSButton {
    private let spinner = Spinner()
    private let arrow = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")
    private let dot = Box(fill: Palette.bad, border: nil, radius: 3.5)
    /// For tests: true while the dot shows.
    var showsDot: Bool { !dot.isHidden }

    init(target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        bezelStyle = .texturedRounded
        image = arrow
        imagePosition = .imageOnly
        addSubview(spinner)
        addSubview(dot)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 32),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            dot.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            dot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])
        spinner.isHidden = true
        dot.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ busy: BusyTracker, parts: [PagePart]) {
        let on = busy.isBusy
        spinner.isHidden = !on
        image = on ? nil : arrow
        let failed = parts.filter { $0.state.didFail }
        dot.isHidden = failed.isEmpty
        var tip = busy.labels
        if !failed.isEmpty { tip.append(contentsOf: failed.map { "\($0.title) did not load" }) }
        tip.append("Refresh now (⌘R) · Refresh everything (⌥⌘R)")
        toolTip = tip.joined(separator: "\n")
        var label = on ? "Refresh. " + busy.labels.joined(separator: ". ") : "Refresh"
        if !failed.isEmpty { label += (on ? ". " : ". ") + "\(failed.count) part\(failed.count == 1 ? "" : "s") of the page did not load" }
        setAccessibilityLabel(label)
    }

    /// One item for each part, then the page and everything.
    static func menu(for parts: [PagePart], page: @escaping () -> Void, everything: @escaping () -> Void) -> NSMenu {
        let menu = NSMenu(title: "Refresh")
        menu.autoenablesItems = false
        if parts.isEmpty {
            let none = NSMenuItem(title: "This page has no parts to refresh", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for p in parts {
            let item = ClosureItem("\(p.title) · \(p.state.word)", p.refresh)
            item.image = NSImage(systemSymbolName: p.state.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let now = ClosureItem("Refresh page", page)
        now.keyEquivalent = "r"
        now.keyEquivalentModifierMask = .command
        let all = ClosureItem("Refresh everything", everything)
        all.keyEquivalent = "r"
        all.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(now)
        menu.addItem(all)
        return menu
    }
}
