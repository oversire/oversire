import Cocoa
import OverSireCore
import OverSireAssistant

// ─── Queue segment of the Plan tab (OVERSIRE-1094) ───────────────────────────
// The page of the queue of one project: a status strip, RUNNING and UP NEXT · MAP ORDER on the left, NEEDS YOU,
// MERGED TODAY and LOG on the right. The top line stays while the page shows the segment: the settings popover
// opens from its button. The body builds again on each change of the queue, the agents, the runs and the events.
// With OverSire Cloud, the line of an open plan change of the Planner sits under the strip, the rows show the code
// areas with their clashes, and the work orders that the hub holds close the left card (OVERSIRE-1095).

/// Runs a catalog action and gives its result on the main thread. The app gives `AppActionCatalog`; a test gives a fake.
protocol QueueActionRunning: AnyObject {
    func run(_ id: String, _ values: [String: JSONValue], done: @escaping (ActionResult) -> Void)
}

extension AppActionCatalog: QueueActionRunning {}

extension QueueWhy {
    /// The tag of an Up next row: a shape and words, so the color is not the only signal.
    var tag: (text: String, color: NSColor) {
        switch self {
        case .pinned: return ("⤒ pinned", Palette.acc)
        case .critical: return ("◆ critical", PlanColor.critical)
        case .slack: return (text, Palette.mut)
        case .notPlanned: return ("◇ not planned", Palette.dim)
        }
    }
}

final class PlanQueuePane: NSStackView {
    /// The open review sheet of a plan change, for `--uishots`.
    static weak var openSheet: NSWindow?
    static var windowNumber: Int? { openSheet?.windowNumber }

    private let model: PlanModel
    private let controls: PlanControls
    private weak var host: PlanHost?
    private let body = NSStackView(v: [], spacing: 14)
    private var watch: ChangeBus.Observation?
    private var popover: QueueSettingsPopover?
    private var sheet: NSWindow?
    /// A plan change was accepted in this pane.
    private var updated = false
    /// The work orders that the hub holds for the items of the project, the oldest first (cloud).
    private var held: [WorkOrder] = []
    /// The code areas of each shown item and its clash: the other item and the shared area (cloud).
    private var areas: [String: [String]] = [:]
    private var clashes: [String: (other: String, area: String)] = [:]
    private var areaKind: (String) -> AreaKind = { _ in .feature }
    /// The model of the last build.
    private(set) var queue: PlanQueueModel

    /// A change of these domains builds the body again.
    static let watches: DataDomains = [.projects, .agents, .queue, .relations, .questions, .config, .runbooks, .events, .planner]
    private static let sideWidth: CGFloat = 340

    init(_ model: PlanModel, controls: PlanControls, host: PlanHost) {
        self.model = model
        self.controls = controls
        self.host = host
        queue = Self.build(model, host: host)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 14
        translatesAutoresizingMaskIntoConstraints = false
        addFull(topLine())
        addFull(body)
        render()
        let storeKey = model.snap.summary.ref.storeKey
        watch = host.data.bus.observe { [weak self] c in
            guard let self, c.touches(Self.watches, repos: nil, projects: [storeKey], items: nil) else { return }
            self.render()
        }
        host.data.queueLog.load(model.ident)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { popover?.close() }
    }

    private var storeKey: String { model.snap.summary.ref.storeKey }

    /// The Planner and the held work orders need a cloud account.
    private var hasCloud: Bool { host.map { UIShots.cloud ?? $0.data.relay.canRun } ?? false }

    /// The open plan change of the Planner for this project (cloud).
    private var openPlan: Suggestion? { hasCloud ? host?.data.suggestions.openPlan(lane: storeKey) : nil }

    /// The model of the segment from the data of the app. `pins`: the pins in place of those of the lane, for a preview.
    static func build(_ model: PlanModel, host: PlanHost?, pins: [String]? = nil) -> PlanQueueModel {
        guard let data = host?.data else {
            return PlanQueueModel.build(plan: model, lane: nil, running: [], runs: [:], human: [], slots: 1, questions: [:], rows: [], runbookName: { _ in nil }, now: Date())
        }
        let storeKey = model.snap.summary.ref.storeKey
        let lane = data.queue.lane(storeKey)
        let running = data.queue.running(lane ?? QueueLane(project: storeKey, identifier: model.ident))
        var sessions: [String: PlanQueueModel.Session] = [:]
        for k in running {
            let a = data.agentIndex.agent(k)
            let card = data.agentIndex.cards.first { $0.id == a?.card }?.path
            sessions[k] = PlanQueueModel.Session(group: data.bindings.binding(k)?.group ?? card.map { ($0 as NSString).lastPathComponent },
                                                 since: a.map { $0.startedAt ?? $0.since })
        }
        let pick = lane.flatMap { $0.entries.isEmpty ? nil : $0.pick(state: data.queue.state(storeKey), world: data.queue.world(workstreams: data.workstreams)) }
        return PlanQueueModel.build(plan: model, lane: lane, running: running,
                                    runs: Dictionary(RUNBOOKS.open.map { ($0.item.key.uppercased(), $0) }, uniquingKeysWith: { a, _ in a }),
                                    human: Self.started(model.graph), slots: AGENTS.slots(storeKey), questions: model.signals.input, rows: data.queueLog.rows(model.ident) ?? [],
                                    runbookName: { PROJECTS_CFG.runtime.runbook($0)?.name }, now: Date(), pick: pick, sessions: sessions, pins: pins,
                                    status: data.pilot.status(model.snap.summary))
    }

    /// The items of the plan with a started state. The model keeps those that have no agent.
    private static func started(_ graph: PlanGraph) -> Set<String> { Set(graph.order.filter { graph.nodes[$0]?.started == true }) }

