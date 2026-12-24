import Cocoa
import OverSireCore

// Intake: the items that wait for triage, with a tab for each project. The AI suggestion shows under its row.
final class IntakeListPage: Page {
    override var fillsHeight: Bool { true }
    private var busy: Set<String> = []
    private var note: String?
    private let more = MoreRows()
    override var buildsLater: Bool { true }

    /// The count for each project, the largest first.
    static func counts(_ list: [FeedEntry]) -> [(project: String, count: Int)] {
        Dictionary(grouping: list) { $0.projectKey ?? FeedFilter.noProject }
            .map { (project: $0.key, count: $0.value.count) }
            .sorted { ($1.count, $0.project) < ($0.count, $1.project) }
    }

    static func addedToday(_ list: [FeedEntry], now: Date = Date(), calendar: Calendar = .current) -> Int {
        list.filter { calendar.isDate($0.at, inSameDayAs: now) }.count
    }

    override var watches: DataDomains { [.projects, .intake, .questions, .config] }
    override var parts: [PagePart] { [data.projectStore.plane] }

    override func sections() -> [PageSection]? {
        pageBusy = data.loadingFirst
        for (pk, snap) in data.projectStore.snapshots where !(snap.intake ?? []).isEmpty {
            data.projectStore.loadIntakeKeys(projectKey: pk) { [weak self] in self?.reload() }
        }
        let all = ActivityFeed.intake(data)
        let counts = IntakeListPage.counts(all)
        let tabs: [String?] = [nil] + counts.map(\.project)
        var project: String?
        if case .intake(let p) = route { project = p }
        let selected = tabs.firstIndex(of: project) ?? 0
        let shown = all.filter { selected == 0 || $0.projectKey == tabs[selected] }

        commands.intercept = { [weak self] c in
            guard let self else { return false }
            switch c {
            case .triage(let id):
                if let (pk, item) = all.first(where: { $0.id == id })?.intake { self.data.enhanceAgent.start(projectKey: pk, target: .intake(item)) }
            case .refineIntake(let id):
                if let e = all.first(where: { $0.id == id }) { self.refine(e) }
            default: return false
            }
            return true
        }
        let agent = data.enhanceAgent
        let groom = data.groomAgent
        let groomKey = selected == 0 ? nil : tabs[selected].flatMap { data.projectStore.snapshot($0)?.summary.ref.storeKey }
        // The All tab shows each Groom run. A project tab shows its own.
        let grooms = data.projectStore.snapshots.keys.sorted().filter { pk in groom.state(pk) != nil && (groomKey == nil || groomKey == pk) }
        let open = shown.compactMap(\.intake).filter { agent.state(.intake($0.item)) == nil }
        let canEnhance = agent.available && !open.isEmpty
        let today = IntakeListPage.addedToday(all)
        let caption = "\(all.count) items wait for triage" + (today > 0 ? " · +\(today) today" : "")
        let plane = data.projectStore.plane
        var top: [PageRow] = [
            PageRow("header", caption, canEnhance ? open.count : -1, groom.available, groomKey, groomKey.flatMap { groom.pill($0)?.text },
                    groomKey.map { groom.undoable.contains($0) } ?? false, plane.state) { [weak self] in
                var actions: [NSView] = plane.staleAccessory
                if let self, groom.available { actions += self.groomActions(groomKey) }
                if canEnhance {
                    let b = ActionButton("Enhance all", symbol: "sparkles", style: .primary) {
                        open.forEach { agent.start(projectKey: $0.projectKey, target: .intake($0.item)) }
                        self?.reload()
                    }
                    b.setAccessibilityLabel("Enhance all \(open.count) items")
                    actions.append(b)
                }
                return PageHeader("Intake", caption: caption, actions: actions)
            },
            PageRow("strip", selected, counts.map { "\($0.project) \($0.count)" }, all.count, full: false) { [weak self] in
                let strip = TabStrip(["All"] + counts.map(\.project), selected: selected, counts: [all.count] + counts.map(\.count))
                strip.onSelect = { i in self?.go(.intake(tabs[i])) }
                return strip
            },
        ]
        if let note { top.append(PageRow("note", note) { Banner(.info, title: note) }) }
        if groom.available && grooms.isEmpty {
            top.append(PageRow("groom.hint", 0) {
                NSStackView(h: [Glyph(Tone.groom.symbol, color: Palette.intake, size: 11), NSTextField.text(
                    "Groom: an agent reads all open items of the project, merges the ones about the same problem, and closes the ones that are done or stale. "
                        + "Run it before Enhance all.", size: 12, color: Palette.dim, lines: 2)], spacing: 6)
            })
        }
        for pk in grooms {
            guard let st = groom.state(pk), let snap = data.projectStore.snapshots[pk] else { continue }
            let enhancing = st.isApplied ? (st.review?.vague.map { agent.find($0.keys.first ?? "").flatMap { agent.pill($0.target)?.text } ?? "" } ?? []) : []
            top.append(PageRow("groom." + pk, String(describing: st), groom.selected[pk]?.sorted() ?? [], GroomPanel.filter[pk]?.rawValue,
                               groom.undoable.contains(pk), groom.handoff[pk]?.count ?? 0, enhancing, groom.pill(pk)?.text) { [weak self] in
                guard let self else { return NSView() }
                return GroomPanel(st, projectKey: pk, identifier: snap.summary.identifier, agent: groom, enhance: agent, questions: self.data.questions,
                                  title: { [weak self] in self?.title(of: $0, in: pk) },
                                  retry: { [weak self] in self?.groomSheet(pk) }, undo: { [weak self] in self?.undoGroom(pk) })
            })
        }
        if !shown.isEmpty {
            top.append(PageRow("keys", 0) {
                NSTextField.text("Keys on a focused line: 1 accept · Q accept and queue · 2 duplicate · 3 decline · H snooze one day. Tab moves between lines.",
                                 size: 12, color: Palette.dim, lines: 2)
            })
            top.append(PageRow("enhance", 0) {
                NSStackView(h: [Glyph("sparkles", color: Palette.acc, size: 11), NSTextField.text(
                    "Enhance: an agent reads the code, asks you what the code cannot tell, and writes a new description. You check what goes to Plane.",
                    size: 12, color: Palette.dim, lines: 2)], spacing: 6)
            })
        }
        var rows = PageRow.limited(shown, more: more, reload: { [weak self] in self?.reload() }) { [weak self] e in
            let state = e.intake.flatMap { agent.state(.intake($0.item)) }.map { String(describing: $0) }
            return PageRow(e.id, e.rowHash, state, e.intake.map { self?.busy.contains($0.item.id) ?? false }, agent.available) {
                self?.row(e) ?? NSView()
            }
        }
        if rows.isEmpty {
            let loading = data.loadingFirst
            if !loading, case .failed = plane.state {
                rows = [PageRow("failed", plane.state) { ReadNote("Plane did not give your items.", part: plane) }]
            } else {
                rows = [PageRow(loading ? "loading" : "empty", 0) { loading ? LoadingNote("Loading the intake") : EmptyNote("No intake waits for triage.") }]
            }
        }
        let table = shown.isEmpty ? nil : FeedLine.intakeLayout
        let list = PageRow.list(table == nil ? "list.plain" : "list", rows: rows) { StickyListCard.table(table) }
        return [PageSection("top", pinned: true, rows: top), PageSection("intake", rows: [list])]
    }

