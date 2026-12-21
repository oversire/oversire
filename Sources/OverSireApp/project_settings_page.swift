import Cocoa
import OverSireCore

enum ProjectSettingsSection: String, CaseIterable {
    case appearance, links, memory, sessions, review, epics, tests, notifications
    case general, workflow, labels, members, features

    var title: String {
        switch self {
        case .memory: return "Vision and memory"
        case .sessions: return "Work"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }
    var local: Bool { [.appearance, .links, .memory, .sessions, .review, .epics, .tests, .notifications].contains(self) }

    var symbol: String {
        switch self {
        case .appearance: return "paintpalette"
        case .links: return "link"
        case .memory: return "scope"
        case .sessions: return "terminal"
        case .review: return "checklist"
        case .epics: return "square.stack.3d.up"
        case .tests: return "testtube.2"
        case .notifications: return "bell"
        case .general: return "info.circle"
        case .workflow: return "circle.dotted"
        case .labels: return "tag"
        case .members: return "person.2"
        case .features: return "switch.2"
        }
    }
}

// What the tracker group can show and change. A field shows only when the adapter has it.
struct TrackerSettingsView {
    let settings: ProjectSettings
    let editable: Set<ProjectSettingsField>

    func canEdit(_ f: ProjectSettingsField) -> Bool { editable.contains(f) }

    var sections: [ProjectSettingsSection] {
        var out: [ProjectSettingsSection] = [.general]
        if !settings.statuses.isEmpty { out.append(.workflow) }
        if !settings.labels.isEmpty || canEdit(.labels) { out.append(.labels) }
        if !settings.members.isEmpty { out.append(.members) }
        if !settings.features.isEmpty { out.append(.features) }
        return out
    }

    var generalFields: [ProjectSettingsField] {
        var out: [ProjectSettingsField] = [.name]
        if settings.description != nil || canEdit(.description) { out.append(.description) }
        if settings.lead != nil || canEdit(.lead) { out.append(.lead) }
        if settings.defaultAssignee != nil || canEdit(.defaultAssignee) { out.append(.defaultAssignee) }
        if settings.visibility != nil { out.append(.visibility) }
        return out
    }

    func canToggle(_ f: ProjectFeature) -> Bool { canEdit(.features) && !settings.readOnlyFeatures.contains(f) }
}

// A pop-up button that calls a closure with the index of the new choice.
final class PopUp: NSPopUpButton {
    private let pick: (Int) -> Void

    init(_ titles: [String], selected: Int, label: String, _ pick: @escaping (Int) -> Void) {
        self.pick = pick
        super.init(frame: .zero, pullsDown: false)
        addItems(withTitles: titles)
        selectItem(at: selected)
        controlSize = .small
        font = .systemFont(ofSize: 12)
        target = self
        action = #selector(changed)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed() { pick(indexOfSelectedItem) }
}

// A text field that calls a closure when the edit ends.
final class TextInput: NSTextField, NSTextFieldDelegate {
    private let commit: (String) -> Void

    init(_ value: String, placeholder: String = "", label: String, mono: Bool = false, lines: Int = 1, _ commit: @escaping (String) -> Void) {
        self.commit = commit
        super.init(frame: .zero)
        stringValue = value
        placeholderString = placeholder
        font = mono ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12.5)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
        delegate = self
        if lines > 1 {
            usesSingleLineMode = false
            cell?.wraps = true
            cell?.isScrollable = false
            heightAnchor.constraint(equalToConstant: CGFloat(lines) * 17 + 8).isActive = true
        }
        setContentHuggingPriority(.init(1), for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    func controlTextDidEndEditing(_ obj: Notification) { commit(stringValue) }
}

// A text field with a character limit. It reports each change. Command-S saves and Esc reverts.
final class LimitedInput: NSTextField, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onSave: (() -> Void)?
    var onRevert: (() -> Void)?

