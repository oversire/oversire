import Cocoa
import OverSireCore

// Settings › Agents › Agents (OVERSIRE-888): all agents in one table, an editor under the row, and the import banner.

/// What the views of the tab need.
struct AgentsEnv {
    var catalog: AgentCatalog
    var secrets: AgentSecrets
    var places: AgentPlaces
    var calls = AgentCalls.shared
    var keys: [AgentSecretKey]?
    var window: () -> NSWindow?
    /// The page builds again.
    var changed: () -> Void = { ChangeBus.shared.post(.config()) }
    /// The prices of home. nil: home keeps none.
    var prices: () -> PricesPage? = { MainActor.assumeIsolated { PRICES.page } }
    var open: (Route) -> Void = { _ in }
    /// Opens Orca on this Mac, for the warning of an agent that Orca does not list (OVERSIRE-1077). nil: Orca is not on this Mac.
    var orca: (() -> Void)? = nil
}

/// The edit in progress. A page build keeps it: the editor reads it again.
final class AgentDraft {
    static var current: AgentDraft?
    static var filter = AgentsTableModel.Filter.all

    let original: AgentDef?
    let originalScope: CatalogAgent.Scope?
    var scope: CatalogAgent.Scope
    var def: AgentDef
    var flagsText: String
    var envOpen = false
    var message: (ok: Bool, text: String)?
    var testing = false

    init(editing a: CatalogAgent) {
        original = a.def
        originalScope = a.scope
        scope = a.scope
        def = a.def
        flagsText = (a.def.flags ?? []).joined(separator: " ")
    }

    /// A new agent, or the first edit of a built-in agent.
    init(name: String = "", cli: String? = "claude") {
        original = nil
        originalScope = nil
        scope = .shared
        def = AgentDef(name: name, cli: cli)
        flagsText = ""
    }

    var isNew: Bool { original == nil }
    var id: String { (originalScope == .local ? "" : "shared/") + (original?.name ?? "") }

    var harness: String { def.cli ?? def.name }

    func setFlags(_ text: String) {
        flagsText = text
        let list = text.split(whereSeparator: \.isWhitespace).map(String.init)
        def.flags = list.isEmpty ? nil : list
    }

    /// The saved record is not the draft.
    var dirty: Bool {
        guard let original, originalScope == scope else { return true }
        return !original.sameDefinition(as: def)
    }
}

/// The table of the Agents tab and the editor under it.
final class AgentsSection: NSStackView {
    private let env: AgentsEnv
    private let model: AgentsTableModel
    private let table = NSStackView(v: [], spacing: 0)
    private var draft: AgentDraft? { AgentDraft.current }

    typealias Columns = [(title: String, width: CGFloat)]
    static let plain: Columns = [
        ("Agent", 0.17), ("Account", 0.19), ("Model", 0.12), ("Effort", 0.08), ("Mode", 0.14), ("Runs on", 0.11), ("Used by", 0.12), ("", 0.07),
    ]
    /// With the price of each agent from home.
    static let priced: Columns = [
        ("Agent", 0.15), ("Account", 0.17), ("Model", 0.11), ("Effort", 0.07), ("Mode", 0.12), ("Runs on", 0.10), ("Used by", 0.10), ("Price", 0.12), ("", 0.06),
    ]
    private let columns: Columns

    init(env: AgentsEnv, input: AgentsTableModel.Input) {
        self.env = env
        var input = input
        input.filter = AgentDraft.filter
        model = AgentsTableModel(input)
        columns = input.prices == nil ? Self.plain : Self.priced
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel("Agents")
        addFull(card(input))
        if let d = draft {
            addFull(AgentEditor(draft: d, env: env, close: { [weak self] in self?.close() }))
        }
    }
    required init(coder: NSCoder) { fatalError() }

    private func card(_ input: AgentsTableModel.Input) -> NSView {
        let c = Card(padding: 12, spacing: 8)
        let filter = Segmented(AgentsTableModel.Filter.allCases.map(\.title), selected: AgentDraft.filter.rawValue, label: "Filter agents", saves: false) { [weak self] i in
            AgentDraft.filter = AgentsTableModel.Filter(rawValue: i) ?? .all
            self?.env.changed()
        }
        let add = ActionButton("+ New agent") { [weak self] in self?.open(AgentDraft()) }
        add.setAccessibilityLabel("New agent")
        let title = NSStackView(h: [NSTextField.text("Agents", size: 13, weight: .semibold),
                                    NSTextField.text("an agent = an account + a model + an effort + flags", size: 11.5, color: Palette.mut), Spacer(), filter, add], spacing: 8)
        c.add(title)
        buildTable(input)
        c.add(table)
        c.add(NSTextField.text("Each row shows its account. Edit shows the rest of the agent.", size: 11.5, color: Palette.mut, lines: 2))
        return c
    }

