import Cocoa
import OverSireAssistant
import OverSireCore
import OverSireSync

extension ProjectStore {
    /// The detail page of an intake item, or the Intake list of the project. `id`: the intake id or the work item id.
    func intakeRoute(_ project: String, id: String? = nil) -> Route {
        guard let s = snapshot(project) else { return .intake(nil) }
        return id.map { .intakeItem(s.summary.identifier, $0) } ?? .intake(s.summary.identifier)
    }
}

// One pending intake item in the main window: triage, Enhance, Refine, the description with Edit, and the files.
// After a triage the page shows the next item. When Refine accepts the item, the page opens the item page.
final class IntakeDetailPage: Page {
    override var pageWidth: CGFloat { 960 }
    /// For `--uishots`: each new description read starts in this state.
    static var presetRead: Read<IntakeDetail>?

    private let markdown = MarkdownView(width: 600)
    private var markdownHeight: NSLayoutConstraint?
    /// Work item id → the read of its description. A failed read waits for its retry plan.
    private var reads: [String: PartReader<IntakeDetail>] = [:]
    private var details: [String: IntakeDetail] { reads.compactMapValues(\.value) }
    private var bodies: [String: String] = [:]          // with signed image links
    /// True while `reload` starts a read. The change of that start must not call `reload` again.
    private var starting = false
    private var mode = MarkdownView.Mode.rendered
    private(set) var descEditor: DescriptionEditor?
    private var lastCurrent: CurrentBody?
    private var titleTries = 0
    private var busy: String?
    private var note: (Tone, String)?
    private var refining = false
    private var lastKey: String?
    private var keyMonitor: Any?

    private var projectId: String { if case .intakeItem(let p, _) = route { return p }; return "" }
    private var intakeId: String { if case .intakeItem(_, let id) = route { return id }; return "" }
    private var snap: ProjectSnapshot? { data.projectStore.snapshot(projectId) }
    private var list: [IntakeItem] { (snap?.intake ?? []).sorted { $0.createdAt > $1.createdAt } }
    private var current: IntakeItem? { list.first { $0.id == intakeId || $0.workItemId == intakeId } }

    override var watches: DataDomains { [.projects, .intake, .agents, .questions, .config] }
    override var shownProjects: Set<String>? { snap.map { [$0.summary.ref.storeKey] } }

    override var isEditing: Bool { super.isEditing || descEditor != nil }

    private func key(of item: IntakeItem) -> String? {
        guard let snap, let n = data.projectStore.intakeKeys[item.workItemId] ?? details[item.workItemId]?.sequence else { return nil }
        return "\(snap.summary.identifier)-\(n)"
    }