    init(_ value: String, placeholder: String = "", label: String, lines: Int) {
        super.init(frame: .zero)
        stringValue = value
        placeholderString = placeholder
        font = .systemFont(ofSize: 12.5)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
        delegate = self
        usesSingleLineMode = false
        cell?.wraps = true
        cell?.isScrollable = false
        heightAnchor.constraint(equalToConstant: CGFloat(lines) * 17 + 8).isActive = true
        setContentHuggingPriority(.init(1), for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    func controlTextDidChange(_ obj: Notification) { onChange?(stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.cancelOperation(_:)): onRevert?(); return true
        case #selector(NSResponder.insertNewline(_:)): textView.insertNewlineIgnoringFieldEditor(nil); return true
        default: return false
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if currentEditor() != nil, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "s" {
            onSave?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// Settings of one project. "In OverSire" stays on this Mac; "In the tracker" changes the project for everyone.
final class ProjectSettingsPage: Page {
    static let okabe = ["#E69F00", "#56B4E9", "#009E73", "#F0E442", "#0072B2", "#D55E00", "#CC79A7", "#999999"]
    static let categories: [(StatusCategory, String)] = [(.todo, "Todo"), (.progress, "In progress"), (.review, "In review"), (.blocked, "Blocked"), (.done, "Done")]

    private var remote: TrackerSettingsView?
    private var remoteError: String?
    private var loadedAt: Date?
    private var loadingKey: String?
    private var draft = ProjectSettingsPatch()
    private var saving = false
    private var note: (Tone, String)?
    private var linkField: NSTextField?
    private var visionDraft: String?
    private var editingFact: String?    // a fact id, or "" for a new entry
    private var iconObserver: Any?
    private var defaultsFor: String?
    // The review setting that the home gave. A client page shows it in place of its own disk.
    private var homeReview: (project: String, state: HomeReview)?
    var testsView: TestMapsView?
    private var testsObserver: Any?
    private var sessionsObservers: [Any] = []

    private var key: String { if case .projectSettings(let k, _) = route { return k }; return "" }
    private var section: ProjectSettingsSection { if case .projectSettings(_, let s) = route { return s }; return .appearance }
    private var project: ProjectSummary? { data.projectStore.tracked.first { $0.identifier.uppercased() == key } }
    private var trackerName: String { project.map { ENV.trackerName($0.ref.account) } ?? "the tracker" }
    private var local: ProjectLocalSettings { PROJECTS_CFG.local(key) }

    override var fillsHeight: Bool { project != nil }
    override var watches: DataDomains { [.config, .projects, .queue] }
    override var shownProjects: Set<String>? { project.map { [$0.ref.storeKey] } }
    override var isEditing: Bool { super.isEditing || !draft.isEmpty || visionDraft != nil || testsView?.isEditing == true }
    override var hasDraft: Bool { testsView?.isEditing == true }
    override func dropDraft() { testsView?.dropDraft() }

    override func viewDidLoad() {
        super.viewDidLoad()
        iconObserver = NotificationCenter.default.addObserver(forName: ProjectIconStore.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.section == .appearance, !self.isEditing else { return }
            self.reload()
        }
        testsObserver = NotificationCenter.default.addObserver(forName: TestMapBook.changed, object: data.testMaps, queue: .main) { [weak self] _ in
            guard let self, self.section == .tests, !self.isEditing else { return }
            self.reload()
        }
        // The Model popup fills when the models of the agent come (OVERSIRE-1077).
        for name in [AgentModelBook.changed, OrcaAgentBook.changed] {
            sessionsObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.section == .sessions, !self.isEditing else { return }
                self.reload()
            })
        }
    }

    deinit {
        iconObserver.map(NotificationCenter.default.removeObserver)
        testsObserver.map(NotificationCenter.default.removeObserver)
        sessionsObservers.forEach(NotificationCenter.default.removeObserver)
    }

    // Opening the Review section reads the home again.
    override func show(_ r: Route) {
        if case .projectSettings(_, .review) = r, section != .review { homeReview = nil }
        super.show(r)
    }

    override func build(_ col: NSStackView) {
        guard let p = project else {
            col.addFull(PageHeader("\(key) settings", caption: "Project settings"))
            col.addFull(ProjectLookup(key: key, data: data) { [weak self] in self?.reload() }.view(key: key, data: data))
            return
        }
        if loadingKey != key { load(p) }
        let icon = NSImageView(image: PROJECT_ICONS.image(for: key, size: 28))
        icon.translatesAutoresizingMaskIntoConstraints = false
        let open = ActionButton("Open project", symbol: "list.bullet") { [weak self] in self?.go(.project(p.identifier.uppercased())) }
        col.addFull(NSStackView(h: [icon, PageHeader("\(p.title) settings", caption: "\(key) · \(trackerName) · \(p.ref.workspace)", actions: [open])], spacing: 12, align: .top))
        if let note { col.addFull(Banner(note.0, title: note.1)) }

        let nav = ListCard()
        nav.add(groupTitle("In OverSire"))
        let hasEpics = data.projectStore.snapshot(key)?.epics != nil
        for s in ProjectSettingsSection.allCases where s.local && (s != .epics || hasEpics) { nav.add(navRow(s)) }
        nav.add(groupTitle("In \(trackerName)"))
        for s in remote?.sections ?? [.general] { nav.add(navRow(s)) }

        let body = NSStackView(v: [], spacing: 12)
        switch section {
        case .appearance: appearance(body, p)
        case .links: links(body, p)
        case .memory: memory(body, p)
        case .sessions: sessions(body)
        case .review: review(body)
        case .epics: epics(body, p)
        case .tests: tests(body, p)
        case .notifications: notifications(body)
        default: tracker(body, p)
        }
        col.addFull(SidePane(side: nav, body: body, sideWidth: 200, keep: "project-settings-\(section)"))
    }

    private func groupTitle(_ t: String) -> NSView {
        let l = NSTextField.text(t.uppercased(), size: 10.5, weight: .semibold, color: Palette.dim)
        let v = NSStackView(h: [l], spacing: 0)
        v.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 4, right: 10)
        v.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return v
    }

    private func navRow(_ s: ProjectSettingsSection) -> NSView {
        let r = Row([Glyph(s.symbol, size: 13), NSTextField.text(s.title, size: 12.5, weight: s == section ? .semibold : .regular), Spacer()],
                    height: 30, label: s.title) { [weak self] in
            guard let self else { return }
            self.go(.projectSettings(self.key, s))
        }
        r.selected = s == section
        return r
    }

    // A card with the source of its settings in the header.
    private func card(_ title: String, local: Bool, trailing: [NSView] = []) -> Card {
        let when = loadedAt.map { " · \(relativeTime($0))" } ?? ""
        let src = Chiplet(local ? "Saved in OverSire" : "Synced with \(trackerName)\(when)", symbol: local ? "laptopcomputer" : "arrow.triangle.2.circlepath",
                          color: local ? Palette.mut : Palette.acc)
        return Card(title: title, trailing: [src] + trailing)
    }

    // A label column, a control and an optional help line.
    private func field(_ name: String, _ control: NSView, help: String? = nil) -> NSView {
        let n = NSTextField.text(name, size: 12, color: Palette.dim)
        n.widthAnchor.constraint(equalToConstant: 130).isActive = true
        var right: [NSView] = [control]
        if let help { right.append(NSTextField.text(help, size: 11.5, color: Palette.dim, lines: 3)) }
        let r = NSStackView(v: right, spacing: 4)
        r.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(h: [n, r], spacing: 12, align: .top)
        row.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        return row
    }

    private func editLocal(_ change: (inout ProjectLocalSettings) -> Void) {
        var l = local
        change(&l)
        PROJECTS_CFG.setLocal(key, l)
        saveConfig()
        ChangeBus.shared.post(.config())
        reload()
    }

    private func openInTracker() { if let u = project.flatMap({ URL(string: $0.url) }) { NSWorkspace.shared.open(u) } }

    // MARK: In OverSire

    private func appearance(_ body: NSStackView, _ p: ProjectSummary) {
        let l = local
        let c = card("Icon", local: true)
        let big = NSImageView(image: PROJECT_ICONS.image(for: key, size: 48))
        big.translatesAutoresizingMaskIntoConstraints = false
        let from = describe(PROJECT_ICONS.source(for: key)) + (l.icon == .auto ? " (auto)" : "")
        c.add(field("Preview", NSStackView(h: [big, NSTextField.text("Icon from \(from)", size: 12, color: Palette.dim), Spacer()], spacing: 10)))
        let chips: [NSView] = PROJECT_ICONS.candidates(for: key).map { choice in
            ToggleChip(label(choice), on: l.icon == choice) { [weak self] in self?.editLocal { $0.icon = choice } }
        }
        c.add(field("Source", Wrap(chips), help: "Auto takes the first source it finds: your image, the \(trackerName) logo, a GitHub repo logo, a GitHub org avatar, then the letter."))
        let upload = ActionButton("Upload…", symbol: "square.and.arrow.up") { [weak self] in self?.pickImage() }
        var acts: [NSView] = [upload]
        if FileManager.default.fileExists(atPath: PROJECT_ICONS.uploadURL(key).path) {
            acts.append(ActionButton("Remove", style: .danger) { [weak self] in
                guard let self else { return }
                PROJECT_ICONS.clearUpload(key: self.key)
                self.editLocal { if $0.icon == .upload { $0.icon = .auto } }
            })
        }
        let sync = ActionButton("Sync now", symbol: "arrow.clockwise")
        sync.onClick = { [weak self, weak sync] in
            guard let self else { return }
            sync?.busy("Syncing…")
            let k = self.key
            let t = self.data.busy.begin("Syncing the icon of \(k)")
            Task { @MainActor in
                await PROJECT_ICONS.sync(k, force: true)
                self.data.busy.end(t)
                self.reload()
            }
        }
        acts += [sync, Spacer()]
        c.add(field("Your image", NSStackView(h: acts, spacing: 6), help: "PNG, JPEG or SVG. OverSire scales it to 128 px. It stays until you change it."))
        body.addFull(c)

        let c2 = card("Color and sidebar", local: true)
        let swatches: [NSView] = Self.okabe.map { hex in
            let on = l.color?.uppercased() == hex
            let b = Chiplet(on ? "✓" : " ", color: .white, fill: ProjectIconStore.color(hex: hex) ?? Palette.raise) { [weak self] in
                self?.editLocal { $0.color = on ? nil : hex }
            }
            b.setAccessibilityLabel("Color \(hex)\(on ? ", selected" : "")")
            return b
        }
        c2.add(field("Color", NSStackView(h: swatches + [Spacer()], spacing: 6), help: "For the letter icon and the project chips. The palette is Okabe-Ito."))
        c2.add(SwitchRow("Show in sidebar", on: !l.hidden) { [weak self] on in self?.editLocal { $0.hidden = !on } })
        body.addFull(c2)
    }

    private func label(_ c: IconChoice) -> String {
        switch c {
        case .auto: return "Auto"
        case .upload: return "Your image"
        case .tracker: return "\(trackerName) logo"
        case .repo(let r): return r
        case .org(let o): return "\(o) avatar"
        case .letter: return "Letter"
        }
    }

    private func describe(_ s: IconSource) -> String {
        switch s {
        case .upload: return "your image"
        case .emoji, .image: return "the \(trackerName) logo"
        case .repo(let r): return r
        case .org(let o): return "the \(o) avatar"
        case .letter: return "the letter"
        }
    }

    private func pickImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .svg]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) else { return }
        do {
            try PROJECT_ICONS.setUpload(key: key, image: img)
            editLocal { $0.icon = .upload }
        } catch {
            note = (.bad, "Could not save the image: \(error.localizedDescription)")
            reload()
        }
    }

