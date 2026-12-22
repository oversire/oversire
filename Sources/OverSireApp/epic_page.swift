import AppKit
import OverSireCore
import OverSireAssistant

// The page of one epic: the goal, the steps in order, the items, the progress with the burn-up chart, the sessions and the recent activity.
final class EpicPage: Page {
    private let markdown = MarkdownView(width: 600)
    private var markdownHeight: NSLayoutConstraint?
    private var editor: MarkdownEditor?
    private var saving = false
    private(set) var note: (Tone, String)?
    var allDone = false
    private var stepsDone = false
    private var popover: NSPopover?
    static let sideWidth: CGFloat = 420
    private static let doneShown = 3
    static let changesSide: CGFloat = 400
    var changesFilter: EpicChanges.Filter = .all
    var changesPick: (review: String, file: String)?
    /// The tickets that show their files. Nil: the first build picks one.
    var changesOpen: Set<String>?
    var changesShowApproved = false
    var arborBases: [String: ArborBase] = [:]
    private var arborRequested: Set<String> = []
    var usageMeasure = UsageMeasure.saved
    var usageSplit = UserDefaults.standard.bool(forKey: "usageEpicSplit")
    var timeMode: EpicTimeMode = .agent
    private var changesHidden: Set<FileGroup> = []
    /// One choice with the item Changes tab.
    private var changesView: FileView {
        get { FileView.saved }
        set { FileView.saved = newValue }
    }
    private var approving: Set<String> = []
    private lazy var changesPanel: EpicChangesPanel = {
        let p = EpicChangesPanel()
        p.toggle = { [weak self] in self?.toggleTicket($0) }
        p.approve = { [weak self] in self?.approve($0) }
        p.unapprove = { [weak self] in self?.unapprove($0) }
        p.open = { [weak self] d, f in self?.pickFile(d, f) }
        p.go = { [weak self] in self?.go($0) }
        p.flip = { [weak self] g in
            guard let self else { return }
            if self.changesHidden.contains(g) { self.changesHidden.remove(g) } else { self.changesHidden.insert(g) }
            self.reload()
        }
        p.setView = { [weak self] v in
            guard let self else { return }
            self.changesView = v
            self.currentGroups().compactMap(\.desk).forEach { $0.view = v }
            self.reload()
        }
        p.showApproved = { [weak self] in
            self?.changesShowApproved = true
            self?.reload()
        }
        p.changed = { [weak self] in self?.reload() }
        return p
    }()
    private lazy var changesTab: ReviewChangesTab = {
        let t = ReviewChangesTab()
        t.reload = { [weak self] in self?.reload() }
        t.window = { [weak self] in self?.view.window }
        t.go = { [weak self] in self?.go($0) }
        return t
    }()

    private var project: String { if case .epic(let p, _, _) = route { return p }; return "" }
    private var epicID: EpicID { if case .epic(_, let id, _) = route { return EpicID(rawValue: id) }; return "" }
    private var tab: Route.EpicTab { if case .epic(_, _, let t) = route { return t }; return .overview }

    private func found() -> (snap: ProjectSnapshot, epic: Epic)? { data.projectStore.epic(project, epicID) }

    private func blocked(_ snap: ProjectSnapshot) -> Set<String> {
        Set(snap.items.filter { $0.epicId != nil && !data.projectStore.blockers(of: $0.key).isEmpty }.map(\.id))
    }

    override func viewDidLoad() {
        markdown.translatesAutoresizingMaskIntoConstraints = true
        markdown.onHeight = { [weak self] h in self?.markdownHeight?.constant = max(24, h) }
        super.viewDidLoad()
    }

    override func show(_ r: Route) {
        if case .epic(let p, let id, _) = r, p != project || id != epicID.rawValue {
            editor = nil
            allDone = false
            stepsDone = false
            note = nil
            changesPick = nil
            changesOpen = nil
            changesShowApproved = false
            changesHidden = []
            arborBases = [:]
            arborRequested = []
        }
        super.show(r)
    }

    override var watches: DataDomains { [.projects, .agents, .questions, .queue, .relations, .summaries, .config, .events, .reviews, .usage, .conduct] }
    override var shownProjects: Set<String>? { found().map { [$0.snap.summary.ref.storeKey] } }
    override var shownItems: Set<String>? {
        guard let (snap, epic) = found() else { return nil }
        var out: Set<String> = [epic.eventKey]
        // A review change names the key of its item.
        if tab == .changes { out.formUnion(changeEntries(snap, epic).flatMap { [$0.key, $0.review?.key].compactMap { $0 } }) }
        return out
    }
    override var isEditing: Bool { super.isEditing || editor != nil }

    override func viewed() {
        if let (snap, _) = found() { data.projectStore.loadPlan(snap.summary.ref.storeKey) }
    }

    override var parts: [PagePart] {
        guard let (snap, epic) = found() else { return [data.projectStore.plane] }
        var out = [data.projectStore.part([snap.summary.ref.storeKey])]
        if let p = EPIC_STUBS.part(epic.eventKey) { out.append(p) }
        switch tab {
        case .items: break
        case .changes:
            // The pull request links of items with no review come from the member rows.
            out.append(EPIC_BURNUPS.part(epic.eventKey))
            let entries = changeEntries(snap, epic)
            out += Set(entries.compactMap { $0.review?.machine }).sorted().map { REVIEWS.part(machine: $0) }
            if let p = pickedChange(currentGroups()) { out += p.desk.parts(file: p.file) }
        case .usage:
            let q = usageQueries(epic)
            out += [USAGE.part(q.items, title: "Token usage"), USAGE.part(q.sessions, title: "Token usage")]
        case .time:
            out += [TIME.part(timeQuery(epic), title: "Agent time"), EPIC_BURNUPS.part(epic.eventKey)]
            if timeMode == .wall { out.append(TIME.spansPart(spanQuery(epic), title: "Agent spans")) }
        default: out += [JOURNAL.part(epic.eventKey), EPIC_BURNUPS.part(epic.eventKey)]
        }
        return out
    }

    // The fetches run here, not in `sections()`: the window calls `sections()` for each change.
    override func reload(reason: String) {
        if let (snap, epic) = found() {
            let keys = snap.members(of: epic.id).compactMap(\.key)
            loadStubs(snap, epic)
            switch tab {
            case .items: break
            case .changes:
                EPIC_BURNUPS.load(epic.eventKey, members: keys)
                loadOpen(currentGroups())
                loadArborBases(for: shownEntries(snap, epic))
            case .usage:
                let q = usageQueries(epic)
                USAGE.load(q.items)
                USAGE.load(q.sessions)
            case .time:
                TIME.load(timeQuery(epic))
                if timeMode == .wall { TIME.loadSpans(spanQuery(epic)) }
                EPIC_BURNUPS.load(epic.eventKey, members: keys)
            default:
                JOURNAL.load(epic.eventKey)
                EPIC_BURNUPS.load(epic.eventKey, members: keys)
            }
        } else {
            pageBusy = data.projectsLoading
        }
        super.reload(reason: reason)
    }

    /// Reads the members that the project read left out.
    private func loadStubs(_ snap: ProjectSnapshot, _ e: Epic) {
        let loaded = Set(snap.items.map(\.id))
        let stubs = snap.members(of: e.id).compactMap { m in
            loaded.contains(m.id) ? nil : m.key.map { EpicStubs.Stub(id: m.id, key: $0, stateId: m.state) }
        }
        guard !stubs.isEmpty else { return }
        let store = data.projectStore
        EPIC_STUBS.load(e.eventKey, epic: e.id, project: snap.summary.ref.storeKey, stubs: stubs) { [weak store] key in
            await withCheckedContinuation { c in
                DispatchQueue.main.async {
                    guard let store else { return c.resume(returning: .failure(.notFound)) }
                    store.readItem(key: key) { c.resume(returning: $0) }
                }
            }
        }
    }

    override func sections() -> [PageSection]? {
        guard let (snap, epic) = found() else {
            let loading = data.projectsLoading, p = project
            return [PageSection("missing", rows: [
                PageRow("header", p) { PageHeader("Epic", caption: p) },
                PageRow("body", p, loading) {
                    loading ? LoadingNote("Loading the epic") : EmptyNote("OverSire has no such epic in \(p). It may be deleted, or its project is not tracked.",
                                                                        symbol: "questionmark.square.dashed")
                },
            ])]
        }
        let r = snap.rollup(epic, blocked: blocked(snap), now: Date())
        data.projectStore.ensurePlan(snap.summary.ref.storeKey)
        let plan = EpicPlan(snap, epic: epic, data: data)
        var top = [headRow(snap, r, plan)]
        if let note { top.append(PageRow("note", "\(note.0.word)", note.1) { Banner(note.0, title: note.1) }) }
        top.append(tabsRow(r, changeEntries(snap, epic)))
        let rows: [PageRow]
        switch tab {
        case .overview: rows = [overview(snap, r)]
        case .steps: rows = stepsRows(snap, r, plan)
        case .items: rows = [itemsRow(snap, r)]
        case .changes: rows = changesRows(snap, r)
        case .usage: rows = usageRows(snap, r)
        case .time: rows = timeRows(snap, r)
        case .timeline: rows = [timelineRow(snap, r)]
        }
        return [PageSection("top", pinned: true, rows: top), PageSection(tab.rawValue, rows: rows)]
    }

    // MARK: Head

    private func headRow(_ snap: ProjectSnapshot, _ r: EpicRollup, _ plan: EpicPlan) -> PageRow {
        let next = snap.nextReady(in: r.epic.id, blocked: blocked(snap)).prefix(5).map(\.key)
        let short = shortID(r.epic)
        let lead = r.epic.lead.flatMap { data.projectStore.memberName($0, projectKey: snap.summary.ref.storeKey) }
        // The run button follows the open run of the epic.
        let run = CONDUCT.open(scope: r.epic.id.rawValue).map(Self.runTitle)
        return PageRow("head", r, snap.summary, next, saving, plan.next?.key, plan.forecast.lateBy, short, lead, run) { [unowned self] in self.head(snap, r, plan, short) }
    }

    private func shortID(_ e: Epic) -> String { data.projectStore.epicShortIDs[e] }