    /// The count of Up next, for the label of the Queue segment and for the row of a project on Work › Queues.
    static func upNextCount(_ model: PlanModel, data: AppData) -> Int {
        let storeKey = model.snap.summary.ref.storeKey
        let lane = data.queue.lane(storeKey)
        let running = data.queue.running(lane ?? QueueLane(project: storeKey, identifier: model.ident))
        return PlanQueueModel.upNext(plan: model, lane: lane, running: running, human: started(model.graph)).count
    }

    static func upNextCount(_ model: PlanModel, host: PlanHost?) -> Int {
        guard let data = host?.data else { return 0 }
        return upNextCount(model, data: data)
    }

    // MARK: Layout

    private func topLine() -> NSView {
        let note = NSTextField.text("Order comes from the map: ◆ critical first, then least slack, then most unblocked work.", size: 12, color: Palette.dim)
        let settings = ActionButton("Queue settings", symbol: "chevron.down")
        settings.imagePosition = .imageTrailing
        settings.toolTip = "Slots, the start rule and what happens after a plan passes its review"
        settings.onClick = { [weak self, weak settings] in
            guard let self, let settings, let data = self.host?.data else { return }
            self.popover?.close()
            let p = QueueSettingsPopover(project: self.model.snap.summary, data: data, go: { [weak self] r in self?.host?.go(r) })
            self.popover = p
            p.show(at: settings)
        }
        return NSStackView(h: [note, Spacer(), settings], spacing: 12)
    }

    /// Builds the strip, the Planner line and the two cards again from the data of now.
    private func render() {
        let draft = openPlan?.plan
        // "With suggestions" shows the queue as after Apply: the order lines of the plan change become the pins of the lane.
        let entries = host?.data.queue.lane(storeKey)?.entries.map(\.key) ?? []
        let preview = controls.queuePreview ? draft?.order(entries) : nil
        queue = Self.build(model, host: host, pins: preview.flatMap { $0.isEmpty ? nil : $0 })
        setCloud(draft: controls.queuePreview ? draft : nil)
        body.clear()
        body.addFull(strip())
        if let line = plannerLine() { body.addFull(line) }
        else if updated { body.addFull(Banner(.ok, title: "✓ Plan updated.")) }
        let left = NSStackView(v: [], spacing: 0)
        left.setHuggingPriority(.init(1), for: .horizontal)
        let right = NSStackView(v: [], spacing: 0)
        right.widthAnchor.constraint(equalToConstant: Self.sideWidth).isActive = true
        let columns = NSStackView(h: [left, right], spacing: 16, align: .top)
        columns.distribution = .fill
        body.addFull(columns)
        let lc = Card(title: nil, padding: 0, spacing: 0), rc = Card(title: nil, padding: 0, spacing: 0)
        left.addFull(lc)
        right.addFull(rc)
        leftCard(lc)
        rightCard(rc)
    }

    // MARK: Planner (cloud)