    private func buildTable(_ input: AgentsTableModel.Input) {
        let head = NSStackView(h: columns.map { c in
            c.title.isEmpty ? NSTextField.text("", size: 11) : NSTextField.text(c.title, size: 11, weight: .semibold, color: Palette.mut)
        }, spacing: 10)
        head.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 4, right: 8)
        table.addFull(head)
        place(head.arrangedSubviews)
        table.addFull(line())
        if model.rows.isEmpty {
            table.addFull(Padded(NSTextField.text("No agent here. Use New agent.", size: 12, color: Palette.dim), vertical: 10, side: 8))
        }
        let byName = Dictionary(input.agents.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        for r in model.rows {
            let row = tableRow(r, input, existing: byName[r.name])
            table.addFull(row)
            place(row.stack.arrangedSubviews)
            table.addFull(line())
        }
    }

    private func line() -> NSView {
        let l = Box(fill: Palette.line, border: nil, radius: 0)
        l.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return l
    }

    // A column is a share of the table width. `layout` sets the widths: a multiplier here made the page narrow.
    private var widths: [[NSLayoutConstraint]] = []

    private func place(_ cells: [NSView]) {
        let group = zip(cells, columns).map { cell, col -> NSLayoutConstraint in
            let c = cell.widthAnchor.constraint(equalToConstant: 40)
            c.priority = .init(700)
            c.isActive = true
            return c
        }
        widths.append(group)
    }

    override func layout() {
        let inner = max(0, table.bounds.width - 16 - 70)
        for group in widths {
            for (c, col) in zip(group, columns) {
                let w = (inner * col.width).rounded(.down)
                if c.constant != w { c.constant = w }
            }
        }
        super.layout()
    }

    private func tableRow(_ r: AgentRowModel, _ input: AgentsTableModel.Input, existing: CatalogAgent?) -> Row {
        func cell(_ main: String, _ note: String? = nil, noteColor: NSColor = Palette.dim, color: NSColor = Palette.fg) -> NSView {
            let v = NSStackView(v: [NSTextField.text(main, size: 12, color: color, lines: 2)], spacing: 1)
            if let note { v.addArrangedSubview(NSTextField.text(note, size: 11, color: noteColor, lines: 2)) }
            v.setContentHuggingPriority(.init(1), for: .horizontal)
            return v
        }
        let dim = r.afterImport ? Palette.dim : Palette.fg
        var nameViews: [NSView] = [NSTextField.text(r.name, size: 12, weight: .medium, color: r.afterImport ? Palette.dim : Palette.fg)]
        if r.isDefault { nameViews.append(Chiplet("default", color: Palette.acc)) }
        if r.afterImport { nameViews.append(Chiplet("after import", color: Palette.dim)) }
        let name = NSStackView(v: [NSStackView(h: nameViews, spacing: 5)], spacing: 1)
        if let s = r.spelling { name.addArrangedSubview(NSTextField.text("⚠ spelling? \(s)", size: 11, color: Palette.warn)) }
        if r.shadowed { name.addArrangedSubview(NSTextField.text("hidden by a local agent", size: 11, color: Palette.dim)) }
        if r.scope == .local { name.addArrangedSubview(NSTextField.text("this Mac only", size: 11, color: Palette.dim)) }
        if r.orcaMissing {
            // The mark, the text and the link tell the warning: the color is not the only signal.
            var views: [NSView] = [NSTextField.text("⚠ " + r.orcaLine, size: 11, color: Palette.warn, lines: 3)]
            if let open = env.orca {
                let show = ActionButton("Show in Orca", style: .link, open)
                show.toolTip = "Orca lists an agent only when it is on in Orca Settings › Agents. Turn it on there."
                show.setAccessibilityLabel("Show in Orca: " + r.orcaLine)
                views.append(show)
            }
            name.addArrangedSubview(NSStackView(h: views, spacing: 6, align: .top))
        }
        name.setContentHuggingPriority(.init(1), for: .horizontal)
        let edit = ActionButton(r.afterImport ? "" : "Edit", style: .link) { [weak self] in self?.edit(r, existing) }
        edit.setAccessibilityLabel("Edit \(r.name)")
        edit.isHidden = r.afterImport
        var cells: [NSView] = [name, cell(r.account, r.accountNote, noteColor: r.warn ? Palette.warn : Palette.dim, color: dim),
                               cell(r.model, color: dim), cell(r.effort, color: dim), cell(r.mode, color: dim), cell(r.runsOn, color: dim),
                               cell(r.usedBy, color: r.usedBy == "—" ? Palette.dim : dim)]
        if columns.count == Self.priced.count {
            cells.append(cell(r.price, color: r.priceWarn ? Palette.warn : r.price == "—" ? Palette.dim : dim))
        }
        cells.append(edit)
        let row = Row(cells, height: 44, inset: 8, label: r.label) { [weak self] in self?.edit(r, existing) }
        row.selected = draft.map { $0.original?.name == r.name && $0.originalScope == r.scope || ($0.original == nil && $0.def.name == r.name && r.scope == nil) } ?? false
        row.isHidden = false
        if r.afterImport { row.onClick = nil }
        return row
    }