    /// "Run · 13 of 33 merged": the run button of an open run of the epic.
    static func runTitle(_ r: ConductRun) -> String {
        let t = r.tickets ?? []
        return "Run · \(t.filter { $0.state == .merged }.count) of \(t.count) merged"
    }

    override var titleBar: (title: String, subtitle: String)? {
        guard let (snap, epic) = found() else { return nil }
        return ("Epic \(shortID(epic))", "\(snap.summary.identifier) › Epics")
    }

    /// ⌘C (Edit › Copy) copies the short ID. A text with a selection takes the key first.
    @objc func copy(_ sender: Any?) {
        if let e = found()?.epic { RowActions.copy(shortID(e)) }
    }

    private func head(_ snap: ProjectSnapshot, _ r: EpicRollup, _ plan: EpicPlan, _ short: String) -> NSView {
        let e = r.epic
        let desc = ENV.descriptor(snap.summary.ref.account)
        let late = r.lateDays != nil || plan.forecast.isLate
        let title = NSTextField.text(e.title, size: 20, weight: .semibold, lines: 2)
        title.setContentHuggingPriority(.init(1), for: .horizontal)

        var chips: [NSView] = [Chiplet(EpicColor.word(e.state), icon: EpicGlyph(e.state, late: false, size: 12), color: Palette.fg)]
        if let d = desc, let noun = d.epicNoun { chips.append(Chiplet("\(d.displayName) \(noun)", symbol: "square.stack.3d.up")) }
        if let lead = e.lead {
            let name = data.projectStore.memberName(lead, projectKey: snap.summary.ref.storeKey)
            let chip = Chiplet(name.map { "Lead \($0)" } ?? "Lead", symbol: "person")
            if name == nil { chip.toolTip = lead }
            chips.append(chip)
        }
        let due = plan.lateText ?? r.due
        if e.targetDate != nil || late { chips.append(Chiplet(due, symbol: late ? nil : "calendar", color: late ? Palette.bad : Palette.mut)) }
        if let c = chips.last as? Chiplet, late { c.setAccessibilityLabel(due.replacingOccurrences(of: "▲ ", with: "Late: ")) }
        if saving { chips.append(NSStackView(h: [Spinner(size: .mini), NSTextField.text("Saving…", size: 12, color: Palette.dim)], spacing: 5)) }

        let buttons = actions(snap, r, plan)
        let line = NSStackView(h: [title, Spacer()] + buttons, spacing: 8)
        let chipRow = Wrap(chips)
        let trail = TrailView([
            Chiplet(snap.summary.title, symbol: "folder", color: Palette.acc) { [weak self] in self?.go(.project(snap.summary.identifier)) },
            Chiplet("Epics", symbol: "square.stack.3d.up", color: Palette.acc) { [weak self] in self?.go(.work(.epics)) },
            Chiplet.copying(short, label: "Copy epic ID \(short)", tip: "Copy epic ID (⌘C)\n\(e.id.rawValue)"),
        ])
        let column = NSStackView(v: [line, chipRow], spacing: 8)
        line.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        chipRow.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        let glyph = EpicGlyph(e.state, late: late, size: 28)
        let body = NSStackView(h: [glyph, column], spacing: 12, align: .top)
        let head = NSStackView(v: [trail, body], spacing: 10)
        body.widthAnchor.constraint(equalTo: head.widthAnchor).isActive = true
        return head
    }