    override func viewDidLoad() {
        markdown.translatesAutoresizingMaskIntoConstraints = true
        markdown.onHeight = { [weak self] h in self?.markdownHeight?.constant = max(24, h) }
        super.viewDidLoad()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e) ?? e }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        keyMonitor.map(NSEvent.removeMonitor)
        keyMonitor = nil
    }

    override func show(_ r: Route) {
        if case .intakeItem(_, let id) = r, id != intakeId {
            descEditor = nil
            lastCurrent = nil
            note = nil
            mode = .rendered
        }
        super.show(r)
    }

    // ↑ ↓ step, Esc goes to the list. Text fields keep their keys.
    private func key(_ e: NSEvent) -> NSEvent? {
        guard isShown, e.window === view.window, e.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              !(view.window?.firstResponder is NSText) else { return e }
        if e.charactersIgnoringModifiers == "e", descEditor == nil, let item = current { beginEdit(item); return descEditor == nil ? e : nil }
        switch e.keyCode {
        case 125: step(1); return nil
        case 126: step(-1); return nil
        case 53: go(.intake(projectId)); return nil
        default: return e
        }
    }

    private func step(_ by: Int) {
        guard descEditor == nil, let i = list.firstIndex(where: { $0.id == current?.id }), list.indices.contains(i + by) else { return }
        go(.intakeItem(projectId, list[i + by].id))
    }

    override func reload(reason: String) {
        if let snap, let item = current {
            data.projectStore.loadIntakeKeys(projectKey: snap.summary.ref.storeKey) { [weak self] in self?.reload() }
            starting = true
            read(item, pk: snap.summary.ref.storeKey).start()
            starting = false
        }
        pageBusy = snap == nil && data.projectsLoading
        super.reload(reason: reason)
    }

    /// The read of the description of an item. It reads each time that `reload` asks only when it has no value or no error.
    func read(_ item: IntakeItem, pk: String) -> PartReader<IntakeDetail> {
        if let r = reads[item.workItemId] { return r }
        let store = data.projectStore
        let r = PartReader<IntakeDetail>(
            fetch: {
                let result: Result<IntakeDetail, ProviderError> = await withCheckedContinuation { c in
                    DispatchQueue.main.async { store.intakeDetail(projectKey: pk, item: item) { c.resume(returning: $0) } }
                }
                return try result.get()
            },
            onRead: { [weak self] d in
                guard let self else { return }
                if UIShots.shooting, UIShots.intakeEdit, self.descEditor == nil { self.beginEdit(item) }
                store.resolveImages(d.body, projectKey: pk) { body in
                    self.bodies[item.workItemId] = body
                    self.reload()
                }
            },
            changed: { [weak self] in
                guard let self, !self.starting else { return }
                self.reload()
            })
        if let seed = Self.presetRead { r.seed(seed) }
        reads[item.workItemId] = r
        if UIShots.shooting, UIShots.intakeEdit, Self.presetRead == nil {
            r.seed(Read(value: IntakeDetail(sequence: 1, body: UIShots.sampleBody, labels: []), at: Date()))
            DispatchQueue.main.async { [weak self] in if self?.descEditor == nil { self?.beginEdit(item) } }
        }
        return r
    }

    override var parts: [PagePart] {
        var out: [PagePart] = []
        if let item = current, let r = reads[item.workItemId] { out.append(r.part(id: "description", title: "Description")) }
        return out + [data.projectStore.plane]
    }

    override func sections() -> [PageSection]? {
        let p = projectId
        guard let snap else {
            let loading = data.projectsLoading
            return [PageSection("missing", rows: [
                PageRow("header", p) { PageHeader("Intake item", caption: p) },
                PageRow("body", p, loading) { loading ? LoadingNote("Loading \(p)") : EmptyNote("OverSire does not track the project \(p).", symbol: "questionmark.square.dashed") },
            ])]
        }
        guard let item = current else { return gone(snap) }
        let pk = snap.summary.ref.storeKey
        let key = key(of: item)
        if let key { lastKey = key }
        var rows = [barRow(snap: snap, item: item, key: key), headRow(snap: snap, item: item, key: key)]
        if let note { rows.append(PageRow("note", "\(note.0.word)", note.1) { Banner(note.0, title: note.1) }) }
        if let r = enhanceRow(pk: pk, item: item) { rows.append(r) }
        if let key, let r = refineRow(key, snap: snap) { rows.append(r) }
        rows.append(descriptionRow(pk: pk, item: item))
        if let r = attachmentRow(snap: snap, item: item, key: key) { rows.append(r) }
        return [PageSection("intake", rows: rows)]
    }

    // The item left the intake. After Refine accepts it, the same key is a work item: its page opens.
    private func gone(_ snap: ProjectSnapshot) -> [PageSection] {
        if busy == nil, let k = lastKey, data.projectStore.item(key: k) != nil {
            DispatchQueue.main.async { [weak self] in self?.go(.item(k, .overview)) }
        }
        let p = projectId, n = list.count
        return [PageSection("gone", rows: [
            PageRow("header", p, n) { [weak self] in
                PageHeader("Intake item", caption: snap.summary.title,
                           actions: [ActionButton("‹ Intake (\(n))") { self?.go(.intake(p)) }])
            },
            PageRow("body", p) { EmptyNote("This item does not wait for triage any more.", symbol: "tray") },
        ])]
    }

    // MARK: Top bar and head

    private func barRow(snap: ProjectSnapshot, item: IntakeItem, key: String?) -> PageRow {
        let ids = list.map(\.id), i = ids.firstIndex(of: item.id) ?? 0
        let agent = data.enhanceAgent
        let canEnhance = agent.available && agent.state(.intake(item)) == nil
        let session = key.flatMap { PlanStarter(data.agentIndex, store: data.projectStore).session($0) } != nil
        let canRefine = key != nil && data.has(.sessionInput)
        let editing = descEditor != nil
        return PageRow("bar", ids, i, busy, canEnhance, session, canRefine, refining, editing) { [unowned self] in
            let p = self.projectId
            let back = ActionButton("‹ Intake (\(ids.count))") { [weak self] in self?.go(.intake(p)) }
            back.toolTip = "Back to the list (Esc)"
            let up = ActionButton("", symbol: "chevron.up") { [weak self] in self?.step(-1) }
            up.toolTip = "Previous item (↑)"
            up.setAccessibilityLabel("Previous item")
            up.isEnabled = i > 0 && !editing
            let down = ActionButton("", symbol: "chevron.down") { [weak self] in self?.step(1) }
            down.toolTip = "Next item (↓)"
            down.setAccessibilityLabel("Next item")
            down.isEnabled = i < ids.count - 1 && !editing
            var views: [NSView] = [back, up, down, NSTextField.text("\(i + 1) of \(ids.count)", size: 12, color: Palette.dim), Spacer()]
            if self.busy != nil { views.append(Spinner()) }
            if canEnhance {
                let b = ActionButton("Enhance", symbol: "sparkles") { [weak self] in self?.data.enhanceAgent.start(projectKey: snap.summary.ref.storeKey, target: .intake(item)) }
                b.toolTip = "A read-only agent reads the code and writes a better description"
                b.contentTintColor = Palette.intake
                views.append(b)
            }
            if canRefine, let key { views.append(self.refineButton(item: item, key: key, session: session, snap: snap)) }
            let idle = self.busy == nil
            let accept = ActionButton(self.busy == "accept" ? "Accepting…" : "Accept", symbol: "checkmark", style: .primary) { [weak self] in self?.triage(.accept) }
            accept.toolTip = "Accept: the item moves to the project's work items"
            let queue = ActionButton("Accept and queue") { [weak self] in self?.acceptAndQueue(item) }
            queue.toolTip = "Accept, then add the start label. Checked Enhance changes go with it."
            let decline = ActionButton(self.busy == "decline" ? "Declining…" : "Decline", symbol: "xmark") { [weak self] in self?.decline() }
            decline.toolTip = "Decline: Plane closes the item"
            let more = ActionButton("", symbol: "ellipsis")
            more.toolTip = "More actions"
            more.setAccessibilityLabel("More actions")
            more.onClick = { [weak self, weak more] in
                guard let self, let more else { return }
                self.moreMenu(item, snap: snap).popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 2), in: more)
            }
            [accept, queue, decline, more].forEach { $0.isEnabled = idle && !editing }
            views += [accept, queue, decline, more]
            return NSStackView(h: views, spacing: 6)
        }
    }

    private func refineButton(item: IntakeItem, key: String, session: Bool, snap: ProjectSnapshot) -> NSView {
        if session {
            return ActionButton("Open session", symbol: "terminal") { [weak self] in self?.openTerminal(key) }
        }
        let b = ActionButton(refining ? "Starting…" : "Plan", symbol: "list.bullet.clipboard") { [weak self] in
            guard let self else { return }
            self.refine(.intake(item, key: key, body: self.details[item.workItemId]?.body), snap: snap)
        }
        b.toolTip = "Talk with an agent about this item. On your approval it accepts \(key) and adds sub-items."
        b.isEnabled = !refining
        return b
    }

    private func refine(_ t: PlanTarget, snap: ProjectSnapshot) {
        refining = true
        note = nil
        reload()
        PlanStarter(data.agentIndex, store: data.projectStore).start(t, in: snap.summary) { [weak self] err in
            guard let self else { return }
            self.refining = false
            if let err { self.note = (.bad, "Plan did not start: \(err)") }
            self.reload()
        }
    }

    private func headRow(snap: ProjectSnapshot, item: IntakeItem, key: String?) -> PageRow {
        let labels = details[item.workItemId]?.labels ?? []
        return PageRow("head", item, key, labels, titleTries, data.actions.refusal("intake.edit")) { [unowned self] in
            var chips: [NSView] = []
            if let key {
                let copy = Chiplet(key, symbol: "doc.on.doc", color: Palette.dim, mono: true)
                copy.toolTip = "Copy \(key)"
                copy.setAccessibilityLabel("Copy \(key)")
                copy.onClick = { [weak copy] in
                    RowActions.copy(key)
                    copy?.flash("Copied")
                }
                chips.append(copy)
            }
            chips += [Pill(Tone(symbol: "clock", color: Palette.warn, word: "Pending"), text: "Pending"), self.priorityChip(snap: snap, item: item)]
            chips += labels.prefix(4).map { Chiplet($0, symbol: "tag") as NSView }
            if let a = item.author { chips.append(Chiplet("From \(a)", symbol: "person")) }
            chips.append(Chiplet(relativeTime(item.createdAt), symbol: "clock"))
            if let s = item.source { chips.append(Chiplet(s == "IN_APP" ? "In-app" : s.capitalized)) }
            let v = NSStackView(v: [], spacing: 8)
            v.addFull(TitleField(item.name, enabled: self.data.actions.refusal("intake.edit") == nil) { [weak self] t in
                self?.update(item, ItemPatch(title: t), what: "title") { [weak self] r in
                    if case .ok = r {} else { self?.titleTries += 1 }
                }
            })
            v.addFull(NSStackView(h: [Wrap(chips), Spacer()], spacing: 6))
            return v
        }
    }

    private func priorityChip(snap: ProjectSnapshot, item: IntakeItem) -> NSView {
        let cur = item.priority ?? "None"
        let chip = MenuChip("Priority: \(cur.capitalized)", symbol: "flag") { [weak self] in
            StatusOption.priorities.map { p in
                let a = ClosureItem(p.name) { self?.update(item, ItemPatch(priority: p.id), what: "priority") }
                a.state = p.name.caseInsensitiveCompare(cur) == .orderedSame ? .on : .off
                return a
            }
        }
        chip.setAccessibilityLabel("Priority: \(cur.capitalized). Change the priority")
        return chip
    }

    // MARK: Enhance, Refine and files

    private func enhanceRow(pk: String, item: IntakeItem) -> PageRow? {
        guard let state = data.enhanceAgent.state(.intake(item)) else { return nil }
        return PageRow("enhance", String(describing: state)) { [unowned self] in
            EnhancePanel(state, projectKey: pk, target: .intake(item), agent: self.data.enhanceAgent, questions: self.data.questions) { [weak self] err in
                self?.note = err.map { (.bad, $0) }
                self?.reload()
            }
        }
    }

    private func refineRow(_ key: String, snap: ProjectSnapshot) -> PageRow? {
        let agents = data.agentIndex
        let starter = PlanStarter(agents, store: data.projectStore)
        guard let a = starter.session(key) else { return nil }
        let last = agents.watch(key)?.recap ?? a.message
        let folder = starter.root(snap.summary) ?? a.repo
        return PageRow("refine", a, last, agents.place, folder) { [unowned self] in
            let card = RefineCard(key: key, session: a, place: agents.place, folder: folder, last: last) { [weak self] in self?.openTerminal(key) }
            card.onWork = { [weak self] in self?.go(.work(.items)) }
            return card
        }
    }

    // The live terminal of the session in its own window. Orca shows it only when the daemon gives no stream and the session is on this Mac.
    private func openTerminal(_ key: String) {
        let agents = data.agentIndex
        agents.stream(key) { [weak self] t in
            guard let self else { return }
            if let t, t.view == .terminal, let id = agents.agent(key)?.paneKey {
                LiveTerminalWindow.show(sessionID: id, title: "\(key) terminal",
                                        stream: SessionStream(request: t.request, view: .terminal, socket: URLSessionWebSockets.daemon), runtime: "Orca", place: agents.place)
            } else if agents.canReveal {
                self.data.actions.click("session.reveal", ["key": .string(key)], in: self.view.window)
            } else {
                AlertConfirm.tell("OverSire cannot open the terminal", info: "The daemon on \(agents.place) gives no live view of \(key).", in: self.view.window)
            }
        }
    }

    private func attachmentRow(snap: ProjectSnapshot, item: IntakeItem, key: String?) -> PageRow? {
        let book = data.attachments
        guard let url = URL(string: snap.summary.url) else { return nil }
        let ref = ItemRef(project: snap.summary.ref, id: item.workItemId, key: key ?? item.name, url: url)
        guard let files = book.files(of: ref, changedAt: item.createdAt), !files.isEmpty else { return nil }
        return PageRow("attachments", hash: PageRow.hash(AttachmentStrip.sig(files, of: ref, book: book))) { AttachmentStrip(files, of: ref, book: book) }
    }

    // MARK: Description

    private func descriptionRow(pk: String, item: IntakeItem) -> PageRow {
        let d = details[item.workItemId]
        let body = d?.body, shown = bodies[item.workItemId]
        let editing = descEditor.map(ObjectIdentifier.init), saving = busy == "body", mode = mode
        let draft = data.descriptionDrafts[DescriptionDrafts.key(intake: item.workItemId)]
        let hasDraft = draft.map { $0.text != $0.base } ?? false
        let part = reads[item.workItemId]?.part(id: "description", title: "Description")
        // The open editor is one view. Its text and draft never change the hash, so typing keeps the focus.
        let key: [AnyHashable] = editing.map { [$0] }
            ?? [body, shown, saving, mode.rawValue, part?.state, part?.retry, hasDraft, data.actions.refusal("intake.edit")]
        return PageRow("description", hash: PageRow.hash(key)) { [unowned self] in
            self.descriptionCard(item, body: body, shown: shown ?? body, part: part, hasDraft: hasDraft, saving: saving, mode: mode)
        }
    }

    private func descriptionCard(_ item: IntakeItem, body: String?, shown: String?, part: PagePart?, hasDraft: Bool, saving: Bool, mode: MarkdownView.Mode) -> NSView {
        if let e = descEditor {
            e.removeFromSuperview()
            return e
        }
        var trailing: [NSView] = part.map { [ReadAccessory($0)] } ?? []
        if let url = URL(string: intakeURL(item)) {
            trailing.append(ActionButton("Open in Plane", symbol: "arrow.up.right.square", style: .ghost) { NSWorkspace.shared.open(url) })
        }
        let seg = NSSegmentedControl(labels: ["Rendered", "Code"], trackingMode: .selectOne, target: self, action: #selector(modeChanged(_:)))
        seg.controlSize = .small
        seg.selectedSegment = mode.rawValue
        seg.setAccessibilityLabel("Description view")
        let edit = ActionButton(hasDraft ? "Draft" : "Edit", symbol: "pencil", style: .primary) { [weak self] in self?.beginEdit(item) }
        edit.toolTip = hasDraft ? "Open the unsaved draft (E)" : "Edit the description (E)"
        edit.setAccessibilityLabel(hasDraft ? "Open the unsaved draft of the description" : "Edit the description")
        edit.isEnabled = body != nil && busy == nil
        edit.gate = data.actions.refusal("intake.edit")
        trailing += [seg, edit]
        let c = Card(title: "Description", trailing: trailing)
        guard let body else {
            if let part, case .failed = part.state {
                c.add(ReadNote("OverSire cannot read the description.", part: part, framed: false))
            } else {
                c.add(LoadingNote("Loading the description", height: 60, compact: true))
            }
            return c
        }
        let parts = DescriptionParts.split(shown ?? body)
        let text = parts.text.trimmed
        if text.isEmpty {
            c.add(NSTextField.text("No description.", size: 12.5, color: Palette.dim))
            if parts.block != nil { c.add(LockedBlockRow()) }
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
        if parts.block != nil { c.add(LockedBlockRow()) }
        // Code mode shows the Markdown as Plane keeps it, with asset ids.
        markdown.show(mode == .code ? body : text, mode: mode)
        return c
    }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        mode = MarkdownView.Mode(rawValue: sender.selectedSegment) ?? .rendered
        reload()
    }

    func beginEdit(_ item: IntakeItem) {
        guard descEditor == nil, data.actions.refusal("intake.edit") == nil, let snap, let body = details[item.workItemId]?.body else { return }
        let pk = snap.summary.ref.storeKey
        let k = DescriptionDrafts.key(intake: item.workItemId)
        let parts = DescriptionParts.split(body)
        let draft = data.descriptionDrafts[k] ?? DescriptionDrafts.Draft(text: parts.text, baseBody: body, startedAt: Date())
        let e = DescriptionEditor(draft: draft, block: parts.block, tracker: ENV.trackerName(snap.summary.ref.account), resolveImages: { [weak self] text, done in
            guard let self else { return }
            self.data.projectStore.resolveImages(text, projectKey: pk, done: done)
        })
        configure(e, item: item, snap: snap)
        descEditor = e
        note = nil
        reload()
        DispatchQueue.main.async { [weak e] in e?.focus() }
    }

    /// Hooks an editor to the page. The uishots use it too.
    func configure(_ e: DescriptionEditor, item: IntakeItem, snap: ProjectSnapshot) {
        let k = DescriptionDrafts.key(intake: item.workItemId)
        e.onChange = { [weak self] d in self?.data.descriptionDrafts[k] = d.text == d.base ? nil : d }
        e.onSave = { [weak self] force in self?.save(item, force: force) }
        e.onCancel = { [weak self] in self?.cancelEdit(item) }
        e.onTakeTheirs = { [weak self] _ in self?.takeTheirs(item) }
        // A file needs a work item key. The tracker must keep files.
        if let key = key(of: item), data.projectStore.has(.attachments, in: snap), let url = URL(string: snap.summary.url) {
            e.attach = { [weak self] name, mime, bytes, done in
                let args: [String: JSONValue] = ["key": .string(key), "project": .string(snap.summary.ref.storeKey), "id": .string(item.workItemId),
                                                 "url": .string(url.absoluteString), "name": .string(name), "mimeType": .string(mime),
                                                 "data": .string(bytes.base64EncodedString())]
                self?.data.actions.run("item.attach", args) { r in
                    if case .ok(_, let d, _) = r, let id = d?["id"]?.string { done(.success(id)) }
                    else { done(.failure(.vendor(code: "attach", message: r.summary))) }
                }
            }
        }
    }

    private func cancelEdit(_ item: IntakeItem) {
        data.descriptionDrafts.drop(DescriptionDrafts.key(intake: item.workItemId))
        descEditor = nil
        lastCurrent = nil
        reload()
    }

    private func takeTheirs(_ item: IntakeItem) {
        data.descriptionDrafts.drop(DescriptionDrafts.key(intake: item.workItemId))
        descEditor = nil
        lastCurrent = nil
        reads[item.workItemId] = nil
        bodies[item.workItemId] = nil
        reload()
    }

    private func save(_ item: IntakeItem, force: Bool) {
        guard let e = descEditor, busy == nil, let snap else { return }
        let pk = snap.summary.ref.storeKey
        let draft = e.draft
        e.phase = .saving
        let saver = DescriptionSaver(
            read: { [weak self] done in
                self?.data.projectStore.intakeDetail(projectKey: pk, item: item) { r in done(r.map { CurrentBody(body: $0.body, by: nil, at: nil) }) }
            },
            write: { [weak self] body, done in
                guard let self else { return }
                self.update(item, ItemPatch(bodyMarkdown: body), what: "body") { r in
                    if case .ok = r { done(nil) } else { done(r.summary) }
                }
            })
        saver.save(draft, force: force, current: lastCurrent ?? CurrentBody(body: details[item.workItemId]?.body ?? draft.baseBody)) { [weak self] outcome in
            guard let self, self.descEditor === e else { return }
            switch outcome {
            case .saved:
                self.data.descriptionDrafts.drop(DescriptionDrafts.key(intake: item.workItemId))
                self.descEditor = nil
                self.lastCurrent = nil
                self.reads[item.workItemId] = nil
                self.bodies[item.workItemId] = nil
                self.reload()
            case .conflict(let c):
                self.lastCurrent = c.current
                e.phase = .conflict(c)
            case .unchecked(let why): e.phase = .unchecked(why)
            case .failed(let why):
                e.phase = .failed(why)
                self.note = nil
            }
        }
    }

    // Body and priority writes keep the item in the intake.
    func update(_ item: IntakeItem, _ patch: ItemPatch, what: String, then: ((ActionResult) -> Void)? = nil) {
        guard let snap, busy == nil,
              let (id, args) = IntakeAction.update(IntakeEdit(patch: patch)).action(project: snap.summary.ref.storeKey, id: item.id) else { return }
        busy = what
        note = nil
        reload()
        data.actions.run(id, args) { [weak self] r in
            guard let self else { return }
            self.busy = nil
            then?(r)
            // The description editor shows the failure of a body save itself.
            if case .ok = r {} else if what != "body" { self.note = (.bad, r.summary) }
            self.reload()
        }
    }

    private func intakeURL(_ item: IntakeItem) -> String {
        (snap?.summary.url ?? "").replacingOccurrences(of: "/issues/", with: "/intake/") + "?currentTab=open&inboxIssueId=\(item.workItemId)"
    }

    // MARK: Triage

    private func decline() {
        confirm("Decline", "Plane closes the item. You can find it later in the Closed tab of the intake in Plane.") { [weak self] in self?.triage(.decline) }
    }

    private func moreMenu(_ item: IntakeItem, snap: ProjectSnapshot) -> NSMenu {
        let m = NSMenu()
        let snooze = NSMenuItem(title: "Snooze", action: nil, keyEquivalent: "")
        snooze.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        let sub = NSMenu()
        for (title, days) in [("Until tomorrow", 1), ("For 3 days", 3), ("For 1 week", 7), ("For 2 weeks", 14), ("For 1 month", 30)] {
            sub.addItem(ClosureItem(title) { [weak self] in
                var d = Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
                d = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: d) ?? d
                self?.triage(.snooze(until: d))
            })
        }
        snooze.submenu = sub
        m.addItem(snooze)
        let entries: [(String, String, () -> Void)] = [
            ("Mark as duplicate…", "plus.square.on.square", { [weak self] in self?.duplicate(item, snap: snap) }),
            ("Copy work item link", "doc.on.doc", { [weak self] in self?.copyLink(item, snap: snap) }),
            ("Open in Plane", "arrow.up.right.square", { [weak self] in
                if let u = self.flatMap({ URL(string: $0.intakeURL(item)) }) { NSWorkspace.shared.open(u) }
            }),
        ]
        for (title, symbol, run) in entries {
            let i = ClosureItem(title, run)
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            m.addItem(i)
        }
        m.addItem(.separator())
        let del = ClosureItem("Delete") { [weak self] in
            self?.confirm("Delete", "Plane deletes the item and its work item. You cannot undo this.") { self?.triage(.delete) }
        }
        del.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        del.attributedTitle = NSAttributedString(string: "Delete", attributes: [.foregroundColor: Palette.bad, .font: NSFont.menuFont(ofSize: 0)])
        m.addItem(del)
        return m
    }

    private func duplicate(_ item: IntakeItem, snap: ProjectSnapshot) {
        let box = NSComboBox(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
        box.completes = true
        box.numberOfVisibleItems = 12
        box.placeholderString = "\(snap.summary.identifier)-12"
        box.addItems(withObjectValues: snap.items.sorted { $0.key.count == $1.key.count ? $0.key > $1.key : $0.key.count > $1.key.count }
            .map { "\($0.key)  \($0.title)" })
        AlertConfirm.show(.init(title: "Mark “\(item.name)” as a duplicate", info: "Select or type the key of the work item that this item duplicates.",
                                buttons: ["Mark as duplicate", "Cancel"], accessory: box, focus: box), in: view.window) { [weak self] r in
            guard let self, r.button == 0 else { return }
            let k = box.stringValue.split(separator: " ").first.map { String($0).uppercased() } ?? ""
            guard let target = snap.items.first(where: { $0.key.uppercased() == k }) else {
                self.note = (.bad, k.isEmpty ? "Type the key of a work item" : "No work item \(k) in \(snap.summary.title)")
                self.reload()
                return
            }
            self.triage(.duplicate(of: target.id))
        }
    }

    // The browse link needs the key. Without it, the link opens the item in the intake.
    private func copyLink(_ item: IntakeItem, snap: ProjectSnapshot) {
        let base = snap.summary.url.components(separatedBy: "/projects/")[0]
        let u = key(of: item).map { "\(base)/browse/\($0)/" } ?? intakeURL(item)
        RowActions.copy(u)
    }

    private func confirm(_ verb: String, _ info: String, then: @escaping () -> Void) {
        guard let item = current else { return }
        AlertConfirm.show(.init(title: "\(verb) “\(item.name)”?", info: info, buttons: [verb, "Cancel"], destructive: verb == "Delete"), in: view.window) {
            if $0.button == 0 { then() }
        }
    }

    // The item after this one, or the one before it, for the page after a triage.
    private var neighbour: IntakeItem? {
        let l = list
        guard let i = l.firstIndex(where: { $0.id == current?.id }) else { return nil }
        return l.indices.contains(i + 1) ? l[i + 1] : (i > 0 ? l[i - 1] : nil)
    }

    private func triage(_ action: IntakeAction) {
        guard let item = current, busy == nil, let snap,
              let (id, args) = action.action(project: snap.summary.ref.storeKey, id: item.id) else { return }
        let after = neighbour
        switch action {
        case .accept: busy = "accept"
        case .decline: busy = "decline"
        default: busy = "other"
        }
        note = nil
        reload()
        data.actions.run(id, args) { [weak self] r in
            guard let self else { return }
            self.busy = nil
            guard case .ok = r else { self.note = (.bad, r.summary); self.reload(); return }
            self.next(after)
        }
    }

    private func acceptAndQueue(_ item: IntakeItem) {
        guard let snap, busy == nil else { return }
        let after = neighbour
        busy = "accept"
        reload()
        data.enhanceAgent.apply(projectKey: snap.summary.ref.storeKey, item: item, accept: true, queue: true) { [weak self] err in
            guard let self else { return }
            self.busy = nil
            if let err { self.note = (.bad, err); self.reload(); return }
            self.next(after)
        }
    }

    private func next(_ after: IntakeItem?) {
        lastKey = nil
        go(after.map { .intakeItem(projectId, $0.id) } ?? .intake(projectId))
    }
}

