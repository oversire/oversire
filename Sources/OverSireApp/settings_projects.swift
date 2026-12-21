import Cocoa
import OverSireCore

// Settings › Projects and repos › Projects: the tracked projects, and a picker to track more. Each change saves at once.
final class ProjectListView: NSStackView {
    private let catalog: ProjectCatalog
    private let accounts: () -> [AgentAccountDef]
    private let open: (String) -> Void
    private var observer: Any?
    private var accountObserver: Any?
    private var applyQueued = false

    /// `accounts` gives the defined accounts of home. A new Claude account changes the "Artifacts go to" popup.
    init(catalog: ProjectCatalog, accounts: @escaping () -> [AgentAccountDef] = { [] }, open: @escaping (String) -> Void) {
        self.catalog = catalog
        self.accounts = accounts
        self.open = open
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        translatesAutoresizingMaskIntoConstraints = false
        observer = NotificationCenter.default.addObserver(forName: ProjectCatalog.changed, object: catalog, queue: .main) { [weak self] _ in self?.render() }
        accountObserver = NotificationCenter.default.addObserver(forName: AgentCatalog.changed, object: nil, queue: .main) { [weak self] _ in self?.render() }
        render()
        if NSApp.delegate is GHActionsBar { catalog.refreshIfStale() }
    }
    required init(coder: NSCoder) { fatalError() }
    deinit {
        observer.map(NotificationCenter.default.removeObserver)
        accountObserver.map(NotificationCenter.default.removeObserver)
    }

    private func render() {
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        let card = ListCard()
        let tracked = catalog.resolve(PROJECTS_CFG)
        if catalog.workspaces.isEmpty {
            card.add(Padded(EmptyNote(emptyText(), symbol: "tray")))
        } else if tracked.isEmpty {
            card.add(Padded(EmptyNote(catalog.refreshing ? "Loading projects…" : "No project is tracked.", symbol: "tray")))
        }
        tracked.forEach { card.add(row($0)) }
        if !catalog.workspaces.isEmpty { card.add(picker()) }
        addFull(card)
    }

    private func emptyText() -> String {
        guard MODE == .client, let home = ClientWords.source?() else { return "Add a tracker account in Accounts and sync." }
        guard let mirrored = catalog.mirrored else { return "Waiting for \(home)." }
        return mirrored.workspaces == nil ? "Update OverSire on \(home) to track projects here." : "\(home) has no tracker account. Add one on \(home)."
    }

    /// "Plan · Ship": the runbooks that plan and ship an item of a project (OVERSIRE-1082). Empty when the project has neither.
    static func runbookText(_ key: String) -> String {
        let plan = PROJECTS_CFG.runbook(for: key, use: .plan), ship = PROJECTS_CFG.runbook(for: key)
        guard plan != nil || ship != nil else { return "" }
        return [plan?.name ?? "no runbook", ship?.name ?? "no runbook"].joined(separator: " · ")
    }

    private func row(_ p: ProjectSummary) -> NSView {
        let key = p.identifier.uppercased()
        let s = PROJECTS_CFG.local(key)
        var meta = ["\(ENV.trackerName(p.ref.account)) \(p.ref.workspace)"]
        meta.append(s.github.isEmpty ? "no repos" : s.github.count == 1 ? "1 repo" : "\(s.github.count) repos")
        if let root = s.orcaRoot { meta.append("Orca " + (root as NSString).abbreviatingWithTildeInPath) }
        if s.notifications != nil { meta.append("custom notifications") }
        let icon = NSImageView(image: PROJECT_ICONS.image(for: key, size: 28))
        icon.setAccessibilityElement(false)
        let name = NSStackView(h: [NSTextField.text(p.title, size: 13, weight: .medium), NSTextField.text(key, size: 11.5, color: Palette.dim, mono: true)], spacing: 6)
        var views: [NSView] = [icon, NSStackView(v: [name, NSTextField.text(meta.joined(separator: " · "), size: 11.5, color: Palette.dim)], spacing: 2), Spacer()]
        if s.muted {
            let m = Pill(.idle, text: "Muted")
            m.toolTip = "This project sends no notifications."
            views.append(m)
        }
        let runbooks = Self.runbookText(key)
        if !runbooks.isEmpty {
            let t = NSTextField.text(runbooks, size: 11.5, color: Palette.dim)
            t.toolTip = "The runbooks that plan and ship an item of \(p.title). Change them on the Work card of the project settings."
            t.setAccessibilityLabel("Runbooks: \(runbooks)")
            views.append(t)
        }
        let model = ArtifactsPopupModel(current: s.artifacts, accounts: accounts())
        let pick = PopUp(model.titles, selected: model.selected, label: "Artifacts of \(p.title)") { [weak self] i in
            guard let self, i < model.targets.count else { return }
            let to = model.targets[i]
            guard to != s.artifacts else { return }
            if let hub = (NSApp.delegate as? GHActionsBar)?.machineHub {
                ArtifactMoveConfirm.ask(project: key, title: p.title, to: to, in: self.window, hub: hub, accounts: self.accounts())
            } else {
                ArtifactMoveConfirm.set(project: key, to: to, accounts: self.accounts())
            }
        }
        pick.toolTip = "Where the new artifacts of \(key) go. A Claude target starts Claude sessions of the project with that defined account."
        views += [NSTextField.text("Artifacts go to", size: 11.5, color: Palette.dim), pick]
        let b = ActionButton("Settings ›") { [weak self] in self?.open(key) }
        b.setAccessibilityLabel("Settings of \(p.title)")
        views.append(b)
        return Row(views, height: 52, label: p.title)
    }