    private func edit(_ r: AgentRowModel, _ existing: CatalogAgent?) {
        if let existing, r.scope != nil {
            open(AgentDraft(editing: existing))
        } else {
            open(AgentDraft(name: r.name, cli: RuntimeConfig.baseCLI(r.name)))
        }
    }

    private func open(_ d: AgentDraft) {
        AgentDraft.current = d
        env.window()?.makeFirstResponder(nil)
        env.changed()
    }

    private func close() {
        AgentDraft.current = nil
        env.window()?.makeFirstResponder(nil)
        env.changed()
    }
}

/// The editor of one agent. A change goes to the draft. Save writes it.
final class AgentEditor: NSStackView {
    private let draft: AgentDraft
    private let env: AgentsEnv
    private let close: () -> Void
    private var observers: [NSObjectProtocol] = []
    private let status = NSStackView(v: [], spacing: 4)
    private let body = NSStackView(v: [], spacing: 12)

    static let efforts = AgentProfile.efforts

    init(draft: AgentDraft, env: AgentsEnv, close: @escaping () -> Void) {
        self.draft = draft
        self.env = env
        self.close = close
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        translatesAutoresizingMaskIntoConstraints = false
        let card = Card(padding: 12, spacing: 12, border: Palette.acc)
        card.setAccessibilityLabel("Edit \(draft.original?.name ?? "new agent")")
        card.add(body)
        addFull(card)
        build()
        observers.append(NotificationCenter.default.addObserver(forName: AgentModelBook.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.window?.firstResponder is NSTextView == false else { return }
            self.build()
        })
        if let h = draft.def.cli { AgentModelBook.shared.load(h) }
    }
    required init(coder: NSCoder) { fatalError() }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private var d: AgentDef {
        get { draft.def }
        set { draft.def = newValue }
    }
    private var local: Bool { draft.scope == .local }
    private var accounts: [AgentAccountDef] { env.catalog.accounts.accounts.filter { $0.harness == draft.harness } }
    private var account: AgentAccountDef? { d.account.flatMap { env.catalog.accounts.account($0) } }

    // MARK: Build

