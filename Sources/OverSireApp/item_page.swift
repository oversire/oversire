import Cocoa
import OverSireCore
import OverSireSync
import OverSireAssistant

// A chip that opens a menu of choices, for status, priority and the like.
final class MenuChip: Chiplet {
    private var actions: [NSMenuItem] = []

    init(_ text: String, symbol: String? = nil, icon: NSView? = nil, color: NSColor = Palette.fg, choices: @escaping () -> [NSMenuItem]) {
        super.init(text, symbol: symbol, icon: icon, color: color)
        onClick = { [weak self] in
            guard let self else { return }
            self.actions = choices()
            let m = NSMenu()
            self.actions.forEach { m.addItem($0) }
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: self.bounds.height + 3), in: self)
        }
        setAccessibilityRole(.popUpButton)
    }
    required init?(coder: NSCoder) { fatalError() }
}

// The page of one work item: its summary, status, session, sub-items and activity.
final class ItemPage: Page, NSTextFieldDelegate {
    override var fillsHeight: Bool { tab == .subitems || tab == .changes }
    private let subTable = ColumnLayout(id: "subitems-2", columns: ItemLine.columns())
    private enum Source: String, CaseIterable {
        case all = "All", tracker = "Tracker", github = "GitHub", orca = "Orca", oversire = "OverSire"

        /// The tracker source shows the name of the tracker of the item.
        func title(_ tracker: String) -> String { self == .tracker ? tracker : rawValue }
    }

    private let markdown = MarkdownView(width: 600)
    private var markdownHeight: NSLayoutConstraint?
    // The description editor (OVERSIRE-612). The unsaved text lives in `data.descriptionDrafts`.
    private(set) var descEditor: DescriptionEditor?
    private var savedAt: Date?
    private var lastCurrent: CurrentBody?
    private var titleTries = 0
    private var keyMonitor: Any?
    private let summaryMarkdown = MarkdownView(width: 600)
    private var summaryHeight: NSLayoutConstraint?
    private var descriptionOpen = false
    private var hiddenSummaries: Set<String> = []
    private var timeline: [ActivityEntry]?
    /// The source app of a client did not give the timeline.
    private var timelineFailed = false
    private var tail: [String] = []
    /// The live terminal or chat of the session, when its daemon gives a stream (OVERSIRE-285, OVERSIRE-286).
    private var live: LiveSessionCard?
    private var streamChecked = Date.distantPast
    private var tailAt = Date.distantPast
    private var saving: String?
    private weak var epicChipView: NSView?
    private var refining = false
    private var note: (Tone, String)?
    private var cleanupOff: Set<String> = []   // safe cleanup lines that the user unchecked
    private var activitySource = Source.all
    /// The Usage tab (OVERSIRE-892): the account filter, the epic share switch, the measure and the accounts of the last page.
    var usageAccount: String?
    var usageEpicShare = UserDefaults.standard.bool(forKey: "usageEpicShare")
    var usageMeasure = UsageMeasure.saved
    var usageAccounts: [String] = []
    /// The Time tab (OVERSIRE-920): the agent filter, the sub-items switch, the open turn detail and the turn that a Timeline chip asked for.
    var timeAgent = ""
    var timeTree = true
    var timeTurn: String?
    var timeWantedTurn: DateInterval?
    /// Your last look of the item on this Mac before this visit, and the time of this visit (OVERSIRE-383).
    private var localLook: Date?
    private var openedAt = Date()
    private var recapOpen = false
    /// The Timeline tab (OVERSIRE-384).
    private var timelineReal = false
    private var timelineFilter = TimelineFilter.all
    private var timelinePin: TimelineGraphView.Target?
    /// The open row of the Timeline table, and the row that gets focus after the rebuild (OVERSIRE-398).
    private var timelineOpen: String?
    private var timelineFocus: String?
    /// The open row that shows itself again when its comment gets its height.
    private var timelineReveal: String?
    private weak var timelineDetail: NSView?
    /// For `--uishots`: the row that opens first.
    static var presetOpen: String?
    static var payloadMode = EventDetailCard.Mode.rendered
    private let eventMarkdown = MarkdownView(width: 600)
    private lazy var comments = CommentBook { [weak self] key, done in
        guard let self else { return done(.failure(.notFound)) }
        self.data.projectStore.comments(key: key, done: done)
    }
    /// The item of the open comment row: the key of its comments part.
    private var commentKey: String?
    private var replyField: NSTextField?
    private var commentField: NSTextField?
    private var askField: NSTextField?
    private var asking = false
    private var sending = false
    private var pendingComment: String?
    private var questionCards: [QuestionID: QuestionCard] = [:]
    private lazy var needsYou = NeedsYouCard(page: self)
    private lazy var runbookTab: RunbookTab = {
        let t = RunbookTab()
        t.reload = { [weak self] in self?.reload() }
        t.window = { [weak self] in self?.view.window }
        t.go = { [weak self] in self?.go($0) }
        return t
    }()
    private lazy var changesTab: ReviewChangesTab = {
        let t = ReviewChangesTab()
        t.reload = { [weak self] in self?.reload() }
        t.window = { [weak self] in self?.view.window }
        t.go = { [weak self] in self?.go($0) }
        return t
    }()
    private lazy var planTab: ReviewPlanTab = {
        let t = ReviewPlanTab()
        t.reload = { [weak self] in self?.reload() }
        t.window = { [weak self] in self?.view.window }
        return t
    }()

    override var pageWidth: CGFloat { 960 }

    private var key: String { if case .item(let k, _) = route { return k }; return "" }
    private var tab: Route.ItemTab { if case .item(_, let t) = route { return t }; return .overview }

    override func viewDidLoad() {
        markdown.translatesAutoresizingMaskIntoConstraints = true
        markdown.onHeight = { [weak self] h in self?.markdownHeight?.constant = max(24, h) }
        markdown.onDoubleClick = { [weak self] in self?.beginDescriptionEdit() }
        summaryMarkdown.translatesAutoresizingMaskIntoConstraints = true
        summaryMarkdown.onHeight = { [weak self] h in self?.summaryHeight?.constant = max(20, h) }
        super.viewDidLoad()
    }