    private func actions(_ snap: ProjectSnapshot, _ r: EpicRollup, _ plan: EpicPlan) -> [NSView] {
        let e = r.epic
        let args: [String: JSONValue] = ["project": .string(snap.summary.identifier), "epic": .string(e.id.rawValue)]
        var out: [NSView] = []
        let ready = snap.nextReady(in: e.id, blocked: blocked(snap)).prefix(5)
        // The plan picks the next step. Without relations it has no order, so the ready list picks.
        let step = plan.next.flatMap { s in snap.items.first { $0.key.uppercased() == s.key } }
        if !e.state.isClosed, let first = step ?? ready.first {
            let go = ActionButton("Start next step", symbol: "play.fill", style: .primary)
            go.onClick = { [weak self, weak go] in
                guard let self, let go else { return }
                SessionStartMenu(self.data).start(first, snap: snap, at: go)
            }
            go.setAccessibilityLabel("Start next step, \(first.key)")
            go.toolTip = "\(first.key)  \(first.title)"
            var views: [NSView] = [go]
            if ready.count > 1 {
                let more = ActionButton("", symbol: "chevron.down", style: .primary)
                more.setAccessibilityLabel("Pick the item to start")
                more.toolTip = "Pick another ready item of this epic"
                more.onClick = { [weak self, weak more] in
                    guard let self, let more else { return }
                    let menu = NSMenu()
                    for item in ready {
                        let a = ClosureItem("\(item.key)  \(item.title)") { [weak self, weak more] in
                            guard let self, let more else { return }
                            SessionStartMenu(self.data).start(item, snap: snap, at: more)
                        }
                        menu.addItem(a)
                    }
                    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 2), in: more)
                }
                views.append(more)
            }
            out.append(NSStackView(h: views, spacing: 1))
        }
        // The conductor run of the epic (OVERSIRE-1160): Start run opens the start dialog. An open run opens its page.
        if let run = CONDUCT.open(scope: e.id.rawValue) {
            let title = Self.runTitle(run)
            let open = ActionButton(title, symbol: "figure.run") { [weak self] in self?.go(.conductRun(run.id.rawValue)) }
            open.toolTip = "Open the run of \(e.title)"
            open.setAccessibilityLabel("\(title), run \(run.id.rawValue)")
            out.append(open)
        } else if !e.state.isClosed {
            let start = ActionButton("Start run", symbol: "play.circle") { [weak self] in
                guard let self else { return }
                RunStartDialog(data: self.data, scope: .epic(project: snap.summary.identifier, id: e.id, short: self.shortID(e), title: e.title), snap: snap).show(in: self.view.window)
            }
            start.toolTip = "A conductor session runs the leaf tickets of this epic, one worker for each"
            out.append(start)
        }
        if !e.state.isClosed {
            out.append(ActionButton("Add items", symbol: "plus") { [weak self] in self?.addItems(snap, e) })
        }
        if let url = URL(string: e.url), !e.url.isEmpty {
            let name = ENV.descriptor(snap.summary.ref.account)?.displayName ?? "tracker"
            out.append(ActionButton("Open in \(name)", symbol: "arrow.up.right.square", style: .ghost) { NSWorkspace.shared.open(url) })
        }
        if !e.state.isClosed {
            let close = ActionButton("Close epic", symbol: "checkmark", action: "epic.close", args, confirm: "Close \(e.title)?")
            if r.open > 0 {
                close.isEnabled = false
                close.toolTip = "\(r.open) item\(r.open == 1 ? " is" : "s are") open"
            }
            out.append(close)
        }
        return out
    }

    private func tabsRow(_ r: EpicRollup, _ entries: [EpicChanges.Entry]) -> PageRow {
        let tab = self.tab, total = r.total, files = EpicChanges.fileCount(entries)
        return PageRow("tabs", tab.rawValue, total, files) { [unowned self] in
            let tabs = Route.EpicTab.allCases
            let strip = TabStrip(tabs: tabs.map { t in
                switch t {
                case .overview: return TabStrip.Tab(title: "Overview")
                case .steps: return TabStrip.Tab(title: "Steps")
                case .items: return TabStrip.Tab(title: "Items", count: total)
                case .changes: return TabStrip.Tab(title: "Changes", count: files)
                case .usage: return TabStrip.Tab(title: "Usage")
                case .time: return TabStrip.Tab(title: "Time")
                case .timeline: return TabStrip.Tab(title: "Timeline")
                }
            }, selected: tabs.firstIndex(of: tab) ?? 0)
            strip.onSelect = { [weak self] i in
                guard let self, case .epic(let p, let id, _) = self.route else { return }
                self.go(.epic(p, id, tabs[i]))
            }
            return NSStackView(h: [strip, Spacer()], spacing: 8)
        }
    }

    // MARK: Usage

    func usageQueries(_ epic: Epic) -> (items: UsageQuery, sessions: UsageQuery) {
        UsageFigures.epicQueries(eventKey: epic.eventKey, start: epic.startDate, now: Date(), zone: .current)
    }

    private func usageRows(_ snap: ProjectSnapshot, _ r: EpicRollup) -> [PageRow] {
        let epic = r.epic
        let q = usageQueries(epic)
        let go: (Route) -> Void = { [weak self] in self?.go($0) }
        guard let items = USAGE.page(q.items) else { return [ItemPage.usageNote(USAGE.status(q.items), go: go)] }
        let sessions = USAGE.page(q.sessions)
        let list = members(snap, epic).map { (key: $0.key, title: $0.loaded?.title ?? "") }
        let labels = UsageLabels.current
        let fig = UsageFigures.epic(eventKey: epic.eventKey, title: "The epic itself", members: list, byItemPhase: items, bySession: sessions,
                                    split: usageSplit, labels: labels)
        let measure = fig.hasCost ? usageMeasure : .tokens
        let print: [AnyHashable] = [items, sessions, measure, usageSplit, list.map(\.key), list.map(\.title)]

        var rows = [PageRow("usage-controls", fig.hasCost, usageSplit, measure) { [unowned self] in self.usageControls(hasCost: fig.hasCost, measure: measure) }]
        if fig.isEmpty {
            let none = "No token usage for this epic yet. Usage shows here when an agent works on it or on its items."
            return rows + [PageRow("usage-empty", none) { EmptyNote(none, symbol: "chart.bar") }]
        }
        rows.append(PageRow("usage-tiles", print) { InsightTile.line(Self.usageTiles(fig, measure: measure)) })
        rows.append(PageRow("usage-bars", print) {
            let c = Card(title: measure == .cost ? "Cost by item and phase" : "Tokens by item and phase", spacing: 10)
            c.add(ItemPhaseBars(fig.rows, measure: measure, go: go))
            c.add(PhaseLegend(fig.phases, measure: measure))
            return c
        })
        rows.append(PageRow("usage-items", print) {
            StatTable.usageItems(title: "Items", rows: fig.rows, measure: measure, hasCost: fig.hasCost, total: fig.total, go: go)
        })
        let note = "Turns of the main session go to the epic or the item that was active at that time."
            + " With \"Split over the items\", the epic columns divide evenly over the \(list.count) items."
        rows.append(PageRow("usage-foot", note) { NSTextField.text(note, size: 11.5, color: Palette.dim, lines: 0) })
        return rows
    }

    private func usageControls(hasCost: Bool, measure: UsageMeasure) -> NSView {
        var views: [NSView] = []
        if hasCost {
            views.append(Segmented(["Tokens", "Cost"], selected: measure == .cost ? 1 : 0, label: "Measure", saves: false) { [weak self] i in
                self?.usageMeasure = i == 1 ? .cost : .tokens
                UsageMeasure.saved = i == 1 ? .cost : .tokens
                self?.reload()
            })
        }
        views.append(NSTextField.text("Epic work:", size: 12, color: Palette.mut))
        views.append(Segmented(["Keep on the epic", "Split over the items"], selected: usageSplit ? 1 : 0, label: "Epic work", saves: false) { [weak self] i in
            guard let self else { return }
            self.usageSplit = i == 1
            UserDefaults.standard.set(self.usageSplit, forKey: "usageEpicSplit")
            self.reload()
        })
        return NSStackView(h: views + [Spacer()], spacing: 8)
    }

    /// The tiles of the tab. A cost view shows the cost of the epic work and the item work.
    static func usageTiles(_ u: EpicUsage, measure: UsageMeasure) -> [InsightTile] {
        let t = u.tiles
        var out: [InsightTile] = []
        if u.hasCost {
            let note = UsageFormat.costNote(t.cost)
            out.append(InsightTile(UsageFormat.cost(t.cost) ?? "–", "est. cost, epic and items" + (note.map { " · " + $0 } ?? "")))
        }
        out.append(InsightTile(UsageFormat.tokens(t.tokens), "tokens, epic and items · \(t.cacheReadShare) cache read"))
        func part(_ name: String, tokens: Int, cost: UsageCostView) -> InsightTile {
            if measure == .cost, let v = cost.amount, let total = u.epicCost.adding(u.itemCost).amount, total > 0 {
                return InsightTile(UsageFormat.cost(cost) ?? "–", "\(name) · " + UsageFormat.share(Int((v * 100).rounded()), of: Int((total * 100).rounded())))
            }
            return InsightTile(UsageFormat.tokens(tokens), "\(name) · " + UsageFormat.share(tokens, of: u.epicWork + u.itemWork))
        }
        out.append(part("epic work", tokens: u.epicWork, cost: u.epicCost))
        out.append(part("item work", tokens: u.itemWork, cost: u.itemCost))
        if u.agents > 0 {
            out.append(InsightTile("\(u.agents)", "agent\(u.agents == 1 ? "" : "s") · \(u.sessions) session\(u.sessions == 1 ? "" : "s")"))
        }
        return out
    }

    // MARK: Time

    func timeQuery(_ epic: Epic) -> AgentTimeQuery { AgentTimeQuery(key: epic.eventKey, tree: true, wall: timeMode == .wall) }

    func spanQuery(_ epic: Epic) -> AgentSpanQuery { AgentSpanQuery(key: epic.eventKey, tree: true) }

    private func timeRows(_ snap: ProjectSnapshot, _ r: EpicRollup) -> [PageRow] {
        let epic = r.epic
        let q = timeQuery(epic)
        let go: (Route) -> Void = { [weak self] in self?.go($0) }
        let mode = timeMode
        let page = TIME.page(q)
        let list = members(snap, epic).map { (key: $0.key, title: $0.loaded?.title ?? "") }
        let merges = EpicTime.merges(EPIC_BURNUPS.rows(epic.eventKey) ?? [])
        let t = page.map { EpicTime.build($0, epicKey: epic.eventKey, members: list, merges: merges, mode: mode) }
        let note = mode == .wall ? "Each second counts once. When agents run at the same time, the second is split between them."
            : t.map { $0.total.openMs > 0 ? "open \(TimeFigures.duration($0.total.openMs)), first start to last merge" : "" } ?? ""
        var rows = [PageRow("time-controls", mode.rawValue, note) { [unowned self] in self.timeControls(note: note) }]
        guard let page, let t else { return rows + [ItemPage.timeNote(TIME.status(q), go: go)] }
        if page.activeMs == 0, page.agents.isEmpty {
            let text = "No agent time yet. Agent time shows here when an agent works on this epic or on its items."
            return rows + [PageRow("time-empty", text) { EmptyNote(text, symbol: "clock") }]
        }
        // The Not tied row offers the tie when home ties and the view has agents with no item.
        let tieAgents = TIME.canTie ? TimeTie.agents(page) : []
        let onTie: (() -> Void)? = tieAgents.isEmpty ? nil : { [weak self] in
            guard let self else { return }
            presentTimeTie(from: self, page: page, epicKey: epic.eventKey, members: list) { [weak self] in self?.reload() }
        }
        switch t.tiles {
        case .agent(let tiles):
            rows.append(PageRow("time-tiles", t) { InsightTile.line(ItemPage.timeTiles(tiles, active: "active agent time · epic and items")) })
        case .wall(let tiles):
            rows.append(PageRow("time-tiles", t) { InsightTile.line(tiles.map { InsightTile($0.value, $0.caption) }) })
        }
        if mode == .agent {
            rows.append(PageRow("time-items", t, tieAgents) { StatTable.epicAgentTime(t, go: go, onTie: onTie) })
            rows.append(PageRow("time-waits", t.waits) { StatTable.epicWaits(t.waits) })
            rows.append(PageRow("time-foot") {
                NSTextField.text("Open is the clock time from the first span of an item to its last merge. Active is the sum of the spans of all agents. "
                                 + "The rest is idle: no agent worked on the item. A time with ≈ includes the run of the tool after an approval.",
                                 size: 11.5, color: Palette.dim, lines: 3)
            })
            return rows
        }
        if let wall = t.wall {
            rows.append(PageRow("time-compare", page.total, wall.time) {
                let c = Card(title: "Agent time against wall time", trailing: [TimeLegend()], spacing: 8)
                c.add(TimeCompareBars(agent: page.total, wall: wall.time))
                return c
            })
        }
        let sq = spanQuery(epic)
        if let spans = TIME.spans(sq) {
            let lanes = EpicTime.lanes(page, spans: spans, epicKey: epic.eventKey)
            let items = Dictionary(lanes.map { ($0.lane.id, $0.item) }, uniquingKeysWith: { a, _ in a })
            let atWork = t.wall?.atWork ?? []
            rows.append(PageRow("time-lanes", lanes.map(\.lane), atWork) { [weak self] in
                let view = TimeLanesView(lanes.map(\.lane), zone: .current, atWork: atWork) { turn in
                    guard let key = items[turn.lane] ?? nil, key != epic.eventKey.uppercased() else { return }
                    self?.openTurn(turn, item: key)
                }
                let note = NSTextField.text("one lane for each agent and its item · a dashed box is a wait on a subagent" + (view.cut.isCut ? " · idle days cut" : ""),
                                            size: 11.5, color: Palette.dim)
                let c = Card(title: "Spans by agent and item", trailing: [note], spacing: 8)
                c.add(view)
                CutNote(view.cut).map(c.add)
                return c
            })
        } else {
            let st = TIME.spanStatus(sq)
            rows.append(PageRow("time-lanes", st.text ?? "loading") {
                let c = Card(title: "Spans by agent and item")
                c.add(st.text.map { NSTextField.text($0, size: 12.5, color: Palette.mut, lines: 2) } ?? LoadingNote("Loading spans"))
                return c
            })
        }
        rows.append(PageRow("time-items", t, tieAgents) { StatTable.epicWallTime(t, go: go, onTie: onTie) })
        rows.append(PageRow("time-foot") {
            NSTextField.text("Wall share: each second of wall time is split between the agents at work in it, so the shares add up to the wall time. "
                             + "Ran alone: the time when no other agent was at work. Blocked on you: each agent at work waits on you.",
                             size: 11.5, color: Palette.dim, lines: 3)
        })
        return rows
    }

    private func timeControls(note: String) -> NSView {
        let pick = Segmented(["Agent time", "Wall time"], selected: timeMode == .wall ? 1 : 0, label: "Count", saves: false) { [weak self] i in
            self?.setTimeMode(i == 1 ? .wall : .agent)
        }
        var views: [NSView] = [NSTextField.text("Count", size: 12, color: Palette.mut), pick]
        if timeMode == .wall {
            views += [NSTextField.text(note, size: 12, color: Palette.mut), Spacer()]
        } else {
            views += [Spacer(), NSTextField.text(note, size: 12, color: Palette.mut)]
        }
        return NSStackView(h: views, spacing: 8)
    }

    func setTimeMode(_ m: EpicTimeMode) {
        timeMode = m
        reload()
    }

    /// Opens the item Time tab at the turn of a lane.
    private func openTurn(_ t: TimeFigures.TurnSlice, item: String) {
        let ms = { (d: Date) in Int((d.timeIntervalSince1970 * 1000).rounded()) }
        let focus = "\(TimeFigures.focusPrefix)\(ms(t.window.start))-\(ms(t.window.end))"
        if let w = view.window?.windowController as? AppWindow { w.go(.item(item, .time), focus: focus) } else { go(.item(item, .time)) }
    }

    // MARK: Changes

    override var fillsHeight: Bool { tab == .changes }

    /// One entry for each member, and for each sub-item with code.
    private func changeEntries(_ snap: ProjectSnapshot, _ e: Epic) -> [EpicChanges.Entry] {
        let list = members(snap, e)
        let memberKeys = Set(list.map { $0.key.uppercased() })
        let links = EpicChanges.prLinks(EPIC_BURNUPS.rows(e.eventKey) ?? [])
        return EpicChanges.entries(
            members: list.map { (key: $0.key, title: $0.loaded?.title ?? "Not loaded") },
            subItems: { k in
                guard let parent = snap.items.first(where: { $0.key == k }) else { return [] }
                return snap.subItemsByKey(of: parent.id).filter { !memberKeys.contains($0.key.uppercased()) }.map { (key: $0.key, title: $0.title) }
            },
            review: { REVIEWS.review($0, kind: .code) }, folded: { REVIEWS.parent(of: $0) }, pr: { links[$0.uppercased()] })
    }

    /// The entries that the filter and the Approved switch show.
    private func shownEntries(_ snap: ProjectSnapshot, _ e: Epic) -> [EpicChanges.Entry] {
        EpicChanges.shown(changeEntries(snap, e), changesFilter, showApproved: changesShowApproved)
    }

    /// The open tickets. The first call picks the ticket to open.
    private func openTickets(_ shown: [EpicChanges.Entry]) -> Set<String> {
        if let open = changesOpen { return open }
        let pick = changesPick.flatMap { p in shown.first { $0.review?.id == p.review }?.key }
        let open = EpicChanges.initialOpen(shown, pick: pick)
        changesOpen = open
        return open
    }

    /// The tickets of the tree. A closed ticket and a ticket that is not loaded have no tree. This makes no read.
    private func groups(_ entries: [EpicChanges.Entry], open: Set<String>) -> [EpicChangesGroup] {
        entries.map { e in
            guard let s = e.review else { return EpicChangesGroup(entry: e, files: [], note: nil, desk: nil) }
            guard let desk = REVIEWS.desk(s) else { return EpicChangesGroup(entry: e, files: [], note: "On \(s.machine) · offline", desk: nil) }
            let files = desk.files.filter { e.part == nil || $0.item == e.part }
            let loaded = desk.detail != nil
            var note: String?
            var loading = false
            if !loaded {
                loading = !desk.review.state.didFail
                note = loading ? "Loading the changes of \(e.key)…" : "The changes did not load."
            } else if files.isEmpty {
                note = "No changed files."
            }
            var g = EpicChangesGroup(entry: e, files: files, note: note, desk: desk, loaded: loaded, loading: loading)
            if loaded, open.contains(e.key) {
                var t = desk.tree
                t.filter = FileFilter(item: e.part, hidden: changesHidden)
                t.grouping = .item
                if let part = e.part { t.collapsed.remove(part) }
                g.tree = t
            }
            return g
        }
    }

    private func currentGroups() -> [EpicChangesGroup] {
        guard let (snap, epic) = found() else { return [] }
        let shown = shownEntries(snap, epic)
        return groups(shown, open: openTickets(shown))
    }

    /// The picked file. The desk wins when a key of the diff panel moved it to another file.
    private func pickedChange(_ groups: [EpicChangesGroup]) -> (entry: EpicChanges.Entry, desk: ReviewDesk, file: ReviewFile)? {
        guard let p = changesPick else { return nil }
        for g in groups {
            guard let desk = g.desk, desk.id == p.review else { continue }
            let id = desk.file.flatMap { f in g.files.contains { $0.id == f } ? f : nil } ?? p.file
            if let file = g.files.first(where: { $0.id == id }) { return (g.entry, desk, file) }
        }
        return nil
    }

    /// Reads the Arbor address of each machine of the shown reviews once.
    private func loadArborBases(for entries: [EpicChanges.Entry]) {
        for m in Set(entries.compactMap { $0.review?.machine }) where !arborRequested.contains(m) {
            guard let host = REVIEWS.source(m) as? ArborHosting else { continue }
            arborRequested.insert(m)
            Task { [weak self] in
                let (base, _) = await host.arbor()
                guard let self else { return }
                await MainActor.run {
                    if let base { self.arborBases[m] = base }
                    self.reload()
                }
            }
        }
    }

    /// Reads the open tickets once, and the diff of the picked file. `Read.wants` stops a loop after a failure.
    private func loadOpen(_ groups: [EpicChangesGroup]) {
        var seen = Set<String>()
        for g in groups where changesOpen?.contains(g.entry.key) == true {
            guard let d = g.desk, seen.insert(d.id).inserted else { continue }
            Task { await d.load(force: false) }
        }
        if let p = pickedChange(groups) { Task { await p.desk.diff(p.file) } }
    }

    private func toggleTicket(_ key: String) {
        var open = changesOpen ?? []
        if open.contains(key) { open.remove(key) } else { open.insert(key) }
        changesOpen = open
        reload()
    }

    /// Shows the file. The large view moves with the pick to the desk of another ticket.
    private func pickFile(_ desk: ReviewDesk, _ f: ReviewFile) {
        if let old = pickedChange(currentGroups())?.desk, old !== desk, old.maximized {
            old.maximized = false
            desk.maximized = true
        }
        changesPick = (desk.id, f.id)
        desk.file = f.id
        changesTab.open(desk)
    }

    /// The files of the open tickets in the order of the tree.
    private func changeSteps() -> [(desk: String, file: String)] {
        let g = currentGroups()
        return EpicChanges.steps(g, open: changesOpen ?? [], view: changesView)
    }

    private func stepper() -> DiffStepper {
        DiffStepper(position: { [weak self] in
            guard let self else { return (nil, 0) }
            let steps = self.changeSteps()
            let at = self.pickedChange(self.currentGroups()).flatMap { c in steps.firstIndex { $0.desk == c.desk.id && $0.file == c.file.id } }
            return (at, steps.count)
        }, step: { [weak self] k in
            guard let self else { return }
            let groups = self.currentGroups(), steps = self.changeSteps()
            guard let c = self.pickedChange(groups), let at = steps.firstIndex(where: { $0.desk == c.desk.id && $0.file == c.file.id }),
                  steps.indices.contains(at + k), let desk = groups.compactMap(\.desk).first(where: { $0.id == steps[at + k].desk }),
                  let f = desk.files.first(where: { $0.id == steps[at + k].file }) else { return NSSound.beep() }
            self.pickFile(desk, f)
        })
    }

    private static func message(_ e: Error) -> String { (e as? ProviderError)?.message ?? e.localizedDescription }

    /// Sends an approve round to the ticket only. It sends no prompt and opens no merge sheet.
    /// A hidden ticket that was picked gives the pick to the next ticket that waits for an approve.
    private func approve(_ e: EpicChanges.Entry) {
        guard EpicChanges.gate(e) == .open, EpicChanges.approval(e) != .approved, !approving.contains(e.key),
              let s = e.review, let desk = REVIEWS.desk(s) else { return }
        note = nil
        let picked = pickedChange(currentGroups())
        let inPick = picked?.entry.key == e.key
        approving.insert(e.key)
        reload()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.approving.remove(e.key)
                self.reload()
            }
            do {
                _ = try await desk.submit(.approve, summary: nil, post: false, keys: e.part.map { [$0] })
                await REVIEWS.refresh(machine: s.machine)
            } catch {
                self.note = (.warning, "\(e.key) is not approved. \(Self.message(error))")
                return
            }
            guard let (snap, epic) = self.found() else { return }
            let entries = EpicChanges.filtered(self.changeEntries(snap, epic), self.changesFilter)
            let hidden = !self.changesShowApproved && entries.first { $0.key == e.key }.map { EpicChanges.approval($0) == .approved } == true
            if inPick, hidden { await self.moveOn(from: e.key, entries, large: picked?.desk) }
            PageToast.show("\(e.key) approved." + (hidden ? " It is hidden." : ""), action: ("Undo", { [weak self] in self?.unapprove(e) }), in: self.view.window)
        }
    }

    /// Opens the next ticket that waits for an approve and picks its first file. Without one, no file is picked.
    private func moveOn(from key: String, _ entries: [EpicChanges.Entry], large: ReviewDesk?) async {
        let wasLarge = large?.maximized == true
        large?.maximized = false
        changesPick = nil
        guard let next = EpicChanges.nextTicket(after: key, in: entries), let s = next.review, let desk = REVIEWS.desk(s) else { return }
        var open = changesOpen ?? []
        open.remove(key)
        open.insert(next.key)
        changesOpen = open
        reload()
        await desk.load(force: false)
        var tree = desk.tree
        tree.filter = FileFilter(item: next.part, hidden: changesHidden)
        tree.grouping = .item
        guard let f = tree.steps(changesView).first else { return }
        desk.maximized = wasLarge
        pickFile(desk, f)
    }

    /// Takes the approval back. The Undo of the toast calls it with the entry from before the approve, so it reads the entry again.
    private func unapprove(_ old: EpicChanges.Entry) {
        guard let (snap, epic) = found() else { return }
        let e = changeEntries(snap, epic).first { $0.key == old.key } ?? old
        guard let s = e.review, let desk = REVIEWS.desk(s), !approving.contains(e.key) else { return }
        let withApproval = (s.parts ?? []).filter { $0.approval != nil }.map(\.key)
        let keys = e.part.map { [$0] } ?? (withApproval.isEmpty ? [e.key] : withApproval)
        note = nil
        approving.insert(e.key)
        reload()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.approving.remove(e.key)
                self.reload()
            }
            do {
                try await desk.unapprove(keys)
                await REVIEWS.refresh(machine: s.machine)
            } catch {
                self.note = (.warning, "The approval of \(e.key) is not withdrawn. \(Self.message(error))")
            }
        }
    }

    private func changesRows(_ snap: ProjectSnapshot, _ r: EpicRollup) -> [PageRow] {
        let all = changeEntries(snap, r.epic)
        let inFilter = EpicChanges.filtered(all, changesFilter)
        let shown = EpicChanges.shown(all, changesFilter, showApproved: changesShowApproved)
        let open = openTickets(shown)
        let groups = groups(shown, open: open)
        let view = changesView
        let approved = inFilter.filter { EpicChanges.approval($0) == .approved }.count
        let loadedN = Set(groups.compactMap { $0.loaded ? $0.desk?.id : nil }).count
        var out = REVIEWS.failureRows(Set(groups.compactMap { $0.entry.review?.machine }).sorted())
        let totals = EpicChanges.totals(all, approved: EpicChanges.filtered(all, .all).filter { EpicChanges.approval($0) == .approved }.count)
        let picked = pickedChange(groups)
        let tickets = Set(all.compactMap { $0.review?.id }).count
        let arborLinks = ArborLinks.epic(EpicChanges.arborParts(shown), bases: arborBases)
        out.append(PageRow("changes-bar", changesFilter, totals, changesShowApproved, approved, loadedN, picked != nil, arborLinks) { [unowned self] in
            let pick = Segmented(EpicChanges.Filter.allCases.map(\.label), selected: EpicChanges.Filter.allCases.firstIndex(of: self.changesFilter) ?? 0,
                                 label: "Show changes") { [weak self] i in
                self?.changesFilter = EpicChanges.Filter.allCases[i]
                self?.reload()
            }
            let chip = SwitchChip("☑", "Approved", color: Palette.ok, noun: "tickets") { [weak self] in
                self?.changesShowApproved.toggle()
                self?.reload()
            }
            chip.set(on: self.changesShowApproved, count: approved)
            chip.widthAnchor.constraint(equalToConstant: 112).isActive = true
            chip.heightAnchor.constraint(equalToConstant: 22).isActive = true
            let total = NSTextField.text(totals, size: 12.5, color: Palette.mut)
            total.lineBreakMode = .byTruncatingTail
            total.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            let load = NSTextField.text("\(loadedN) of \(tickets) loaded", size: 12, color: Palette.dim)
            load.setContentCompressionResistancePriority(.required, for: .horizontal)
            let large = ActionButton("Maximize", symbol: "arrow.up.left.and.arrow.down.right") { [weak self] in self?.maximize() }
            large.isEnabled = picked != nil
            large.toolTip = picked == nil ? "Pick a file first." : "Show the diff in the large view (⇧⌘M)"
            let arbor = ReviewChangesTab.arborButton(links: arborLinks, refusal: nil, label: "Open the changes of the epic in Arbor",
                                                     emptyTip: "Arbor does not run on the machines of these reviews.")
            return NSStackView(h: [pick, chip, total, Spacer(), load, arbor, large], spacing: 14)
        })
        var key: [AnyHashable] = [AnyHashable(groups.map { [AnyHashable($0.entry), AnyHashable($0.files), AnyHashable($0.note), AnyHashable($0.tree?.rows(view))] })]
        key += [AnyHashable(open), changesShowApproved, view, changesHidden, approving, AnyHashable(shown.map { EpicChanges.mark($0) })]
        if let p = picked {
            let t = changesTab.threads(p.desk), read = p.desk.diffRead(p.file)
            key += [p.desk.id, p.desk.file, p.desk.split, p.desk.pick, p.desk.shownDiff(p.file), read.state, read.last.retry(now: Date()), p.desk.comments(in: p.file),
                    t.hash, p.desk.pendingByFile, p.desk.wrap, p.desk.wholeFile, p.desk.opened, p.desk.change, p.desk.maximized, p.desk.maxFiles,
                    EpicChanges.gate(p.entry), EpicChanges.approval(p.entry)]
        }
        let fill: (NSView) -> Void = { [unowned self] v in
            guard let pane = v as? TwoPane else { return }
            let counts = Dictionary(groups.filter(\.loaded).flatMap(\.files).map { (FileGroup($0.status), 1) }, uniquingKeysWith: +)
            let shownFiles = groups.reduce(0) { $0 + ($1.tree?.shown.count ?? 0) }
            self.changesPanel.refresh(rows: EpicChanges.rows(groups, open: open, view: view, busy: self.approving), groups: groups,
                                      pick: picked.map { ($0.desk.id, $0.file.id) }, view: view, hidden: self.changesHidden, counts: counts,
                                      shown: shownFiles, total: EpicChanges.fileCount(all), allApproved: shown.isEmpty && !inFilter.isEmpty,
                                      showingApproved: self.changesShowApproved)
            guard let p = picked else {
                self.changesTab.closeModal()
                pane.side.set(header: nil, fill: self.changesPanel.card, place: "files")
                return pane.main.set(header: nil, body: EmptyNote("Pick a file.", symbol: "doc.text"), place: "")
            }
            let panel = self.changesTab.diffPanel(p.desk)
            panel.stepper = self.stepper()
            panel.update(p.file, diff: p.desk.shownDiff(p.file))
            self.changesTab.place(panel, desk: p.desk, files: self.changesPanel.card, in: pane, header: self.changesHead(p.entry),
                                  filesWidth: Self.changesSide, place: p.file.id)
        }
        out.append(PageRow("changes-body", hash: PageRow.hash(key), update: fill) {
            let pane = TwoPane(sideWidth: Self.changesSide, keep: "epic-changes")
            // The diff header needs about 650 points. A narrow window gives the list less than 400.
            pane.adapt(side: 270...Self.changesSide, mainMin: 650)
            fill(pane)
            return pane
        })
        return out
    }

    private func maximize() {
        guard let d = pickedChange(currentGroups())?.desk else { return NSSound.beep() }
        d.maximized = true
        reload()
    }

    /// The work status of the ticket and the link to its Changes tab, over the diff. The approve button is here too.
    private func changesHead(_ e: EpicChanges.Entry) -> NSView {
        let m = EpicChanges.mark(e)
        let badge = Chiplet(m.map { "\($0.glyph) \($0.word)" } ?? "○ No changes", color: m?.color ?? Palette.dim)
        let title = NSTextField.text(e.title, size: 12.5, color: Palette.mut)
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        let link = ActionButton("\(e.key) › Changes", style: .link) { [weak self] in self?.go(.item(e.key, .changes)) }
        var views: [NSView] = [badge, title, Spacer(), link]
        if EpicChanges.approval(e) != .approved {
            switch EpicChanges.gate(e) {
            case .open:
                let b = ActionButton("Approve \(e.key)", symbol: "checkmark", style: .ok) { [weak self] in self?.approve(e) }
                b.isEnabled = !approving.contains(e.key)
                views.append(b)
            case .blocked(let why):
                let b = ActionButton("Approve \(e.key)", symbol: "checkmark", style: .ok)
                b.isEnabled = false
                b.toolTip = why
                views.append(b)
            case .hidden: break
            }
        }
        let row = NSStackView(h: views, spacing: 10)
        row.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        return row
    }

    // MARK: Steps

    private func stepsRows(_ snap: ProjectSnapshot, _ r: EpicRollup, _ plan: EpicPlan) -> [PageRow] {
        let e = r.epic
        let sentence = plan.steps.whereWeAre(rollup: r, forecast: plan.forecast) { plan.graph.nodes[$0]?.title ?? $0 }
        let whereRow = PageRow("where", r, e.goal, sentence) { [unowned self] in self.whereCard(r, sentence) }
        let questions = plan.steps.open.map { plan.questions[$0.key]?.id.rawValue }
        let stepsRow = PageRow("steps", plan.signature, questions, stepsDone, snap.summary) { [unowned self] in
            self.stepsCard(snap, plan)
        }
        return [whereRow, stepsRow]
    }

    /// The goal, where the epic is now, and the bar with its legend.
    private func whereCard(_ r: EpicRollup, _ sentence: String) -> NSView {
        let box = Box()
        let label = NSTextField.text("GOAL", size: 11, weight: .semibold, color: Palette.dim)
        label.attributedStringValue = NSAttributedString(string: "GOAL", attributes: [.kern: 0.5, .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                                                                                    .foregroundColor: Palette.dim])
        let headline = Self.headline(r.epic.goal)
        let goal = NSTextField.text(headline ?? "No goal yet.", size: 14.5, weight: headline == nil ? .regular : .semibold,
                                    color: headline == nil ? Palette.dim : Palette.fg, lines: 2)
        goal.toolTip = r.epic.goal
        let now = NSTextField.text("Where we are: " + sentence, size: 12.5, color: Palette.mut, lines: 3)
        let left = NSStackView(v: [label, goal, now], spacing: 6)
        for v in [goal, now] { v.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true }
        left.setContentHuggingPriority(.init(1), for: .horizontal)

        let pct = r.total == 0 ? 0 : Int((Double(r.done) / Double(r.total) * 100).rounded())
        let counts = NSStackView(h: [NSTextField.text(r.total == 0 ? "No items" : "\(r.done) of \(r.total) done", size: 12.5), Spacer(),
                                     NSTextField.text("\(pct)%", size: 12.5, color: Palette.mut)], spacing: 6)
        let todo = max(0, r.total - r.done - r.started)
        func legend(_ shape: String, _ word: String, _ n: Int, _ color: NSColor) -> NSView {
            let v = NSStackView(h: [NSTextField.text(shape, size: 11.5, color: color), NSTextField.text("\(word) \(n)", size: 11.5, color: Palette.dim)], spacing: 3)
            v.setAccessibilityElement(true)
            v.setAccessibilityLabel("\(word), \(n)")
            return v
        }
        let keys = NSStackView(h: [legend("■", "done", r.done, Palette.ok), legend("■", "doing", r.started, Palette.run),
                                   legend("□", "to do", todo, Palette.dim), Spacer()], spacing: 12)
        let bar = EpicBar(done: r.done, started: r.started, total: r.total, height: 8)
        let right = NSStackView(v: [counts, bar, keys], spacing: 6)
        for v in right.arrangedSubviews { v.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true }
        right.widthAnchor.constraint(equalToConstant: 260).isActive = true

        let row = NSStackView(h: [left, right], spacing: 28)
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 18), row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -18),
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 14), row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14),
        ])
        box.setAccessibilityElement(true)
        box.setAccessibilityRole(.group)
        box.setAccessibilityLabel("Where we are")
        return box
    }

    /// The first line of the goal, with no Markdown marks.
    static func headline(_ goal: String?) -> String? {
        let line = (goal ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        guard var text = line else { return nil }
        while let f = text.first, "#->*".contains(f) { text = text.dropFirst().trimmingCharacters(in: .whitespaces) }
        text = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
        return text.isEmpty ? nil : text
    }

    private func stepsCard(_ snap: ProjectSnapshot, _ plan: EpicPlan) -> NSView {
        let c = Card(padding: 14, spacing: 0)
        let ident = snap.summary.identifier, id = plan.epic.id
        let show = { [weak self] (segment: PlanView.Segment) in
            ProjectPage.pending[ident.uppercased()] = PlanFocus(segment: segment, key: nil, epic: id)
            self?.go(.project(ident))
        }
        let note = NSTextField.text("done first, then by the schedule", size: 12, color: Palette.dim)
        note.setContentHuggingPriority(.init(1), for: .horizontal)
        c.add(NSStackView(h: [NSTextField.text("Steps, in order", size: 13, weight: .bold), note,
                              ActionButton("Show on map ›", style: .link) { show(.map) },
                              ActionButton("Show on timeline ›", style: .link) { show(.timeline) }], spacing: 8))
        let steps = plan.steps
        if steps.done.isEmpty && steps.open.isEmpty {
            c.add(NSTextField.text("The epic has no loaded items. Use Add items.", size: 12.5, color: Palette.dim))
            return c
        }
        if !steps.done.isEmpty {
            c.add(Self.rule())
            c.add(doneFold(steps.done, plan))
            if stepsDone {
                for (i, k) in steps.done.enumerated() { c.add(doneLine(i + 1, k, plan)) }
            }
        }
        for (i, step) in steps.open.enumerated() {
            c.add(Self.rule())
            c.add(stepLine(snap, step, plan, last: i == steps.open.count - 1))
        }
        return c
    }

    private static func rule() -> NSView {
        let v = Box(fill: Palette.line, border: nil, radius: 0)
        v.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return v
    }

    private func doneFold(_ done: [String], _ plan: EpicPlan) -> NSView {
        let titles = done.map { plan.graph.nodes[$0]?.title ?? $0 }
        let range = done.count == 1 ? "Step 1 done" : "Steps 1–\(done.count) done"
        let text = NSTextField.text("\(range): " + titles.joined(separator: ", "), size: 12.5, color: Palette.dim)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        let toggle = ActionButton(stepsDone ? "Hide" : "Show", style: .link) { [weak self] in
            self?.stepsDone.toggle()
            self?.reload()
        }
        toggle.setAccessibilityLabel(stepsDone ? "Hide the done steps" : "Show the done steps")
        return Row([Glyph("checkmark.circle.fill", color: Palette.ok, size: 16, label: "done"), text, toggle], height: 34, inset: 0, label: "\(range)")
    }

    private func doneLine(_ number: Int, _ key: String, _ plan: EpicPlan) -> NSView {
        let title = plan.graph.nodes[key]?.title ?? key
        let t = NSTextField.text(title, size: 13, color: Palette.mut)
        t.setContentHuggingPriority(.init(1), for: .horizontal)
        return Row([StepMarker(number, state: .done, line: false), t, NSTextField.text(key, size: 11.5, color: Palette.dim, mono: true)], height: 32, inset: 0,
                   label: "Step \(number), \(title), \(key), done") { [weak self] in self?.go(.item(key, .overview)) }
    }

    private func stepLine(_ snap: ProjectSnapshot, _ step: PlanSteps.Step, _ plan: EpicPlan, last: Bool) -> NSView {
        let key = step.key
        let item = snap.items.first { $0.key.uppercased() == key }
        let displayKey = item?.key ?? key
        let title = plan.graph.nodes[key]?.title ?? key
        let titleField = NSTextField.text(title, size: 14, weight: .semibold)
        let keyField = NSTextField.text(displayKey, size: 11.5, color: Palette.dim, mono: true)
        keyField.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleField.setContentHuggingPriority(.init(1), for: .horizontal)
        var line: [NSView] = [titleField, keyField]
        let (word, color) = stepState(step, plan)
        let state = NSTextField.text(word, size: 12, color: color)
        state.setContentCompressionResistancePriority(.required, for: .horizontal)
        line.append(state)
        if step.state == .ready, let item {
            let start = ActionButton("Start", style: .primary)
            start.controlSize = .small
            start.onClick = { [weak self, weak start] in
                guard let self, let start else { return }
                SessionStartMenu(self.data).start(item, snap: snap, at: start)
            }
            start.setAccessibilityLabel("Start step \(step.number), \(displayKey)")
            line.append(start)
        } else if step.state == .nospec {
            let planButton = ActionButton("Plan") { [weak self] in self?.go(.item(displayKey, .plan)) }
            planButton.controlSize = .small
            planButton.setAccessibilityLabel("Plan step \(step.number), \(displayKey)")
            line.append(planButton)
        }
        let head = NSStackView(h: line, spacing: 10)
        head.distribution = .fill
        var body: [NSView] = [head]
        var label = "Step \(step.number), \(title), \(displayKey), \(word)"
        if let wait = step.waitsOnStep.map({ "Waits on step \($0)." }) ?? step.waitsOnKey.map({ "Waits on \($0)." }) {
            body.append(NSTextField.text(wait, size: 12.5, color: Palette.mut))
            label += ". \(wait)"
        }
        if let q = plan.questions[key] { body.append(questionBox(q)) }
        let column = NSStackView(v: body, spacing: 6)
        for v in body { v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        column.setContentHuggingPriority(.init(1), for: .horizontal)

        let marker = StepMarker(step.number, state: step.state, line: !last)
        let row = Row([marker, column], height: 40, inset: 0, label: label) { [weak self] in self?.go(.item(displayKey, .overview)) }
        row.stack.alignment = .top
        row.stack.distribution = .fill
        row.stack.spacing = 12
        marker.bottomAnchor.constraint(equalTo: row.bottomAnchor).isActive = true
        return row
    }

    /// The state text of a step: a glyph and a word, so the state never relies on color.
    private func stepState(_ step: PlanSteps.Step, _ plan: EpicPlan) -> (String, NSColor) {
        let key = step.key
        func age(_ d: Date?) -> String { d.map { " · " + relativeTime($0).replacingOccurrences(of: " ago", with: "") } ?? "" }
        switch step.state {
        case .working:
            let a = plan.agents[key]
            let who = a.map { " · \($0.agent.rawValue)" } ?? ""
            return ("● working\(who)\(age(a.map { $0.startedAt ?? $0.since }))", Palette.run)
        case .input:
            let at = plan.questions[key]?.question.askedAt ?? plan.agents[key]?.since
            return ("▲ needs your answer\(age(at))", Palette.warn)
        case .ready: return ("○ ready", Palette.dim)
        case .nospec: return ("◌ no spec", Palette.dim)
        case .waits: return ("⏸ waits", Palette.dim)
        case .done: return ("✓ done", Palette.ok)
        }
    }

    /// The question of a step in one line, with Answer. Answer opens the question card in a popover.
    private func questionBox(_ e: QuestionBoard.Entry) -> NSView {
        let box = Box(fill: Palette.raise, border: Palette.warn.withAlphaComponent(0.35), radius: 8)
        let first = e.question.items.first
        let more = e.question.items.count - 1
        let text = NSTextField.text((first?.text ?? "The agent asks a question.") + (more > 0 ? "  (+\(more) more)" : ""), size: 12.5, lines: 2)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        let answer = ActionButton("Answer")
        answer.controlSize = .small
        answer.onClick = { [weak self, weak answer] in
            guard let self, let answer else { return }
            self.openAnswer(e, at: answer)
        }
        answer.setAccessibilityLabel("Answer the question: \(first?.text ?? "")")
        let row = NSStackView(h: [NSTextField.text("?", size: 13, weight: .bold, color: Palette.warn), text, answer], spacing: 10)
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10), row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 7), row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
        ])
        return box
    }

    private func openAnswer(_ e: QuestionBoard.Entry, at anchor: NSView) {
        popover?.close()
        let card = data.questions.card(e)
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 8), card.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -8),
            card.topAnchor.constraint(equalTo: holder.topAnchor, constant: 8), card.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -8),
            holder.widthAnchor.constraint(equalToConstant: 480),
        ])
        holder.layoutSubtreeIfNeeded()
        let vc = NSViewController()
        vc.view = holder
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = vc
        p.contentSize = holder.fittingSize
        popover = p
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    // MARK: Overview

    private func overview(_ snap: ProjectSnapshot, _ r: EpicRollup) -> PageRow {
        let e = r.epic
        let key = e.eventKey
        let journal = JOURNAL.rows(key), history = EPIC_BURNUPS.rows(key)
        let editing = editor != nil
        let job = data.statusJob
        let members = members(snap, e)
        let loaded = members.compactMap(\.loaded)
        let live = loaded.map { m in [AnyHashable(m.key), AnyHashable(job.item(m.key)?.label), AnyHashable(data.questions.count(key: m.key))] }
        let items = itemsSig(snap, members)
        return PageRow("overview", r, snap.summary, editing, saving, allDone, items, journal?.count, history?.count, live, journal?.last?.id) { [unowned self] in
            // The empty view at the end takes the spare height, so the goal card keeps its own height.
            let rest = NSView()
            rest.translatesAutoresizingMaskIntoConstraints = false
            rest.setContentHuggingPriority(.init(1), for: .vertical)
            let left = NSStackView(v: [self.goalCard(snap, e), self.itemsCard(snap, r, members), rest], spacing: 14)
            let right = NSStackView(v: [self.progressCard(snap, r, journal: journal, history: history), self.sessionsCard(snap, loaded),
                                        self.recentCard(snap, e, journal, history)], spacing: 14)
            for v in left.arrangedSubviews { v.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true }
            for v in right.arrangedSubviews { v.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true }
            right.widthAnchor.constraint(equalToConstant: Self.sideWidth).isActive = true
            let both = NSStackView(h: [left, right], spacing: 14, align: .top)
            both.distribution = .fill
            left.setContentHuggingPriority(.init(1), for: .horizontal)
            left.setHuggingPriority(.init(1), for: .horizontal)
            return both
        }
    }

    /// The loaded items and the index stubs of the epic. Open first, then by priority and key. Done items last.
    /// A stub with no key has nothing to show, so it is out.
    private func members(_ snap: ProjectSnapshot, _ e: Epic) -> [EpicMember] {
        let loaded = Dictionary(snap.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let list = snap.members(of: e.id).compactMap { m -> EpicMember? in
            if let item = loaded[m.id] { return .item(item) }
            guard let key = m.key else { return nil }
            if let item = EPIC_STUBS.item(e.eventKey, .init(id: m.id, key: key, stateId: m.state)) { return .item(item) }
            return .stub(id: m.id, key: key, stateId: m.state)
        }
        return list.sorted { a, b in
            let (da, db) = (snap.isClosed(a.stateId), snap.isClosed(b.stateId))
            if da != db { return !da }
            let (ra, rb) = (LaneOrder.rank(a.loaded?.fields["Priority"]), LaneOrder.rank(b.loaded?.fields["Priority"]))
            if ra != rb { return ra < rb }
            return a.key.localizedStandardCompare(b.key) == .orderedAscending
        }
    }

    private func itemsSig(_ snap: ProjectSnapshot, _ members: [EpicMember]) -> Int {
        PageRow.hash(members.map { [AnyHashable($0), AnyHashable(snap.option($0.stateId))] })
    }

    // MARK: Goal

    private func goalCard(_ snap: ProjectSnapshot, _ e: Epic) -> NSView {
        let canEdit = ENV.descriptor(snap.summary.ref.account)?.epicFields.contains(.goal) ?? false
        var trailing: [NSView] = []
        if canEdit, editor == nil {
            let edit = ActionButton("Edit", symbol: "pencil", style: .ghost) { [weak self] in self?.beginEdit(e) }
            edit.isEnabled = !saving
            trailing.append(edit)
        }
        let c = Card(title: "Goal", trailing: trailing)
        if let editor {
            editor.removeFromSuperview()
            c.add(editor)
            let save = ActionButton(saving ? "Saving…" : "Save", style: .primary) { [weak self] in self?.save(snap, e) }
            save.isEnabled = !saving
            let cancel = ActionButton("Cancel", style: .ghost) { [weak self] in self?.cancelEdit() }
            c.add(NSStackView(h: [save, cancel, NSTextField.text("⌘S saves. Esc cancels. The goal stays Markdown.", size: 12, color: Palette.dim), Spacer()],
                              spacing: 8))
            return c
        }
        let goal = (e.goal ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else {
            c.add(NSTextField.text("No goal yet.", size: 12.5, color: Palette.dim))
            return c
        }
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        markdown.removeFromSuperview()
        holder.addSubview(markdown)
        markdown.autoresizingMask = [.width, .height]
        markdown.frame = holder.bounds
        let h = holder.heightAnchor.constraint(equalToConstant: max(24, markdown.contentHeight))
        h.isActive = true
        markdownHeight = h
        c.add(holder)
        markdown.show(goal, mode: .rendered)
        return c
    }

    private func beginEdit(_ e: Epic) {
        let ed = MarkdownEditor(e.goal ?? "", height: 220)
        ed.onSave = { [weak self] in if let self, let (snap, epic) = self.found() { self.save(snap, epic) } }
        ed.onCancel = { [weak self] in self?.cancelEdit() }
        editor = ed
        note = nil
        reload()
        DispatchQueue.main.async { [weak self, weak ed] in if let ed { self?.view.window?.makeFirstResponder(ed.text) } }
    }

    private func cancelEdit() {
        editor = nil
        reload()
    }

    private func save(_ snap: ProjectSnapshot, _ e: Epic) {
        guard let text = editor?.string, !saving else { return }
        guard text != (e.goal ?? "") else { cancelEdit(); return }
        saving = true
        note = nil
        reload()
        let args: [String: JSONValue] = ["project": .string(snap.summary.identifier), "epic": .string(e.id.rawValue), "goal": .string(text)]
        data.actions.run("epic.update", args) { [weak self] r in
            guard let self else { return }
            self.saving = false
            if case .ok = r { self.editor = nil } else { self.note = (.bad, r.summary) }
            self.reload()
        }
    }

    // MARK: Items

    private func itemsCard(_ snap: ProjectSnapshot, _ r: EpicRollup, _ members: [EpicMember]) -> NSView {
        let c = Card(title: "Items", trailing: [NSTextField.text("Open first · then priority", size: 12, color: Palette.dim)], spacing: 2)
        if members.isEmpty {
            c.add(NSTextField.text("No loaded items. Use Add items.", size: 12.5, color: Palette.dim))
            return c
        }
        let open = members.filter { !snap.isClosed($0.stateId) }
        let done = members.filter { snap.isClosed($0.stateId) }
        let shownDone = allDone ? done : Array(done.prefix(Self.doneShown))
        for m in open + shownDone {
            switch m {
            case .item(let item): c.add(itemLine(snap, item))
            case .stub(_, let key, let state): c.add(stubLine(snap, key: key, stateId: state))
            }
        }
        let hidden = done.count - shownDone.count
        if hidden > 0 || (allDone && done.count > Self.doneShown) {
            let text = allDone ? "Show fewer done items" : "\(hidden) more done item\(hidden == 1 ? "" : "s")"
            c.add(Row([Glyph(allDone ? "chevron.up" : "chevron.down", color: Palette.dim, size: 11),
                       NSTextField.text(text, size: 12.5, color: Palette.mut), Spacer()], height: 30, label: text) { [weak self] in
                self?.allDone.toggle()
                self?.reload()
            })
        }
        return c
    }

    /// An item that the app did not load: the key and the state. A click opens the item.
    private func stubLine(_ snap: ProjectSnapshot, key: String, stateId: String?) -> NSView {
        let opt = snap.option(stateId)
        let name = opt?.name ?? "No status"
        let glyph = StatusGlyph(category: opt?.category ?? .todo, color: projectColor(opt?.color ?? "GRAY"), name: name)
        let keyView = NSTextField.text(key, size: 11.5, color: Palette.dim, mono: true).fixedWidth(96)
        let title = NSTextField.text("Not loaded", size: 13, color: Palette.dim)
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        title.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        let state = NSTextField.text(name, size: 11.5, color: Palette.mut)
        state.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return Row([glyph.sized(16), keyView, title, state, Spacer(20)], height: 36, inset: 0,
                   label: "\(key), not loaded. \(name)") { [weak self] in
            self?.go(.item(key, .overview))
        }
    }

    private func itemLine(_ snap: ProjectSnapshot, _ item: Item) -> NSView {
        let st = data.statusJob.item(item.key)
        let opt = snap.option(item.statusOptionId)?.name ?? "No status"
        let key = NSTextField.text(item.key, size: 11.5, color: Palette.dim, mono: true).fixedWidth(96)
        let title = NSTextField.text(item.title, size: 13)
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        // The title truncates first, so the state and the avatar always show.
        title.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        let status: NSView = st.map { StatusPill($0) } ?? NSTextField.text(opt, size: 11.5, color: Palette.mut)
        status.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let who: NSView = item.assignees.first.map { Avatar($0) } ?? Spacer(20)
        var label = "\(item.key) \(item.title). \(opt)"
        if let st { label += ", \(st.label)" }
        return Row([StatusGlyph.item(item, snap: snap).sized(16), key, title, status, who], height: 36, inset: 0, label: label) { [weak self] in
            self?.go(.item(item.key, .overview))
        }
    }

    private func itemsRow(_ snap: ProjectSnapshot, _ r: EpicRollup) -> PageRow {
        let members = members(snap, r.epic)
        let job = data.statusJob
        let live = members.compactMap(\.loaded).map { [AnyHashable($0.key), AnyHashable(job.item($0.key)?.label)] }
        return PageRow("items", r.total, itemsSig(snap, members), allDone, live) { [unowned self] in self.itemsCard(snap, r, members) }
    }

    // MARK: Add items

    // The open items of the project that are not in the epic, as a list of checkboxes.
    private func addItems(_ snap: ProjectSnapshot, _ e: Epic) {
        let names = Dictionary((snap.epics ?? []).map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let candidates = snap.items.filter { $0.epicId != e.id && !snap.isClosed($0.statusOptionId) }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.prefix(200)
        guard !candidates.isEmpty else {
            AlertConfirm.tell("No items to add", info: "Each open item of \(snap.summary.identifier) is in \(e.title) already, or OverSire did not load it.", in: view.window)
            return
        }
        let boxes = candidates.map { i -> (NSButton, String) in
            let other = i.epicId.flatMap { names[$0] }.map { "  (now in \($0))" } ?? ""
            let b = NSButton(checkboxWithTitle: "\(i.key)  \(i.title)\(other)", target: nil, action: nil)
            b.lineBreakMode = .byTruncatingTail
            return (b, i.key)
        }
        let list = NSStackView(v: boxes.map(\.0), spacing: 6)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: min(list.fittingSize.height, 260)))
        list.frame = NSRect(x: 0, y: 0, width: 420, height: list.fittingSize.height)
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        AlertConfirm.show(.init(title: "Add items to \(e.title)?", info: "An item sits in one epic only. A checked item leaves its other epic.",
                                buttons: ["Add items", "Cancel"], accessory: scroll), in: view.window) { [weak self] r in
            guard let self, r.button == 0 else { return }
            let chosen = boxes.filter { $0.0.state == .on }.map(\.1)
            guard !chosen.isEmpty else { return }
            self.saving = true
            self.note = nil
            self.reload()
            let args: [String: JSONValue] = ["project": .string(snap.summary.identifier), "epic": .string(e.id.rawValue),
                                             "keys": .array(chosen.map(JSONValue.string))]
            self.data.actions.run("epic.addItems", args) { [weak self] r in
                guard let self else { return }
                self.saving = false
                if case .ok = r {} else { self.note = (.bad, r.summary) }
                self.reload()
            }
        }
    }

    // MARK: Progress

    private func progressCard(_ snap: ProjectSnapshot, _ r: EpicRollup, journal: [Event]?, history: [Event]?) -> NSView {
        let c = Card(title: "Progress")
        let big = NSTextField.text(r.total == 0 ? "No items" : "\(r.done) of \(r.total) done", size: 24, weight: .semibold)
        c.add(big)
        c.add(EpicBar(done: r.done, started: r.started, total: r.total, height: 8))
        let todo = max(0, r.total - r.done - r.started)
        func legend(_ shape: String, _ word: String, _ n: Int, _ color: NSColor) -> NSView {
            let v = NSStackView(h: [NSTextField.text(shape, size: 12, color: color), NSTextField.text("\(word) \(n)", size: 11.5, color: Palette.mut)], spacing: 4)
            v.setAccessibilityElement(true)
            v.setAccessibilityLabel("\(word), \(n)")
            return v
        }
        c.add(NSStackView(h: [legend("●", "Done", r.done, Palette.ok), legend("◐", "In progress", r.started, Palette.run), legend("○", "To do", todo, Palette.dim), Spacer()],
                          spacing: 12))
        if let burn = EPIC_BURNUPS.burnUp(r, epicRows: journal, now: Date()) {
            let chart = BurnUpChart(burn)
            c.add(chart)
            c.add(NSTextField.text("Dashed: scope · solid: done · from the first event to \(burn.closed ? "the close" : "now")", size: 11, color: Palette.dim))
        } else if case .failed = EPIC_BURNUPS.part(r.epic.eventKey).state {
            c.add(NSTextField.text("The history is not available. The daemon did not answer.", size: 12, color: Palette.dim, lines: 2))
        } else {
            c.add(NSStackView(h: [Spinner(size: .mini), NSTextField.text("Loading the history", size: 12, color: Palette.dim)], spacing: 6))
        }
        return c
    }

    // MARK: Sessions

    private func sessionsCard(_ snap: ProjectSnapshot, _ items: [Item]) -> NSView {
        let job = data.statusJob
        let live = items.filter { job.item($0.key) != nil || data.questions.count(key: $0.key) > 0 }
        let c = Card(title: "Sessions", trailing: live.isEmpty ? [] : [NSTextField.text("\(live.count)", size: 12, color: Palette.dim)])
        guard !live.isEmpty else {
            c.add(NSTextField.text("No sessions run for these items.", size: 12.5, color: Palette.dim))
            return c
        }
        for item in live.prefix(8) {
            let asks = data.questions.count(key: item.key)
            let status: NSView = job.item(item.key).map { StatusPill($0) }
                ?? Pill(.question, text: "\(asks) question\(asks == 1 ? "" : "s")")
            let title = NSTextField.text(item.title, size: 12)
            title.setContentHuggingPriority(.init(1), for: .horizontal)
            c.add(Row([NSTextField.text(item.key, size: 11.5, color: Palette.dim, mono: true), title, status], height: 30, inset: 0,
                      label: "\(item.key) \(item.title), \(job.item(item.key)?.label ?? "waits for you")") { [weak self] in
                self?.go(.item(item.key, .overview))
            })
        }
        if live.count > 8 { c.add(NSTextField.text("\(live.count - 8) more", size: 11.5, color: Palette.dim)) }
        return c
    }

    // MARK: Recent

    /// The lines of the epic Timeline. The rows of the items come from `EPIC_BURNUPS`.
    private func lines(_ snap: ProjectSnapshot, _ e: Epic, _ journal: [Event]?, _ history: [Event]?, scope: EpicTimeline.Scope, limit: Int) -> [EpicTimeline.Line] {
        let members = Set(snap.members(of: e.id).compactMap(\.key))
        return EpicTimeline.lines(epicKey: e.eventKey, epicRows: journal ?? [], memberRows: history ?? [], members: members, scope: scope, limit: limit)
    }

    private func recentCard(_ snap: ProjectSnapshot, _ e: Epic, _ journal: [Event]?, _ history: [Event]?) -> NSView {
        let rows = lines(snap, e, journal, history, scope: .items, limit: 10)
        let c = Card(title: "Recent", trailing: [ActionButton("Timeline", style: .link) { [weak self] in
            guard let self, case .epic(let p, let id, _) = self.route else { return }
            self.go(.epic(p, id, .timeline))
        }])
        guard !rows.isEmpty else {
            c.add(NSTextField.text(journal == nil ? "Loading the activity…" : "No activity yet.", size: 12.5, color: Palette.dim))
            return c
        }
        for l in rows {
            let text = NSTextField.text(l.text, size: 12, lines: 2)
            let at = l.at
            let sub = NSStackView(h: [NSTextField.text(l.item ?? "", size: 11, color: Palette.dim, mono: true), RelativeTimeLabel({ at }, size: 11)], spacing: 6)
            let v = NSStackView(v: [text, sub], spacing: 2)
            v.setAccessibilityElement(true)
            v.setAccessibilityLabel("\(l.text), \(l.item ?? ""), \(relativeTime(at))")
            c.add(v)
        }
        return c
    }

    // MARK: Timeline

    private static let timelineColumns: (when: CGFloat, item: CGFloat, kind: CGFloat, who: CGFloat, indent: CGFloat) = (110, 110, 90, 90, 14)

    private func timelineRow(_ snap: ProjectSnapshot, _ r: EpicRollup) -> PageRow {
        let key = r.epic.eventKey
        let journal = JOURNAL.rows(key), history = EPIC_BURNUPS.rows(key)
        let part = JOURNAL.part(key)
        let scope = EpicTimeline.scope(for: key)
        let short = shortID(r.epic)
        let historyFailed: Bool = { if case .failed = EPIC_BURNUPS.part(key).state { return true }; return false }()
        return PageRow("timeline", scope, journal?.count, history?.count, journal?.last?.id, history?.last?.id, part.state, historyFailed, short) { [unowned self] in
            let lines = self.lines(snap, r.epic, journal, history, scope: scope, limit: 300)
            let picker = Segmented(EpicTimeline.Scope.allCases.map(\.label), selected: scope == .epic ? 0 : 1, label: "Timeline scope") { [weak self] i in
                EpicTimeline.setScope(i == 0 ? .epic : .items, for: key)
                self?.reload()
            }
            let count = NSTextField.text("\(lines.count) event\(lines.count == 1 ? "" : "s")", size: 11.5, color: Palette.dim)
            let c = Card(title: "Timeline", trailing: [picker, count, ReadAccessory(part)])
            if scope == .items, historyFailed {
                c.add(NSTextField.text("The activity of the items is not available. The daemon did not answer.", size: 12, color: Palette.dim))
            }
            guard !lines.isEmpty else {
                c.add(journal == nil ? LoadingNote("Loading the activity", height: 60, compact: true) : EmptyNote("No activity yet.", symbol: "clock"))
                return c
            }
            for l in lines { c.add(self.timelineLine(l, epicKey: key, short: short)) }
            return c
        }
    }

    private func timelineLine(_ l: EpicTimeline.Line, epicKey: String, short: String) -> NSView {
        let w = Self.timelineColumns
        let when = timestampFmt.string(from: l.at)
        let at = NSTextField.text(when, size: 11.5, color: Palette.dim).fixedWidth(w.when)
        let item: NSView
        if let key = l.item, key.uppercased() != epicKey.uppercased() {
            let link = ActionButton(key, style: .link) { [weak self] in self?.go(.item(key, .overview)) }
            link.truncates()
            link.setAccessibilityLabel("Open \(key)")
            item = NSStackView(h: (l.indent ? [Spacer(w.indent)] : []) + [link, Spacer()], spacing: 0).fixedWidth(w.item)
        } else {
            item = NSTextField.text(l.item == nil ? "" : short, size: 11.5, color: Palette.dim, mono: true).fixedWidth(w.item)
        }
        let tag = EventTag(l.kind)
        let tagBox = NSStackView(h: [tag.view(), Spacer()], spacing: 0).fixedWidth(w.kind)
        let text = NSTextField.text(l.text, size: 12.5)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        text.toolTip = l.text
        let who = NSTextField.text(l.who ?? "", size: 11.5, color: Palette.dim).fixedWidth(w.who)
        return Row([at, item, tagBox, text, who], height: 30, inset: 0,
                   label: "\(when), \(l.item ?? ""), \(tag.word), \(l.text)" + (l.who.map { ", \($0)" } ?? ""))
    }
}