    private func links(_ body: NSStackView, _ p: ProjectSummary) {
        let l = local
        let c = card("GitHub", local: true)
        let chips: [NSView] = l.github.map { g in
            let chip = Chiplet("\(g)  ×", symbol: g.contains("/") ? "shippingbox" : "building.2", mono: true) { [weak self] in
                self?.editLocal { $0.github.removeAll { $0 == g } }
            }
            chip.setAccessibilityLabel("Remove \(g)")
            return chip
        }
        c.add(field("Orgs and repos", chips.isEmpty ? NSTextField.text("No links", size: 12, color: Palette.dim) : Wrap(chips),
                    help: "A link is an icon source. It also maps runs and pull requests to this project for the Inbox filter, Runs and Pull requests."))
        let f = TextInput("", placeholder: "org or owner/repo", label: "GitHub org or repo", mono: true) { _ in }
        f.target = self
        f.action = #selector(addLink)
        linkField = f
        c.add(field("Add", NSStackView(h: [f, ActionButton("Link") { [weak self] in self?.addLink() }], spacing: 6)))
        let suggested = suggestions(p).filter { !l.github.contains($0) }.prefix(6)
        if !suggested.isEmpty {
            c.add(field("Suggested", Wrap(suggested.map { g in
                Chiplet("+ \(g)", mono: true) { [weak self] in self?.editLocal { $0.github.append(g) } } as NSView
            }), help: "Tracked repos whose name matches this project."))
        }
        body.addFull(c)

        let c2 = card("Orca and branches", local: true)
        let root = TextInput(PROJECTS_CFG.orcaRoot(p) ?? "", placeholder: "~/Projects/\(p.identifier.lowercased())", label: "Orca workspace", mono: true) { [weak self] v in
            guard let self, let p = self.project else { return }
            let path = v.trimmingCharacters(in: .whitespaces)
            guard path != PROJECTS_CFG.orcaRoot(p) ?? "" else { return }
            PROJECTS_CFG.setOrcaRoot(p, path.isEmpty ? nil : path)
            saveConfig()
        }
        let choose = ActionButton("Choose…") { [weak self] in self?.chooseRoot() }
        let md = Self.agentRulesState(PROJECTS_CFG.orcaRoot(p), remote: data.agentIndex.remote)
        c2.add(field("Orca workspace", NSStackView(h: [root, choose], spacing: 6),
                     help: "The main workspace of the project. Sessions open as tabs here." + (md.map { " Root agent rules: \($0)." } ?? "")))
        let places: [(SessionPlace, String)] = [(.tab, "Tab in the main workspace"), (.workspace, "Own Orca workspace")]
        c2.add(field("Sessions open in",
                     PopUp(places.map(\.1), selected: places.firstIndex { $0.0 == l.sessionsIn } ?? 0, label: "Sessions open in") { [weak self] i in
                         self?.setSessions(p, places[i].0)
                     },
                     help: l.sessionsIn == .tab
                         ? "Tab: one tab for each epic in this workspace, one pane for each session. The code goes to the group .wt/{key}. "
                             + "Orca can show the .wt worktrees of nested repos as cards; `orca repo set --external-worktree-visibility hide` hides them."
                         : "Own Orca workspace: each session gets its own Orca card, as before. The code goes to the group .wt/{key}."))
        let sample = data.projectStore.snapshot(key)?.items.first
        let branch = TextInput(l.branchTemplate ?? "", placeholder: ProjectLocalSettings.defaultBranch, label: "Branch name", mono: true) { [weak self] v in
            guard let self, v != (self.local.branchTemplate ?? "") else { return }
            self.editLocal { $0.branchTemplate = v.isEmpty ? nil : v }
        }
        let example = sample.map { "Example: \(l.branch(for: $0))." } ?? ""
        c2.add(field("Branch name", branch, help: "Used by \"Copy branch name\" and new sessions. Placeholders: {key}, {KEY}, {slug}, {title}. \(example)"))
        body.addFull(c2)
    }

    private func suggestions(_ p: ProjectSummary) -> [String] {
        let words = Set([p.identifier.lowercased(), p.title.lowercased().replacingOccurrences(of: " ", with: "-")])
        return REPOS.filter { r in
            let name = String(r.split(separator: "/").last ?? "").lowercased()
            return words.contains { name == $0 || name.hasPrefix($0 + "-") || name.hasSuffix("-" + $0) }
        }
    }

    @objc private func addLink() {
        guard let f = linkField else { return }
        guard let g = ProjectLinks.normalize(f.stringValue) else { note = (.warning, "Type an org, or owner/repo."); reload(); return }
        f.stringValue = ""
        guard !local.github.contains(where: { $0.caseInsensitiveCompare(g) == .orderedSame }) else { return }
        editLocal { $0.github.append(g) }
    }

    // "worktree groups" when the root AGENTS.md or CLAUDE.md tells the agent about worktree groups.
    static func agentRulesState(_ root: String?, remote: Bool) -> String? {
        guard let root, !root.isEmpty else { return nil }
        if remote { return "on the server" }
        let dir = (root as NSString).expandingTildeInPath as NSString
        let texts = ["AGENTS.md", "CLAUDE.md"].compactMap { try? String(contentsOfFile: dir.appendingPathComponent($0), encoding: .utf8) }
        guard !texts.isEmpty else { return "missing" }
        return texts.contains { $0.range(of: "worktree group", options: .caseInsensitive) != nil } ? "worktree groups" : "no worktree groups"
    }

    private func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url, let p = project else { return }
        PROJECTS_CFG.setOrcaRoot(p, url.path)
        saveConfig()
        reload()
    }

    /// A change of the card "Agent sessions". It writes the event row, as `oversire project sessions` does.
    private func saveSessions(_ change: SessionsChange) {
        guard let p = project else { return }
        do {
            try change.save(project: p, events: data.projectStore.events, actor: .user)
        } catch {
            note = (.bad, "Could not save the setting: \(error.localizedDescription)")
        }
        reload()
    }

    /// The "Sessions open in" popup.
    private func setSessions(_ p: ProjectSummary, _ place: SessionPlace) {
        saveSessions(SessionsChange(openIn: place))
    }

    // MARK: Vision and memory