    private func build() {
        body.clear()
        let title = draft.isNew ? (d.name.isEmpty ? "New agent" : "New agent \(d.name)") : "Edit \(draft.original?.name ?? "")"
        let share = NSButton(checkboxWithTitle: "Share with all Macs", target: self, action: #selector(toggleShare(_:)))
        share.state = draft.scope == .shared ? .on : .off
        share.controlSize = .small
        share.font = .systemFont(ofSize: 12)
        share.isEnabled = env.places.home != nil || draft.scope == .shared
        share.setAccessibilityLabel("Share with all Macs")
        let scopeNote = NSTextField.text(draft.scope == .shared ? "On all Macs" : "This Mac only", size: 11.5, color: Palette.mut)
        // Only an agent that did not move to home has a choice (OVERSIRE-1282).
        body.addFull(NSStackView(h: [NSTextField.text(title, size: 13, weight: .semibold), Spacer()]
                                     + (draft.originalScope == .local ? [scopeNote, share] : []), spacing: 8))

        let name = ChangeField(d.name, placeholder: "claude-fast", label: "Name", mono: false)
        name.onChange = { [weak self] v in
            self?.d.name = v.trimmingCharacters(in: .whitespaces)
            self?.refreshPreview()
        }
        let nameBox = AgentUI.labeled("Name", name)
        if let s = AgentText.spelling(d.name), draft.original != nil {
            let fix = ActionButton("Rename to \(s)", style: .link) { [weak self] in
                self?.d.name = s
                self?.build()
            }
            nameBox.addArrangedSubview(fix)
        }
        let harnesses = RuntimeConfig.baseCLIs
        let harness = AgentUI.wide(PopUp(["terminal only"] + harnesses.map(AgentText.tool), selected: d.cli.flatMap { harnesses.firstIndex(of: $0) }.map { $0 + 1 } ?? 0,
                                         label: "Harness of \(d.name)") { [weak self] i in self?.setHarness(i == 0 ? nil : harnesses[i - 1]) })
        let accountBox: NSView
        if local || draft.def.cli == nil {
            let p = AgentUI.wide(PopUp(["Login of this Mac"], selected: 0, label: "Account of \(d.name)") { _ in })
            p.isEnabled = false
            accountBox = AgentUI.labeled("Account", p, note: local ? "Share the agent to use an account." : "Pick a harness to use an account.")
        } else {
            let list = accounts
            let titles = ["Login of this Mac"] + list.map(\.displayLabel)
            let sel = d.account.flatMap { id in list.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
            var items = titles
            if let id = d.account, !list.contains(where: { $0.id == id }) { items.append(id + " (missing)") }
            let p = AgentUI.wide(PopUp(items, selected: d.account != nil && sel == 0 ? items.count - 1 : sel, label: "Account of \(d.name)") { [weak self] i in
                guard let self else { return }
                self.d.account = i == 0 ? nil : (i - 1 < list.count ? list[i - 1].id : self.d.account)
                self.build()
            })
            let note = account.map { "\(AgentText.tool($0.harness)) · \($0.login == .subscription ? "subscription login" : AgentText.secretWord($0.login))" }
                ?? "\(AgentText.tool(draft.harness)) · login of this Mac"
            accountBox = AgentUI.labeled("Account", p, note: note)
        }
        let modelBox = AgentUI.labeled("Model", modelPopUp(), note: account?.models == nil ? nil : "the model map of this account")
        let modes: [AgentMode?] = [nil] + AgentMode.all.filter { m in draft.def.cli.map { AgentCommand.modeFlags(harness: $0, mode: m) != nil } ?? false }
        let modeIndex = modes.firstIndex { $0 == d.mode } ?? 0
        let mode = AgentUI.wide(PopUp(modes.map(AgentText.mode), selected: modeIndex, label: "Mode of \(d.name)") { [weak self] i in
            self?.d.mode = modes[i]
            self?.refreshPreview()
        })
        mode.isEnabled = !local
        let modeBox = AgentUI.labeled("Mode", mode, note: local ? "Share the agent to set a mode." : nil)
        body.addFull(AgentUI.columns((draft.isNew ? [nameBox, AgentUI.labeled("Harness", harness)] : [nameBox]) + [accountBox, modelBox, modeBox]))

        let profile = AgentProfile(cli: d.cli)
        if profile.hasEffort {
            let seg = Segmented(Self.efforts.map { $0.isEmpty ? "Auto" : $0 }, selected: Self.efforts.firstIndex(of: d.effort ?? "") ?? 0,
                                label: "Effort of \(d.name)", saves: false) { [weak self] i in
                self?.d.effort = Self.efforts[i].isEmpty ? nil : Self.efforts[i]
                self?.refreshPreview()
            }
            body.addFull(NSStackView(v: [NSTextField.text("Effort", size: 12), seg], spacing: 5))
        }

        let flags = ChangeField(draft.flagsText, placeholder: "--add-dir ~/notes", label: "Extra flags of \(d.name)", mono: true)
        flags.isEnabled = !local
        flags.onChange = { [weak self] v in
            self?.draft.setFlags(v)
            self?.refreshPreview()
        }
        body.addFull(AgentUI.columns([AgentUI.labeled("Extra flags", flags, note: local ? "Share the agent to add flags." : nil), AgentUI.labeled("Runs on", runsOn())]))

        body.addFull(AgentUI.preview(title: "OverSire starts", lines: [AgentUI.mono(AgentText.startLine(d))] + [envLine()] + priceLine()))
        if let link = priceLink() { body.addFull(link) }
        body.addFull(envSection())
        body.addFull(status)
        showStatus()
        body.addFull(buttons())
    }

    private func envLine() -> NSView {
        let keys = account?.envPreview().map(\.key) ?? []
        let text = keys.isEmpty ? "Env from the account: none (the login of this Mac)." : "Env from the account: \(keys.joined(separator: ", "))."
        return NSTextField.text(text, size: 11, color: Palette.mut, lines: 2)
    }

    /// The price of the saved agent, as home counts it. A new agent has none yet.
    private func priceLine() -> [NSView] {
        guard let page = env.prices(), let name = draft.original?.name else { return [] }
        let v = page.agents.first { $0.agent == name }
        let label = v?.account.flatMap { id in page.accounts.first { $0.account == id }?.label }
        return [NSTextField.text(PriceText.agentLine(v, cards: page.cards, accountLabel: label), size: 11, color: Palette.mut, lines: 3)]
    }

    private func priceLink() -> NSView? {
        guard let page = env.prices(), let name = draft.original?.name else { return nil }
        let account = page.agents.first { $0.agent == name }?.account
        let link = ActionButton("Prices ›", style: .link) { [env] in env.open(.settings(.agents, tab: .prices, anchor: account)) }
        link.setAccessibilityLabel("Open the Prices tab for \(name)")
        return NSStackView(h: [link, Spacer()], spacing: 0)
    }

    private func refreshPreview() {
        guard let box = body.arrangedSubviews.first(where: { $0.accessibilityLabel()?.hasPrefix("OverSire starts") == true }) as? Box,
              let stack = box.subviews.first as? NSStackView else { return }
        (stack.arrangedSubviews[1] as? NSTextField)?.stringValue = AgentText.startLine(d)
        box.setAccessibilityLabel("OverSire starts. " + AgentText.startLine(d))
    }

    private func setHarness(_ h: String?) {
        d.cli = h
        if let id = d.account, env.catalog.accounts.account(id)?.harness != h { d.account = nil }
        if let m = d.mode, h.map({ AgentCommand.modeFlags(harness: $0, mode: m) == nil }) ?? true { d.mode = nil }
        if !AgentProfile(cli: h).hasEffort { d.effort = nil }
        if let h { AgentModelBook.shared.load(h) }
        build()
    }

    private func modelPopUp() -> NSView {
        var ids = [""]
        var titles = ["Auto"]
        if let a = account, let m = a.models {
            for alias in AgentAccountDef.modelAliases where alias != "default" {
                if let v = m[alias] { ids.append(alias); titles.append("\(alias) (\(v))") }
            }
        }
        let list = draft.def.cli.flatMap { AgentModelBook.shared.lists[$0] }
        for m in list?.models ?? [] where !ids.contains(m.id) { ids.append(m.id); titles.append(AgentModelBook.shared.title(m)) }
        if let cur = d.model, !ids.contains(cur) { ids.append(cur); titles.append(cur) }
        if list == nil, d.cli != nil { ids.append(""); titles.append("Loading the models…") }
        titles.append("Other model id…")
        let sel = ids.firstIndex(of: d.model ?? "") ?? 0
        let p = AgentUI.wide(PopUp(titles, selected: sel, label: "Model of \(d.name)") { [weak self] i in
            guard let self else { return }
            if i == titles.count - 1 { self.otherModel(); return }
            self.d.model = ids[i].isEmpty ? nil : ids[i]
            self.refreshPreview()
        })
        p.isEnabled = d.cli != nil
        return p
    }

    private func otherModel() {
        AlertConfirm.input("Model id for \(d.name)", info: "The id that the harness takes, for example claude-opus-5-5.", value: d.model ?? "", button: "Use",
                           in: env.window()) { [weak self] id in
            self?.d.model = id
            self?.build()
        }
        build()
    }

    private func runsOn() -> NSView {
        let list = d.runsOn
        var chips: [NSView] = [ToggleChip("Any Mac", on: list == nil) { [weak self] in
            self?.d.runsOn = nil
            self?.build()
        }]
        for m in env.places.machines {
            let on = list?.contains(m.name) ?? false
            chips.append(ToggleChip(m.name, on: on) { [weak self] in
                guard let self else { return }
                var l = self.d.runsOn ?? []
                if on { l.removeAll { $0 == m.name } } else { l.append(m.name) }
                self.d.runsOn = l.isEmpty ? nil : l
                self.build()
            })
        }
        for gone in list ?? [] where !env.places.machines.contains(where: { $0.name == gone }) {
            chips.append(Chiplet("✕ \(gone): not in the group", color: Palette.bad) { [weak self] in
                guard let self else { return }
                let rest = (self.d.runsOn ?? []).filter { $0 != gone }
                self.d.runsOn = rest.isEmpty ? nil : rest
                self.build()
            })
        }
        return Wrap(chips)
    }

    private func envSection() -> NSView {
        let n = d.env.count
        let toggle = ActionButton(draft.envOpen ? "Hide env rows" : "Env rows" + (n > 0 ? " (\(n))" : "") + "…", style: .link) { [weak self] in
            self?.draft.envOpen.toggle()
            self?.build()
        }
        toggle.setAccessibilityLabel(draft.envOpen ? "Hide the env rows of \(d.name)" : "Show the env rows of \(d.name)")
        let v = NSStackView(v: [toggle], spacing: 6)
        guard draft.envOpen else { return v }
        let sid = env.secrets.scope(draft.scope)
        let name = d.name
        let ops = AgentUI.secretOps(places: env.places, keys: env.keys, scope: sid, agent: name,
                                    set: { [env] k, val in try await env.secrets.set(name, scope: self.draft.scope, key: k, value: val) },
                                    remove: { [env] k in try await env.secrets.remove(name, scope: self.draft.scope, key: k) },
                                    failed: { [weak self] what, e in self?.draft.message = (false, "OverSire could not \(what) the secret. \(e.localizedDescription)"); self?.showStatus() })
        let editor = EnvEditor(agent: name, env: d.env, inherited: env.catalog.allEnv, secrets: ops, noSecrets: AgentSecrets.Failure.noHome.localizedDescription) { [weak self] rows in
            self?.d.env = rows
        }
        v.addFull(editor)
        return v
    }

    private func buttons() -> NSView {
        let save = ActionButton("Save", style: .primary, key: "\r") { [weak self] in self?.save() }
        save.setAccessibilityLabel("Save \(d.name)")
        let dup = ActionButton("Duplicate") { [weak self] in self?.duplicate() }
        dup.isEnabled = !draft.isNew
        let test = ActionButton("Test session") { [weak self] in self?.test() }
        test.isEnabled = !draft.isNew && !draft.testing
        test.setAccessibilityLabel("Test session of \(d.name)")
        let closeB = ActionButton("Close", style: .ghost, key: "\u{1b}") { [weak self] in self?.close() }
        closeB.setAccessibilityLabel("Close the editor")
        var views: [NSView] = []
        if !draft.isNew {
            let rm = ActionButton("Remove", style: .danger) { [weak self] in self?.remove() }
            rm.setAccessibilityLabel("Remove \(d.name)")
            views = [rm]
        }
        return NSStackView(h: views + [Spacer(), closeB, dup, test, save], spacing: 8)
    }

    private func showStatus() {
        status.clear()
        if let m = draft.message { status.addFull(AgentUI.message(m.ok ? "✓" : "✕", m.text, ok: m.ok)) }
        if draft.testing { status.addFull(NSTextField.text("Test session runs…", size: 11.5, color: Palette.mut)) }
    }

    // MARK: Actions

    @objc private func toggleShare(_ b: NSButton) {
        draft.scope = b.state == .on ? .shared : .local
        if draft.scope == .local {
            d.account = nil
            d.mode = nil
            draft.setFlags("")
        }
        build()
    }

    private func save() {
        let name = d.name.trimmingCharacters(in: .whitespaces)
        guard name.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) != nil else {
            return fail("Use lowercase letters, digits and dashes in the name.")
        }
        d.name = name
        let renamed = draft.original.map { $0.name != name } ?? false
        let moved = draft.originalScope.map { $0 != draft.scope } ?? false
        if draft.isNew || renamed || moved {
            if env.catalog.agent(name, scope: draft.scope) != nil {
                return fail("An agent with the name \(name) is in this list. Use another name.")
            }
        }
        let def = d, scope = draft.scope, original = draft.original, was = draft.originalScope
        draft.message = nil
        showStatus()
        Task { @MainActor [weak self, env] in
            do {
                try await env.catalog.save(def, scope: scope)
                if let o = original, let was, renamed || moved {
                    try await env.catalog.remove(o.name, scope: was)
                }
            } catch {
                self?.fail(error.localizedDescription)
                return
            }
            let secrets = def.env.filter(\.secret).map(\.key)
            let note = moved && !secrets.isEmpty ? " Type the secret values again: \(secrets.joined(separator: ", "))." : ""
            AgentDraft.current = nil
            env.window()?.makeFirstResponder(nil)
            env.changed()
            if !note.isEmpty { AlertConfirm.tell("Type the secret values again", info: "OverSire cannot move a secret value.\(note)", in: env.window()) }
        }
    }

    private func fail(_ text: String) {
        draft.message = (false, text)
        showStatus()
    }

    private func duplicate() {
        guard let o = draft.original else { return }
        AlertConfirm.input("Duplicate \(o.name)", info: "The new agent gets the fields and the env of \(o.name). A secret row comes with no value: type it again.",
                           placeholder: o.name + "-fast", button: "Duplicate", in: env.window()) { [weak self] n in
            guard let self else { return }
            let env = self.env, scope = self.draft.originalScope ?? self.draft.scope
            Task { @MainActor in
                do {
                    try await env.catalog.duplicate(o.name, scope: scope, as: n)
                    if let copy = env.catalog.agents.first(where: { $0.name == n }) { AgentDraft.current = AgentDraft(editing: copy) }
                } catch {
                    return AlertConfirm.tell("OverSire cannot make \(n)", info: error.localizedDescription, in: env.window())
                }
                env.changed()
            }
        }
    }

    private func remove() {
        guard let o = draft.original, let scope = draft.originalScope else { return }
        AlertConfirm.ask("Remove \(o.name)?", info: scope == .shared ? "All your Macs lose \(o.name)." : "This Mac loses \(o.name).",
                         button: "Remove", critical: true, in: env.window()) { [env] in
            Task { @MainActor in
                do { try await env.catalog.remove(o.name, scope: scope) } catch {
                    return AlertConfirm.tell("OverSire cannot remove \(o.name)", info: error.localizedDescription, in: env.window())
                }
                AgentDraft.current = nil
                env.changed()
            }
        }
    }

    private func test() {
        guard let o = draft.original else { return }
        guard !draft.dirty else { return fail("Save the agent first. The test runs the saved agent.") }
        draft.testing = true
        draft.message = nil
        showStatus()
        let calls = env.calls
        Task { @MainActor [weak self] in
            var msg: (Bool, String)
            do {
                msg = AgentText.testLine(try await calls.test(o.name))
            } catch {
                msg = (false, DaemonClient.reason(error))
            }
            guard let self else { return }
            self.draft.testing = false
            self.draft.message = msg
            self.showStatus()
            self.refreshButtons()
        }
    }

    private func refreshButtons() {
        guard let row = body.arrangedSubviews.last as? NSStackView else { return }
        for case let b as ActionButton in row.arrangedSubviews where b.title == "Test session" { b.isEnabled = !draft.testing }
    }
}

// MARK: Import banner and sheet

/// The banner of the scripts on this Mac that set an account outside OverSire.
final class ImportBanner: Box {
    init(plan: [ImportScript], env: AgentsEnv) {
        super.init(fill: Palette.panel, border: Palette.warn, radius: 8)
        let names = plan.map(\.script)
        let n = names.count
        let tokens = plan.filter { $0.login == .oauth }.map(\.script)
        let keys = plan.filter { $0.login != .oauth }.map(\.script)
        var detail: [String] = []
        if !tokens.isEmpty { detail.append("\(tokens.map { "**\($0)**" }.joined(separator: ", ")) (OAuth token\(tokens.count == 1 ? "" : "s"))") }
        if !keys.isEmpty {
            let hosts = Set(plan.filter { $0.login != .oauth }.compactMap { $0.baseUrl.flatMap { URLComponents(string: $0)?.host } })
            let what = hosts.count == 1 ? "\(hosts.first!) base URL and key" : "API key"
            detail.append("\(keys.map { "**\($0)**" }.joined(separator: ", ")) (\(what))")
        }
        let text = "\(n) command\(n == 1 ? "" : "s") on this Mac set an account outside OverSire: " + detail.joined(separator: " and ")
            + ". Make accounts from them, and OverSire keeps the secrets on home."
        let label = NSTextField(labelWithAttributedString: Self.bold(text))
        label.maximumNumberOfLines = 3
        label.lineBreakMode = .byWordWrapping
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let a = Set(plan.map(\.account)).count
        let go = ActionButton("Import \(a) account\(a == 1 ? "" : "s")…", style: .primary) { [weak self] in
            self?.present(plan, env)
        }
        go.setAccessibilityLabel("Import \(a) accounts from the wrapper scripts")
        let mark = NSTextField.text("⚠", size: 13, weight: .bold, color: Palette.warn)
        let row = NSStackView(h: [mark, label, go], spacing: 10, align: .centerY)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Warning: " + text.replacingOccurrences(of: "**", with: ""))
        identifier = SettingsAnchor.importAccounts.id
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The text with the **words** in bold.
    static func bold(_ s: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (i, part) in s.components(separatedBy: "**").enumerated() {
            out.append(NSAttributedString(string: part, attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: i % 2 == 1 ? .bold : .regular), .foregroundColor: Palette.fg,
            ]))
        }
        return out
    }