    // MARK: Groom

    // "Groom…" before "Enhance all". On the All tab it asks for the project first.
    private func groomActions(_ pk: String?) -> [NSView] {
        let groom = data.groomAgent
        var out: [NSView] = []
        if let pk {
            if groom.undoable.contains(pk), groom.state(pk)?.isApplied != true {
                out.append(ActionButton("Undo last Groom", style: .link) { [weak self] in self?.undoGroom(pk) })
            }
            if let p = groom.pill(pk) { out.append(Pill(p.tone, text: p.text)) }
            guard groom.state(pk) == nil || groom.state(pk)?.isApplied == true else { return out }
        }
        let b = ActionButton("Groom…", symbol: Tone.groom.symbol)
        b.onClick = { [weak self, weak b] in
            if let pk { self?.groomSheet(pk) } else if let b { self?.pickGroomProject(from: b) }
        }
        b.contentTintColor = Palette.intake
        b.setAccessibilityLabel(pk.flatMap { data.projectStore.snapshots[$0] }.map { "Groom \($0.summary.identifier)" } ?? "Groom a project")
        out.append(b)
        return out
    }

    private func pickGroomProject(from b: NSView) {
        let groom = data.groomAgent
        let menu = NSMenu()
        // Groom works on the intake and the Plane writes: only projects of a tracker with intake.
        let groomable = data.projectStore.snapshots.values.filter { data.projectStore.has(.intake, in: $0) }
        for snap in groomable.sorted(by: { $0.summary.identifier < $1.summary.identifier }) {
            let pk = snap.summary.ref.storeKey
            let busy = groom.state(pk).map { !$0.isApplied } ?? false
            let item = NSMenuItem(title: "\(snap.summary.identifier) · \(snap.summary.title)", action: nil, keyEquivalent: "")
            item.isEnabled = !busy
            let t = ClosureTarget { [weak self] in self?.groomSheet(pk) }
            item.target = t
            item.action = #selector(ClosureTarget.fire)
            item.representedObject = t
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.isFlipped ? b.bounds.height + 4 : -4), in: b)
    }

    func groomSheet(_ pk: String) {
        guard let win = view.window, GroomSheet.open == nil, let snap = data.projectStore.snapshots[pk] else { return }
        let labels = Set(snap.items.flatMap(\.labels)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        if case .applied = data.groomAgent.state(pk) { data.groomAgent.dismiss(pk) }
        if case .failed = data.groomAgent.state(pk) { data.groomAgent.dismiss(pk) }
        GroomSheet(agent: data.groomAgent, projectKey: pk, identifier: snap.summary.identifier, labels: labels).present(over: win)
    }

    private func undoGroom(_ pk: String) {
        let groom = data.groomAgent
        groom.undoCheck(pk) { [weak self] changed in
            guard let self else { return }
            var info = "Undo puts back the states, descriptions, parents and intake items that the last Groom changed. The comments stay."
            if !changed.isEmpty {
                info += " \(changed.count) item\(changed.count == 1 ? "" : "s") changed after Groom: \(changed.prefix(6).joined(separator: ", ")). Undo leaves them as they are."
            }
            AlertConfirm.ask("Undo the last Groom?", info: info, button: "Undo", in: self.view.window) {
                groom.undo(pk) { [weak self] out in
                    var text = "Undo put back \(out.undone.count) item\(out.undone.count == 1 ? "" : "s")."
                    if !out.left.isEmpty { text += " \(out.left.count) changed after Groom and stay as they are." }
                    if !out.failed.isEmpty { text += " \(out.failed.count) failed: " + out.failed.map { "\($0.key) \($0.value)" }.sorted().prefix(3).joined(separator: "; ") }
                    self?.note = text
                    self?.reload()
                }
            }
        }
    }

    private func title(of key: String, in pk: String) -> String? {
        let k = key.uppercased()
        if let i = data.groomAgent.state(pk)?.review?.intake[k] { return i.name }
        return data.projectStore.snapshots[pk]?.items.first(where: { $0.key.uppercased() == k })?.title
    }

    // Starts Refine, then opens the detail page: its Refine card shows the session.
    private func refine(_ e: FeedEntry) {
        guard let (pk, item) = e.intake, let key = e.intakeKey, let snap = data.projectStore.snapshot(pk) else { return }
        PlanStarter(data.agentIndex, store: data.projectStore).start(.intake(item, key: key, body: nil), in: snap.summary) { [weak self] err in
            if let err { AlertConfirm.tell("Plan did not start", info: err, in: self?.view.window) }
        }
        go(data.projectStore.intakeRoute(pk, id: item.id))
    }

    private func row(_ e: FeedEntry) -> NSView {
        guard let (pk, item) = e.intake else { return NSView() }
        let agent = data.enhanceAgent
        let detail = data.projectStore.intakeRoute(pk, id: item.id)
        let canRefine = e.intakeKey != nil && data.has(.sessionInput) && PlanStarter(data.agentIndex, store: data.projectStore).session(e.intakeKey ?? "") == nil
        var actions: [NSView] = []
        if busy.contains(item.id) {
            actions.append(Spinner())
        } else {
            if agent.available && agent.state(.intake(item)) == nil {
                actions.append(ActionButton("Enhance", symbol: "sparkles", style: .primary) { agent.start(projectKey: pk, target: .intake(item)) })
            }
            if canRefine { actions.append(ActionButton("Plan") { [weak self] in self?.refine(e) }) }
            actions.append(ActionButton("Accept  1") { [weak self] in self?.triage(pk, item, .accept) })
            actions.append(ActionButton("Accept and queue  Q") { [weak self] in self?.queue(pk, item) })
            actions.append(ActionButton("Duplicate  2") { [weak self] in self?.go(detail) })
            actions.append(ActionButton("Decline  3") { [weak self] in self?.triage(pk, item, .decline) })
            actions.append(ActionButton("Snooze  H") { [weak self] in self?.triage(pk, item, .snooze(until: Date().addingTimeInterval(86400))) })
        }
        actions.forEach { ($0 as? NSButton)?.controlSize = .small }
        let pill = agent.pill(.intake(item)).map { Pill($0.tone, text: $0.text) }
        let r = FeedLine(e, layout: FeedLine.intakeLayout, badge: pill) { [weak self] in self?.go(detail) }
        r.hoverViews = actions
        r.onKey = { [weak self] c in
            switch c {
            case "1": self?.triage(pk, item, .accept)
            case "q": self?.queue(pk, item)
            case "2": self?.go(detail)
            case "3": self?.triage(pk, item, .decline)
            case "h": self?.triage(pk, item, .snooze(until: Date().addingTimeInterval(86400)))
            default: return false
            }
            return true
        }
        let canTriage = agent.available && agent.state(.intake(item)) == nil
        commands.attach(r) { _ in RowMenu.activity(e, projectKey: nil, canTriage: canTriage, canRefine: canRefine,
                                                     tracker: self.data.projectStore.trackerName(of: pk)) }
        guard let state = agent.state(.intake(item)) else { return r }
        let panel = EnhancePanel(state, projectKey: pk, target: .intake(item), agent: agent, questions: data.questions) { [weak self] err in
            self?.note = err
            self?.reload()
        }
        let v = NSStackView(v: [r, panel], spacing: 6)
        r.widthAnchor.constraint(equalTo: v.widthAnchor).isActive = true
        panel.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -28).isActive = true
        v.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 10, right: 0)
        v.alignment = .centerX
        return v
    }

    // Accepts the item and adds the start label. Checked Enhance changes go with it.
    private func queue(_ pk: String, _ item: IntakeItem) {
        guard !busy.contains(item.id) else { return }
        busy.insert(item.id)
        reload()
        data.enhanceAgent.apply(projectKey: pk, item: item, accept: true, queue: true) { [weak self] err in
            guard let self else { return }
            self.busy.remove(item.id)
            self.note = err
            self.reload()
        }
    }

    private func triage(_ pk: String, _ item: IntakeItem, _ action: IntakeAction) {
        guard !busy.contains(item.id) else { return }
        busy.insert(item.id)
        reload()
        guard let (id, args) = action.action(project: pk, id: item.id) else { busy.remove(item.id); return }
        data.actions.run(id, args) { [weak self] r in
            guard let self else { return }
            self.busy.remove(item.id)
            if case .ok = r { self.note = nil } else { self.note = r.summary }
            self.reload()
        }
    }
}