    /// The code areas of the shown items with their clashes, and the work orders that the hub holds for the project.
    /// A draft changes the areas and gives the kind of its new areas.
    private func setCloud(draft: PlanDraft?) {
        areas = [:]
        clashes = [:]
        held = []
        guard let data = host?.data, hasCloud else { return }
        let key = storeKey, book = data.queue.areaBook()
        areaKind = { draft?.kinds?[$0] ?? data.planner.kind($0, project: key) }
        for k in queue.running.map(\.key) + queue.next.map(\.key) {
            areas[k] = draft.map { $0.areas(of: k, base: book?.areas(key: k) ?? []) } ?? book?.areas(key: k) ?? []
        }
        // Cards that run at the same time and share an area.
        let cards = queue.running.map { PlanBoard.Card(key: $0.key, areas: areas[$0.key] ?? [], running: true) }
            + queue.next.map { PlanBoard.Card(key: $0.key, areas: areas[$0.key] ?? []) }
        clashes = PlanBoard(cards: cards, slots: queue.slots).clashes(kind: areaKind)
        let prefix = model.ident.uppercased() + "-"
        held = CloudAIRecords.load(STORE_WRITES).orders.filter { $0.state == .held && $0.itemKey?.uppercased().hasPrefix(prefix) == true }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// The area chips of an item, and the chip of its clash with another item that runs at the same time.
    private func areaChips(_ key: String) -> [NSView] {
        var views: [NSView] = (areas[key] ?? []).map { AreaChip($0, kind: areaKind($0)) }
        if let c = clashes[key] { views.append(Chiplet("▲ Same area as \(c.other) (\(c.area))", color: Palette.bad)) }
        return views
    }

    // A slim line for an open plan change of the Planner. "With suggestions" shows the queue as after Apply.
    private func plannerLine() -> NSView? {
        guard let data = host?.data, let s = openPlan, let draft = s.plan else { return nil }
        let n = draft.lines.count
        var text = "\(n) suggestion\(n == 1 ? "" : "s")"
        if let o = draft.overlaps { text += ". They \(o.phrase)." }
        let t = NSTextField.text(text, size: 12.5, color: Palette.mut)
        t.lineBreakMode = .byTruncatingTail
        t.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let chip = Chiplet("Planner order", symbol: "arrow.triangle.branch", color: Palette.intake)
        let preview = ToggleChip("With suggestions", on: controls.queuePreview) { [weak self] in
            guard let self else { return }
            self.controls.queuePreview.toggle()
            self.render()
        }
        preview.toolTip = "Show the queue as after Apply. The order lines become the pins."
        let content = NSStackView(h: [chip, t, Spacer(), preview, ActionButton("Apply", style: .primary) { [weak self] in self?.apply(s, draft) },
                                     ActionButton("Review") { [weak self] in self?.review(s, draft) },
                                     ActionButton("Dismiss") { [weak self] in self?.dismiss(s) }, PlannerCard.cloudMark()], spacing: 8)
        content.setAccessibilityElement(true)
        content.setAccessibilityRole(.group)
        content.setAccessibilityLabel("Planner order: \(text)")
        let box = Box(fill: Palette.intake.withAlphaComponent(0.06), border: Palette.intake.withAlphaComponent(0.4), radius: 8)
        let pad = Padded(content, vertical: 7, side: 10)
        box.addSubview(pad)
        NSLayoutConstraint.activate([
            pad.leadingAnchor.constraint(equalTo: box.leadingAnchor), pad.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            pad.topAnchor.constraint(equalTo: box.topAnchor), pad.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    /// Apply accepts the plan change. The order lines become the pins of the lane first, so the queue follows the accepted order.
    private func apply(_ s: Suggestion, _ draft: PlanDraft) {
        guard let data = host?.data else { return }
        pin(draft, data: data)
        data.suggestions.accept(s.id, drop: [], by: Self.device)
        updated = true
        controls.queuePreview = false
        render()
    }

    private func dismiss(_ s: Suggestion) {
        host?.data.suggestions.dismiss(s.id, by: Self.device)
        updated = false
        controls.queuePreview = false
        render()
    }

    private static var device: String? { RELAY.deviceID.isEmpty ? nil : RELAY.deviceID }

    /// The order lines of a plan change that the user accepts become the pins of the lane (decision Q12 of OVERSIRE-1090).
    private func pin(_ draft: PlanDraft, data: AppData) {
        let keys = draft.order(data.queue.lane(storeKey)?.entries.map(\.key) ?? [])
        if !keys.isEmpty { data.queue.reorder(storeKey, keys: keys) }
    }

    /// The review of the plan change, in a sheet on the window. Accept and Dismiss write the decision through the store.
    private func review(_ s: Suggestion, _ draft: PlanDraft) {
        guard let data = host?.data, let win = window, sheet == nil else { return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 200), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        let close = { [weak self, weak win, weak w] in
            guard let self, let w else { return }
            win?.endSheet(w)
            self.sheet = nil
        }
        let cancel = ActionButton("Close", key: "\u{1b}") { close() }
        let card = Card(title: "Review the plan change", trailing: [cancel], padding: 18, border: .clear)
        card.add(NSTextField.text("Clear a line to keep it out. Nothing changes before you accept.", size: 12, color: Palette.dim, lines: 2))
        card.add(planReview(s, draft, data: data) { [weak self] decided in
            close()
            if decided { self?.updated = true }
            self?.controls.queuePreview = false
            self?.render()
        })
        w.contentView = card
        card.widthAnchor.constraint(equalToConstant: 540).isActive = true
        sheet = w
        win.beginSheet(w)
        Self.openSheet = w
    }

    /// The review of a plan change, as the item page shows it. `decided`: the user accepted the checked lines.
    private func planReview(_ s: Suggestion, _ draft: PlanDraft, data: AppData, decided: @escaping (Bool) -> Void) -> PlanReviewView {
        let book = data.suggestions, device = Self.device, project = s.lane ?? ""
        let planner = data.planner
        return PlanReviewView(s, draft: draft, store: data.projectStore, kind: { planner.kind($0, project: project) },
                              accept: { [weak self] drop in
                                  self?.pin(draft.dropping(drop), data: data)
                                  book.accept(s.id, drop: drop, by: device)
                                  decided(true)
                              },
                              dismiss: { book.dismiss(s.id, by: device); decided(false) })
    }

    /// "● 1 of 3 slots busy · ◉ 2 merged today · ▲ 1 needs you · Forecast ends ◆ Dec 28".
    /// A pause or the off state replaces the counts with what it means for the new starts (OVERSIRE-1101).
    private func strip() -> NSView {
        let q = queue, ap = q.autopilot
        /// `gives`: the part wraps when the strip is tight. The other parts keep their text.
        func part(_ views: [NSView], _ label: String, gives: Bool = false) -> NSView {
            let v = NSStackView(h: views, spacing: 6)
            v.setAccessibilityElement(true)
            v.setAccessibilityRole(.staticText)
            v.setAccessibilityLabel(label)
            // A stack view sizes its content by the priorities of its text fields, not by its own.
            if !gives { for case let t as NSTextField in views { t.setContentCompressionResistancePriority(.required, for: .horizontal) } }
            return v
        }
        let slots = NSStackView(h: [part([Self.mark("●", Palette.run), NSTextField.text("\(q.busy) of \(q.slots) slot\(q.slots == 1 ? "" : "s") busy", size: 12.5)],
                                         "\(q.busy) of \(q.slots) slots busy"),
                                       SlotMeter(busy: q.busy, slots: q.slots)], spacing: 8)
        let merged = part([Self.mark("◉", Palette.ok), NSTextField.text("\(q.merged.count) merged today", size: 12.5)], "\(q.merged.count) merged today")
        let needs = part([Self.mark("▲", Palette.warn), NSTextField.text("\(q.needs.count) need\(q.needs.count == 1 ? "s" : "") you", size: 12.5)],
                         "\(q.needs.count) need you")
        var forecast: [NSView] = []
        if q.end > 0 {
            let date = model.date(q.end - 1)
            forecast = [part([NSTextField.text("Forecast ends", size: 12.5), Self.mark("◆", PlanColor.critical), NSTextField.text(date, size: 12.5)],
                             "Forecast ends \(date)")]
        }
        var parts: [NSView] = []
        if let ap {
            let tone = ap.on ? Palette.ok : ap.paused ? Palette.warn : Palette.fg
            let lead = ap.lead(now: Date(), calendar: .current)
            parts.append(part([Self.mark(String(lead.prefix(1)), tone), NSTextField.text(String(lead.dropFirst(2)), size: 12.5, weight: .semibold, color: tone)], lead))
            let body = ap.body(running: q.busy)
            if !body.isEmpty { parts.append(part([NSTextField.text(body, size: 12.5, color: Palette.mut, lines: 2)], body, gives: true)) }
        }
        if ap?.paused == true {
            parts += [Spacer(), merged, needs]
            if ap?.state == .allPaused { parts.append(resumeAll()) }
        } else if ap?.state == .off {
            parts += [Spacer(), merged]
        } else {
            parts += [slots, merged, needs, Spacer()] + forecast
        }
        let box = Box(fill: ap?.paused == true ? Palette.warn.withAlphaComponent(0.1) : ap?.on == true ? Palette.ok.withAlphaComponent(0.1) : Palette.panel,
                      border: ap?.paused == true ? Palette.warn.withAlphaComponent(0.5) : ap?.on == true ? Palette.ok.withAlphaComponent(0.5) : Palette.line, radius: 10)
        let row = NSStackView(h: parts, spacing: 18)
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -9),
        ])
        return box
    }

    /// Ends the global pause from the strip of the project.
    private func resumeAll() -> NSView {
        let b = ActionButton("Resume all")
        b.onClick = { [weak self, weak b] in self?.host?.data.actions.click("autopilot.resumeAll", in: b?.window, asked: true) }
        b.setAccessibilityLabel("Resume autopilot in all projects")
        return b
    }

    private func leftCard(_ c: Card) {
        let q = queue
        c.add(caption("Running", q.running.count))
        for r in q.running { c.add(runningRow(r)) }
        let free = max(0, q.slots - q.busy)
        if free > 0 { c.add(freeSlots(free)) }
        c.add(Self.line())
        let add = ActionButton("Add", symbol: "plus", style: .link)
        add.onClick = { [weak self, weak add] in if let add { self?.addMenu(add) } }
        add.setAccessibilityLabel("Add an item to the queue")
        c.add(caption("Up next · map order", q.next.count, trailing: [add]))
        for n in q.next { c.add(nextRow(n)) }
        if q.next.isEmpty { c.add(note("Nothing is ready. The items that wait on a blocker join when the blocker merges.")) }
        c.add(note("\(q.ready) ready · \(q.waiting) wait\(q.waiting == 1 ? "s" : "") on a blocker. They join when their last blocker merges."))
        // The hub holds these work orders (cloud).
        if !held.isEmpty {
            c.add(Self.line())
            c.add(caption("Held by the cloud", held.count, trailing: [PlannerCard.cloudMark()]))
            for o in held {
                guard let key = o.itemKey else { continue }
                let title = model.title(key)
                c.add(HeldRow(key: key, title: title == key ? nil : title, note: o.hold.flatMap(QueueBoard.note) ?? "Held") { [weak self] in
                    self?.host?.go(.item(key, .overview))
                })
            }
        }
    }

    private func rightCard(_ c: Card) {
        let q = queue
        let stops = q.autopilot?.stops ?? []
        c.add(caption("Needs you", q.needs.count + stops.count))
        for n in q.needs { c.add(needsRow(n)) }
        for s in stops { c.add(stopRow(s)) }
        for l in q.autopilot?.limited ?? [] { c.add(limitedLine(l)) }
        if q.needs.isEmpty, stops.isEmpty { c.add(note("No question waits for you.")) }
        c.add(Self.line())
        c.add(caption("Merged today", q.merged.count))
        for m in q.merged { c.add(mergedRow(m)) }
        if q.merged.isEmpty { c.add(note("Nothing merged today.")) }
        c.add(Self.line())
        c.add(caption("Log", q.log.count))
        for l in q.log { c.add(logLine(l)) }
        if q.log.isEmpty { c.add(note("No queue event today.")) }
    }

    // MARK: Rows

    /// A slot holder: ●, key, epic tag, title, the step bar of the run, the group and the time.
    /// An item that you started shows "you · not in a slot" in place of the step. With a cloud account, the areas and their clash follow.
    private func runningRow(_ r: PlanQueueModel.Running) -> NSView {
        let key = NSTextField.text(r.key, size: 12, color: Palette.dim, mono: true)
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        let title = Self.growing(r.title)
        let run = RUNBOOKS.run(for: r.key)
        let bar: NSView? = run.flatMap { $0.state.isOpen ? RunStepBar($0) : nil }
        let state = r.inSlot ? model.state(r.key) : ("you · not in a slot", Palette.mut)
        // The lead mark is the ● of the state text.
        var stateText = state.0
        if stateText.hasPrefix("● ") { stateText.removeFirst(2) }
        let status: NSView = bar ?? NSTextField.text(stateText, size: 12, color: state.1)
        var views: [NSView] = [Self.mark("●", r.byAutopilot ? Palette.ok : r.inSlot ? Palette.run : Palette.mut), key, epicTag(r.epic), title, status] + areaChips(r.key)
        // A running item whose claim could not grow.
        if let claim = claimText(r.key) { views.append(Chiplet(claim, color: Palette.warn)) }
        if let g = r.group {
            let group = NSTextField.text((g as NSString).lastPathComponent, size: 11.5, color: Palette.dim, mono: true)
            group.toolTip = g
            views.append(group)
        }
        if let since = r.since { views.append(RelativeTimeLabel.since(since)) }
        let clash = clashes[r.key].map { "same area as \($0.other)" }
        let parts = ["\(r.key) \(r.title)", r.step?.text, r.inSlot ? "in a slot" : "you, not in a slot", r.group.map { "group \($0)" }, clash,
                     areaLabel(r.key)].compactMap { $0 }
        let row = Row(views, height: 40, inset: 14, label: parts.joined(separator: ", ")) { [weak self] in self?.host?.go(.item(r.key, .session)) }
        if let s = r.step { row.toolTip = "\(s.text) · \(stateText)" }
        return row
    }

    // A running item whose claim could not grow.
    private func claimText(_ key: String) -> String? {
        guard let b = host?.data.planner.claim(key: key)?.blocked?.first, let by = b.by else { return nil }
        return "⊘ Area used by \(by.key) (\(b.area))"
    }

    /// "areas a, b" for the label of a row, or nil with no area.
    private func areaLabel(_ key: String) -> String? {
        let a = areas[key] ?? []
        return a.isEmpty ? nil : "areas " + a.joined(separator: ", ")
    }

    /// One empty slot box for each free slot, at the left of the line.
    private func freeSlots(_ n: Int) -> NSView {
        let row = NSStackView(h: (0..<n).map { _ in FreeSlot() } + [Spacer()], spacing: 8)
        for v in row.arrangedSubviews where !(v is Spacer) { v.widthAnchor.constraint(equalToConstant: 110).isActive = true }
        row.edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 10, right: 14)
        return row
    }