// The Refine session of an intake item: the machine, the state, the last turn and Open terminal.
final class RefineCard: Card {
    var onWork: (() -> Void)?

    init(key: String, session a: AgentSession, place: String, folder: String, last: String?, open: @escaping () -> Void) {
        let tone = a.phase == .waiting ? Tone(symbol: "circle.fill", color: Palette.intake, word: "Waits for you") : Tone(a.phase)
        let path = folder.hasPrefix("/") ? (folder as NSString).abbreviatingWithTildeInPath : folder
        let more = ActionButton("", symbol: "ellipsis")
        more.toolTip = "More actions"
        more.setAccessibilityLabel("More actions")
        var trailing: [NSView] = [Chiplet("Runs on: \(place)")]
        if !path.isEmpty { trailing.append(Chiplet(path, mono: true)) }
        trailing += [Pill(tone, text: a.phase == .waiting ? tone.word : a.label()), ActionButton("Open terminal", symbol: "terminal", style: .primary, open), more]
        super.init(title: "Plan session", trailing: trailing)
        more.onClick = { [weak self, weak more] in
            guard let self, let more else { return }
            let m = NSMenu()
            m.autoenablesItems = false
            let work = ClosureItem("Show on the Work page") { [weak self] in self?.onWork?() }
            let copy = ClosureItem("Copy the folder path") {
                RowActions.copy(folder)
            }
            copy.isEnabled = !folder.isEmpty
            [work, copy].forEach { m.addItem($0) }
            self.menuActions = [work, copy]
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 2), in: more)
        }
        if let last = last?.trimmingCharacters(in: .whitespacesAndNewlines), !last.isEmpty {
            let t = NSMutableAttributedString(string: "Last turn: ", attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: Palette.fg])
            t.append(NSAttributedString(string: "“\(last.prefix(400))”", attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: Palette.fg]))
            let f = NSTextField.text("", size: 12.5, lines: 4)
            f.attributedStringValue = t
            add(f)
        }
        add(NSTextField.text("The agent asks questions and gives a plan or a preview. When you approve, it accepts \(key) (same ID), "
                             + "writes the refined description and adds sub-items. The page then becomes the item page.", size: 12, color: Palette.dim, lines: 3))
    }
    private var menuActions: [NSMenuItem] = []
    required init?(coder: NSCoder) { fatalError() }
}

// A Markdown text area. ⌘S saves, Esc cancels.
final class MarkdownEditor: Box {
    final class Text: NSTextView {
        var onSave: (() -> Void)?
        var onCancel: (() -> Void)?

        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            if e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, e.charactersIgnoringModifiers == "s" { onSave?(); return true }
            return super.performKeyEquivalent(with: e)
        }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
    }

    let text = Text()
    var onSave: (() -> Void)? { get { text.onSave } set { text.onSave = newValue } }
    var onCancel: (() -> Void)? { get { text.onCancel } set { text.onCancel = newValue } }
    var string: String { text.string }

    init(_ body: String, height: CGFloat = 320) {
        super.init(fill: Palette.raise, border: Palette.line, radius: 8)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textColor = Palette.fg
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.string = body
        text.setAccessibilityLabel("Description, Markdown")
        scroll.documentView = text
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: height),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}