    // The projects of each workspace, with a check box each. A workspace check tracks all, also new ones.
    private func picker() -> NSView {
        let d = Disclosure("Track a project", id: "track-project")
        for slug in catalog.workspaces {
            let projects = PROJECTS_CFG.sorted(catalog.projects(of: slug)).filter { !$0.closed }
            let all = PROJECTS_CFG.allOf.contains(slug)
            var head: [NSView] = [NSTextField.text(slug, size: 12.5, weight: .semibold)]
            switch catalog.fetch(slug) {
            case .loading: head.append(NSTextField.text("Loading…", size: 11.5, color: Palette.dim))
            case .failed(let msg):
                let p = Pill(.bad, text: "Failed")
                p.toolTip = msg
                head.append(p)
            case .idle: head.append(NSTextField.text(all ? "All \(projects.count) · includes new projects" : "\(projects.count) projects", size: 11.5, color: Palette.dim))
            }
            head.append(Spacer())
            let t = ActionButton(all ? "Untrack all" : "Track all", style: .link) { [weak self] in self?.toggleAll(slug) }
            t.toolTip = "Track all projects of \(slug), also projects added later"
            head.append(t)
            let r = ActionButton("", symbol: "arrow.clockwise") { [weak self] in self?.catalog.refresh(slug, force: true) }
            r.setAccessibilityLabel("Refresh \(slug)")
            head.append(r)
            d.add(Row(head, height: 36, inset: 26, label: slug))
            for p in projects {
                let cb = NSButton(checkboxWithTitle: " \(p.title)  \(p.identifier)", target: self, action: #selector(toggleProject(_:)))
                cb.font = .systemFont(ofSize: 13)
                cb.state = all || PROJECTS_CFG.picked.contains(p.ref.storeKey) ? .on : .off
                cb.identifier = NSUserInterfaceItemIdentifier(p.ref.storeKey)
                cb.setAccessibilityLabel(p.title)
                if let h = catalog.holder(of: p, in: PROJECTS_CFG) {
                    cb.state = .off
                    cb.toolTip = Self.keyTaken(p, by: h)
                }
                d.add(Row([cb, Spacer()], height: 32, inset: 44, label: p.title))
            }
        }
        return d
    }

    // MARK: Changes

    private func toggleAll(_ slug: String) {
        let was = PROJECTS_CFG.allOf.contains(slug)
        PROJECTS_CFG.allOf.removeAll { $0 == slug }
        PROJECTS_CFG.picked.removeAll { $0.hasPrefix(slug + "/") }
        if !was { PROJECTS_CFG.allOf.append(slug) }
        save()
        let skipped = catalog.projects(of: slug).filter { !$0.closed }.compactMap { p in catalog.holder(of: p, in: PROJECTS_CFG).map { Self.keyTaken(p, by: $0) } }
        if !was, !skipped.isEmpty {
            AlertConfirm.tell("OverSire did not track \(skipped.count == 1 ? "1 project" : "\(skipped.count) projects") of \(slug)",
                              info: skipped.joined(separator: "\n\n"), in: window)
        }
    }

    @objc private func toggleProject(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        let slug = key.split(separator: "/").first.map(String.init) ?? key
        if sender.state == .on, let p = catalog.projects(of: slug).first(where: { $0.ref.storeKey == key }),
           let h = catalog.holder(of: p, in: PROJECTS_CFG) {
            sender.state = .off
            AlertConfirm.tell("OverSire cannot track \(p.title)", info: Self.keyTaken(p, by: h), in: window)
            return
        }
        PROJECTS_CFG = Self.toggled(PROJECTS_CFG, key: key, on: sender.state == .on, catalog: catalog)
        save()
    }

    /// Why `p` cannot be tracked: `h` holds its key.
    static func keyTaken(_ p: ProjectSummary, by h: ProjectSummary) -> String {
        let key = p.identifier.uppercased()
        return "\(p.title) (\(ENV.trackerName(p.ref.account)) \(p.ref.workspace)) has the key \(key). "
            + "OverSire tracks \(h.title) (\(ENV.trackerName(h.ref.account)) \(h.ref.workspace)) with that key already. "
            + "Two tracked projects cannot share a key. Untrack \(h.title), or change the key of one project in its tracker."
    }

    /// The config after a check box change. A project of a workspace that is picked as a whole turns the others to single picks.
    /// A project whose key another tracked project holds stays off.
    static func toggled(_ cfg: ProjectsConfig, key: String, on: Bool, catalog: ProjectCatalog) -> ProjectsConfig {
        var cfg = cfg
        let slug = key.split(separator: "/").first.map(String.init) ?? key
        if on, let p = catalog.projects(of: slug).first(where: { $0.ref.storeKey == key }), catalog.holder(of: p, in: cfg) != nil { return cfg }
        if cfg.allOf.contains(slug) {
            cfg.allOf.removeAll { $0 == slug }
            cfg.picked = cfg.picked.filter { !$0.hasPrefix(slug + "/") }
                + catalog.projects(of: slug).filter { !$0.closed && $0.ref.storeKey != key }.map(\.ref.storeKey)
        } else if on {
            if !cfg.picked.contains(key) { cfg.picked.append(key) }
        } else {
            cfg.picked.removeAll { $0 == key }
        }
        return cfg
    }

    // Saves at once, and applies the picks once after a burst of clicks.
    private func save() {
        saveConfig()
        render()
        guard !applyQueued else { return }
        applyQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.applyQueued = false
            (NSApp.delegate as? GHActionsBar)?.applyProjectSelection()
            // The home refreshes after it applies the picks.
            if MODE == .full { self?.catalog.refreshAll() }
        }
    }
}