    func present(_ plan: [ImportScript], _ env: AgentsEnv) {
        ImportSheet(plan: plan, env: env).present()
    }
}

/// The sheet of the import. It lists names and env keys, never a value.
final class ImportSheet: NSObject {
    private let plan: [ImportScript]
    private let env: AgentsEnv
    private var boxes: [NSButton] = []
    private let agents = NSButton(checkboxWithTitle: "Make an agent for each script", target: nil, action: nil)

    init(plan: [ImportScript], env: AgentsEnv) {
        self.plan = plan
        self.env = env
    }

    /// The lines of the plan, for the sheet and the tests.
    static func lines(_ p: ImportScript) -> String {
        var parts = ["\(p.script) → \(p.account)", AgentText.secretWord(p.login)]
        if let u = p.baseUrl, let h = URLComponents(string: u)?.host { parts.append(h) }
        let keys = ([p.secretKey].compactMap { $0 } + p.envKeys + p.secretEnvKeys).filter { !$0.isEmpty }
        if !keys.isEmpty { parts.append("keys " + Array(Set(keys)).sorted().joined(separator: ", ")) }
        if let a = p.agent { parts.append("agent \(a)") }
        return parts.joined(separator: " · ")
    }

    var accessory: NSView {
        boxes = plan.map { p in
            let b = NSButton(checkboxWithTitle: Self.lines(p), target: nil, action: nil)
            b.state = .on
            b.font = .systemFont(ofSize: 12)
            b.setAccessibilityLabel("Import \(p.script)")
            return b
        }
        agents.state = plan.contains { $0.agent != nil } ? .on : .off
        agents.font = .systemFont(ofSize: 12)
        let stack = NSStackView(v: boxes + [agents], spacing: 6)
        stack.frame = NSRect(x: 0, y: 0, width: 680, height: CGFloat(boxes.count + 1) * 22)
        stack.translatesAutoresizingMaskIntoConstraints = true
        return stack
    }