    override func show(_ r: Route) {
        if case .item(let k, let t) = r, k != key || t != tab {
            if k != key {
                timeline = nil; timelineFailed = false; tail = []; descriptionOpen = false
                descEditor = nil; savedAt = nil; lastCurrent = nil
                localLook = JOURNAL.lastLook(k)
                openedAt = Date()
                recapOpen = false
                timelinePin = nil
                timelineOpen = nil
                timeAgent = ""
                timeTree = true
                timeTurn = nil
                timeWantedTurn = nil
                JOURNAL.look(k, at: openedAt)
            }
            tailAt = .distantPast
            dropLive()
        }
        super.show(r)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.editKey(e) ?? e }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        keyMonitor.map(NSEvent.removeMonitor)
        keyMonitor = nil
        dropLive()
    }

    // E starts the edit of the description, unless a text field has the keyboard.
    private func editKey(_ e: NSEvent) -> NSEvent? {
        guard isShown, tab == .overview, e.window === view.window, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              e.charactersIgnoringModifiers == "e", descEditor == nil, !(view.window?.firstResponder is NSText) else { return e }
        beginDescriptionEdit()
        return descEditor == nil ? e : nil
    }

    private func dropLive() {
        live?.stop()
        live = nil
        streamChecked = .distantPast
    }

    override var watches: DataDomains {
        var d: DataDomains = [.projects, .agents, .questions, .queue, .summaries, .config, .intake, .runbooks, .reviews]
        switch tab {
        case .overview: d.formUnion([.relations, .planner, .runs, .prs, .events])
        case .activity: d.formUnion([.runs, .prs, .events, .usage])
        case .usage, .time: d.formUnion([.usage, .events])
        case .session: d.formUnion([.runs, .prs])
        case .runbook, .subitems, .plan, .changes: break
        }
        return d
    }
    override var shownItems: Set<String>? { [key.uppercased(), key] }
    override var shownProjects: Set<String>? { data.projectStore.item(key: key).map { [$0.0] } }

    override var isEditing: Bool {
        super.isEditing || !(replyField?.stringValue.isEmpty ?? true) || !(commentField?.stringValue.isEmpty ?? true) || !(askField?.stringValue.isEmpty ?? true)
            || questionCards.values.contains { $0.isTyping } || descEditor != nil
    }

    // The fetches of the page run here, not in `sections()`: the window calls `sections()` for each change.
    override func reload(reason: String) {
        if UIShots.shooting, let state = UIShots.description, !shotDone, key.uppercased() == "FRITZ-17",
           let (pk, snap, item) = data.projectStore.item(key: key) {
            shotDescription(state, pk: pk, snap: snap, item: item)
            return
        }
        if let (_, snap, item) = data.projectStore.item(key: key) {
            loadData(item: item, stream: data.workstreams.stream(key))
            if tab == .overview, data.projectStore.relations.supports(item.key) { data.projectStore.relations.load([item.key]) }
            loadReview()
            if tab == .overview || tab == .activity { JOURNAL.load(item.key) }
            if tab == .activity, let p = item.parentId.flatMap({ snap.key(of: $0) }) { JOURNAL.load(p) }
            if tab == .usage { usageQueries(item: item, snap: snap).forEach { USAGE.load($0) } }
            if tab == .time {
                TIME.load(timeQuery(item: item))
                if !timeAgent.isEmpty { TIME.load(timeAllQuery(item: item)) }
                TIME.loadSpans(spanQuery(item: item))
            }
            if tab == .activity, JOURNAL.rows(key)?.contains(where: { $0.tokens != nil }) == true { USAGE.load(timelineUsageQuery(item)) }
            if tab == .overview, let (snap, cu) = catchUp(), let rows = JOURNAL.rows(key) {
                RECAPS.want(key, title: item.title, since: cu.since, rows: cu.fresh.isEmpty ? [] : rows.filter { r in cu.fresh.contains { $0.id == r.id } },
                            open: !snap.isClosed(item.statusOptionId))
            }
        } else {
            pageBusy = data.projectsLoading
        }
        super.reload(reason: reason)
    }

    // Each row hash holds only what the row shows. A change updates only the rows whose data changed.
    override func sections() -> [PageSection]? {
        let store = data.projectStore
        guard let (pk, snap, item) = store.item(key: key) else {
            let k = key, loading = data.projectsLoading
            return [PageSection("missing", rows: [
                PageRow("header", k) { PageHeader(k, caption: "Work item") },
                PageRow("body", k, loading) {
                    guard loading else {
                        return EmptyNote("OverSire has no item \(k). It may be in a project that OverSire does not track, or it was deleted.",
                                         symbol: "questionmark.square.dashed")
                    }
                    let c = ListCard()
                    c.add(LoadingNote("Loading \(k)"))
                    return c
                },
            ])]
        }
        let stream = data.workstreams.stream(key)
        var top = [headRow(snap: snap, item: item)] + ClientBanner.rows()
        if let note { top.append(PageRow("note", "\(note.0)", note.1) { Banner(note.0, title: note.1) }) }
        if snap.isDoneWithOpenSubItems(item) { top.append(openSubItemsRow(snap: snap, item: item)) }
        top.append(tabsRow(snap: snap, item: item))
        let rows: [PageRow]
        switch tab {
        case .overview: rows = overview(pk: pk, snap: snap, item: item, stream: stream)
        case .runbook: rows = runbook(snap: snap, item: item, stream: stream)
        case .session: rows = session(stream: stream)
        case .subitems: rows = subItems(snap: snap, item: item)
        case .activity: rows = activity(item: item, stream: stream)
        case .usage: rows = usageRows(snap: snap, item: item)
        case .time: rows = timeRows(snap: snap, item: item)
        case .plan: rows = reviewRows(.plan) { planTab.rows($0) }
        case .changes: rows = reviewRows(.code) { changesTab.rows($0) }
        }
        return [PageSection("top", pinned: true, rows: top), PageSection(tab.rawValue, rows: rows)]
    }

    // MARK: Review

    /// The desk of the open review of the item, from the daemon of its machine.
    private func reviewDesk(_ kind: ReviewKind) -> ReviewDesk? {
        REVIEWS.review(key, kind: kind).flatMap { REVIEWS.desk($0) }
    }

    /// Reads the review and the diff of the shown file. `Read.wants` stops a loop after a failure: the part tries again by itself.
    private func loadReview() {
        guard tab == .plan || tab == .changes, let desk = reviewDesk(tab == .plan ? .plan : .code) else { return }
        Task { await desk.load(force: false) }
        if tab == .changes, let f = desk.files.first(where: { $0.id == desk.file }) { Task { await desk.diff(f) } }
    }

    override func viewed() {
        if let pk = data.projectStore.item(key: key)?.key { data.projectStore.viewed(pk) }
    }

    override var parts: [PagePart] {
        var out: [PagePart] = []
        if let pk = data.projectStore.item(key: key)?.0 { out.append(data.projectStore.part([pk])) }
        switch tab {
        case .overview: out += (data.projectStore.relations.part(key).map { [$0] } ?? []) + [JOURNAL.part(key)]
        case .activity: out += [JOURNAL.part(key)] + (commentKey.flatMap { comments.part($0) }.map { [$0] } ?? [])
        case .runbook: out += RUNBOOKS.run(for: key).flatMap { runbookTab.part($0) }.map { [$0] } ?? []
        case .plan, .changes:
            if let desk = reviewDesk(tab == .plan ? .plan : .code) {
                out += desk.parts(file: desk.files.first { $0.id == desk.file }) + [REVIEWS.part(machine: desk.summary.machine)]
            }
        case .usage:
            if let (_, snap, item) = data.projectStore.item(key: key) {
                out += usageQueries(item: item, snap: snap).map { USAGE.part($0, title: "Token usage") }
            }
        case .time:
            if let (_, _, item) = data.projectStore.item(key: key) {
                out += [TIME.part(timeQuery(item: item), title: "Agent time"), TIME.spansPart(spanQuery(item: item), title: "Agent spans")]
            }
        case .session, .subitems: break
        }
        return out
    }

    /// The rows of a review tab, after a warning when the last read of its machine failed.
    private func reviewRows(_ kind: ReviewKind, _ tab: (ReviewDesk) -> [PageRow]) -> [PageRow] {
        guard let desk = reviewDesk(kind) else {
            if kind == .code, let p = REVIEWS.parent(of: key) { return REVIEWS.failureRows([p.machine]) + reviewedIn(p) }
            return REVIEWS.failureRows() + noReview(kind)
        }
        return REVIEWS.failureRows([desk.summary.machine]) + tab(desk)
    }

    /// A sub-item key as the focus of the Changes tab shows only the files of that sub-item.
    override func focus(_ id: String) {
        if tab == .usage, id.hasPrefix("usage-agent:"), revealAgent(id) { return }
        if tab == .time, id.hasPrefix(TimeFigures.focusPrefix), revealTurn(id) { return }
        if tab == .changes, let desk = reviewDesk(.code), desk.summary.part(id) != nil {
            desk.filter.item = id
            reload()
            return
        }
        super.focus(id)
    }

    /// A sub-item whose code folds into the review of its parent (OVERSIRE-591).
    private func reviewedIn(_ p: ReviewSummary) -> [PageRow] {
        let k = key, part = p.part(key)
        return [PageRow("reviewed-in", k, p.key, part?.state, part?.pending) { [weak self] in
            let c = Card(padding: 12, spacing: 8)
            let text = "The code of \(k) is reviewed in \(p.key), with the other sub-items."
                + (part.map { " Its group is \(ReviewRow.word($0.state))" + ($0.pending > 0 ? ", \($0.pending) pending comment\($0.pending == 1 ? "" : "s")." : ".") } ?? "")
            let open = ActionButton("Open \(p.key) Changes", symbol: "arrow.right", style: .primary) {
                // Show only the files of this sub-item in the parent.
                REVIEWS.desk(p)?.filter.item = k
                self?.go(.item(p.key, .changes))
            }
            c.add(NSStackView(h: [Glyph("square.stack", color: Palette.acc, size: 13), NSTextField.text(text, size: 12.5, color: Palette.mut, lines: 2), Spacer(), open], spacing: 8))
            return c
        }]
    }

    private func noReview(_ kind: ReviewKind) -> [PageRow] {
        let k = key
        return [PageRow("none", k, kind) {
            EmptyNote(kind == .plan ? "\(k) has no plan to review. A plan shows here when a Plan session hands off."
                                    : "\(k) has no code to review. Code shows here when its worktree group has commits and no session works in it.",
                      symbol: "checkmark.circle")
        }]
    }

    // A hash part for values that are not Hashable.
    private static func sig(_ parts: Any?...) -> String { parts.map { String(describing: $0) }.joined(separator: "|") }

    private func tabsRow(snap: ProjectSnapshot, item: Item) -> PageRow {
        let prog = snap.progress(of: item.id)
        let started = snap.started(of: item.id)
        let warn = snap.isDoneWithOpenSubItems(item)
        let asks = data.questions.count(key: key)
        let tab = self.tab
        let run = RUNBOOKS.run(for: key)
        let hasRun = run != nil || tab == .runbook
        let mark = run.map { RunbookTab.tone($0.state) }
        let plan = REVIEWS.review(key, kind: .plan), code = REVIEWS.review(key, kind: .code)
        let folded = code == nil ? REVIEWS.parent(of: key) : nil
        let hasPlan = plan != nil || tab == .plan, hasCode = code != nil || folded != nil || tab == .changes
        return PageRow("tabs", tab, prog.done, started, prog.total, warn, asks, hasRun, run?.state, run?.position, plan, code, folded?.key) { [unowned self] in
            let tabs = Route.ItemTab.allCases.filter { t in
                switch t {
                case .runbook: return hasRun
                case .plan: return hasPlan
                case .changes: return hasCode
                default: return true
                }
            }
            var sub = TabStrip.Tab(title: "Sub-items")
            if prog.total > 0 {
                sub.lead = [ProgressRing(done: prog.done, started: started, total: prog.total).sized(14)]
                if warn { sub.trail = [Glyph("exclamationmark.triangle.fill", color: Palette.warn, size: 11)] }
                sub.label = "Sub-items, \(prog.done) of \(prog.total) done" + (warn ? ", Done with open sub-items" : "")
            }
            let sessionTab = TabStrip.Tab(title: "Session", count: asks > 0 ? asks : nil,
                                          label: asks > 0 ? "Session, \(asks) question\(asks == 1 ? "" : "s")" : nil)
            var runTab = TabStrip.Tab(title: "Runbook")
            if let run, let mark {
                runTab.lead = [Glyph(mark.symbol, color: mark.color, size: 11)]
                runTab.label = "Runbook, \(mark.word)" + (run.position.map { ", step \($0) of \(run.runbook.steps.count)" } ?? "")
            }
            let strip = TabStrip(tabs: tabs.map { t -> TabStrip.Tab in
                switch t {
                case .overview: return TabStrip.Tab(title: "Overview")
                case .plan: return Self.reviewTab("Plan", plan, count: nil)
                case .runbook: return runTab
                case .session: return sessionTab
                case .changes: return Self.reviewTab("Changes", code, count: code?.fileCount)
                case .subitems: return sub
                case .usage: return TabStrip.Tab(title: "Usage")
                case .time: return TabStrip.Tab(title: "Time")
                case .activity: return TabStrip.Tab(title: "Timeline")
                }
            }, selected: tabs.firstIndex(of: tab) ?? 0)
            strip.onSelect = { [weak self] i in guard let self else { return }; self.go(.item(self.key, tabs[i])) }
            return NSStackView(h: [strip, Spacer()])
        }
    }

    /// A review tab: ◆ when it is your turn, ● while the agent works, ✕ on a conflict.
    static func reviewTab(_ title: String, _ s: ReviewSummary?, count: Int?) -> TabStrip.Tab {
        var t = TabStrip.Tab(title: title, count: count)
        guard let s else { return t }
        let mark = ReviewMark(s)
        t.lead = [mark.view(size: 11)]
        t.label = "\(title), \(mark.word)" + (count.map { ", \($0) files" } ?? "")
        return t
    }

    private func loadData(item: Item, stream: Workstream?) {
        if timeline == nil, !timelineFailed {
            data.projectStore.timelineRead(itemId: item.id) { [weak self] r in
                guard let self, self.key == item.key else { return }
                if case .success(let e) = r { self.timeline = e } else { self.timelineFailed = true }
                if self.tab == .activity { self.reload() }
            }
        }
        // A handover changes the view of the same session.
        if let a = stream?.agent, let v = a.view, let l = live, l.sessionID == a.paneKey, (l is SessionChatCard) != (v == .chat) {
            l.stop()
            live = nil
            streamChecked = .distantPast
        }
        if let a = stream?.agent, showsLive, live?.sessionID != a.paneKey, -streamChecked.timeIntervalSinceNow > 15 {
            streamChecked = Date()
            let k = key
            data.agentIndex.stream(k) { [weak self] t in
                guard let self, self.key == k, self.showsLive, let t, let id = a.paneKey else { return }
                self.live?.stop()
                self.live = t.view == .chat ? self.chatCard(a, session: id, request: t.request) : self.terminalCard(a, session: id, request: t.request)
                self.reload()
            }
        }
        if stream?.agent != nil, live == nil, showsLive, -tailAt.timeIntervalSinceNow > 5 {
            tailAt = Date()
            data.agentIndex.tail(key, lines: 60) { [weak self] lines in
                guard let self, lines != self.tail else { return }
                self.tail = lines
                if !self.isEditing { self.reload() }
            }
        }
    }

    /// The Session tab and the Runbook tab show the terminal of the session.
    private var showsLive: Bool { tab == .session || tab == .runbook }

    // MARK: Head and properties

    private func headRow(snap: ProjectSnapshot, item: Item) -> PageRow {
        let prog = snap.progress(of: item.id)
        let cleanup = data.cleaner.lines(item.key, data: data)
        return PageRow("head", item, snap.summary, snap.statusOptions, prog.done, prog.total, snap.openSubItems(of: item.id),
                       snap.canCloseParent(item), data.questions.count(key: key), saving, data.queue.contains(key),
                       Self.sig(cleanup, data.statusJob.item(key)), canEnhance, refining,
                       Self.sig(epicRollup(snap, item), item.otherEpicIds), trail(snap, item), titleTries,
                       data.actions.refusal("item.edit")) { [unowned self] in self.head(snap: snap, item: item, cleanup: cleanup) }
    }

    private var enhanceTarget: EnhanceTarget? {
        data.projectStore.item(key: key).flatMap { $0.item.ref(in: $0.snap.summary.ref) }.map { .item($0) }
    }

    private var canEnhance: Bool {
        guard let t = enhanceTarget else { return false }
        return data.enhanceAgent.available && data.enhanceAgent.state(t) == nil
    }

    private func head(snap: ProjectSnapshot, item: Item, cleanup: [CleanupLine]) -> NSView {
        let trailView = TrailView.item(trail(snap, item)) { [weak self] in self?.go($0) }
        var top: [NSView] = [trailView, Spacer()]
        let asks = data.questions.count(key: key)
        if asks > 0 { top.append(Pill(.question, text: "Waits for you · \(asks) question\(asks == 1 ? "" : "s")")) }
        if let sib = trail(snap, item).siblings { top.append(siblingStepper(sib)) }
        let keyLine = NSStackView(h: top, spacing: 8)
        var chips: [NSView] = [statusChip(snap: snap, item: item)]
        if !snap.isDoneWithOpenSubItems(item),
           let c = ItemLine.finishChip(item, snap: snap, cleanup: cleanup) { chips.append(c) }
        if snap.canCloseParent(item), let done = snap.firstState(group: "completed", else: .done) {
            let b = ActionButton("Close parent?", style: .link) { [weak self] in self?.save("status", "item.setStatus", done.id) }
            b.toolTip = "All sub-items are finished. Set \(item.key) to \(done.name)."
            chips.append(b)
        }
        if snap.hasPriority { chips.append(priorityChip(item)) }
        if let c = epicChip(snap: snap, item: item) { chips.append(c) }
        chips += item.labels.prefix(4).map { Chiplet($0, symbol: "tag") as NSView }
        if !item.assignees.isEmpty { chips.append(Chiplet(item.assignees.joined(separator: ", "), symbol: "person")) }
        let at = item.activityAt
        chips.append(RelativeTimeLabel({ at }, size: 12, format: { "Updated " + $0 }))
        if let saving { chips.append(NSStackView(h: [Spinner(size: .mini), NSTextField.text("Saving \(saving)…", size: 12, color: Palette.dim)], spacing: 5)) }
        let inQueue = data.queue.contains(key)
        let queue = ActionButton(inQueue ? "In the queue" : "Add to queue", symbol: "text.line.first.and.arrowtriangle.forward")
        queue.onClick = { [weak self, weak queue] in
            guard let self, let queue else { return }
            if inQueue { self.go(.work(.items)) } else { QueueAddMenu(data: self.data).show(key, at: queue) { self.reload() } }
        }
        var actions: [NSView] = [queue]
        if let s = data.statusJob.item(key) {
            actions.append(StatusPill(s))
        } else {
            // A split button: the left part starts with the default agent, the arrow picks another one for one start.
            let b = ActionButton("Start in Orca", symbol: "play.fill", style: .primary)
            b.onClick = { [weak self, weak b] in
                guard let self, let b else { return }
                SessionStartMenu(self.data).start(item, snap: snap, at: b)
            }
            let more = ActionButton("", symbol: "chevron.down", style: .primary)
            more.setAccessibilityLabel("Start in Orca with")
            more.toolTip = "Start in Orca with another agent, or run a runbook"
            more.onClick = { [weak self, weak b, weak more] in
                guard let self, let b, let more else { return }
                let starts = SessionStartMenu(self.data)
                let menu = starts.agents(item, snap: snap, at: b)
                if self.data.has(.runbooks), RUNBOOKS.run(for: item.key)?.state.isOpen != true {
                    starts.runbooks(into: menu, item, snap: snap, at: b) { [weak self] _ in self?.go(.item(item.key, .runbook)) }
                }
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 2), in: more)
            }
            actions.append(NSStackView(h: [b, more], spacing: 1))
        }
        if data.statusJob.item(key) == nil, data.has(.sessionInput), PlanStarter(data.agentIndex, store: data.projectStore).session(key) == nil {
            let b = ActionButton(refining ? "Starting…" : "Plan", symbol: "list.bullet.clipboard") { [weak self] in self?.refine(item, snap: snap) }
            b.toolTip = "An agent plans this item and adds sub-items. You approve the plan in Work › Review."
            b.isEnabled = !refining
            actions.insert(b, at: 0)
        }
        if canEnhance, let t = enhanceTarget {
            let b = ActionButton("Enhance", symbol: "sparkles") { [weak self] in self?.data.enhanceAgent.start(projectKey: snap.summary.ref.storeKey, target: t) }
            b.toolTip = "A read-only agent reads the code and writes a better description"
            b.contentTintColor = Palette.intake
            actions.insert(b, at: 0)
        }
        actions += [
            ActionButton("Copy link", symbol: "link") { [weak self] in
                guard let self else { return }
                RowActions.copy(Route.item(self.key, .overview).url.absoluteString)
            },
            ActionButton("Open in \(ENV.trackerName(snap.summary.ref.account))", symbol: "arrow.up.right.square") {
                if let url = URL(string: item.url) { NSWorkspace.shared.open(url) }
            },
        ]
        let v = NSStackView(v: [], spacing: 7)
        v.addFull(keyLine)
        v.addFull(TitleField(item.title, enabled: data.actions.refusal("item.edit") == nil) { [weak self] in self?.saveTitle($0) })
        v.addFull(NSStackView(h: [Wrap(chips), Spacer()] + actions, spacing: 6))
        return v
    }

    private func refine(_ item: Item, snap: ProjectSnapshot) {
        refining = true
        reload()
        PlanStarter(data.agentIndex, store: data.projectStore).start(.item(item), in: snap.summary) { [weak self] err in
            guard let self else { return }
            self.refining = false
            if let err { AlertConfirm.tell("Plan did not start", info: err, in: self.view.window) }
            self.reload()
        }
    }

    private func statusChip(snap: ProjectSnapshot, item: Item) -> NSView {
        let opt = snap.option(item.statusOptionId)
        let open = snap.isDoneWithOpenSubItems(item) ? snap.openSubItems(of: item.id) : 0
        let name = (opt?.name ?? "No status") + (open > 0 ? " · \(open) sub-item\(open == 1 ? "" : "s") open" : "")
        let glyph = StatusGlyph.item(item, snap: snap).sized(12)
        let chip = MenuChip(name, icon: glyph) { [weak self] in
            snap.statusOptions.map { o in
                let a = ClosureItem(o.name) { self?.save("status", "item.setStatus", o.id) }
                a.state = o.id == item.statusOptionId ? .on : .off
                return a
            }
        }
        return chip.follows("item.setStatus")
    }

    // MARK: Done with open sub-items

    private func openSubItemsRow(snap: ProjectSnapshot, item: Item) -> PageRow {
        let open = snap.openDescendants(of: item.id)
        return PageRow("open-subs", open, snap.progress(of: item.id).total, snap.option(item.statusOptionId)?.name) { [unowned self] in
            self.openSubItemsBanner(snap: snap, item: item, open: open)
        }
    }

    private func openSubItemsBanner(snap: ProjectSnapshot, item: Item, open: [String]) -> NSView {
        let total = snap.progress(of: item.id).total
        let closeTitle = "Close \(open.count) sub-item\(open.count == 1 ? "" : "s")"
        return Banner(.warning, title: "\(ENV.trackerName(snap.summary.ref.account)) says \(snap.option(item.statusOptionId)?.name ?? "Done"), but \(open.count) of \(max(total, open.count)) sub-items are open.",
                      body: "OverSire counts this item as not finished. Close the sub-items, or move the parent back to In progress.",
                      actions: [
                        ActionButton(closeTitle, symbol: "checkmark.circle", style: .primary) { [weak self] in self?.closeSubItems(open, snap: snap, item: item) },
                        ActionButton("Reopen parent", symbol: "arrow.uturn.backward") { [weak self] in
                            guard let self else { return }
                            self.saving = "status"
                            self.reload()
                            self.data.actions.run("item.reopen", ["key": .string(item.key)]) { [weak self] in self?.saved($0) }
                        },
                      ])
    }

    // A sheet with one checkbox for each open sub-item. Sub-items that OverSire did not load share one box.
    private func closeSubItems(_ ids: [String], snap: ProjectSnapshot, item: Item) {
        let loaded = ids.compactMap { id in snap.items.first { $0.id == id } }
        let stubs = ids.filter { id in !loaded.contains { $0.id == id } }
        var boxes: [(NSButton, [String])] = loaded.map { (NSButton(checkboxWithTitle: "\($0.key)  \($0.title)", target: nil, action: nil), [$0.id]) }
        if !stubs.isEmpty {
            boxes.append((NSButton(checkboxWithTitle: "\(stubs.count) more sub-item\(stubs.count == 1 ? "" : "s") that OverSire did not load", target: nil, action: nil), stubs))
        }
        boxes.forEach { $0.0.state = .on; $0.0.lineBreakMode = .byTruncatingTail }
        let list = NSStackView(v: boxes.map(\.0), spacing: 6)
        list.frame = NSRect(x: 0, y: 0, width: 380, height: list.fittingSize.height)
        let state = snap.firstState(group: "completed", else: .done)?.name ?? "Done"
        AlertConfirm.show(.init(title: "Close the open sub-items of \(item.key)?", info: "OverSire sets each checked sub-item to \(state) and adds a comment.",
                                buttons: ["Close sub-items", "Cancel"], accessory: list), in: view.window) { [weak self] r in
            guard let self, r.button == 0 else { return }
            let chosen = boxes.filter { $0.0.state == .on }.flatMap(\.1)
            guard !chosen.isEmpty else { return }
            self.saving = "sub-items"
            self.note = nil
            self.reload()
            self.data.actions.run("item.closeSubItems", ["key": .string(item.key), "keys": .array(chosen.map(JSONValue.string))]) { [weak self] in self?.saved($0) }
        }
    }

    private func saved(_ r: ActionResult) {
        saving = nil
        if case .ok = r {} else { note = (.bad, r.summary) }
        reload()
    }

    // MARK: Cleanup

    // The card updates in place, so a check or a run does not build the page again.
    private func cleanupRow(_ item: Item) -> PageRow? {
        let lines = data.cleaner.lines(item.key, data: data)
        guard !lines.isEmpty else { return nil }
        let off = cleanupOff, running = data.cleaner.running.contains(item.key.uppercased())
        return PageRow("cleanup", Self.sig(lines), off, running, update: { ($0 as? CleanupCard)?.show(lines, off: off, running: running) }) { [unowned self] in
            let c = CleanupCard(run: { [weak self] in self?.runCleanup() }) { [weak self] id in
                guard let self else { return }
                if self.cleanupOff.remove(id) == nil { self.cleanupOff.insert(id) }
                self.reload()
            }
            c.show(lines, off: off, running: running)
            return c
        }
    }

    // The Cleaner posts a change for this item when the run starts and ends.
    private func runCleanup() {
        let chosen = data.cleaner.lines(key, data: data).filter { $0.safe && $0.removable && !cleanupOff.contains($0.id) }
        guard !chosen.isEmpty else { return }
        data.actions.run("worktree.remove", ["key": .string(key), "lines": .array(chosen.map { .string($0.id) })]) { [weak self] r in
            guard let self else { return }
            let failed: Bool = { if case .ok = r { return false } else { return true } }()
            guard failed || self.note != nil else { return }
            self.note = failed ? (.bad, r.summary) : nil
            self.reload()
        }
    }

    private func priorityChip(_ item: Item) -> NSView {
        let cur = item.fields["Priority"] ?? "None"
        return MenuChip(cur == "None" ? "No priority" : cur, symbol: "flag") { [weak self] in
            StatusOption.priorities.map { p in
                let a = ClosureItem(p.name) { self?.save("priority", "item.setPriority", p.id) }
                a.state = p.name == cur ? .on : .off
                return a
            }
        }.follows("item.setPriority")
    }

    private func trail(_ snap: ProjectSnapshot, _ item: Item) -> ItemTrail {
        ItemTrail.build(snap: snap, item: item, shortIDs: data.projectStore.epicShortIDs)
    }

    override var titleBar: (title: String, subtitle: String)? {
        guard let (_, snap, item) = data.projectStore.item(key: key) else { return nil }
        return (item.key, trail(snap, item).subtitle)
    }

    /// "Sub-item 2 of 4" with buttons for the sibling before and after, in key order.
    private func siblingStepper(_ s: ItemTrail.Siblings) -> NSView {
        func step(_ symbol: String, _ label: String, to key: String?) -> ActionButton {
            let b = ActionButton("", symbol: symbol, style: .ghost) { [weak self] in
                if let key { self?.go(.item(key, .overview)) }
            }
            b.isEnabled = key != nil
            b.toolTip = key.map { "\(label) \($0)" } ?? "No \(label.lowercased())"
            b.setAccessibilityLabel(key.map { "\(label) \($0)" } ?? label)
            return b
        }
        let text = NSTextField.text("Sub-item \(s.index) of \(s.count)", size: 12, color: Palette.mut)
        text.setAccessibilityElement(false)
        text.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stack = NSStackView(h: [step("chevron.left", "Previous sub-item", to: s.previous), text,
                                    step("chevron.right", "Next sub-item", to: s.next)], spacing: 4)
        stack.setAccessibilityElement(true)
        stack.setAccessibilityRole(.group)
        stack.setAccessibilityLabel("Sub-item \(s.index) of \(s.count)")
        return stack
    }

    // MARK: Epic

    /// "Epic: Review desk · 6/8 ▾" or "No epic ▾". `conflict`: the tracker has the item in more than one epic.
    /// `via`: the key of the ancestor that gives the epic. The text has no "▾" then, because the epic is not the item's own.
    static func epicChipText(snap: ProjectSnapshot, item: Item) -> (text: String, conflict: Bool, via: String?) {
        let conflict = !(item.otherEpicIds ?? []).isEmpty
        guard let src = snap.epicSource(of: item.id), let epic = snap.epic(src.epicId) else { return ("No epic ▾", conflict, nil) }
        let r = snap.rollup(epic)
        let name = epic.title.count > 36 ? String(epic.title.prefix(35)) + "…" : epic.title
        guard src.fromItemId != nil else { return ("Epic: \(name) · \(r.done)/\(r.total) ▾", conflict, nil) }
        return ("Epic: \(name) · \(r.done)/\(r.total)", false, src.fromKey ?? "the parent")
    }

    private func epicRollup(_ snap: ProjectSnapshot, _ item: Item) -> EpicRollup? {
        guard snap.epics != nil, let src = snap.epicSource(of: item.id), let e = snap.epic(src.epicId) else { return nil }
        return snap.rollup(e)
    }

    /// The chip shows only when the project has epics (`snap.epics` is nil without the capability or with Modules off).
    private func epicChip(snap: ProjectSnapshot, item: Item) -> NSView? {
        guard snap.epics != nil else { return nil }
        let (text, conflict, via) = Self.epicChipText(snap: snap, item: item)
        let roll = epicRollup(snap, item)
        let glyph = roll.map { EpicGlyph($0.epic.state, late: $0.lateDays != nil, size: 12) as NSView }
        let chip = Chiplet((conflict ? "▲ " : "") + text, symbol: roll == nil ? "target" : nil, icon: glyph, color: Palette.fg,
                           detail: via.map { "· via \($0)" }) { [weak self] in
            if let r = roll, via != nil { self?.go(.epic(snap.summary.identifier, r.epic.id.rawValue, .overview)) } else { self?.showEpicPicker() }
        }
        if roll != nil { chip.border = EpicColor.accent }
        chip.setAccessibilityRole(via == nil ? .popUpButton : .button)
        var label = roll.map { "Epic: \($0.epic.title), \($0.done) of \($0.total) done" } ?? "No epic"
        if let via {
            let why = "The epic comes from the parent. Change it on \(via)."
            chip.toolTip = why
            label = "Epic \(roll?.epic.title ?? ""), from \(via). " + why
        } else if conflict {
            let n = (item.otherEpicIds ?? []).count + 1
            let noun = ENV.descriptor(snap.summary.ref.account).flatMap { d in d.epicNoun.map { "\(d.displayName) \($0)s" } } ?? "epics"
            let why = "This item is in \(n) \(noun). Pick one."
            chip.toolTip = why
            label += ". " + why
        } else {
            chip.toolTip = "Move \(item.key) to an epic"
        }
        chip.setAccessibilityLabel(label)
        epicChipView = chip
        return chip
    }

    /// The picker of the epic chip. ⌘K › Move to epic… calls it.
    func showEpicPicker() {
        guard let (_, snap, item) = data.projectStore.item(key: key), snap.epics != nil else { return }
        let anchor = epicChipView?.window != nil ? epicChipView! : view
        EpicPicker.show(for: item, snap: snap, data: data, from: anchor, started: { [weak self] in
            self?.saving = "epic"
            self?.note = nil
            self?.reload()
        }, done: { [weak self] _ in
            self?.saving = nil
            self?.reload()
        })
    }

    /// The Epic card: the progress, the due line and the next item that can start.
    private func epicRow(snap: ProjectSnapshot, item: Item) -> PageRow? {
        guard let r = epicRollup(snap, item) else { return nil }
        let store = data.projectStore
        let blocked = Set(snap.items.filter { $0.epicId == r.epic.id && !store.blockers(of: $0.key).isEmpty }.map(\.id))
        let next = snap.nextReady(in: r.epic.id, blocked: blocked).first { $0.id != item.id }?.key
        return PageRow("epic", r, next, snap.summary.identifier) { [unowned self] in self.epicCard(snap: snap, rollup: r, next: next) }
    }

    private func epicCard(snap: ProjectSnapshot, rollup r: EpicRollup, next: String?) -> NSView {
        let e = r.epic
        let ident = snap.summary.identifier
        let open = ActionButton("Open ›", style: .link) { [weak self] in self?.go(.epic(ident, e.id.rawValue, .overview)) }
        open.setAccessibilityLabel("Open epic \(e.title)")
        let card = Card(title: "Epic", trailing: [open])
        let late = r.lateDays != nil
        let name = NSStackView(h: [EpicGlyph(e.state, late: late), NSTextField.text(e.title, size: 14, weight: .semibold)], spacing: 8)
        let bar = EpicBar(done: r.done, started: r.started, total: r.total)
        let due = EpicBoard.due(r)
        let progress = r.total == 0 ? "No items" : "\(r.done) of \(r.total) done"
        let line = NSStackView(h: [NSTextField.text(progress, size: 12.5, color: Palette.mut),
                                   NSTextField.text(due, size: 12.5, weight: late ? .semibold : .regular, color: late ? Palette.bad : Palette.mut), Spacer()], spacing: 12)
        card.add(name)
        card.add(bar)
        card.add(line)
        if let next {
            let go = ActionButton(next, style: .link) { [weak self] in self?.go(.item(next, .overview)) }
            go.setAccessibilityLabel("Next in the epic: \(next)")
            card.add(NSStackView(h: [NSTextField.text("Next in the epic after this:", size: 12, color: Palette.dim), go, Spacer()], spacing: 4))
        }
        return card
    }

    // `what` names the busy chip. `action` takes the key and one option id.
    private func save(_ what: String, _ action: String, _ option: String) {
        saving = what
        note = nil
        reload()
        if what == "status" {
            CloseGuard(actions: data.actions, store: data.projectStore).setStatus(key: key, status: option, in: view.window) { [weak self] in self?.saved($0) }
            return
        }
        data.actions.run(action, ["key": .string(key), "priority": .string(option)]) { [weak self] in self?.saved($0) }
    }

    // MARK: Overview

    private func overview(pk: String, snap: ProjectSnapshot, item: Item, stream: Workstream?) -> [PageRow] {
        let body = (item.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sums = data.itemSummaries
        let k = item.key.uppercased()
        let long = ItemSummaries.offers(body)
        let summary = hiddenSummaries.contains(item.key) ? nil : sums.summary(item.key)
        let busy = sums.busy.contains(k)
        var rows: [PageRow] = []
        if summary != nil || busy || (long && (sums.hasEngine || sums.errors[k] != nil)) {
            let linked = ItemPage.linkedKeys(body, except: k).filter { data.projectStore.item(key: $0) != nil }
            rows.append(PageRow("summary", Self.sig(summary), busy, sums.errors[k], summary != nil && sums.isStale(k, body: body), sums.hasEngine,
                                AI_CFG.itemSummary, linked, body.count) { [unowned self] in
                self.summaryPanel(item, body: body, summary: summary, busy: busy, linked: linked)
            })
        }
        if let r = enhanceRow(pk: pk) { rows.append(r) }
        rows += questionRows()
        rows.append(statusRow(stream: stream))
        rows.append(landedRow(item) ?? worktreeRow(item))
        if let r = cleanupRow(item) { rows.append(r) }
        if hasCloud, data.suggestions.openPlan(naming: item.key) != nil {
            rows.append(PageRow("suggestion", item.key) { [unowned self] in self.suggestion(item) })
        }
        if let r = plannerRow(item) { rows.append(r) }
        if let r = attachmentRow(snap: snap, item: item) { rows.append(r) }
        if let r = epicRow(snap: snap, item: item) { rows.append(r) }
        let open = descriptionOpen, hasSummary = summary != nil
        let parts = DescriptionParts.split(item.body ?? ""), draft = data.descriptionDrafts[DescriptionDrafts.key(item: item.key)]
        let hasDraft = draft.map { $0.text != $0.base } ?? false
        // The open editor is one view. Its text and draft never change the hash, so typing keeps the focus.
        let key: [AnyHashable] = descEditor.map { [ObjectIdentifier($0)] }
            ?? [parts.text.trimmed, parts.block != nil, hasSummary, open, pk, hasDraft, savedAt, data.actions.refusal("item.edit")]
        rows.append(PageRow("description", hash: PageRow.hash(key)) { [unowned self] in
            self.descriptionCard(item, parts: parts, hasDraft: hasDraft, pk: pk, hasSummary: hasSummary, open: open)
        })
        return rows
    }

    // The hash holds each input of StatusCard.
    private func statusRow(stream: Workstream?) -> PageRow {
        let job = data.statusJob, agents = data.agentIndex
        let k = key.uppercased()
        let s = job.status(k)
        let print = Self.sig(s, job.reading.contains(k), stream, agents.agent(k), job.item(k), s.flatMap(job.outOfDate), job.on,
                             agents.watch(k)?.recap, data.projectStore.isDone(key: k), AGENTS.writeBack, data.questions.entries(key: key))
        let input = recapInput()
        let rprint = Self.sig(input?.catchUp, input?.ai, input?.busy, input?.expanded)
        return PageRow("status", print, rprint) { [unowned self] in
            StatusCard(key: self.key, stream: stream, data: self.data, needsYou: self.needsYou, recap: input) { [weak self] in self?.go($0) }.build()
        }
    }

    // The card of a merged review whose group folder is gone. It keeps the link to the commits.
    private func landedRow(_ item: Item) -> PageRow? {
        guard let s = REVIEWS.review(item.key, kind: .code), s.state == .merged,
              !(s.landed ?? []).isEmpty || !(s.prs ?? []).isEmpty else { return nil }
        let b = data.bindings.binding(item.key)
        guard b == nil || b.flatMap({ data.worktreeScan.state(of: $0) })?.exists == false else { return nil }
        let by = JOURNAL.rows(item.key)?.last { $0.kind == .gitMerge && $0.item?.uppercased() == item.key.uppercased() }.map(TimelineGraphView.who)
        let here = s.machine == data.agentPlaces.this
        return PageRow("landed", s.landed, s.prs, s.mergedAt, s.machine, by, here) { [unowned self] in
            self.landedCard(item, s, by: by, here: here)
        }
    }

    private func landedCard(_ item: Item, _ s: ReviewSummary, by: String?, here: Bool) -> NSView {
        let landed = s.landed ?? []
        var trailing: [NSView] = []
        if !landed.isEmpty {
            let links = landed.map { ReviewChangesTab.localLink($0, machine: s.machine) }.joined(separator: "\n")
            let copy = ActionButton("Copy link", symbol: "link", style: .plain) { RowActions.copy(links) }
            copy.setAccessibilityLabel("Copy the local link of \(item.key)")
            trailing.append(copy)
        }
        let changes = ActionButton("Changes →", style: .plain) { [weak self] in self?.go(.item(item.key, .changes)) }
        changes.setAccessibilityLabel("Open the changes of \(item.key)")
        trailing.append(changes)
        let c = Card(title: "Landed", trailing: trailing)
        func line(_ label: String, _ views: [NSView]) {
            let l = NSTextField.text(label, size: 12, color: Palette.dim)
            l.widthAnchor.constraint(equalToConstant: 84).isActive = true
            c.add(NSStackView(h: [l] + views + [Spacer()], spacing: 8))
        }
        var merged = [s.mergedAt.map(ReviewChangesTab.landedDate) ?? "Merged", "on " + s.machine]
        if let by { merged.append("by " + by) }
        for l in landed {
            let branch = l.branch.map { "\($0) → \(l.base)" } ?? "→ \(l.base)"
            line("Repo", [NSTextField.text(l.name, size: 12.5, weight: .semibold, mono: true), NSTextField.text(branch, size: 12, color: Palette.mut, mono: true)])
            line("Local link", [ReviewChangesTab.linkBox(ReviewChangesTab.localLink(l, machine: s.machine))])
            let push = ReviewChangesTab.pushMark(l)
            if l.pushed {
                var gh: [NSView] = [push.view(size: 11.5), NSTextField.text(push.word, size: 12, color: push.color)]
                if let url = ReviewChangesTab.compareURL(l) { gh.append(ActionButton("GitHub ↗", style: .plain) { NSWorkspace.shared.open(url) }) }
                line("GitHub", gh)
            } else {
                line("GitHub", [push.view(size: 11.5), NSTextField.text("Not pushed. A compare link shows here after a push.", size: 12, color: Palette.mut)])
            }
        }
        for pr in s.prs ?? [] {
            line("Pull request", [ActionButton("#\(pr.number) \(pr.repo) ↗", style: .plain) { URL(string: pr.url).map { NSWorkspace.shared.open($0) } }])
        }
        line("Merged", [NSTextField.text(merged.joined(separator: " · "), size: 12)])
        let bases = Array(Set(landed.map(\.base))).sorted()
        let base = bases.isEmpty ? "the base" : bases.joined(separator: ", ")
        let note = landed.isEmpty ? "The worktree is removed." : "The worktree is removed. The commits stay on \(base), and a hidden ref keeps them."
        let n = NSTextField.text(note, size: 12, color: Palette.dim, lines: 2)
        n.isSelectable = true
        c.add(n)
        return c
    }

    // The fixed worktree folder of the item (OVERSIRE-588).
    private func worktreeRow(_ item: Item) -> PageRow {
        let b = data.bindings.binding(item.key)
        let st = b.flatMap { data.worktreeScan.state(of: $0) }
        let this = data.agentPlaces.this
        return PageRow("worktree", b, st?.uncommitted, st?.ahead, st?.exists, this) { [unowned self] in
            self.worktreeCard(item, b, state: st, this: this)
        }
    }

    private func worktreeCard(_ item: Item, _ b: WorktreeBinding?, state st: (uncommitted: Int, ahead: Int, exists: Bool)?, this: String) -> NSView {
        guard let b else {
            let link = ActionButton("Link…", style: .plain) { [weak self] in self?.pickWorktree(item) }
            link.setAccessibilityLabel("Link a worktree folder to \(item.key)")
            let c = Card(title: "Worktree", trailing: [link])
            c.add(NSTextField.text("No worktree. The work makes the default folder when it starts.", size: 12.5, color: Palette.dim))
            return c
        }
        let copy = ActionButton("Copy path", symbol: "doc.on.doc", style: .plain) { RowActions.copy(b.dir) }
        copy.setAccessibilityLabel("Copy the worktree path of \(item.key)")
        let here = b.machine == this
        let term = ActionButton("Open in Terminal", symbol: "terminal", style: .plain) {
            NSWorkspace.shared.open([URL(fileURLWithPath: b.dir)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                    configuration: NSWorkspace.OpenConfiguration())
        }
        term.isEnabled = here && st?.exists != false
        term.toolTip = here ? (st?.exists == false ? "The folder is not there yet" : b.dir) : "The folder is on \(b.machine)"
        let changes = ActionButton("Changes", style: .plain) { [weak self] in self?.go(.item(item.key, .changes)) }
        changes.setAccessibilityLabel("Open the changes of \(item.key)")
        let c = Card(title: "Worktree", trailing: [copy, term, changes])
        let path = NSTextField.text(b.dir, size: 12.5, mono: true)
        path.lineBreakMode = .byTruncatingMiddle
        path.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        path.toolTip = b.dir
        c.add(path)
        var facts = ["on \(b.machine)"]
        if !b.branch.isEmpty { facts.append("branch \(b.branch)") }
        if b.mode == .parent, let p = b.parent { facts.append("the group of \(p)") }
        let state: String
        var color = Palette.dim
        switch st {
        case nil: state = "State not read yet"
        case let s? where !s.exists: state = "No worktree yet. The work makes it."
        case let s?:
            let parts = AgentsPage.changes(WorktreeInfo(path: b.dir, repo: "", branch: b.branch, base: "", uncommitted: s.uncommitted, ahead: s.ahead))
            state = parts.isEmpty ? "No changes" : parts
            if !parts.isEmpty { color = Palette.warn }
        }
        let line = NSTextField.text(facts.joined(separator: " · ") + " · " + state, size: 12, color: color)
        line.setAccessibilityLabel("Worktree \(b.dir), " + facts.joined(separator: ", ") + ". " + state)
        c.add(line)
        return c
    }

    // The palette lists items, not folders, so a menu lists the unlinked worktrees.
    private func pickWorktree(_ item: Item) {
        let rows = data.worktreeScan.unlinked
        guard !rows.isEmpty else {
            note = (.info, "No worktree has changes and no item. Bind a folder with oversire item bind \(item.key) --worktree <path>.")
            reload()
            return
        }
        let menu = NSMenu()
        for u in rows {
            menu.addItem(ClosureItem("\(u.dir) on \(u.machine)") { [weak self] in
                guard let self else { return }
                let r = self.data.binder.link(key: item.key, dir: u.dir, machine: u.machine, branch: u.info.branch, source: .link, actor: .user)
                if case .failure(let e)? = r { self.note = (.bad, "Could not link: \(e.message)") }
                self.reload()
            })
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// The catch-up of the item tree from the event rows. Nil before the first read.
    private func catchUp() -> (ProjectSnapshot, CatchUp)? {
        guard let (_, snap, item) = data.projectStore.item(key: key), let rows = JOURNAL.rows(key) else { return nil }
        let subs = snap.subItemsByKey(of: item.id).map { CatchUpBuilder.Sub(key: $0.key, title: $0.title, closed: snap.isClosed($0.statusOptionId)) }
        let since = JOURNAL.since(key, before: localLook, opened: openedAt)
        return (snap, CatchUpBuilder(key: item.key, subs: subs, rows: rows, since: since, notPushed: REVIEWS.notPushed).build())
    }

    private func recapInput() -> StatusCard.RecapInput? {
        guard let (_, cu) = catchUp() else { return nil }
        let k = key.uppercased()
        let fresh = JOURNAL.rows(key)?.filter { r in cu.fresh.contains { $0.id == r.id } } ?? []
        return StatusCard.RecapInput(
            catchUp: cu, ai: fresh.isEmpty ? nil : RECAPS.recap(k, rows: fresh), busy: RECAPS.busy.contains(k), expanded: recapOpen,
            expand: { [weak self] in self?.recapOpen = true; self?.reload() },
            confirm: { RECAPS.confirm(k, $0) },
            askWhy: { [weak self] ch in
                guard let self else { return }
                let target = JOURNAL.rows(k)?.first { ch.ids.contains($0.id) }?.item ?? k
                self.data.actions.run("session.send", ["key": .string(target), "text": .string("Why did you choose this: \(ch.text)? Answer in 2 sentences.")]) { [weak self] r in
                    if case .ok = r {} else { self?.note = (.bad, "Could not ask: \(r.summary)"); self?.reload() }
                }
            })
    }

    // The web view keeps its holder while the body stays the same.
    // No row for an item with no files, or before the first list.
    private func attachmentRow(snap: ProjectSnapshot, item: Item) -> PageRow? {
        let book = data.attachments
        guard let ref = item.ref(in: snap.summary.ref), let files = book.files(of: ref, changedAt: item.activityAt), !files.isEmpty else { return nil }
        return PageRow("attachments", hash: PageRow.hash(AttachmentStrip.sig(files, of: ref, book: book))) { AttachmentStrip(files, of: ref, book: book) }
    }

    private func descriptionCard(_ item: Item, parts: DescriptionParts, hasDraft: Bool, pk: String, hasSummary: Bool, open: Bool) -> NSView {
        if let e = descEditor {
            e.removeFromSuperview()
            return e
        }
        let body = parts.text.trimmed
        var trailing: [NSView] = []
        if let at = savedAt {
            let tracker = data.projectStore.trackerName(of: item.key)
            let note = RelativeTimeLabel({ at }, size: 12, color: Palette.ok, format: { "Saved to \(tracker) · " + $0 })
            trailing.append(NSStackView(h: [Glyph("checkmark.circle.fill", color: Palette.ok, size: 12, label: "Saved"), note], spacing: 4))
        }
        if !body.isEmpty { trailing.append(NSTextField.text("\(body.count.formatted()) characters", size: 12, color: Palette.dim)) }
        let edit = ActionButton(hasDraft ? "Draft" : "Edit", symbol: "pencil") { [weak self] in self?.beginDescriptionEdit() }
        edit.toolTip = hasDraft ? "Open the unsaved draft (E)" : "Edit the description (E)"
        edit.setAccessibilityLabel(hasDraft ? "Open the unsaved draft of the description" : "Edit the description")
        edit.gate = data.actions.refusal("item.edit")
        trailing.append(edit)
        let d = Card(title: "Description", trailing: trailing)
        if body.isEmpty {
            d.add(NSTextField.text("No description.", size: 12.5, color: Palette.dim))
        } else {
            if hasSummary {
                d.add(Row([Glyph(open ? "chevron.down" : "chevron.right", color: Palette.dim, size: 11),
                           NSTextField.text(open ? "Hide full description" : "Show full description", size: 12.5, color: Palette.mut), Spacer()],
                          height: 26, inset: 2, label: open ? "Hide full description" : "Show full description") { [weak self] in
                    self?.descriptionOpen.toggle()
                    self?.reload()
                })
            }
            if !hasSummary || open {
                d.add(markdownHolder(markdown, height: &markdownHeight, min: 24))
                data.projectStore.resolveImages(body, projectKey: pk) { [weak self] out in self?.markdown.show(out, mode: .rendered) }
            }
        }
        if parts.block != nil { d.add(LockedBlockRow()) }
        return d
    }

    // MARK: Description editor

    private var draftKey: String { DescriptionDrafts.key(item: key) }

    func beginDescriptionEdit() {
        guard descEditor == nil, data.actions.refusal("item.edit") == nil, let (pk, snap, item) = data.projectStore.item(key: key) else { return }
        let body = item.body ?? ""
        let draft = data.descriptionDrafts[draftKey]
            ?? DescriptionDrafts.Draft(text: DescriptionParts.split(body).text, baseBody: body, startedAt: Date())
        let e = DescriptionEditor(draft: draft, block: DescriptionParts.split(body).block, tracker: data.projectStore.trackerName(of: key),
                                  resolveImages: { [weak self] text, done in
            guard let self else { return }
            self.data.projectStore.resolveImages(text, projectKey: pk, done: done)
        })
        configure(e, snap: snap)
        descEditor = e
        savedAt = nil
        note = nil
        reload()
        DispatchQueue.main.async { [weak e] in e?.focus() }
    }

    /// Hooks an editor to the page. The uishots use it too.
    func configure(_ e: DescriptionEditor, snap: ProjectSnapshot) {
        let k = draftKey
        e.onChange = { [weak self] d in
            self?.data.descriptionDrafts[k] = d.text == d.base ? nil : d
        }
        e.onSave = { [weak self] force in self?.saveDescription(force: force) }
        e.onCancel = { [weak self] in self?.cancelDescriptionEdit() }
        e.onTakeTheirs = { [weak self] c in self?.takeTheirs(c) }
        if data.projectStore.has(.attachments, in: snap) {
            e.attach = { [weak self] name, mime, bytes, done in
                guard let self else { return }
                let args: [String: JSONValue] = ["key": .string(self.key), "name": .string(name), "mimeType": .string(mime), "data": .string(bytes.base64EncodedString())]
                self.data.actions.run("item.attach", args) { r in
                    if case .ok(_, let d, _) = r, let id = d?["id"]?.string { done(.success(id)) }
                    else { done(.failure(.vendor(code: "attach", message: r.summary))) }
                }
            }
        }
    }

    private func saveDescription(force: Bool) {
        guard let e = descEditor else { return }
        let key = self.key
        let draft = e.draft
        e.phase = .saving
        let saver = DescriptionSaver(
            read: { [weak self] done in
                guard let self else { return }
                self.data.projectStore.readItem(key: key) { r in done(r.map { CurrentBody(body: $0.body ?? "", by: $0.updatedBy, at: $0.updatedAt) }) }
            },
            write: { [weak self] body, done in
                guard let self else { return }
                self.data.actions.run("item.edit", ["key": .string(key), "body": .string(body)]) { r in
                    if case .ok = r { done(nil) } else { done(r.summary) }
                }
            })
        let known = lastCurrent ?? CurrentBody(body: data.projectStore.item(key: key)?.item.body ?? draft.baseBody)
        saver.save(draft, force: force, current: known) { [weak self] outcome in
            guard let self, self.descEditor === e else { return }
            switch outcome {
            case .saved:
                self.data.descriptionDrafts.drop(self.draftKey)
                self.descEditor = nil
                self.lastCurrent = nil
                self.savedAt = Date()
                self.reload()
            case .conflict(let c):
                self.lastCurrent = c.current
                e.phase = .conflict(c)
            case .unchecked(let why): e.phase = .unchecked(why)
            case .failed(let why): e.phase = .failed(why)
            }
        }
    }

    private func cancelDescriptionEdit() {
        data.descriptionDrafts.drop(draftKey)
        descEditor = nil
        lastCurrent = nil
        reload()
    }

    // Their version wins. The draft goes, and the item loads again from the tracker.
    private func takeTheirs(_ c: DescriptionConflict) {
        data.descriptionDrafts.drop(draftKey)
        descEditor = nil
        lastCurrent = nil
        if let pk = data.projectStore.item(key: key)?.key {
            data.projectStore.refresh([pk], force: true, priority: .user) { [weak self] _ in self?.reload() }
        }
        reload()
    }

    // OVERSIRE_UISHOTS_DESCRIPTION: opens the editor of FRITZ-17 in a fixed state, with no tracker call.
    private var shotDone = false

    private func shotDescription(_ state: String, pk: String, snap: ProjectSnapshot, item: Item) {
        shotDone = true
        let parts = DescriptionParts.split(item.body ?? "")
        let more = "\n\n## Open\n\n- [ ] Add a Stop button to the row.\n- [x] Show the agent state in the row."
        let theirs = parts.text.replacingOccurrences(of: "A second ▶ opens the same terminal.", with: "A second ▶ focuses the same terminal.")
        switch state {
        case "spec": break
        case "saved": savedAt = Date().addingTimeInterval(-20)
        case "draft":
            data.descriptionDrafts[draftKey] = DescriptionDrafts.Draft(text: parts.text + more, baseBody: item.body ?? "", startedAt: Date())
        case "title":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, let f = Self.find(TitleField.self, in: self.view) else { return }
                f.begin()
                f.currentEditor()?.string = item.title + " and show the state"
            }
        default:
            let draft = DescriptionDrafts.Draft(text: parts.text + more, baseBody: item.body ?? "", preview: state == "preview", startedAt: Date())
            let e = DescriptionEditor(draft: draft, block: parts.block, tracker: data.projectStore.trackerName(of: key),
                                      resolveImages: { text, done in done(text) })
            e.attach = { _, _, _, _ in }
            switch state {
            case "conflict":
                let d = DescriptionDiff.lines(from: draft.text, to: theirs)
                e.phase = .conflict(DescriptionConflict(current: CurrentBody(body: theirs, by: "flarco", at: Date().addingTimeInterval(-120)),
                                                        theirs: theirs, diff: d.lines, more: d.more))
            case "unchecked": e.phase = .unchecked("Plane did not answer in time.")
            case "saving": e.phase = .saving
            default: break
            }
            descEditor = e
        }
        reload()
    }

    private static func find<T: NSView>(_ type: T.Type, in v: NSView) -> T? {
        if let t = v as? T { return t }
        for s in v.subviews { if let t = find(type, in: s) { return t } }
        return nil
    }

    private func saveTitle(_ title: String) {
        data.actions.run("item.edit", ["key": .string(key), "title": .string(title)]) { [weak self] r in
            guard let self else { return }
            if case .ok = r {} else {
                self.note = (.bad, "OverSire could not save the title: \(r.summary)")
                self.titleTries += 1
            }
            self.reload()
        }
    }

    private func markdownHolder(_ view: MarkdownView, height: inout NSLayoutConstraint?, min: CGFloat) -> NSView {
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        view.removeFromSuperview()
        holder.addSubview(view)
        view.autoresizingMask = [.width, .height]
        view.frame = holder.bounds
        let h = holder.heightAnchor.constraint(equalToConstant: max(min, view.contentHeight))
        h.isActive = true
        height = h
        return holder
    }

    // MARK: Summary

    // The Summary card: the AI summary of a long description, a placeholder while the AI works, or the error.
    private func summaryPanel(_ item: Item, body: String, summary: ItemSummary?, busy: Bool, linked: [String]) -> NSView {
        let sums = data.itemSummaries
        let k = item.key.uppercased()
        var head: [NSView] = []
        if AI_CFG.itemSummary, sums.hasEngine {
            let auto = Chiplet("Auto", symbol: "sparkles", color: Palette.run)
            auto.toolTip = "OverSire summarizes open items that changed in the last 7 days (Settings › AI)"
            head.append(auto)
        }
        if let summary { head.append(NSTextField.text(relativeTime(summary.at), size: 12, color: Palette.dim)) }
        if busy {
            head.append(NSStackView(h: [Spinner(size: .mini), NSTextField.text("Summarizing…", size: 12, color: Palette.dim)], spacing: 5))
        } else if sums.hasEngine {
            let b = ActionButton(summary == nil ? "Summarize" : "Refresh", symbol: summary == nil ? "sparkles" : "arrow.clockwise",
                                 style: summary == nil ? .plain : .link, key: "S") { [weak self] in
                guard let self else { return }
                self.hiddenSummaries.remove(item.key)
                sums.summarize(item)
                self.reload()
            }
            b.toolTip = "Ask the AI for a summary of the description (⌘⇧S)"
            head.append(b)
        }
        if summary != nil {
            head.append(ActionButton("Hide", style: .link) { [weak self] in
                self?.hiddenSummaries.insert(item.key)
                self?.reload()
            })
        }
        let c = Card(title: "Summary", trailing: head, spacing: 9)
        if let err = sums.errors[k], !busy {
            c.add(Banner(.bad, title: "No summary.", body: err,
                         actions: sums.hasEngine ? [ActionButton("Retry") { sums.summarize(item) }] : []))
        } else if summary != nil, sums.isStale(k, body: body), !busy {
            c.add(Banner(.warning, title: "The description changed after this summary.", body: "Click Refresh for a new one."))
        }
        if let summary {
            c.add(markdownHolder(summaryMarkdown, height: &summaryHeight, min: 20))
            summaryMarkdown.show(summary.markdown, mode: .rendered)
            if !linked.isEmpty {
                let chips = linked.map { key in Chiplet(key, symbol: "link") { [weak self] in self?.go(.item(key, .overview)) } as NSView }
                c.add(NSStackView(h: [NSTextField.text("Linked:", size: 12, color: Palette.dim), Wrap(chips), Spacer()], spacing: 6))
            }
            c.add(NSTextField.text("From the description of \(body.count.formatted()) characters · \(summary.length.formatted()) characters",
                                   size: 11.5, color: Palette.dim))
        } else if busy {
            c.add(NSTextField.text("The AI reads \(body.count.formatted()) characters. You can leave this page. The summary goes into the cache.",
                                   size: 12.5, color: Palette.dim, lines: 2))
        } else {
            c.add(NSTextField.text("The description has \(body.count.formatted()) characters. Click Summarize for a short summary.",
                                   size: 12.5, color: Palette.dim, lines: 2))
        }
        return c
    }

    // Item keys in a description, in order, without repeats. Pure, for the selftest.
    static func linkedKeys(_ body: String, except: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "\\b[A-Z][A-Z0-9]{1,15}-[0-9]{1,6}\\b") else { return [] }
        var out: [String] = []
        for m in re.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
            guard let r = Range(m.range, in: body) else { continue }
            let k = String(body[r])
            if k != except, !out.contains(k) { out.append(k) }
            if out.count == 8 { break }
        }
        return out
    }

    // MARK: Planner

    private func plannerRow(_ item: Item) -> PageRow? {
        let rc = data.projectStore.relations
        guard rc.supports(item.key) else { return nil }
        let rels = rc.relations(item.key)
        let part = rc.part(item.key)
        let project = data.projectStore.item(key: item.key)?.snap.summary.ref.storeKey ?? ""
        let areas = self.areas(item) ?? []
        let shown = (rels ?? []).map { r in data.projectStore.item(key: r.item.key)?.item }
        let print = Self.sig(rels, shown, data.projectStore.blockers(of: item.key), self.areas(item), areas.map { data.planner.kind($0, project: project) },
                             part?.state, part?.retry?.k)
        return PageRow("planner", print) { [unowned self] in self.plannerCard(item) }
    }

    private func plannerCard(_ item: Item) -> NSView {
        let rc = data.projectStore.relations
        let actions = PlannerCard.Actions(
            open: { [weak self] k in self?.go(.item(k, .overview)) },
            add: { [weak self] k in self?.pickRelation(k, for: item) },
            remove: { [weak self] r in self?.writeRelations(RelationPatch(remove: [r]), item: item) },
            editAreas: { [weak self] in self?.editAreas(item) })
        let project = data.projectStore.item(key: item.key)?.snap.summary.ref.storeKey ?? ""
        let planner = data.planner
        return PlannerCard(read: rc.read(item.key)?.last, part: rc.part(item.key), store: data.projectStore,
                           openBlockers: data.projectStore.blockers(of: item.key), areas: areas(item),
                           kind: { planner.kind($0, project: project) }, actions: actions)
    }

    private func pickRelation(_ kind: RelationKind, for item: Item) {
        guard let w = view.window?.windowController as? AppWindow else { return }
        let title = PlannerCard.groups.first { $0.0 == kind }?.1 ?? ""
        let have = Set((data.projectStore.relations.relations(item.key) ?? []).map(\.item.key))
        CommandPalette.pickItem(over: w, prompt: "\(title) \(item.key): type a key or a title", exclude: have.union([item.key])) { [weak self] k in
            guard let self, let found = self.data.projectStore.item(key: k), let ref = found.item.ref(in: found.snap.summary.ref) else { return }
            self.writeRelations(RelationPatch(add: [ItemRelation(kind: kind, item: ref)]), item: item)
        }
    }

    private func writeRelations(_ patch: RelationPatch, item: Item) {
        saving = "relations"
        reload()
        data.projectStore.relations.apply(patch, to: item.key) { [weak self] err in
            guard let self else { return }
            self.saving = nil
            self.note = err.map { (.bad, "Could not change the relations: \($0)") }
            self.reload()
        }
    }

    /// Nil without a cloud account.
    private func areas(_ item: Item) -> [String]? {
        guard hasCloud, let ref = itemRef(item) else { return nil }
        return data.areas.areas(of: ref)
    }

    private func itemRef(_ item: Item) -> ItemRef? {
        data.projectStore.item(key: item.key).flatMap { item.ref(in: $0.snap.summary.ref) }
    }

    private func editAreas(_ item: Item) {
        guard let ref = itemRef(item) else { return }
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        f.stringValue = data.areas.areas(of: ref).joined(separator: ", ")
        f.placeholderString = "api, status-page"
        let r = AlertConfirm.run(.init(title: "Code areas of \(item.key)",
                                       info: "The queue does not start two items with the same area at a time. Use commas between the areas. "
                                           + "An area has lower-case letters, digits and hyphens. At most \(ItemAreas.maxAreas) areas.",
                                       buttons: ["Save", "Cancel"], accessory: f, focus: f))
        guard r.button == 0 else { return }
        data.areas.save(f.stringValue.split(separator: ",").map(String.init), for: ref)
        reload()
    }

    private func suggestion(_ item: Item) -> NSView {
        Banner(.info, title: "The Planner has a plan change for \(item.key).",
                      actions: [ActionButton("Review") { [weak self] in self?.go(.work(.lanes)) }])
    }

    private func replyRow() -> NSView {
        let f = NSTextField()
        f.placeholderString = "Send to the session…"
        f.setAccessibilityLabel("Reply to the session")
        f.delegate = self
        f.stringValue = replyField?.stringValue ?? ""
        f.target = self
        f.action = #selector(sendReply)
        replyField = f
        let b = ActionButton("Send", style: .primary) { [weak self] in self?.sendReply() }
        if sending { b.busy("Sending…") }
        return NSStackView(h: [f, b], spacing: 6)
    }

    @objc private func sendReply() {
        guard let f = replyField else { return }
        let text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        reload()
        // The Send click is the consent: no second ask.
        data.actions.run("session.send", ["key": .string(key), "text": .string(text)]) { [weak self] r in
            guard let self else { return }
            self.sending = false
            if case .ok = r { self.replyField?.stringValue = ""; self.note = nil; self.tailAt = .distantPast } else { self.note = (.bad, "Could not send: \(r.summary)") }
            self.reload()
        }
    }

    // MARK: Session

    // The question cards of the item. Overview and Session both show them; one tab builds at a time.
    private func enhanceRow(pk: String) -> PageRow? {
        guard let t = enhanceTarget, let state = data.enhanceAgent.state(t) else { return nil }
        return PageRow("enhance", Self.sig(state)) { [unowned self] in
            EnhancePanel(state, projectKey: pk, target: t, agent: self.data.enhanceAgent, questions: self.data.questions) { [weak self] err in
                self?.note = err.map { (.bad, $0) }
                self?.reload()
            }
        }
    }

    // The questions of an Enhance session show in its card.
    private func questionRows() -> [PageRow] {
        let enhancing = enhanceTarget.flatMap { data.enhanceAgent.state($0)?.run?.session }
        let entries = data.questions.entries(key: key).filter { $0.question.session != enhancing }
        questionCards = questionCards.filter { id, _ in entries.contains { $0.question.id == id } }
        return entries.map { e in
            PageRow("q-\(e.question.id)", e) { [unowned self] in
                let c = self.data.questions.card(e)
                self.questionCards[e.question.id] = c
                return c
            }
        }
    }

    private func session(stream: Workstream?) -> [PageRow] {
        var rows = DaemonBanner.rows() + questionRows()
        if let a = stream?.agent {
            rows.append(liveRow(a))
        } else {
            rows.append(PageRow("no-session", key) { Banner(.idle, title: "No Orca session yet.", body: "Start the item in Orca to see its session here.") })
        }
        let notes = data.sessions, k = key.uppercased(), hasAgent = stream?.agent != nil
        rows.append(PageRow("summary", Self.sig(notes.summary(key)), notes.busy.contains(k), hasAgent, AI_CFG.enabled, AI_CFG.sessionSummary,
                            AGENTS.writeBack.sessionComment) { [unowned self] in self.summaryCard(hasAgent: hasAgent) })
        if hasAgent {
            rows.append(PageRow("ask", Self.sig(notes.answers[k]), asking, AI_CFG.enabled) { [unowned self] in self.askCard() })
        }
        return rows
    }

    /// The live terminal or chat of the session, else its last screen lines.
    private func liveRow(_ a: AgentSession) -> PageRow {
        let s = data.statusJob.item(key)
        if let live, live.sessionID == a.paneKey {
            let fill = { [unowned self] in live.setHead(self.liveChips(a, chat: live is SessionChatCard), since: a.since) }
            return PageRow("live-" + live.sessionID, ObjectIdentifier(live), Self.sig(a, s), sending, update: { _ in fill() }) { fill(); return live }
        }
        return PageRow("terminal", Self.sig(a, s), tail, sending) { [unowned self] in self.terminalCard(a, status: s) }
    }

    // MARK: Runbook

    private func runbook(snap: ProjectSnapshot, item: Item, stream: Workstream?) -> [PageRow] {
        let k = key
        guard let run = RUNBOOKS.run(for: k) else {
            return [PageRow("rb-none", k) { Banner(.idle, title: "No runbook run yet.", body: "Use the arrow of Start in Orca to run a runbook on this item.") }]
        }
        let live = stream?.agent.map { liveRow($0) }
        return DaemonBanner.rows() + questionRows() + runbookTab.rows(run, item: item, snap: snap, canReveal: data.agentIndex.canReveal, live: live)
    }

    private func terminalCard(_ a: AgentSession, status s: ItemStatus?) -> NSView {
        let c = Card(title: "Terminal", trailing: [placeChip()])
        c.add(NSStackView(h: terminalHead(a, status: s), spacing: 6))
        if let h = s?.headline, !h.isEmpty { c.add(NSTextField.text(h, size: 12.5, color: Palette.mut, lines: 3)) }
        c.add(tail.isEmpty ? InlineSpinner("Reading the terminal…") : TermView(lines: tail, height: 300))
        if let r = replyRowIfOpen(a) { c.add(r) }
        return c
    }

    private func terminalHead(_ a: AgentSession, status s: ItemStatus?) -> [NSView] {
        [StatusPill.or(s), Chiplet(a.agent.rawValue, symbol: "cpu")] + Self.profileTag(a) + [RelativeTimeLabel({ a.since }, size: 12, format: { "since " + $0 }), Spacer()]
    }

    /// "claude-max · Opus 5.5 · Max", only for a session that OverSire started with an agent.
    static func profileTag(_ a: AgentSession) -> [NSView] {
        guard let p = a.profile, !p.isEmpty else { return [] }
        let model = a.model.map { AgentModelBook.shared.name($0, cli: a.agent.rawValue) } ?? "Auto"
        let text = ([p, model] + (a.effort.map { [AgentProfile.effortName($0)] } ?? [])).joined(separator: " · ")
        let c = Chiplet(text, color: Palette.acc)
        c.setAccessibilityLabel("Agent \(p), model \(model)" + (a.effort.map { ", effort \(AgentProfile.effortName($0))" } ?? ""))
        return [c]
    }

    private func replyRowIfOpen(_ a: AgentSession) -> NSView? { a.phase != .done && a.phase != .failed ? replyRow() : nil }

    private func placeChip() -> NSView {
        let agents = data.agentIndex
        return agents.canReveal ? ActionButton("Open in Orca", symbol: "terminal", action: "session.reveal", ["key": .string(key)])
                                : Chiplet("on \(agents.place)", symbol: "desktopcomputer", mono: false)
    }

    /// The agent and the place of a live card: "claude", "Orca · this Mac".
    private func liveChips(_ a: AgentSession, chat: Bool) -> [NSView] {
        let place = data.agentIndex.place
        let chips: [NSView]
        switch (chat, a.view) {
        case (true, _): chips = [Chiplet("\(a.agent.rawValue) · agent-wire"), Chiplet("OverSire runner · \(place)")]
        case (false, .terminal): chips = [Chiplet("\(a.agent.rawValue) · terminal"), Chiplet("OverSire runner · \(place)")]
        default: chips = [Chiplet(a.agent.rawValue), Chiplet("Orca · \(place)")]
        }
        return chips + Self.profileTag(a)
    }

    private func terminalCard(_ a: AgentSession, session id: String, request: URLRequest) -> LiveTerminalCard {
        let k = key, place = data.agentIndex.place
        // An oversire session after a handover: the agent CLI runs in a terminal of the daemon.
        let own = a.view == .terminal
        let runtime = own ? "OverSire" : "Orca"
        let pop = ActionButton("Pop out", symbol: "macwindow") {
            LiveTerminalWindow.show(sessionID: id, title: "\(k) terminal",
                                    stream: SessionStream(request: request, view: .terminal, socket: URLSessionWebSockets.daemon), runtime: runtime, place: place)
        }
        pop.setAccessibilityLabel("Open the terminal in its own window")
        var trailing: [NSView] = [pop]
        if own {
            let back = ActionButton("Back to chat", symbol: "bubble.left.and.bubble.right") { [weak self] in self?.handover(k, to: .chat) }
            back.setAccessibilityLabel("Move the session back to the chat when you quit the agent in the terminal")
            trailing.append(back)
        } else if data.agentIndex.canReveal {
            // Only a session on this Mac opens in Orca. A remote session uses Pop out.
            trailing.append(ActionButton("Open in Orca ↗", action: "session.reveal", ["key": .string(k)]))
        }
        let c = LiveTerminalCard(sessionID: id, stream: SessionStream(request: request, view: .terminal, socket: URLSessionWebSockets.daemon),
                                 runtime: runtime, place: place, trailing: trailing)
        c.onDetails = { [weak self] in self?.go(.settings(.machines)) }
        c.onRetry = { [weak self] in self?.retryLive(k) }
        return c
    }

    /// The daemon of the session pairs with its runtime again. Then the card connects again.
    private func retryLive(_ k: String) {
        data.agentIndex.daemonSession(k) { [weak self] s in
            guard let self, let s else { return }
            MachinesController.shared.retry(s.machine.rawValue, runtime: s.runtime) { [weak self] in
                guard let self, self.key == k else { return }
                self.live?.stop()
                self.live = nil
                self.streamChecked = .distantPast
                self.reload()
            }
        }
    }

    private func chatCard(_ a: AgentSession, session id: String, request: URLRequest) -> SessionChatCard {
        let k = key
        let open = ActionButton("Open in a terminal", symbol: "terminal") { [weak self] in self?.openInTerminal(k) }
        open.setAccessibilityLabel("Resume the session in a terminal")
        let stop = ActionButton("Stop session", style: .link) { [weak self] in self?.confirmStop(k) }
        stop.setAccessibilityLabel("Stop the session")
        return SessionChatCard(sessionID: id, agent: a.agent.rawValue, stream: SessionStream(request: request, view: .chat, socket: URLSessionWebSockets.daemon),
                               trailing: [open, stop])
    }

    /// The daemon moves the session to its own terminal when it can. Else Terminal opens in the folder of the session.
    private func openInTerminal(_ k: String) {
        data.agentIndex.canHandover(k) { [weak self] ok in
            guard let self else { return }
            if ok { self.handover(k, to: .terminal) } else { self.openTerminalApp(k) }
        }
    }

    private func handover(_ k: String, to view: DaemonSession.View) {
        note = (.info, view == .terminal ? "The session moves to a terminal at the end of the turn."
                                         : "The session moves back to the chat when you quit the agent in the terminal.")
        reload()
        data.agentIndex.handover(k, to: view) { [weak self] e in
            guard let self, let e else { return }
            self.note = (.bad, "Could not move the session: \(e.message)")
            self.reload()
        }
    }

    /// On this Mac, Terminal opens in the folder of the session. The harness session id goes to the clipboard.
    private func openTerminalApp(_ k: String) {
        let agents = data.agentIndex
        agents.daemonSession(k) { [weak self] s in
            guard let self else { return }
            defer { self.reload() }
            guard let s else { self.note = (.bad, "OverSire could not read the session from its daemon."); return }
            let id = s.harnessSession ?? s.id
            RowActions.copy(id)
            if agents.remote {
                self.note = (.info, "The session runs on \(s.machine.rawValue), in \(s.cwd). The \(s.harness) session id \(id) is on the clipboard.")
                return
            }
            NSWorkspace.shared.open([URL(fileURLWithPath: s.cwd)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                    configuration: NSWorkspace.OpenConfiguration())
            self.note = (.info, "Terminal opens in \(s.cwd). The \(s.harness) session id \(id) is on the clipboard. Stop the chat session before you resume it.")
        }
    }

    private func confirmStop(_ k: String) {
        AlertConfirm.show(.init(title: "Stop the session of \(k)?", info: "The agent stops. The worktree and the turns stay.", buttons: ["Stop", "Cancel"],
                                destructive: true), in: view.window) { [weak self] answer in
            guard answer.button == 0, let self else { return }
            self.data.agentIndex.stop(k) { e in
                self.note = e.map { (.bad, "Could not stop the session: \($0.message)") }
                self.reload()
            }
        }
    }

    private func summaryCard(hasAgent: Bool) -> NSView {
        let notes = data.sessions
        let k = key
        let busy = notes.busy.contains(k.uppercased())
        let summary = notes.summary(k)
        let sum = ActionButton(summary == nil ? "Summarize" : "Summarize again", symbol: "sparkles") { [weak self] in
            notes.summarize(k) { s in
                guard let self, s == nil else { return }
                self.note = (.warning, "No summary. AI is off, or OverSire found no transcript.")
                self.reload()
            }
        }
        sum.isEnabled = hasAgent && AI_CFG.enabled && AI_CFG.sessionSummary
        if busy { sum.busy("Summarizing…") }
        let copy = ActionButton("Copy hand-off", symbol: "doc.on.doc") { [weak self] in
            RowActions.copy(notes.handoff(k))
            self?.note = (.ok, "The hand-off note is on the clipboard.")
            self?.reload()
        }
        let c = Card(title: "Summary", trailing: [copy, sum])
        if busy, summary == nil {
            c.add(LoadingNote("The AI writes the summary", compact: true))
            return c
        }
        guard let s = summary else {
            let why = !AI_CFG.enabled ? "Turn on AI in Settings › AI to summarize sessions."
                : !AI_CFG.sessionSummary ? "Session summaries are off in Settings › AI."
                : "No summary yet. OverSire writes one when the session ends" + (AGENTS.writeBack.sessionComment ? ", and posts it as one \(data.projectStore.trackerName(of: key)) comment." : ".")
            c.add(EmptyNote(why, symbol: "sparkles"))
            return c
        }
        for (title, list) in [("Done", s.done), ("Files", s.files), ("Decisions", s.decisions), ("Open questions", s.questions)] where !list.isEmpty {
            c.add(NSTextField.text(title, size: 12.5, weight: .semibold))
            for l in list {
                c.add(NSStackView(h: [NSTextField.text("•", color: Palette.dim),
                                      NSTextField.text(l, size: 12.5, color: Palette.mut, lines: 3, mono: title == "Files")], spacing: 6, align: .top))
            }
        }
        c.add(NSTextField.text("Updated \(relativeTime(s.at))", size: 11.5, color: Palette.dim))
        return c
    }

    private func askCard() -> NSView {
        let c = Card(title: "Ask about this session")
        for qa in data.sessions.answers[key.uppercased()] ?? [] {
            c.add(NSTextField.text(qa.q, size: 12.5, weight: .semibold))
            c.add(NSTextField.text(qa.a, size: 12.5, color: Palette.mut, lines: 12))
        }
        let f = NSTextField()
        f.placeholderString = AI_CFG.enabled ? "Why did the session change the config?" : "Turn on AI in Settings › AI to ask."
        f.isEnabled = AI_CFG.enabled
        f.setAccessibilityLabel("Question about the session")
        f.stringValue = askField?.stringValue ?? ""
        f.target = self
        f.action = #selector(sendAsk)
        askField = f
        let b = ActionButton("Ask", style: .primary) { [weak self] in self?.sendAsk() }
        b.isEnabled = AI_CFG.enabled
        if asking {
            b.busy("Asking…")
            c.add(LoadingNote("The AI writes the answer", compact: true))
        }
        c.add(NSStackView(h: [f, b], spacing: 6))
        return c
    }

    @objc private func sendAsk() {
        guard let f = askField, !asking else { return }
        let q = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        asking = true
        reload()
        data.sessions.ask(key, question: q) { [weak self] a in
            guard let self else { return }
            self.asking = false
            if a == nil { self.note = (.bad, "AI did not answer. Check Settings › AI.") } else { self.askField?.stringValue = "" }
            self.reload()
        }
    }

    // MARK: Sub-items

    /// In progress and Not started in priority lanes, as on Work. Done has no lanes, the newest change first.
    static func subGroups(_ kids: [Item], snap: ProjectSnapshot, status: (String) -> ItemStatus?) -> [(title: String, lanes: [WorkPage.Lane])] {
        let done = kids.filter(snap.isFinished)
        let open = kids.filter { !snap.isFinished($0) }.map { ($0, snap, nil as Workstream?) }
        var out = WorkPage.groups(open, status: status)
        if !done.isEmpty { out.append(("Done", [("", done.sorted { $0.updatedAt > $1.updatedAt }.map { ($0, snap, nil) })])) }
        return out
    }

    private func subItems(snap: ProjectSnapshot, item: Item) -> [PageRow] {
        let kids = snap.children(of: item.id)
        let progress = snap.progress(of: item.id)
        let started = snap.started(of: item.id)
        var rows: [PageRow] = []
        if progress.total > 0 {
            rows.append(PageRow("progress", progress.done, started, progress.total) {
                var views: [NSView] = [ProgressRing(done: progress.done, started: started, total: progress.total).sized(16),
                                       NSTextField.text("\(progress.done) of \(progress.total) done", size: 13, weight: .semibold)]
                if started > 0 { views.append(NSTextField.text("\(started) in progress", size: 13, color: Palette.mut)) }
                return NSStackView(h: views + [Spacer()], spacing: 8)
            })
        }
        let job = data.statusJob
        let print = kids.map { k in
            ItemLine.hash(k, snap: snap, stream: data.workstreams.stream(k.key), status: job.item(k.key), cleanup: data.cleaner.lines(k.key, data: data))
        }
        rows.append(PageRow("list", print, progress.total) { [unowned self] in
            let list = StickyListCard.table(kids.isEmpty ? nil : self.subTable)
            for g in ItemPage.subGroups(kids, snap: snap, status: job.item) {
                list.addGroup(g.title, count: g.lanes.reduce(0) { $0 + $1.entries.count })
                for lane in g.lanes {
                    if !lane.priority.isEmpty { list.add(WorkPage.laneRow(lane)) }
                    for e in lane.entries {
                        list.add(ItemLine(e.item, snap: snap, stream: self.data.workstreams.stream(e.item.key), status: job.item(e.item.key), layout: self.subTable,
                                          cleanup: self.data.cleaner.lines(e.item.key, data: self.data)) { [weak self] in self?.go($0) })
                    }
                }
            }
            if progress.total > kids.count {
                list.add(Row([NSTextField.text("\(progress.total - kids.count) more sub-items in \(ENV.trackerName(snap.summary.ref.account))", size: 12, color: Palette.acc)], height: 32) {
                    if let url = URL(string: item.url) { NSWorkspace.shared.open(url) } })
            }
            if list.isEmpty { list.add(EmptyNote("No sub-items.", symbol: "list.bullet.indent")) }
            return list
        })
        return rows
    }

    // MARK: Activity

    private struct Event { let source: Source; let text: String; let at: Date; var body: String? = nil; var route: Route? = nil }

    private func events(item: Item, stream: Workstream?) -> [Event] {
        var out: [Event] = []
        for e in timeline ?? [] {
            if case .comments(_, let c) = e.change {
                out.append(Event(source: .tracker, text: "\(c.author ?? "Someone") commented", at: c.createdAt, body: c.body))
            } else {
                out.append(Event(source: .tracker, text: (e.actor.map { "\($0): " } ?? "") + e.text, at: e.at))
            }
        }
        for r in stream?.runs.prefix(20) ?? [] {
            let t = Tone(r.run)
            out.append(Event(source: .github, text: "\(r.run.workflowName ?? r.run.name) #\(r.run.number) \(t.word.lowercased()) on \(r.run.headBranch)",
                             at: r.run.lastActivity, route: .run(repo: r.repo, id: r.run.id)))
        }
        // PRs and sessions come from the work facts, as in the assistant. Sessions on other machines show too.
        let facts = WorkContext(data).facts(item.key)
        for p in facts.prs {
            out.append(Event(source: .github, text: "PR #\(p.number) \(p.title)", at: parseISO(p.updatedAt) ?? .distantPast))
        }
        for s in facts.sessions {
            let label = s.local ? stream?.agent?.label() ?? s.state : "\(s.state) on \(s.machine)"
            out.append(Event(source: .orca, text: "Session: \(label)" + (s.message.map { " · \($0)" } ?? ""), at: s.since))
        }
        for j in data.statusJob.statuses where j.key == key {
            out.append(Event(source: .oversire, text: "Status: \(j.word) · \(j.reply.headline)", at: j.at,
                             body: (j.reply.done + j.reply.next).joined(separator: "\n")))
        }
        return out.sorted { $0.at > $1.at }
    }

    private func activity(item: Item, stream: Workstream?) -> [PageRow] {
        if let t = timelineRows(item: item) { return t }
        var lead: [PageRow] = []
        let journal = JOURNAL.part(item.key)
        if case .failed = journal.state {
            lead.append(PageRow("journal-failed", journal.state, journal.retry) { ReadNote("The activity of the daemon did not load.", part: journal) })
        }
        let all = events(item: item, stream: stream)
        let source = activitySource, pending = pendingComment, loading = timeline == nil && !timelineFailed, failed = timelineFailed
        let shown = all.filter { source == .all || $0.source == source }
        return lead + [
            PageRow("filters", source) { [unowned self] in
                let tracker = self.data.projectStore.trackerName(of: self.key)
                return NSStackView(h: Source.allCases.map { s in
                    ToggleChip(s.title(tracker), on: source == s) { [weak self] in self?.activitySource = s; self?.reload() } as NSView
                } + [Spacer()], spacing: 6)
            },
            PageRow("compose", pending != nil) { [unowned self] in self.composeRow() },
            PageRow("list", Self.sig(shown), pending, loading, failed) { [unowned self] in self.activityList(shown, pending: pending, loading: loading, failed: failed) },
        ]
    }

    // MARK: Timeline

    /// The lane graph and the event rows. Nil with no rows: the page then shows the tracker activity.
    private func timelineRows(item: Item) -> [PageRow]? {
        guard let (_, snap, _) = data.projectStore.item(key: item.key), var rows = JOURNAL.rows(item.key), !rows.isEmpty else { return nil }
        var parent: TimelineModel.Lane?
        if let pid = item.parentId, let p = snap.items.first(where: { $0.id == pid }) {
            let pk = p.key
            parent = TimelineModel.Lane(key: p.key, title: p.title)
            rows = ItemJournal.merge(rows, (JOURNAL.rows(pk) ?? []).filter { $0.item?.uppercased() == pk.uppercased() })
        }
        let subs = parent == nil ? snap.subItemsByKey(of: item.id).map { TimelineModel.Lane(key: $0.key, title: $0.title) } : []
        let now = Date()
        let model = TimelineModel.build(key: item.key, title: item.title, subs: subs, parent: parent, rows: rows, now: now)
        let since = JOURNAL.since(item.key, before: localLook, opened: openedAt)
        let preset = TimelineGraphView.preset
        let real = preset?.real ?? timelineReal, filter = timelineFilter, pin = timelinePin, pending = pendingComment
        let shown = Array(rows.filter { filter.matches($0) }.reversed().prefix(300))
        if let o = Self.presetOpen { timelineOpen = o; timelineFocus = o; timelineReveal = o; Self.presetOpen = nil }
        let open = shown.first { $0.id == timelineOpen }
        let openKey = open?.item ?? item.key
        let body = open?.commentID.map { comments.body(key: openKey, id: $0) { [weak self] in self?.reload() } }
        let bodyPart = body == nil ? nil : comments.part(openKey)
        commentKey = bodyPart == nil ? nil : openKey
        let journal = JOURNAL.part(item.key)
        let mode = Self.payloadMode
        let head = "\(spanText(model.end.timeIntervalSince(model.start))) · \(Int((model.active / 3600).rounded())) active hours"
        let usagePage = USAGE.page(timelineUsageQuery(item))
        let own = rows.filter { $0.item?.uppercased() != parent?.key.uppercased() }
        let marks = Dictionary(uniqueKeysWithValues: shown.compactMap { e in
            e.item?.uppercased() == parent?.key.uppercased() ? nil : UsageFigures.mark(e, page: usagePage, labels: .current).map { (e.id, $0) }
        })
        let timeMarks = Dictionary(uniqueKeysWithValues: shown.compactMap { e in
            e.item?.uppercased() == parent?.key.uppercased() ? nil : TimeFigures.mark(e).map { (e.id, $0) }
        })
        var out: [PageRow] = []
        if let n = UsageFigures.soFar(own, page: usagePage) {
            let k = item.key
            out.append(PageRow("timeline-usage", n) { [unowned self] in
                let open = ActionButton("Open Usage ›", style: .link) { [weak self] in self?.go(.item(k, .usage)) }
                let line = NSStackView(h: [NSTextField.text("\(UsageFormat.tokens(n)) tokens so far", size: 12.5, weight: .semibold),
                                           NSTextField.text("·", size: 12.5, color: Palette.dim), open, Spacer()], spacing: 6)
                line.setAccessibilityElement(true)
                line.setAccessibilityRole(.group)
                line.setAccessibilityLabel("\(UsageFormat.words(n).replacingOccurrences(of: "tokens", with: "tokens so far")). Open Usage")
                return line
            })
        }
        out += [
            PageRow("tl-head", head, real, journal.state) { [unowned self] in
                NSStackView(h: [NSTextField.text(head, size: 12.5, weight: .medium, color: Palette.mut), Spacer(), ReadAccessory(journal),
                                ToggleChip("Cut empty time", on: !real) { [weak self] in self?.timelineReal = false; self?.reload() },
                                ToggleChip("Real time", on: real) { [weak self] in self?.timelineReal = true; self?.reload() }], spacing: 6)
            },
            PageRow("tl-graph", Self.sig(rows.map(\.id)), real, pin?.id, since, model.lanes.map(\.key), preset) { [unowned self] in
                let g = TimelineGraphView(model: model, real: real, lastLook: since, now: now, pinned: pin?.id)
                g.onPin = { [weak self] t in self?.timelinePin = t; self?.reload() }
                return g
            },
            PageRow("tl-legend") { TimelineLegend.view() },
        ]
        if let pin {
            out.append(PageRow("tl-pin", pin.id) { [unowned self] in
                let c = Card(title: pin.title, trailing: [ActionButton("Unpin", style: .link) { [weak self] in self?.timelinePin = nil; self?.reload() }])
                for d in pin.detail where !d.isEmpty { c.add(NSTextField.text(d, size: 12.5, color: Palette.mut, lines: 4)) }
                if let id = pin.event { c.add(NSTextField.text("Event \(id)", size: 11, color: Palette.dim, mono: true)) }
                return c
            })
        }
        out += [
            PageRow("tl-filters", filter) { [unowned self] in
                NSStackView(h: TimelineFilter.allCases.map { f in
                    ToggleChip(f.rawValue, on: filter == f) { [weak self] in self?.timelineFilter = f; self?.reload() } as NSView
                } + [Spacer()], spacing: 6)
            },
            PageRow("compose", pending != nil) { [unowned self] in self.composeRow() },
            PageRow("tl-rows", Self.sig(shown.map(\.id)), marks, timeMarks, shown.filter { $0.kind == .gitMerge }.map { REVIEWS.review($0.item ?? key, kind: .code) != nil }, pending, open?.id, body, bodyPart?.state, bodyPart?.retry, mode) { [unowned self] in
                self.eventList(shown, pending: pending, open: open.map { ($0, body, bodyPart, mode) }, marks: marks, timeMarks: timeMarks, now: now)
            },
        ]
        return out
    }

    /// The usage query of the Timeline: the same read as the Usage tab with no account filter.
    private func timelineUsageQuery(_ item: Item) -> UsageQuery {
        UsageFigures.itemQueries(key: item.key, created: item.createdAt, account: nil, epicKey: nil, now: Date(), zone: .current)[1]
    }

    /// The Timeline table. A click, Return or Space opens a row in place. Esc closes it.
    private func eventList(_ shown: [OverSireCore.Event], pending: String?, open: (OverSireCore.Event, CommentBook.Body?, PagePart?, EventDetailCard.Mode)?,
                           marks: [String: TokenMark] = [:], timeMarks: [String: TimeMark] = [:], now: Date) -> NSView {
        let list = ListCard()
        func fixed(_ v: NSView, _ w: CGFloat) -> NSView {
            let box = NSView()
            box.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(v)
            NSLayoutConstraint.activate([
                box.widthAnchor.constraint(equalToConstant: w), box.heightAnchor.constraint(equalTo: v.heightAnchor),
                v.leadingAnchor.constraint(equalTo: box.leadingAnchor), v.topAnchor.constraint(equalTo: box.topAnchor),
                v.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor),
            ])
            return box
        }
        let widths: [CGFloat] = [96, 64, 120, 84]
        let head = zip(["TIME", "ITEM", "AUTHOR", "TYPE"], widths).map { fixed(NSTextField.text($0, size: 10.5, weight: .semibold, color: Palette.dim), $1) }
        let event = NSTextField.text("EVENT", size: 10.5, weight: .semibold, color: Palette.dim)
        event.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = Row(head + [event, Spacer(14)], height: 22, label: "Columns: time, item, author, type, event")
        header.setAccessibilityRole(.row)
        list.add(header)
        if let pending {
            list.add(Row([Spinner(size: .mini), NSTextField.text(pending, size: 12.5, color: Palette.dim, lines: 2), NSTextField.text("Sending…", size: 11.5, color: Palette.dim)],
                         height: 34, label: "Sending comment: \(pending)"))
        }
        for e in shown {
            let item = TimelineGraphView.short(e.item ?? key)
            let who = TimelineGraphView.who(e)
            let tag = EventTag(e.kind)
            let isOpen = open?.0.id == e.id
            // Private text stays on your Macs. This app runs on one of them.
            let text = (e.isPrivate ? "Private · " : "") + e.headline
            let actor = NSTextField.text(who, size: 11.5, color: Palette.dim)
            let body = NSTextField.text(text, size: 12.5, lines: 2)
            body.setContentHuggingPriority(.init(1), for: .horizontal)
            let chevron = Glyph(isOpen ? "chevron.down" : "chevron.right", color: Palette.dim, size: 10)
            chevron.widthAnchor.constraint(equalToConstant: 14).isActive = true
            var tail: [NSView] = [chevron]
            let k = e.item ?? key
            if e.kind == .gitMerge, REVIEWS.review(k, kind: .code) != nil {
                let view = ActionButton("View changes", style: .link) { [weak self] in self?.go(.item(k, .changes)) }
                view.setAccessibilityLabel("View the changes of \(k)")
                tail.insert(view, at: 0)
            }
            let cols = [NSTextField.text(dayTime(e.at, now: now), size: 11, color: Palette.dim, mono: true), Chiplet(item), actor, tag.view()]
            let id = e.id
            var spoken = ""
            if let m = marks[id] {
                let chip = TokenChip(m) { [weak self] in
                    guard let self else { return }
                    self.go(.item(self.key, .usage))
                    if !m.focus.isEmpty { self.focus(m.focus) }
                }
                tail.insert(chip, at: 0)
                spoken = ", " + m.spoken
            }
            if let m = timeMarks[id] {
                let chip = TimeChip(m) { [weak self] in self?.openTime(m) }
                tail.insert(chip, at: marks[id] == nil ? 0 : 1)
                spoken += ", " + m.spoken
            }
            let row = EventRow(zip(cols, widths).map { fixed($0, $1) } + [body] + tail, height: 30,
                               label: "\(dayTime(e.at, now: now)), \(item), \(who), \(tag.word): \(text)\(spoken). \(isOpen ? "Open" : "Closed")") { [weak self] in
                self?.toggleEvent(id)
            }
            row.selected = isOpen
            if isOpen { row.onEscape = { [weak self] in self?.toggleEvent(id) } }
            list.add(row)
            var detail: NSView?
            if timelineFocus == id {
                timelineFocus = nil
                DispatchQueue.main.async {
                    row.window?.makeFirstResponder(row)
                    let v = detail ?? row
                    v.scrollToVisible(v.bounds)
                }
            }
            if isOpen, let (e, body, bodyPart, mode) = open {
                let card = EventDetailCard(e, pageKey: key, body: body, bodyPart: bodyPart, mode: mode, markdown: eventMarkdown, now: now,
                                           go: { [weak self] r in self?.go(r) },
                                           onMode: { [weak self] m in Self.payloadMode = m; self?.reload() },
                                           onClose: { [weak self] in self?.toggleEvent(id) },
                                           onSized: { [weak self] in self?.revealOpen(id) })
                let pad = NSView()
                pad.translatesAutoresizingMaskIntoConstraints = false
                pad.addSubview(card)
                NSLayoutConstraint.activate([
                    card.leadingAnchor.constraint(equalTo: pad.leadingAnchor, constant: 8), card.trailingAnchor.constraint(equalTo: pad.trailingAnchor, constant: -8),
                    card.topAnchor.constraint(equalTo: pad.topAnchor, constant: 4), card.bottomAnchor.constraint(equalTo: pad.bottomAnchor, constant: -8),
                ])
                list.list.addFull(pad)
                detail = pad
                timelineDetail = pad
            }
        }
        if shown.isEmpty { list.add(EmptyNote("No rows for this filter.")) }
        return list
    }

    /// Opens the Time tab at the turn of a Timeline row.
    func openTime(_ m: TimeMark) {
        timeWantedTurn = TimeFigures.window(m.focus)
        timeTurn = nil
        go(.item(key, .time))
    }

    /// Opens a row of the Timeline table, or closes the open row. The row keeps the focus.
    private func toggleEvent(_ id: String) {
        timelineOpen = timelineOpen == id ? nil : id
        timelineFocus = id
        timelineReveal = timelineOpen
        reload()
    }

    private func revealOpen(_ id: String) {
        guard timelineReveal == id, let pad = timelineDetail else { return }
        pad.scrollToVisible(pad.bounds)
    }

    private func composeRow() -> NSView {
        let f = NSTextField()
        f.placeholderString = "Write a comment (Markdown). Return sends."
        f.setAccessibilityLabel("Comment")
        f.stringValue = commentField?.stringValue ?? ""
        f.target = self
        f.action = #selector(sendComment)
        commentField = f
        f.follows("item.comment")
        let send = ActionButton("Comment") { [weak self] in self?.sendComment() }.follows("item.comment")
        if pendingComment != nil { send.busy("Sending…") }
        return NSStackView(h: [f, send], spacing: 6)
    }

    private func activityList(_ shown: [Event], pending: String?, loading: Bool, failed: Bool = false) -> NSView {
        let list = ListCard()
        let tracker = data.projectStore.trackerName(of: key)
        if let pending {
            list.add(Row([Spinner(size: .mini), NSTextField.text(pending, size: 12.5, color: Palette.dim, lines: 2), NSTextField.text("Sending…", size: 11.5, color: Palette.dim)],
                         height: 34, label: "Sending comment: \(pending)"))
        }
        if loading { list.add(LoadingNote(ClientWords.loading("Loading the activity"))) }
        if failed {
            let again = ActionButton("Try again") { [weak self] in self?.timelineFailed = false; self?.reload() }
            list.add(Row([NSTextField.text(ClientWords.failed("Could not load the activity."), size: 12.5, color: Palette.dim), Spacer(), again],
                         height: 40, label: ClientWords.failed("Could not load the activity.")))
        }
        for e in shown {
            var col: [NSView] = [NSTextField.text(e.text, size: 12.5, lines: 2)]
            if let b = e.body?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty {
                let t = NSTextField(labelWithAttributedString: ItemWindow.inline(b, font: .systemFont(ofSize: 12.5)))
                t.maximumNumberOfLines = 12
                t.lineBreakMode = .byWordWrapping
                t.isSelectable = true
                t.translatesAutoresizingMaskIntoConstraints = false
                t.setContentCompressionResistancePriority(.init(1), for: .horizontal)
                t.preferredMaxLayoutWidth = 0
                col.append(t)
            }
            let text = NSStackView(v: col, spacing: 4)
            text.setContentHuggingPriority(.init(1), for: .horizontal)
            let src = Chiplet(e.source.title(tracker))
            let srcBox = NSView()
            srcBox.translatesAutoresizingMaskIntoConstraints = false
            srcBox.addSubview(src)
            NSLayoutConstraint.activate([
                srcBox.widthAnchor.constraint(equalToConstant: 72), srcBox.heightAnchor.constraint(equalTo: src.heightAnchor),
                src.leadingAnchor.constraint(equalTo: srcBox.leadingAnchor), src.topAnchor.constraint(equalTo: srcBox.topAnchor),
            ])
            let route = e.route
            let at = e.at
            let row = Row([srcBox, text, RelativeTimeLabel({ at })], height: 34,
                          label: "\(e.source.title(tracker)): \(e.text)", onClick: route.map { r in { [weak self] in self?.go(r) } })
            row.stack.alignment = .top
            list.add(row)
        }
        if list.isEmpty { list.add(EmptyNote("No activity.")) }
        return list
    }

    @objc private func sendComment() {
        guard let f = commentField else { return }
        let text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, pendingComment == nil else { return }
        pendingComment = text
        f.stringValue = ""
        reload()
        data.actions.run("item.comment", ["key": .string(key), "body": .string(text)]) { [weak self] r in
            guard let self else { return }
            self.pendingComment = nil
            if case .ok = r { self.commentField?.stringValue = ""; self.timeline = nil; self.timelineFailed = false; self.note = nil } else { self.commentField?.stringValue = text; self.note = (.bad, r.summary) }
            self.reload()
        }
    }
}