    /// An Up next row. The first line: number, key, epic tag and title. The second line: the why tag, the run tag, then
    /// "queued", the mark of row 1 and the code areas with a clash (cloud). The pin, or Start when autopilot is off, shows
    /// over the trailing edge on hover or focus.
    private func nextRow(_ n: PlanQueueModel.Next) -> NSView {
        let num = NSTextField.text("\(n.number)", size: 12, weight: .semibold, color: Palette.dim, mono: true)
        num.alignment = .right
        num.widthAnchor.constraint(equalToConstant: 20).isActive = true
        let key = NSTextField.text(n.key, size: 12, color: Palette.dim, mono: true)
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        var tags: [NSView] = [Chiplet(n.why.tag.text, color: n.why.tag.color), Chiplet(n.run, color: Palette.mut)]
        if n.queued { tags.append(Chiplet("queued", symbol: "list.bullet", color: Palette.acc)) }
        if n.isNext, queue.autopilot == nil { tags.append(Chiplet("Starts next", symbol: "checkmark", color: Palette.ok)) }
        // The mark of row 1 while autopilot is on or paused (OVERSIRE-1101).
        if let mark = n.mark {
            tags.append(mark == .next ? NSTextField.text("next", size: 11.5, weight: .semibold) : NSTextField.text("after the pause", size: 11.5, color: Palette.mut))
        }
        tags += areaChips(n.key)
        let head = NSStackView(h: [num, key, epicTag(n.epic), Self.growing(n.title)], spacing: 10)
        let line = NSStackView(h: tags, spacing: 6)
        line.edgeInsets = NSEdgeInsets(top: 0, left: 30, bottom: 0, right: 0)
        let content = NSStackView(v: [], spacing: 6)
        content.setHuggingPriority(.init(1), for: .horizontal)
        content.addFull(head)
        content.addFull(line)
        let clash = clashes[n.key].map { "same area as \($0.other)" }
        let parts = ["Number \(n.number): \(n.key), \(n.title), \(n.why.tag.text), \(n.run)", n.queued ? "queued" : nil, n.isNext ? "starts next" : nil,
                     n.mark == .next ? "next" : nil, n.mark == .afterPause ? "after the pause" : nil, clash, areaLabel(n.key)]
        let row = Row([content], height: 0, inset: 14, label: parts.compactMap { $0 }.joined(separator: ", ")) { [weak self] in self?.host?.go(.item(n.key, .overview)) }
        row.stack.distribution = .fill
        // Off: Start in place of the pin. On or paused: the pin, and row 1 shows that it is next.
        row.hoverViews = queue.autopilot?.pins == false ? [startButton(n)] : [pinButton(n)]
        if n.mark == .next { row.restFill = Palette.acc.withAlphaComponent(0.1) }
        return row
    }