    func present() {
        let view = accessory
        AlertConfirm.show(.init(title: "Import accounts from \(plan.count) script\(plan.count == 1 ? "" : "s")",
                                info: "OverSire reads the scripts and keeps the secrets on the home daemon. The scripts stay as they are.",
                                buttons: ["Import", "Cancel"], accessory: view), in: env.window()) { [weak self] a in
            guard a.button == 0, let self else { return }
            self.run()
        }
    }

    private func run() {
        let chosen = zip(plan, boxes).filter { $0.1.state == .on }.map(\.0.script)
        guard !chosen.isEmpty else { return }
        let req = AgentAccountImportRequest(from: chosen, dryRun: false, agents: agents.state == .on)
        let calls = env.calls
        let window = env.window()
        let changed = env.changed
        Task { @MainActor in
            do {
                let r = try await calls.importer(req)
                var text = "Imported \(r.accounts.count) account\(r.accounts.count == 1 ? "" : "s"), \(r.agents.count) agent\(r.agents.count == 1 ? "" : "s") and \(r.secrets.count) secret\(r.secrets.count == 1 ? "" : "s")."
                if !r.failed.isEmpty { text += " Failed: " + r.failed.map { "\($0.script) (\($0.error))" }.joined(separator: ", ") + "." }
                ImportScan.shared.reset()
                AgentKeyCache.load(env.secrets, force: true)
                AlertConfirm.show(.init(title: r.failed.isEmpty ? "Import done" : "Import done with errors", info: text), in: window)
            } catch {
                AlertConfirm.tell("OverSire could not import", info: DaemonClient.reason(error), in: window)
            }
            ImportScan.shared.scanIfDue(calls, force: true)
            changed()
        }
    }
}