    private func memory(_ body: NSStackView, _ p: ProjectSummary) {
        let mem = data.memory
        let saved = mem.vision(of: p.ref)
        let c = card("North star", local: true)
        c.add(NSTextField.text("The true north of \(p.title). Triage and the queue order read it. Keep it short.", size: 12, color: Palette.dim, lines: 2))
        let text = visionDraft ?? saved?.text ?? ""
        let input = LimitedInput(text, placeholder: "What this project is for, and what is out of scope.", label: "North star", lines: 5)
        let counter = NSTextField.text("", size: 11.5, color: Palette.dim)
        let revert = ActionButton("Revert") { [weak self] in self?.revertVision() }
        let save = ActionButton("Save", style: .primary) { [weak self] in self?.saveVision(p) }
        let update = { [weak self] (t: String) in
            let n = t.trimmingCharacters(in: .whitespacesAndNewlines).count
            let over = n > MemoryDraft.maxText
            counter.stringValue = over ? "⚠ \(n) / \(MemoryDraft.maxText) · \(n - MemoryDraft.maxText) over the limit" : "\(n) / \(MemoryDraft.maxText)"
            counter.textColor = over ? Palette.bad : Palette.dim
            counter.setAccessibilityLabel(over ? "\(n) of \(MemoryDraft.maxText) characters, \(n - MemoryDraft.maxText) over the limit" : "\(n) of \(MemoryDraft.maxText) characters")
            let changed = t != (saved?.text ?? "")
            save.isEnabled = changed && !over
            revert.isEnabled = changed
            self?.visionDraft = changed ? t : nil
        }
        input.onChange = update
        input.onSave = { [weak self] in self?.saveVision(p) }
        input.onRevert = { [weak self] in self?.revertVision() }
        update(text)
        c.add(input)
        let who = saved.map { "Last saved by \(source($0)) · \(relativeTime($0.updatedAt))" } ?? "No north star yet"
        c.add(NSStackView(h: [counter, NSTextField.text("·", size: 11.5, color: Palette.dim), NSTextField.text(who, size: 11.5, color: Palette.dim), Spacer(), revert, save], spacing: 6))
        c.add(NSTextField.text("⌘S saves. Esc reverts. One north star for each project, at most \(MemoryDraft.maxText) characters.", size: 11, color: Palette.dim))
        body.addFull(c)

        let facts = mem.facts(of: p.ref)
        let add = ActionButton("Add entry", symbol: "plus") { [weak self] in self?.editFact("") }
        let c2 = card("Project memory", local: true, trailing: [add])
        c2.add(NSTextField.text("Short facts that AI jobs read. An accepted AI suggestion adds one here.", size: 12, color: Palette.dim, lines: 2))
        let list = ListCard()
        for f in facts { list.add(factRow(f, p)) }
        if editingFact == "" { list.add(factEditor(nil, p)) }
        if facts.isEmpty && editingFact != "" {
            list.add(Row([NSTextField.text("No entries", size: 12, color: Palette.dim), Spacer()], height: 36, label: "No memory entries"))
        }
        c2.add(list)
        body.addFull(c2)
    }

    private func source(_ e: MemoryEntry) -> String { e.source == .user ? "You" : "AI · accepted" }

    private func factRow(_ f: MemoryEntry, _ p: ProjectSummary) -> NSView {
        if editingFact == f.id { return factEditor(f, p) }
        let src = Chiplet(source(f), symbol: f.source == .user ? "person" : "sparkles", color: f.source == .user ? Palette.mut : Palette.acc)
        let edit = ActionButton("Edit") { [weak self] in self?.editFact(f.id) }
        let del = ActionButton("Delete", style: .danger) { [weak self] in
            self?.data.memory.remove(id: f.id)
            self?.reload()
        }
        edit.setAccessibilityLabel("Edit entry: \(f.text)")
        del.setAccessibilityLabel("Delete entry: \(f.text)")
        return Row([NSTextField.text(f.text, size: 12.5, lines: 3), Spacer(), src, edit, del], height: 44,
                   label: "\(f.text). Source: \(source(f)). \(relativeTime(f.updatedAt))")
    }

    // One line to add or change a fact. Return saves, Esc cancels.
    private func factEditor(_ f: MemoryEntry?, _ p: ProjectSummary) -> NSView {
        let input = LimitedInput(f?.text ?? "", placeholder: "For example: the app never stores GitHub tokens.", label: f == nil ? "New memory entry" : "Memory entry", lines: 2)
        let commit = { [weak self, weak input] in
            guard let self, let input else { return }
            do {
                try self.data.memory.saveFact(input.stringValue, id: f?.id, of: p.ref)
                self.editingFact = nil
                self.note = nil
            } catch ProjectMemory.SaveError.tooLong(let n) {
                self.note = (.warning, "An entry has at most \(MemoryDraft.maxText) characters. This one has \(n).")
            } catch {
                self.note = (.bad, "Could not save the entry: \(error.localizedDescription)")
            }
            self.reload()
        }
        input.onSave = commit
        input.onRevert = { [weak self] in self?.editingFact = nil; self?.reload() }
        let save = ActionButton("Save", style: .primary) { commit() }
        let cancel = ActionButton("Cancel") { [weak self] in self?.editingFact = nil; self?.reload() }
        DispatchQueue.main.async { [weak input] in input?.window?.makeFirstResponder(input) }
        let r = NSStackView(h: [input, cancel, save], spacing: 6)
        r.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        return r
    }

    private func editFact(_ id: String) {
        editingFact = id
        reload()
    }