    /// ⤒ pins the item to the top, or removes the pin. A toggle: its value says pressed or not.
    /// A preview shows the pins that Apply makes, so the button waits for Apply or Dismiss.
    private func pinButton(_ n: PlanQueueModel.Next) -> ActionButton {
        let b = ActionButton("⤒", style: n.pinned ? .plain : .ghost).follows("queue.pin")
        b.setAccessibilityRole(.checkBox)
        b.setAccessibilityValue(n.pinned ? 1 : 0)
        b.setAccessibilityValueDescription(n.pinned ? "pressed" : "not pressed")
        b.setAccessibilityLabel(n.pinned ? "Unpin \(n.key)" : "Pin \(n.key) to the top")
        b.toolTip = n.pinned ? "Remove the pin. \(n.key) follows the map order again." : "Pin \(n.key) to the top of the queue."
        if controls.queuePreview, openPlan != nil {
            b.isEnabled = false
            b.toolTip = "The plan change sets these pins. Apply or dismiss it to change them."
        }
        b.onClick = { [weak self, weak b] in
            guard let self else { return }
            self.host?.data.actions.click("queue.pin", ["key": .string(n.key), "off": .bool(n.pinned)], in: b?.window)
        }
        return b
    }

    private func startButton(_ n: PlanQueueModel.Next) -> ActionButton {
        let b = ActionButton("Start").follows("queue.start")
        b.onClick = { [weak self, weak b] in self?.start(n, from: b) }
        return b
    }

    /// Start on an Up next row. An item with no spec asks "Plan first, or ship as is?". A project with no Orca workspace
    /// asks for one. Then the confirm "Start KEY now?", `queue.add` for an item that is no entry (with the runbook of the
    /// project), and `queue.start`.
    private func start(_ n: PlanQueueModel.Next, from button: ActionButton?) {
        guard let host, let snap = host.data.projectStore.snapshot(model.snap.summary.ref.storeKey),
              let item = snap.items.first(where: { $0.key.uppercased() == n.key }) else { return }
        let window = button?.window, data = host.data, menu = SessionStartMenu(data)
        func args(_ root: String?) -> [String: JSONValue] {
            var a: [String: JSONValue] = ["key": .string(n.key)]
            if let root { a["root"] = .string(root) }
            return a
        }
        menu.shipGate(item, snap: snap, in: window) { [weak self, weak button] in
            guard let self else { return }
            menu.pickRoot(snap, at: button.map { $0 as NSView } ?? self, key: n.key) { root in
                guard let data = self.host?.data else { return }
                let help = data.actions.spec("queue.start")?.help ?? ""
                AlertConfirm.ask("Start \(n.key) now?", info: help, button: "Start now", in: window) {
                    let go = { data.actions.click("queue.start", args(root), in: window, asked: true) }
                    guard !n.queued else { go(); return }
                    var add: [String: JSONValue] = ["key": .string(n.key)]
                    if let book = PROJECTS_CFG.runbook(for: self.model.ident) { add["runbook"] = .string(book.id) }
                    data.actions.click("queue.add", add, in: window, done: { r in
                        guard case .ok = r else { return }
                        go()
                    })
                }
            }
        }
    }