// The Cleanup card of a finished item. `show` updates the checks, the text and the button in place.
final class CleanupCard: Card {
    private let button: ActionButton
    private let summary = NSTextField.text("", size: 12.5, color: Palette.mut)
    private let flip: (String) -> Void
    private var lines: [CleanupLine] = []
    private var rows: [String: NSStackView] = [:]
    private var boxes: [String: (view: ToggleChip, on: Bool)] = [:]

    init(run: @escaping () -> Void, flip: @escaping (String) -> Void) {
        button = ActionButton("Clean up", symbol: "bubbles.and.sparkles", style: .primary, run)
        self.flip = flip
        super.init(title: "Cleanup", trailing: [button])
        add(summary)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ lines: [CleanupLine], off: Set<String>, running: Bool) {
        let safe = lines.filter { $0.safe && $0.removable }
        let look = lines.count - safe.count
        let chosen = safe.filter { !off.contains($0.id) }.count
        if running {
            if !button.isBusy { button.busy("Cleaning up…") }
        } else {
            button.done()
            button.title = "Clean up \(chosen)"
            button.isEnabled = chosen > 0
        }
        summary.stringValue = look == 0 ? "The item is finished. These are left over." : "\(safe.count) safe, \(look) need\(look == 1 ? "s" : "") a look."
        if lines != self.lines {
            rows.values.forEach { $0.removeFromSuperview() }
            rows = [:]
            boxes = [:]
            for l in lines { rows[l.id] = row(l); add(rows[l.id]!) }
            self.lines = lines
        }
        for l in lines { setBox(l, on: l.safe && l.removable && !off.contains(l.id)) }
    }