/// The plan of one epic: the numbered steps and the forecast. The graph is the graph of the project plan, so a blocker in
/// another epic or in an item with no epic counts. Keys are upper case.
struct EpicPlan {
    let epic: Epic
    let graph: PlanGraph
    let schedule: PlanSchedule
    let steps: PlanSteps
    let forecast: EpicForecast
    let agents: [String: AgentSession]
    let questions: [String: QuestionBoard.Entry]

    init(_ snap: ProjectSnapshot, epic: Epic, data: AppData, today: Date = Date()) {
        var agents: [String: AgentSession] = [:], questions: [String: QuestionBoard.Entry] = [:]
        var signals = PlanSignals()
        for i in snap.items {
            let k = i.key.uppercased()
            if let q = data.questions.open(key: i.key).first {
                questions[k] = q
                signals.input[k] = q.question.items.first?.text ?? ""
            }
            guard let a = data.agentIndex.agent(k) else { continue }
            agents[k] = a
            if a.needsInput {
                signals.input[k] = signals.input[k] ?? AgentSession.question(in: a.message) ?? ""
            } else if a.phase == .starting || a.phase == .working {
                signals.working[k] = a.agent.rawValue
            }
        }
        self.epic = epic
        self.agents = agents
        self.questions = questions
        graph = PlanGraph.build(snap, epics: snap.epics ?? [], relations: data.projectStore.relations.byKey, signals: signals, today: today,
                                outside: { data.projectStore.doneState(key: $0) }, scope: .project)
        schedule = PlanSchedule.build(graph)
        steps = PlanSteps.build(epic: epic.id, graph: graph, schedule: schedule)
        forecast = schedule.forecast(epic, in: graph, today: today)
    }