    /// The menu of the open items of the project that have no agent and are not in the queue (QueueAddMenu): each starts
    /// with a runbook or one session. A blocked item joins Up next when its last blocker merges.
    private func addMenu(_ anchor: NSView) {
        guard let data = host?.data, let snap = data.projectStore.snapshot(model.snap.summary.ref.storeKey) else { return }
        let open = snap.items.filter { i in
            let cat = snap.option(i.statusOptionId)?.category
            return (cat == .todo || cat == nil) && data.agentIndex.agent(i.key) == nil && !data.queue.contains(i.key)
        }
        let m = NSMenu()
        let add = QueueAddMenu(data: data)
        var keep: [NSMenuItem] = []
        for i in open.prefix(30) {
            let choices = add.choices(i.key)
            keep += choices
            let mi = NSMenuItem(title: "\(i.key)  \(i.title.prefix(70))", action: nil, keyEquivalent: "")
            mi.submenu = NSMenu()
            choices.forEach { mi.submenu?.addItem($0) }
            m.addItem(mi)
        }
        if m.items.isEmpty { m.addItem(withTitle: "No open item without a session", action: nil, keyEquivalent: "").isEnabled = false }
        _ = withExtendedLifetime(keep) { m.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 3), in: anchor) }
    }

    /// A question that waits for you. "Answer" opens the session page. "Open tab" shows the session in its runtime.
    /// Its slot is free while it waits. "Skip item" comes when autopilot follows the item.
    private func needsRow(_ n: PlanQueueModel.Needs) -> NSView {
        var head: [NSView] = [Self.mark("▲", Palette.warn), NSTextField.text(n.key, size: 12, color: Palette.dim, mono: true)]
        if !n.step.isEmpty { head.append(NSTextField.text(n.step, size: 12, color: Palette.dim)) }
        let answer = ActionButton("Answer", style: .link) { [weak self] in self?.host?.go(.item(n.key, .session)) }
        answer.setAccessibilityLabel("Answer \(n.key) on its session page")
        let open: NSView? = host?.data.agentIndex.canReveal == true ? ActionButton("Open tab", symbol: "terminal", action: "session.reveal", ["key": .string(n.key)]) : nil
        var buttons: [NSView] = [answer]
        if let open { buttons.append(open) }
        if n.skip { buttons.append(skipButton(n.key)) }
        // Each line fills the width of the card, so the question wraps.
        let content = NSStackView(v: [], spacing: 5)
        content.setHuggingPriority(.init(1), for: .horizontal)
        content.addFull(NSStackView(h: head, spacing: 6))
        content.addFull(NSTextField.text(n.question, size: 12.5, lines: 3))
        content.addFull(NSTextField.text("The slot is free while it waits.", size: 12, color: Palette.dim))
        content.addFull(NSStackView(h: buttons, spacing: 10))
        let row = Row([content], height: 0, inset: 12, label: "\(n.key) needs you: \(n.question)") { [weak self] in self?.host?.go(.item(n.key, .session)) }
        row.stack.distribution = .fill
        row.restFill = Palette.raise; row.restBorder = Palette.line; row.radius = 8
        return row
    }

    /// An item that autopilot stopped (OVERSIRE-1101): the glyph and the word of the reason, the step, the note, then
    /// "Open item" and "Skip item". Its slot is free.
    private func stopRow(_ s: PlanQueueModel.Autopilot.Stop) -> NSView {
        let m = PlanQueueModel.Autopilot.Stop.mark(s.reason)
        var head: [NSView] = [Self.mark(m.glyph, m.color), NSTextField.text(s.key, size: 12, color: Palette.dim, mono: true),
                              NSTextField.text(m.word, size: 12, weight: .semibold, color: m.color)]
        if !s.step.isEmpty { head.append(NSTextField.text(s.step, size: 12, color: Palette.dim)) }
        let open = ActionButton("Open item", style: .link) { [weak self] in self?.host?.go(.item(s.key, .overview)) }
        open.setAccessibilityLabel("Open item \(s.key)")
        let content = NSStackView(v: [], spacing: 5)
        content.setHuggingPriority(.init(1), for: .horizontal)
        content.addFull(NSStackView(h: head, spacing: 6))
        if let note = s.note { content.addFull(NSTextField.text(note, size: 12.5, lines: 3)) }
        content.addFull(NSStackView(h: [open, skipButton(s.key)], spacing: 10))
        let row = Row([content], height: 0, inset: 12, label: "\(s.key) needs you: \(m.word)" + (s.note.map { ", \($0)" } ?? "")) { [weak self] in
            self?.host?.go(.item(s.key, .overview))
        }
        row.stack.distribution = .fill
        row.restFill = Palette.raise; row.restBorder = m.color.withAlphaComponent(0.4); row.radius = 8
        return row
    }

    /// "Skip item": autopilot no longer follows the item, until the next turn on.
    private func skipButton(_ key: String) -> ActionButton {
        let b = ActionButton("Skip item")
        b.onClick = { [weak self, weak b] in
            self?.host?.data.actions.click("autopilot.skip", ["key": .string(key)], in: b?.window, asked: true)
        }
        b.setAccessibilityLabel("Skip item \(key)")
        return b
    }

    /// An agent that holds the new starts: "■ claude-max is at its account limit until 14:00. A new start that uses it waits for the reset."
    /// The mark is ■ for a limit, ▲ for ahead, ‖ for the reserve, ? for a failed read of the pace.
    private func limitedLine(_ l: PlanQueueModel.Autopilot.Limited) -> NSView {
        let text = l.text(now: Date(), calendar: .current)
        let row = NSStackView(h: [Self.mark(l.mark.glyph, l.mark.color), NSTextField.text(text, size: 12, color: Palette.mut, lines: 3)], spacing: 6)
        row.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.staticText)
        row.setAccessibilityLabel(text)
        return row
    }

    /// An item that shipped or merged today: ◉, or ◆ when it unblocks the critical path, key, title and the time.
    /// For a merge of autopilot, the row says "plan + code" or "code".
    private func mergedRow(_ m: PlanQueueModel.Merged) -> NSView {
        let time = clockFmt.string(from: m.at)
        let clock = NSTextField.text(time, size: 11.5, color: Palette.dim, mono: true)
        clock.setContentCompressionResistancePriority(.required, for: .horizontal)
        let what: NSView? = m.what.map { NSTextField.text($0, size: 11.5, color: Palette.dim) }
        let views: [NSView?] = [Self.mark(m.critical ? "◆" : "◉", m.critical ? PlanColor.critical : Palette.ok),
                                m.key.isEmpty ? nil : NSTextField.text(m.key, size: 12, color: Palette.dim, mono: true), Self.growing(m.text), what, clock]
        let label = "\(m.key) \(m.text)" + (m.what.map { ", \($0)" } ?? "") + ", \(time)" + (m.critical ? ", unblocks the critical path" : "")
        let row = Row(views.compactMap { $0 }, height: 30, inset: 12, label: label) { [weak self] in
            guard !m.key.isEmpty else { return }
            self?.host?.go(.item(m.key, .overview))
        }
        if m.critical { row.toolTip = "An open item that waits on this one is on the critical path." }
        return row
    }

    private func logLine(_ l: PlanQueueModel.Line) -> NSView {
        let time = clockFmt.string(from: l.at)
        let clock = NSTextField.text(time, size: 11.5, color: Palette.dim, mono: true)
        clock.setContentCompressionResistancePriority(.required, for: .horizontal)
        clock.setContentHuggingPriority(.required, for: .horizontal)
        let text = NSTextField.text(l.text, size: 12, color: Palette.mut, lines: 2)
        text.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(h: [clock, text], spacing: 8, align: .firstBaseline)
        row.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.staticText)
        row.setAccessibilityLabel("\(time) \(l.text)")
        return row
    }

    // MARK: Kit

    /// A small caps title with its count, as "RUNNING 2". `trailing` goes to the right.
    private func caption(_ title: String, _ count: Int, trailing: [NSView] = []) -> NSView {
        let t = NSTextField.text("", size: 11, weight: .semibold, color: Palette.dim)
        t.attributedStringValue = NSAttributedString(string: title.uppercased(), attributes: [
            .kern: 0.5, .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Palette.dim])
        t.setAccessibilityLabel("\(title), \(count)")
        let n = NSTextField.text("\(count)", size: 11, color: Palette.dim)
        n.setAccessibilityElement(false)
        let row = NSStackView(h: [t, n, Spacer()] + trailing, spacing: 6)
        row.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 6, right: 14)
        return row
    }

    private func note(_ text: String) -> NSView {
        let row = NSStackView(v: [], spacing: 0)
        row.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 10, right: 14)
        row.addFull(NSTextField.text(text, size: 12, color: Palette.dim, lines: 3))
        return row
    }

    /// The epic tag: the code of the epic in its hue. The tooltip and the label name the epic.
    private func epicTag(_ id: EpicID?) -> NSView {
        let c = Chiplet(model.epicCode(id), color: model.epicHue(id))
        if let id {
            c.toolTip = model.name(id)
            c.setAccessibilityLabel("Epic \(model.name(id))")
        } else { c.setAccessibilityLabel("No epic") }
        return c
    }

    /// A shape mark in a tone color. The words next to it say the state.
    private static func mark(_ m: String, _ color: NSColor) -> NSView {
        let t = NSTextField.text(m, size: 12, weight: .semibold, color: color)
        t.alignment = .center
        t.widthAnchor.constraint(equalToConstant: 14).isActive = true
        t.setContentHuggingPriority(.required, for: .horizontal)
        t.setContentCompressionResistancePriority(.required, for: .horizontal)
        t.setAccessibilityElement(false)
        return t
    }

    /// A title that gives way to the tags and cuts with an ellipsis.
    private static func growing(_ title: String) -> NSTextField {
        let t = NSTextField.text(title, size: 12.5)
        t.lineBreakMode = .byTruncatingTail
        t.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        t.setContentHuggingPriority(.init(1), for: .horizontal)
        return t
    }

    private static func line() -> NSView {
        let l = Box(fill: Palette.line, border: nil, radius: 0)
        l.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return l
    }
}