    // A text goes through the action, so that each edit makes an event. An empty text removes the north star.
    private func saveVision(_ p: ProjectSummary) {
        guard let t = visionDraft else { return }
        guard t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            data.actions.click("project.setNorthStar", ["project": .string(p.identifier), "text": .string(t)], in: view.window) { [weak self] r in
                guard let self else { return }
                if case .ok = r { (self.visionDraft, self.note) = (nil, nil) }
                self.reload()
            }
            return
        }
        do {
            try data.memory.saveVision(t, of: p.ref)
            visionDraft = nil
            note = nil
        } catch {
            note = (.bad, "Could not remove the north star: \(error.localizedDescription)")
        }
        reload()
    }

    private func revertVision() {
        visionDraft = nil
        view.window?.makeFirstResponder(nil)
        reload()
    }

    /// The agent of the project: the agents of OverSire, then the agent kinds of Orca under their label (OVERSIRE-1077).
    private var sessionAgents: [String] {
        let r = PROJECTS_CFG.runtime
        OrcaAgentBook.shared.refresh()
        var agents = r.agents + OrcaAgentBook.shared.pickable(config: r).map { OrcaAgentName.name($0.id) }
        if let a = local.agent, !agents.contains(a) { agents.append(a) }
        return agents
    }

    /// "Plan · 3 steps": a runbook of the Work card.
    static func runbookTitle(_ b: Runbook) -> String { "\(b.name) · \(b.steps.count) step\(b.steps.count == 1 ? "" : "s")" }

    /// The section Work (OVERSIRE-1082). The card "Work" holds the two runbooks of the project, the agent of one session with its model
    /// (OVERSIRE-1077), and the rule for an item with no spec. The card "Agent sessions" holds the prompt rows.
    private func sessions(_ body: NSStackView) {
        let l = local
        let c = card("Work", local: true)
        let books = PROJECTS_CFG.runtime.runbooks
        func runbookPopup(_ label: String, _ current: String?, _ arg: String) -> NSView {
            guard !books.isEmpty else { return NSTextField.text("No runbook", size: 12, color: Palette.dim) }
            return PopUp(books.map(Self.runbookTitle), selected: books.firstIndex { $0.id == current } ?? 0, label: label) { [weak self] i in
                self?.setRunbooks([arg: .string(books[i].id)])
            }
        }
        c.add(field("Plan with", runbookPopup("Plan with", PROJECTS_CFG.runbook(for: key, use: .plan)?.id, "plan"), help: "Map › Plan, and items with no spec."))
        c.add(field("Ship with", runbookPopup("Ship with", PROJECTS_CFG.runbook(for: key)?.id, "ship"), help: "Map › Ship, Start, and the queue."))

        let agents = sessionAgents
        let titles = ["App default (\(PROJECTS_CFG.runtime.agent))"] + agents.map { OrcaAgentName.id($0).map(OrcaAgentName.label) ?? $0 }
        c.add(field("One session agent", PopUp(titles, selected: l.agent.flatMap { agents.firstIndex(of: $0) }.map { $0 + 1 } ?? 0, label: "One session agent") { [weak self] i in
            self?.setAgent(i == 0 ? nil : agents[i - 1])
        }, help: "The agent that the runtime starts for this project, from Map › One session. An agent of Orca starts through Orca and takes the model below. "
                     + "The app default and the start command of each OverSire agent are in Settings › Agents."))
        c.add(field("Model", modelPopup(l.agent ?? PROJECTS_CFG.runtime.agent), help: l.agent.flatMap(OrcaAgentName.id) != nil
                    ? "The model that Orca gives the agent. Default: Orca picks the model of the agent."
                    : "The model of the agent for this project. Default: the model of the agent in Settings › Agents."))

        let rules: [(NoSpecRule, String)] = [(.planFirst, "Plan it first, then ship it"), (.hold, "Hold it until I plan it")]
        c.add(field("An item with no spec", PopUp(rules.map(\.1), selected: rules.firstIndex { $0.0 == PROJECTS_CFG.noSpec(for: key) } ?? 0, label: "An item with no spec") { [weak self] i in
            self?.setRunbooks(["noSpec": .string(rules[i].0.rawValue)])
        }, help: "Plan it first: the item goes through Plan with before Ship with. Hold it: the item waits until you plan it."))
        c.add(NSTextField.text("A new project starts with Plan and Ship.", size: 11, color: Palette.dim))
        body.addFull(c)
        if let p = project { body.addFull(autopilot(p)) }
        body.addFull(agentSessions())
    }

    /// The card "Autopilot" (OVERSIRE-1101): the switch of the project, the same as in its header, and whether agents may
    /// turn it on with no question.
    private func autopilot(_ p: ProjectSummary) -> Card {
        let c = card("Autopilot", local: true)
        let sw = AutopilotSwitch.controls(data, p, window: { [weak self] in self?.view.window })
        c.add(field("Switch", sw, help: "The same switch as the project header. Pause it there for some hours or a day. "
            + "On: OverSire plans, ships, merges on this Mac and sets Done, in the slots of the project. It never pushes."))
        c.add(SwitchRow("Let agents turn on autopilot", note: "With no question. Off: the app asks you each time an agent turns it on.",
                        on: data.pilot.setting(p.ref.storeKey)?.agentsMay == true, saves: false) { [weak self] on in
            guard let self else { return }
            // The pilot writes the synced record and the event row, as the autopilot actions do.
            self.data.pilot.setAgentsMay(on, project: p, by: .user)
            self.reload()
        })
        return c
    }

    /// The card "Agent sessions" holds the prompt rows.
    private func agentSessions() -> Card {
        let s = card("Agent sessions", local: true)
        s.add(SwitchRow("Use the app default prompt", note: PROJECTS_CFG.runtime.prompt, on: local.prompt == nil) { [weak self] on in
            guard let self else { return }
            self.editLocal { $0.prompt = on ? nil : PROJECTS_CFG.runtime.prompt }
        })
        if let prompt = local.prompt {
            s.add(field("Prompt", TextInput(prompt, label: "Prompt template", mono: true, lines: 3) { [weak self] v in
                guard let self, v != self.local.prompt else { return }
                self.editLocal { $0.prompt = v }
            }, help: "Placeholders: {url}, {group}, {key}, {title}."))
        }
        return s
    }

    /// A pick of the Work card goes through project.setRunbooks (OVERSIRE-1079), so Undo on the Runbooks page and the event row apply.
    /// A refusal shows in the note banner. `then` runs after a pick that worked.
    private func setRunbooks(_ args: [String: JSONValue], then: (() -> Void)? = nil) {
        var a = args
        a["project"] = .string(key)
        data.actions.run("project.setRunbooks", a) { [weak self] r in
            guard let self else { return }
            switch r {
            case .ok: self.note = nil; then?()
            case .failed(let m), .notAllowed(let m): self.note = (.bad, "OverSire did not change the setting: \(m)")
            }
            self.reload()
        }
    }

    /// The agent of one session. Another agent starts with the default model (OVERSIRE-1077).
    private func setAgent(_ name: String?) {
        let hadModel = local.agentModel, before = local.agent
        setRunbooks(["agent": .string(name ?? "")]) { [weak self] in
            guard let self, hadModel != nil, self.local.agent != before else { return }
            self.saveSessions(SessionsChange(model: .some(nil)))
        }
    }

    /// The Model popup of the Work card (OVERSIRE-1077): the default first, then the models of the agent. An agent kind of Orca lists
    /// the models that Orca sees, with their efforts. The models of an Orca agent can differ by workspace, so the read names the workspace of the project.
    private func modelPopup(_ agent: String) -> PopUp {
        let book = AgentModelBook.shared
        let orca = OrcaAgentName.id(agent) != nil
        let key = AgentModelBook.key(agent, PROJECTS_CFG.runtime.profile(agent))
        if let key { book.load(key, repo: orca ? project.flatMap { PROJECTS_CFG.orcaRoot($0) } : nil) }
        let list = key.flatMap { book.lists[$0] }
        var ids = [""]
        var titles = [orca ? "Orca default" : "Agent default"]
        for m in list?.models ?? [] where m.id != "default" && !ids.contains(m.id) {
            ids.append(m.id)
            titles.append(book.title(m))
        }
        if let cur = local.agentModel, !ids.contains(cur) { ids.append(cur); titles.append(cur) }
        if list == nil, key != nil { ids.append(""); titles.append("Loading the models…") }
        let sel = local.agentModel.flatMap { ids.firstIndex(of: $0) } ?? 0
        let popup = PopUp(titles, selected: sel, label: "Model") { [weak self] i in self?.saveSessions(SessionsChange(model: .some(ids[i].isEmpty ? nil : ids[i]))) }
        popup.isEnabled = key != nil
        return popup
    }

    private func review(_ body: NSStackView) {
        guard let p = project else { return }
        guard data.actions.forwards("project.review") else {
            loadGithubDefaults(p)
            let r = PROJECTS_CFG.review(of: p, githubDefaults: ReviewDefaults.cached)
            body.addFull(codeReview(p, r, home: nil))
            body.addFull(agentsGet(r, machine: data.projectStore.events.machine()))
            return
        }
        let home = data.actions.sourceName()
        if homeReview?.project != p.identifier { loadHomeReview(p) }
        switch homeReview?.state ?? .loading {
        case .loading:
            let c = card("Code review", local: true)
            c.add(LoadingNote("Loading the review setting from \(home)"))
            body.addFull(c)
        case .failed(let text):
            let c = card("Code review", local: true)
            c.add(EmptyNote(text, symbol: "exclamationmark.triangle"))
            c.add(NSStackView(h: [ActionButton("Retry", symbol: "arrow.clockwise") { [weak self] in
                self?.homeReview = nil
                self?.reload()
            }, Spacer()], spacing: 6))
            body.addFull(c)
        case .loaded(let r):
            body.addFull(codeReview(p, r, home: home))
            body.addFull(agentsGet(r, machine: home))
        }
    }

    /// Asks the home for the review setting. The answer comes with the default branches.
    private func loadHomeReview(_ p: ProjectSummary) {
        let id = p.identifier, home = data.actions.sourceName()
        homeReview = (id, .loading)
        data.actions.run("project.review", ["project": .string(id)]) { [weak self] r in
            guard let self, self.project?.identifier == id else { return }
            self.homeReview = (id, HomeReview.from(r, home: home))
            self.reload()
        }
    }

    private func epics(_ body: NSStackView, _ p: ProjectSummary) {
        let c = card("Epics", local: true)
        c.add(SwitchRow("Close an epic when all items are done",
                        note: "OverSire sets the epic to Done when its last item is done. The Mac that runs the automations does it. An epic with no items stays open.",
                        on: local.closeDoneEpics) { [weak self] on in
            guard let self else { return }
            EpicAutoCloseSetting.set(on, project: p, events: self.data.projectStore.events, actor: .user)
            self.reload()
        })
        body.addFull(c)
    }

    private func saveReview(_ p: ProjectSummary, _ change: ReviewChange) {
        let home = data.actions.sourceName()
        let sent = data.actions.forwards("project.setReview")
        data.actions.click("project.setReview", change.args(project: p.identifier), in: view.window, done: { [weak self] r in
            guard let self else { return }
            if sent, case .ok = r { self.homeReview = (p.identifier, HomeReview.from(r, home: home)) }
            Task { await REVIEWS.refresh() }
            self.reload()
        })
    }

    private func codeReview(_ p: ProjectSummary, _ r: ProjectReview, home: String?) -> Card {
        let c = card("Code review", local: true)
        let modes: [(ReviewModeChoice, String)] = [(.auto, "Auto"), (.local, "In OverSire"), (.pr, "Pull request")]
        let why = r.detected.prefix(1).lowercased() + r.detected.dropFirst()
        let help: String
        switch r.mode {
        case .auto: help = r.effective == .unknown ? r.detected : "Auto uses \(r.effective == .pr ? "a pull request" : "review in OverSire"): \(why)"
        case .pr: help = "Agents push the branch and open a PR on GitHub. Your team reviews and merges there."
        case .local: help = "You review the diff in Work › Review and merge locally. Nothing is pushed."
        }
        c.add(field("Review in", Segmented(modes.map(\.1), selected: modes.firstIndex { $0.0 == r.mode } ?? 0, label: "Review in") { [weak self] i in
            self?.saveReview(p, ReviewChange(mode: modes[i].0))
        }, help: help))

        let folder = NSTextField.text(r.root ?? "No workspace folder", size: 12, color: r.root == nil ? Palette.dim : Palette.fg, mono: true)
        folder.lineBreakMode = .byTruncatingMiddle
        let shape = Chiplet(r.repos.count == 1 ? "1 git repo" : "\(r.repos.count) repos", symbol: r.effective == .pr ? "shippingbox" : "square.stack.3d.up",
                            color: r.effective == .pr ? Palette.acc : Palette.ok)
        let change = ActionButton("Change in Links") { [weak self] in
            guard let self else { return }
            self.go(.projectSettings(self.key, .links))
        }
        let repos = r.repos.isEmpty ? r.detected : (r.repos.count == 1 ? "Repo: " : "Repos: ") + r.repos.map { $0.repo ?? $0.folder }.joined(separator: ", ") + "."
        let list = home.map { "On \($0): " + repos } ?? repos
        var row: [NSView] = [folder]
        if let home { row.append(Chiplet("On \(home)", symbol: "desktopcomputer", color: Palette.mut)) }
        row += [shape, Spacer(), change]
        c.add(field("Workspace", NSStackView(h: row, spacing: 8), help: list))

        let s = r.effective == .pr
        if s {
            for repo in r.repos {
                let name = repo.repo ?? repo.folder
                let input = TextInput(repo.base ?? "", placeholder: repo.githubDefault ?? "GitHub default", label: "Base branch of \(name)", mono: true) { [weak self] v in
                    guard let self, v.trimmingCharacters(in: .whitespaces) != (repo.base ?? "") else { return }
                    self.saveReview(p, ReviewChange(bases: [repo.folder: v]))
                }
                let note = repo.base.map { _ in "Empty uses the default branch on GitHub: \(repo.githubDefault ?? "unknown")." } ?? "Empty uses the default branch on GitHub."
                c.add(field(r.repos.count > 1 ? name : "Base branch", input, help: "The PR goes into this branch. \(note)"))
            }
            let methods: [(MergeMethod, String)] = [(.squash, "Squash"), (.merge, "Merge commit"), (.rebase, "Rebase")]
            c.add(field("Merge method", Segmented(methods.map(\.1), selected: methods.firstIndex { $0.0 == r.merge } ?? 0, label: "Merge method") { [weak self] i in
                self?.saveReview(p, ReviewChange(merge: methods[i].0))
            }, help: "Ship uses this method when it merges the PR."))
            c.add(SwitchRow("Ship merges the PR when CI passes",
                            note: "Ship opens the PR, waits for CI and fixes failed runs. Then it merges. Off: ship stops when CI passes, and a person merges on GitHub.",
                            on: r.shipMerges) { [weak self] on in self?.saveReview(p, ReviewChange(shipMerges: on)) })
            c.add(SwitchRow("Remove the worktree after the merge",
                            note: "OverSire sees the merged PR, sets the item to Done, and deletes the worktree and the local branch.",
                            on: r.cleanup) { [weak self] on in self?.saveReview(p, ReviewChange(cleanup: on)) })
        }
        c.add(SwitchRow("Review sub-items in the parent",
                        note: s ? "Only for review in OverSire. In pull request mode, each item has one PR."
                                : "Work › Review shows one row for the parent, with the code of each sub-item that has its own worktree. Off: each sub-item has its own row.",
                        on: local.foldSubitems && !s, enabled: !s) { [weak self] on in
            self?.editLocal { $0.foldSubitems = on }
            Task { await REVIEWS.refresh() }
        })
        return c
    }

    /// The text that `oversire ticket skill` gives an agent for this project.
    private func agentsGet(_ r: ProjectReview, machine: String) -> Card {
        let c = Card(title: "What agents get", trailing: [Chiplet("From this setting", symbol: "text.badge.checkmark", color: Palette.mut)])
        let folder = r.root.map { ($0 as NSString).expandingTildeInPath } ?? "unknown"
        let lines = ["$ oversire ticket skill", "...", "## This session", "- Machine: \(machine). Folder: \(folder).", r.line]
        let box = Box(fill: Palette.raise, border: Palette.line, radius: 6)
        let text = NSTextField.text(lines.joined(separator: "\n"), size: 11.5, color: Palette.fg, lines: 6, mono: true)
        text.isSelectable = true
        text.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10), text.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            text.topAnchor.constraint(equalTo: box.topAnchor, constant: 8), text.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
        ])
        c.add(box)
        for (i, step) in ReviewFlow.steps(r).enumerated() {
            let n = NSTextField.text("\(i + 1)", size: 11.5, weight: .semibold, color: Palette.dim)
            n.widthAnchor.constraint(equalToConstant: 14).isActive = true
            let t = NSTextField.text(step.title, size: 12, weight: .medium, mono: true)
            let d = NSTextField.text(step.text, size: 12, color: Palette.mut, lines: 3)
            c.add(NSStackView(h: [n, NSStackView(v: [t, d], spacing: 2)], spacing: 8, align: .top))
        }
        return c
    }

    /// Reads the default branch of each repo once. The page then shows it as the placeholder.
    private func loadGithubDefaults(_ p: ProjectSummary) {
        guard defaultsFor != p.identifier else { return }
        defaultsFor = p.identifier
        let r = PROJECTS_CFG.review(of: p)
        guard r.effective == .pr else { return }
        let before = ReviewDefaults.cached
        Task { [weak self] in
            let got = await ReviewDefaults.read(r)
            await MainActor.run { if got != before { self?.reload() } }
        }
    }

    private func notifications(_ body: NSStackView) {
        let l = local
        let c = card("Notifications", local: true, trailing: [ActionButton(l.muted ? "Unmute project" : "Mute project", symbol: l.muted ? "bell" : "bell.slash") { [weak self] in
            self?.editLocal { $0.muted.toggle() }
        }])
        if l.muted { c.add(Banner(.idle, title: "This project is muted. OverSire sends no notifications for it.")) }
        c.add(SwitchRow("Use the app defaults", note: "Settings › Notifications", on: l.notifications == nil) { [weak self] on in
            self?.editLocal { $0.notifications = on ? nil : PROJECTS_CFG.notifications }
        })
        if let n = l.notifications {
            let scopes: [(String, WritableKeyPath<ProjectNotificationSettings, NotifyScope>)] = [
                ("New comment", \.comment), ("Status changes", \.status), ("Item is added", \.added),
                ("Item is closed or set to Done", \.closed), ("Other fields change", \.otherFields),
            ]
            for (title, path) in scopes {
                let s = n[keyPath: path]
                c.add(Row([NSTextField.text(title, size: 12.5), Spacer(),
                           ToggleChip("Any item", on: s.any) { [weak self] in self?.editLocal { $0.notifications?[keyPath: path].any.toggle() } },
                           ToggleChip("My items", on: s.mine) { [weak self] in self?.editLocal { $0.notifications?[keyPath: path].mine.toggle() } }],
                          height: 34, label: title))
            }
            let flags: [(String, WritableKeyPath<ProjectNotificationSettings, Bool>)] = [
                ("Someone mentions me", \.mention), ("Item is assigned to me", \.assigned), ("Intake item is new", \.intake),
                ("Orca session needs input", \.agentWaiting), ("Orca session is done", \.agentDone),
            ]
            for (title, path) in flags {
                c.add(SwitchRow(title, on: n[keyPath: path]) { [weak self] on in self?.editLocal { $0.notifications?[keyPath: path] = on } })
            }
        }
        body.addFull(c)
    }

    // MARK: In the tracker

    private func load(_ p: ProjectSummary) {
        loadingKey = key
        pageBusy = true
        let k = key
        data.projectStore.projectSettings(projectKey: p.ref.storeKey) { [weak self] r in
            guard let self, self.key == k else { return }
            self.pageBusy = false
            switch r {
            case .success(let read): self.remote = TrackerSettingsView(settings: read.settings, editable: read.editable); self.remoteError = nil; self.loadedAt = Date()
            case .failure(.unsupported): self.remoteError = "\(self.trackerName) gives no project settings to OverSire."
            case .failure(let e): self.remoteError = e.message
            }
            if !self.isEditing || self.draft.isEmpty { self.reload() }
        }
    }

    private func refresh() {
        guard let p = project else { return }
        draft = ProjectSettingsPatch()
        load(p)
        reload()
    }

    private func tracker(_ body: NSStackView, _ p: ProjectSummary) {
        guard let v = remote else {
            let c = card(section.title, local: false)
            if let remoteError {
                c.add(EmptyNote(remoteError, symbol: "exclamationmark.triangle"))
                c.add(NSStackView(h: [ActionButton("Retry", symbol: "arrow.clockwise") { [weak self] in self?.refresh() },
                                      ActionButton("Open in \(trackerName)", symbol: "arrow.up.right.square") { [weak self] in self?.openInTracker() }, Spacer()], spacing: 6))
            } else {
                c.add(LoadingNote("Loading the \(trackerName) settings"))
            }
            body.addFull(c)
            return
        }
        switch section {
        case .general: general(body, v)
        case .workflow: workflow(body, v)
        case .labels: labels(body, v)
        case .members: members(body, v)
        case .features: features(body, v)
        default: break
        }
        if !draft.isEmpty { body.addFull(saveBar()) }
    }

    private func editInTracker(_ help: String? = nil) -> NSView {
        let b = ActionButton("Edit in \(trackerName) ↗", style: .link) { [weak self] in self?.openInTracker() }
        guard let help else { return b }
        return NSStackView(h: [NSTextField.text(help, size: 11.5, color: Palette.dim, lines: 2), b, Spacer()], spacing: 6)
    }

    private func general(_ body: NSStackView, _ v: TrackerSettingsView) {
        let s = v.settings
        let c = card("General", local: false, trailing: [ActionButton("Refresh", symbol: "arrow.clockwise") { [weak self] in self?.refresh() }])
        let people = s.members.map(\.person)
        for f in v.generalFields {
            switch f {
            case .name:
                if v.canEdit(.name) {
                    c.add(field("Name", TextInput(draft.name ?? s.name, label: "Name") { [weak self] t in
                        self?.change { $0.name = t == s.name ? nil : t }
                    }))
                } else { c.add(field("Name", NSTextField.text(s.name, size: 12.5), help: nil)); c.add(field("", editInTracker())) }
            case .description:
                let cur = draft.description ?? s.description ?? ""
                if v.canEdit(.description) {
                    c.add(field("Description", TextInput(cur, label: "Description", lines: 4) { [weak self] t in
                        self?.change { $0.description = t == (s.description ?? "") ? nil : t }
                    }))
                } else { c.add(field("Description", NSTextField.text(cur, size: 12.5, lines: 6), help: nil)) }
            case .lead, .defaultAssignee:
                let isLead = f == .lead
                let current = isLead ? s.lead : s.defaultAssignee
                let pending: String?? = isLead ? draft.lead : draft.defaultAssignee
                let id = pending ?? current?.id
                if v.canEdit(f) {
                    let titles = ["None"] + people.map(\.name)
                    let sel = id.flatMap { i in people.firstIndex { $0.id == i } }.map { $0 + 1 } ?? 0
                    c.add(field(f.label, PopUp(titles, selected: sel, label: f.label) { [weak self] i in
                        let new: String? = i == 0 ? nil : people[i - 1].id
                        self?.change { p in
                            let value: String?? = new == current?.id ? .none : .some(new)
                            if isLead { p.lead = value } else { p.defaultAssignee = value }
                        }
                    }))
                } else { c.add(field(f.label, NSTextField.text(current?.name ?? "None", size: 12.5))) }
            case .visibility:
                let cur = draft.visibility ?? s.visibility ?? .private
                if v.canEdit(.visibility) {
                    let all = ProjectVisibility.allCases
                    c.add(field("Visibility", PopUp(all.map(\.label), selected: all.firstIndex(of: cur) ?? 0, label: "Visibility") { [weak self] i in
                        self?.change { $0.visibility = all[i] == s.visibility ? nil : all[i] }
                    }))
                } else { c.add(field("Visibility", NSTextField.text(cur.label, size: 12.5))) }
            default: break
            }
        }
        if let k = s.key {
            c.add(field("Key", NSTextField.text(k, size: 12.5, mono: true), help: nil))
            c.add(field("", editInTracker("A new key changes the ID of every item.")))
        }
        body.addFull(c)
    }

    private func workflow(_ body: NSStackView, _ v: TrackerSettingsView) {
        let c = card("Statuses", local: false)
        let cats = Self.categories
        for o in v.settings.statuses {
            let cur = PROJECTS_CFG.category(o, project: key)
            let dot = Glyph("circle.fill", color: ProjectIconStore.color(hex: o.color) ?? Palette.dim, size: 10)
            let group = o.group.map { " · \(trackerName) group: \($0)" } ?? ""
            let pop = PopUp(cats.map(\.1), selected: cats.firstIndex { $0.0 == cur } ?? 0, label: "OverSire category of \(o.name)") { [weak self] i in
                self?.editLocal { $0.categories[o.id] = cats[i].0 == o.autoCategory ? nil : cats[i].0 }
                self?.data.projectStore.applyLocalSettings()
            }
            c.add(Row([dot, NSTextField.text(o.name, size: 12.5, weight: .medium), NSTextField.text(group, size: 11.5, color: Palette.dim), Spacer(),
                       NSTextField.text("OverSire", size: 11.5, color: Palette.dim), pop,
                       NSTextField.text(cur == o.autoCategory ? "auto" : "changed", size: 11.5, color: cur == o.autoCategory ? Palette.dim : Palette.warn).fixedWidth(54)],
                      height: 36, label: "\(o.name), OverSire category \(cur.label)"))
        }
        c.add(NSTextField.text("The OverSire category sets the light, the order and \"Show done\". It stays on this Mac and does not change the \(trackerName) group.",
                               size: 11.5, color: Palette.dim, lines: 3))
        c.add(editInTracker("Add or rename statuses in \(trackerName)."))
        body.addFull(c)
    }

    private func labels(_ body: NSStackView, _ v: TrackerSettingsView) {
        var trailing: [NSView] = []
        if v.canEdit(.labels) { trailing.append(ActionButton("New label", symbol: "plus") { [weak self] in self?.newLabel() }) }
        let c = card("Labels", local: false, trailing: trailing)
        let counts = Dictionary(grouping: data.projectStore.snapshot(key)?.items.flatMap(\.labels) ?? [], by: { $0 }).mapValues(\.count)
        for o in v.settings.labels {
            c.add(Row([Glyph("circle.fill", color: ProjectIconStore.color(hex: o.color) ?? Palette.dim, size: 10), NSTextField.text(o.name, size: 12.5), Spacer(),
                       NSTextField.text(counts[o.name].map { "\($0) open items" } ?? "", size: 11.5, color: Palette.dim)], height: 32, label: o.name))
        }
        for d in draft.newLabels ?? [] {
            c.add(Row([Glyph("circle.dashed", color: ProjectIconStore.color(hex: d.color) ?? Palette.dim, size: 10), NSTextField.text(d.name, size: 12.5), Spacer(),
                       NSTextField.text("new", size: 11.5, color: Palette.warn)], height: 32, label: "New label \(d.name)"))
        }
        if v.settings.labels.isEmpty && (draft.newLabels ?? []).isEmpty { c.add(EmptyNote("No labels.", symbol: "tag")) }
        if !v.canEdit(.labels) { c.add(editInTracker()) }
        body.addFull(c)
    }

    private func newLabel() {
        AlertConfirm.input("New label in \(project?.title ?? key)", info: "The label is added in \(trackerName) when you save.",
                           placeholder: "Label name", button: "Add", width: 240, in: nil) { [self] name in
            let drafted: Int = draft.newLabels?.count ?? 0
            let existing: Int = remote?.settings.labels.count ?? 0
            let color: String = Self.okabe[(drafted + existing) % Self.okabe.count]
            change { $0.newLabels = ($0.newLabels ?? []) + [LabelDraft(name: name, color: color)] }
        }
    }

    private func members(_ body: NSStackView, _ v: TrackerSettingsView) {
        let c = card("Members", local: false)
        for m in v.settings.members {
            let initials = m.person.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
            c.add(Row([Chiplet(initials.isEmpty ? "?" : initials, mono: true), NSTextField.text(m.person.name, size: 12.5),
                       NSTextField.text(m.person.login.map { "@" + $0 } ?? "", size: 11.5, color: Palette.dim, mono: true), Spacer(),
                       Chiplet((m.role ?? "member").capitalized)], height: 34, label: "\(m.person.name), \(m.role ?? "member")"))
        }
        c.add(NSStackView(h: [NSTextField.text("\(trackerName) manages members and roles. OverSire reads them for the assignee lists.", size: 11.5, color: Palette.dim, lines: 2),
                              ActionButton("Manage in \(trackerName) ↗", style: .link) { [weak self] in self?.openInTracker() }, Spacer()], spacing: 6))
        body.addFull(c)
    }

    private func features(_ body: NSStackView, _ v: TrackerSettingsView) {
        let c = card("Features", local: false)
        for f in ProjectFeature.allCases {
            guard let saved = v.settings.features[f] else { continue }
            let on = draft.features?[f] ?? saved
            let uses = f == .intake ? "OverSire uses Intake for triage in the Inbox." : nil
            let why = v.canToggle(f) ? uses : [uses, "\(trackerName) does not let OverSire change it."].compactMap { $0 }.joined(separator: " ")
            c.add(SwitchRow(f.label, note: why, on: on, enabled: v.canToggle(f)) { [weak self] new in
                self?.change { p in
                    var fs = p.features ?? [:]
                    fs[f] = new == saved ? nil : new
                    p.features = fs.isEmpty ? nil : fs
                }
            })
        }
        body.addFull(c)
    }

    // MARK: Save

    private func change(_ edit: (inout ProjectSettingsPatch) -> Void) {
        edit(&draft)
        reload()
    }

    private func saveBar() -> NSView {
        let names = draft.fields.map(\.label).sorted().joined(separator: ", ")
        let save = ActionButton("Save to \(trackerName)", style: .primary) { [weak self] in self?.save() }
        if saving { save.busy("Saving…") }
        let revert = ActionButton("Revert") { [weak self] in self?.draft = ProjectSettingsPatch(); self?.reload() }
        revert.isEnabled = !saving
        return Banner(.warning, title: "This changes \(names) in \(trackerName) for everyone.", actions: [revert, save])
    }

    private func save() {
        guard let p = project, !draft.isEmpty, let patch = try? MirrorCodec.body(draft) else { return }
        saving = true
        reload()
        let fields = draft.fields, ref = p.ref, k = key
        let token = data.busy.begin("Saving the \(trackerName) settings of \(k)")
        data.actions.click("project.updateSettings", ["project": .string(p.identifier), "patch": patch], in: view.window) { [weak self] r in
            guard let self else { return }
            self.data.busy.end(token)
            self.saving = false
            switch r {
            case .ok:
                self.draft = ProjectSettingsPatch()
                self.note = (.ok, "\(self.trackerName) saved \(fields.map(\.label).sorted().joined(separator: ", ")).")
                self.load(p)
                self.data.projectStore.refresh([ref.storeKey], force: true) { _ in }
            case .failed(let m), .notAllowed(let m):
                self.note = (.bad, "\(self.trackerName) did not save: \(m)")
            }
            self.reload()
        }
    }
}