    private func row(_ l: CleanupLine) -> NSStackView {
        let ok = l.safe && l.removable
        var parts: [NSView] = [Pill(ok ? .ok : .warning, text: ok ? "Safe" : "Look"), NSTextField.text(l.title, size: 12.5, weight: .medium),
                               NSTextField.text(l.detail, size: 12, color: Palette.dim), Spacer()]
        if let url = l.url.flatMap(URL.init(string:)) {
            parts.append(ActionButton(l.kind == .pr ? "Open the PR" : "Open", style: .link) { NSWorkspace.shared.open(url) })
        }
        return NSStackView(h: parts, spacing: 8)
    }

    // ToggleChip has a fixed state. A new chip takes the place of the old one, and keeps the focus.
    private func setBox(_ l: CleanupLine, on: Bool) {
        guard let row = rows[l.id], boxes[l.id]?.on != on else { return }
        let ok = l.safe && l.removable
        let id = l.id
        let box = ToggleChip("", on: on, enabled: ok) { [weak self] in self?.flip(id) }
        box.setAccessibilityLabel(l.title)
        let old = boxes[l.id]?.view
        let focused = old.map { window?.firstResponder === $0 } ?? false
        old?.removeFromSuperview()
        row.insertArrangedSubview(box, at: 0)
        boxes[l.id] = (box, on)
        if focused { window?.makeFirstResponder(box) }
    }
}