/// The settings of the queue of a project, in a popover from "Queue settings": the slots, the start rule, the rule
/// for a plan that passes its review, where the sessions open (OVERSIRE-1073) and the runbooks of the project (OVERSIRE-1082).
/// Each control runs its action (`queue.setSlots`, `queue.setRules`, `project.setSessions`), then the rows build again with the
/// new values. The link of the runbooks opens the Work card of the project settings. Esc closes the popover.
final class QueueSettingsPopover: NSViewController, NSPopoverDelegate {
    static let width: CGFloat = 400

    private static weak var current: QueueSettingsPopover?
    /// The window number of the open popover, for `--uishots`.
    static var windowNumber: Int? { current?.view.window?.windowNumber }
    static func dismiss() { current?.close() }

    private let project: ProjectSummary
    private let data: AppData
    private let actions: QueueActionRunning
    /// Opens a route of the app: the Work card of the project settings.
    private let go: ((Route) -> Void)?
    private let popover = NSPopover()
    private var keyMonitor: Any?
    private let stack = NSStackView(v: [], spacing: 0)

    /// `actions`: nil gives the catalog of the app. A test gives a fake.
    init(project: ProjectSummary, data: AppData, actions: QueueActionRunning? = nil, go: ((Route) -> Void)? = nil) {
        self.project = project
        self.data = data
        self.actions = actions ?? data.actions
        self.go = go
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        view = stack
        render()
    }

    private var rules: ProjectQueueSettings { PROJECTS_CFG.local(project.identifier).queue ?? ProjectQueueSettings() }
    private var slots: Int { AGENTS.slots(project.ref.storeKey) }
    private var place: SessionPlace { PROJECTS_CFG.sessionPlace(project.identifier) }