// ─── Artifacts go to ─────────────────────────────────────────────────────────
// The popup of a project row (OVERSIRE-700): This Mac and each defined account of Claude.

/// The options of the "Artifacts go to" popup of a project row.
struct ArtifactsPopupModel: Equatable {
    var titles: [String]
    var targets: [String?]
    var selected: Int
    /// The defined accounts of Claude that the titles name.
    private(set) var accounts: [AgentAccountDef]

    /// `current`: the raw target of the setting, nil for This Mac.
    init(current: String?, accounts: [AgentAccountDef]) {
        let claude = accounts.filter { $0.harness == "claude" }.sorted { $0.id < $1.id }
        self.accounts = claude
        titles = [ArtifactTargetText.defaultTitle(current == nil ? nil : "mac", accounts: claude)]
        targets = [nil]
        for a in claude {
            titles.append(ArtifactTargetText.title(a.id, accounts: claude))
            targets.append(a.id)
        }
        if let current, current.hasPrefix("claude:"), !claude.contains(where: { $0.id == current }) {
            titles.append(ArtifactTargetText.title(current, accounts: claude))
            targets.append(current)
        }
        selected = targets.firstIndex { $0 == current } ?? 0
    }

    /// The words of a target, for the ticket panel.
    func title(for target: String) -> String { ArtifactTargetText.title(target, accounts: accounts) }
}