    /// The first ready step. A ready step has no open blocker.
    var next: PlanSteps.Step? { steps.open.first { $0.state == .ready } }

    /// "▲ 2 days late · due Nov 16". Nil when the forecast is not late.
    var lateText: String? {
        guard let late = forecast.lateBy, late > 0 else { return nil }
        return "▲ \(late) day\(late == 1 ? "" : "s") late" + (epic.targetDate.map { " · due " + EpicBoard.day($0) } ?? "")
    }

    /// Changes when the steps change.
    var signature: [String] {
        steps.done + steps.open.map { "\($0.number) \($0.key) \($0.state.rawValue) \($0.waitsOnStep ?? 0) \($0.waitsOnKey ?? "")" }
    }
}

private extension EpicRollup {
    var due: String { EpicBoard.due(self) }
}

/// A member of an epic: an item that the app loaded, or an index stub of an old item.
enum EpicMember: Hashable {
    case item(Item)
    case stub(id: String, key: String, stateId: String?)

    var key: String {
        switch self {
        case .item(let i): return i.key
        case .stub(_, let key, _): return key
        }
    }

    var stateId: String? {
        switch self {
        case .item(let i): return i.statusOptionId
        case .stub(_, _, let s): return s
        }
    }

    var loaded: Item? {
        if case .item(let i) = self { return i }
        return nil
    }
}