    /// The rows of the popover, from the settings of now.
    func render() {
        stack.clear()
        let n = slots
        let labels = [1, 2, 3] + (n == 4 ? [4] : [])
        let seg = Segmented(labels.map(String.init), selected: labels.firstIndex(of: n) ?? 0, label: "Slots", saves: false) { [weak self] i in self?.setSlots(labels[i]) }
        stack.addFull(Self.row("Slots", "Sessions of \(project.identifier) at a time", seg))
        stack.addFull(Self.line())
        let conditions = QueueEntry.Condition.allCases
        let start = PopUp(conditions.map(\.label), selected: conditions.firstIndex(of: rules.startWhen) ?? 0, label: "Start the next item when") { [weak self] i in
            self?.setRules(startWhen: conditions[i])
        }
        stack.addFull(Self.row("Start the next item when", "The rule of the project wins over the start condition of each entry.", start))
        stack.addFull(Self.line())
        let plan = Segmented(["Goes on to Ship", "Stops for me"], selected: rules.afterPlan == .ship ? 0 : 1, label: "A plan that passes its review", saves: false) { [weak self] i in
            self?.setRules(afterPlan: i == 0 ? .ship : .stop)
        }
        stack.addFull(Self.row("A plan that passes its review", nil, plan))
        stack.addFull(Self.line())
        let places: [(SessionPlace, String)] = [(.tab, "Tab in main"), (.workspace, "Own workspace")]
        let sessions = Segmented(places.map(\.1), selected: places.firstIndex { $0.0 == place } ?? 0, label: "Sessions open in", saves: false) { [weak self] i in
            self?.setSessions(places[i].0)
        }
        stack.addFull(Self.row("Sessions open in", "Tab in main: one pane for each session in the tab of its epic. Own workspace: an own Orca workspace for each session.", sessions))
        stack.addFull(Self.line())
        stack.addFull(runbooksRow())
    }

    /// Shows the popover under `anchor`. Esc closes it.
    func show(at anchor: NSView) {
        Self.current?.close()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = self
        popover.delegate = self
        NSApp.withPinnedAppearance { popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY) }
        Self.current = self
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 53 else { return e }
            self.close()
            return nil
        }
    }

    func close() { popover.close() }

    func popoverDidClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if Self.current === self { Self.current = nil }
    }

    private func setSlots(_ n: Int) {
        actions.run("queue.setSlots", ["project": .string(project.identifier), "slots": .int(n)]) { [weak self] r in self?.changed(r, "The slots did not change") }
    }

    private func setRules(startWhen: QueueEntry.Condition? = nil, afterPlan: ProjectQueueSettings.AfterPlan? = nil) {
        var args: [String: JSONValue] = ["project": .string(project.identifier)]
        if let c = startWhen { args["startWhen"] = .string(c.rawValue) }
        if let a = afterPlan { args["afterPlan"] = .string(a.rawValue) }
        actions.run("queue.setRules", args) { [weak self] r in self?.changed(r, "The rule did not change") }
    }

    /// Where the sessions of the project open. `project.setSessions` saves the setting and writes the event row (OVERSIRE-1073).
    private func setSessions(_ place: SessionPlace) {
        actions.run("project.setSessions", ["project": .string(project.identifier), "openIn": .string(place.rawValue)]) { [weak self] r in
            self?.changed(r, "The session place did not change")
        }
    }

    /// The row "Runbooks": the Plan and Ship runbooks of the project as chips, and a link to their Work card.
    private func runbooksRow() -> NSView {
        let link = ActionButton("Settings › Projects", style: .link) { [weak self] in
            guard let self else { return }
            self.close()
            self.go?(.projectSettings(self.project.identifier, .sessions))
        }
        link.toolTip = "The runbooks that plan and ship an item of \(project.identifier). Change them on the Work card of the project settings"
        let head = NSStackView(h: [NSTextField.text("Runbooks", size: 12.5, weight: .medium), Spacer(), link], spacing: 10)
        let col = NSStackView(v: [], spacing: 7)
        col.edgeInsets = NSEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        col.addFull(head)
        col.addFull(Wrap(RunbookRole.allCases.map { runbookChip($0) }))
        return col
    }

    /// A runbook of the project as a chip: "Plan · 3 steps". The label and the tooltip name the role, so a custom name stays clear.
    private func runbookChip(_ role: RunbookRole) -> Chiplet {
        let with = role == .plan ? "Plan with" : "Ship with"
        guard let b = PROJECTS_CFG.runbook(for: project.identifier, use: role) else {
            return Chiplet("No \(role.rawValue.capitalized) runbook", color: Palette.dim)
        }
        let title = ProjectSettingsPage.runbookTitle(b)
        let chip = Chiplet(title, color: Palette.mut)
        chip.toolTip = "\(with) \(title)."
        chip.setAccessibilityLabel("\(with): \(title)")
        return chip
    }

    /// A change tells the pages and builds the rows again. A failure tells the user.
    private func changed(_ r: ActionResult, _ failure: String) {
        switch r {
        case .ok:
            data.bus.post(DataChange.config())
            render()
        case .failed(let m), .notAllowed(let m): AlertConfirm.tell(failure, info: m, in: view.window)
        }
    }

    /// A title line with its control at the right end, and a note under it.
    private static func row(_ title: String, _ note: String?, _ control: NSView) -> NSView {
        let col = NSStackView(v: [NSStackView(h: [NSTextField.text(title, size: 12.5, weight: .medium), Spacer(), control], spacing: 10)], spacing: 5)
        col.edgeInsets = NSEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        if let note { col.addFull(NSTextField.text(note, size: 11.5, color: Palette.dim, lines: 2)) }
        return col
    }

    private static func line() -> NSView {
        let l = Box(fill: Palette.line, border: nil, radius: 0)
        l.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return l
    }
}