/// Saves the artifact target of a project, pushes it to the daemons and writes the settings row. A change from the
/// popup then asks to move the artifacts that have another target.
enum ArtifactMoveConfirm {
    /// The question of the move. Tests replace it: the answer says yes or no.
    static var question: (_ title: String, _ info: String, _ button: String, NSWindow?, _ yes: @escaping () -> Void) -> Void = { title, info, button, window, yes in
        AlertConfirm.ask(title, info: info, button: button, in: window, yes)
    }
    /// The result of the move. Tests replace it.
    static var tell: (String, String, NSWindow?) -> Void = { title, info, window in AlertConfirm.tell(title, info: info, in: window) }
    /// The event desk of the settings row.
    static var desk: () -> EventDesk = { EVENTS }

    /// Saves the target of `project`, pushes it to the daemons and writes `project.settings_changed` with the field artifacts.
    /// Gives the title of the target.
    @discardableResult
    static func set(project: String, to: String?, accounts: [AgentAccountDef], events: EventDesk? = nil, actor: EventActor = .user) -> String {
        var l = PROJECTS_CFG.local(project)
        l.artifacts = to
        PROJECTS_CFG.setLocal(project, l)
        saveConfig()
        ChangeBus.shared.post(.config())
        NotificationCenter.default.post(name: ArtifactTargetPush.changed, object: nil)
        (events ?? desk()).action(.projectSettingsChanged, item: nil, project: project, verb: "settings",
                                  "Settings of \(project) changed: artifacts",
                                  payload: ["project": .string(project), "fields": .array([.string("artifacts")])],
                                  actorType: actor.type, actor: actor.name, via: actor.via)
        return ArtifactTargetText.title(to, accounts: accounts)
    }

    /// Saves the target, then counts the artifacts of the project on each machine whose target is another one.
    /// Above 0 it asks to move them now. Yes moves on each machine and tells the moved and the kept counts; No keeps the old copies.
    static func ask(project: String, title: String, to: String?, in window: NSWindow?, hub: MachineHub, accounts: [AgentAccountDef]) {
        let label = set(project: project, to: to, accounts: accounts)
        let target = to ?? "mac"
        Task { @MainActor in
            let machines = await hub.artifacts(project: project).map { m in (client: m.client, machine: m.machine, rows: m.rows.filter { $0.target != target }) }
                .filter { !$0.rows.isEmpty }
            let count = machines.reduce(0) { $0 + $1.rows.count }
            guard count > 0 else { return }
            question("Move \(count) artifact\(count == 1 ? "" : "s") of \(title.lowercased()) to \(label) now?", "", "Move", window) {
                Task { @MainActor in
                    var moved = 0, kept = 0
                    for m in machines {
                        guard let r = try? await m.client.moveArtifacts(ArtifactMove(to: target, project: project)) else { continue }
                        moved += r.moved.count
                        kept += r.kept.count
                    }
                    var text = "Moved \(moved) artifact\(moved == 1 ? "" : "s") of \(title.lowercased()) to \(label)."
                    if kept > 0 { text += " \(kept) artifact\(kept == 1 ? "" : "s") stay\(kept == 1 ? "s" : "") where \(kept == 1 ? "it is" : "they are")." }
                    tell(text, "", window)
                }
            }
        }
    }
}

extension SettingsPage {
    static let trackerPoll = [2, 5, 10, 15, 30]

    func projects(_ b: NSStackView) {
        // A new defined account of Claude on home shows in the popup.
        data.agentCatalog.refreshIfDue()
        // The button opens the Work card: the runbooks, the agent of one session and the rule for an item with no spec (OVERSIRE-1082).
        let list = ProjectListView(catalog: data.projectCatalog, accounts: { [weak self] in self?.data.agentCatalog.accounts.accounts ?? [] }) { [weak self] key in
            self?.go(.projectSettings(key, .sessions))
        }
        list.identifier = SettingsAnchor.projects.id
        b.addFull(list)
        let poll = Segmented(Self.trackerPoll.map { "\($0) min" }, selected: Self.trackerPoll.firstIndex(of: PROJECTS_CFG.pollMinutes) ?? 1,
                             label: "Check trackers every") { [weak self] i in
            PROJECTS_CFG.pollMinutes = Self.trackerPoll[i]
            saveConfig()
            self?.app?.projectStore.restartTimer()
        }
        b.addFull(section(.refresh, [
            FieldRow("Check trackers every", note: "For workspaces without a webhook or a live stream, and when the cloud is off.", poll),
        ]))
    }
}
