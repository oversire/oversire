import Cocoa
import OverSireCore

// Settings › Agents › Accounts (OVERSIRE-888): the cards of the accounts, the editor and the limit steps.

/// The edit in progress. A page build keeps it.
final class AccountDraft {
    static var current: AccountDraft?

    let original: AgentAccountDef?
    var def: AgentAccountDef
    /// The label that the person types. The id comes from it for a new account.
    var name: String
    /// A new secret value. It goes to home after the account saves. It never goes to the config.
    var secret = ""
    var replacing = false
    var message: (ok: Bool, text: String)?
    var checking = false

    init(editing a: AgentAccountDef) {
        original = a
        def = a
        name = a.label ?? ""
    }

    init(harness: String = "claude", provider: AgentProvider = .anthropic, login: AgentAccountLogin = .subscription, name: String = "") {
        original = nil
        self.name = name
        def = AgentAccountDef(id: "", harness: harness, provider: provider, login: login)
    }

    var isNew: Bool { original == nil }

    /// "claude:btd" for a new account from its name, else the id of the saved one.
    var id: String? { original?.id ?? AgentText.accountID(harness: def.harness, name: name) }
}

/// The Accounts tab: a grid of cards and an editor under it.
final class AccountsSection: NSStackView {
    private let env: AgentsEnv
    private let model: AccountsModel

    init(env: AgentsEnv, input: AccountsModel.Input, observed: [AgentAccount]) {
        self.env = env
        model = AccountsModel(input)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        translatesAutoresizingMaskIntoConstraints = false
        identifier = SettingsAnchor.agentAccounts.id
        let add = ActionButton("+ New account", style: .primary) { [weak self] in self?.open(AccountDraft()) }
        add.setAccessibilityLabel("New account")
        let intro = NSTextField.text("An account says how a harness logs in and where its calls go. Secrets stay on the home daemon and go to the harness process on start, never in the command line.",
                                     size: 12.5, color: Palette.mut, lines: 3)
        intro.setContentHuggingPriority(.init(1), for: .horizontal)
        intro.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        addFull(NSStackView(h: [intro, add], spacing: 12, align: .top))
        let cards = model.cards.map { card($0, input.accounts, observed) }
        if cards.isEmpty {
            addFull(EmptyNote("No account yet. A harness with no account uses the login of each Mac.", symbol: "person.crop.circle"))
        } else {
            addFull(CardGrid(cards, minWidth: 280))
        }
        if let d = AccountDraft.current {
            addFull(AccountEditor(draft: d, env: env, close: { [weak self] in self?.close() }))
        }
    }
    required init(coder: NSCoder) { fatalError() }

    private func card(_ m: AccountCardModel, _ accounts: [AgentAccountDef], _ observed: [AgentAccount]) -> NSView {
        let title = NSTextField.text(m.title, size: 13, weight: .semibold)
        var head: [NSView] = [title]
        if let b = m.badge { head.append(Chiplet(b, color: m.isPending ? Palette.warn : Palette.mut)) }
        head.append(Spacer())
        head.append(Chiplet(m.chip, color: Palette.mut))
        var views: [NSView] = [NSStackView(h: head, spacing: 6)]
        for l in m.lines {
            let key = NSTextField.text(l.key, size: 11, color: Palette.dim)
            let value = NSTextField.text(l.value, size: 12, color: l.warn ? Palette.warn : Palette.fg, lines: 2)
            views.append(NSStackView(v: [key, value], spacing: 1))
        }
        let body = NSStackView(v: views, spacing: 6)
        body.setContentHuggingPriority(.init(1), for: .horizontal)
        let selected: Bool
        if case .defined(let id) = m.kind { selected = AccountDraft.current?.original?.id == id } else { selected = false }
        let row = Row([body], height: 60, inset: 12, label: m.label) { [weak self] in self?.tap(m, accounts, observed) }
        row.restFill = Palette.panel
        row.restBorder = selected ? Palette.acc : Palette.line
        row.borderWidth = selected ? 2 : 1
        row.radius = 10
        if m.isPending { return DashedBox.around(row, inset: 0) }
        return row
    }

    private func tap(_ m: AccountCardModel, _ accounts: [AgentAccountDef], _ observed: [AgentAccount]) {
        switch m.kind {
        case .defined(let id):
            if let a = accounts.first(where: { $0.id == id }) { open(AccountDraft(editing: a)) }
        case .pending(let script):
            if let p = ImportScan.shared.plan.first(where: { $0.script == script }) { ImportSheet(plan: [p], env: env).present() }
        case .observed(let id):
            guard let o = observed.first(where: { $0.id.rawValue == id }) else { return }
            open(AccountDraft(harness: o.harness, provider: o.harness == "codex" ? .openai : .anthropic, login: AgentText.defined(o.login),
                              name: o.plan ?? ""))
        }
    }

    private func open(_ d: AccountDraft) {
        AccountDraft.current = d
        env.window()?.makeFirstResponder(nil)
        env.changed()
    }

    private func close() {
        AccountDraft.current = nil
        env.window()?.makeFirstResponder(nil)
        env.changed()
    }
}

extension AccountCardModel {
    var isPending: Bool { if case .pending = kind { return true } else { return false } }
}

/// The editor of one account. A change goes to the draft. Save writes it.
final class AccountEditor: NSStackView {
    private let draft: AccountDraft
    private let env: AgentsEnv
    private let close: () -> Void
    private let body = NSStackView(v: [], spacing: 12)
    private let status = NSStackView(v: [], spacing: 4)
    private let previewHolder = NSStackView(v: [], spacing: 0)

    static let providers: [AgentProvider] = [.anthropic, .bedrock, .vertex, .openrouter, .zai, .custom]
    static let logins: [AgentAccountLogin] = [.subscription, .oauth, .apiKey]
    static let loginTitles = ["Subscription login of the Mac", "OAuth token", "API key"]

    init(draft: AccountDraft, env: AgentsEnv, close: @escaping () -> Void) {
        self.draft = draft
        self.env = env
        self.close = close
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        translatesAutoresizingMaskIntoConstraints = false
        let card = Card(padding: 12, spacing: 12, border: Palette.acc)
        card.borderWidth = 2
        card.add(body)
        card.setAccessibilityLabel("Edit account")
        addFull(card)
        build()
    }
    required init(coder: NSCoder) { fatalError() }

    private var d: AgentAccountDef {
        get { draft.def }
        set { draft.def = newValue }
    }
    private var harnessTitle: String { AgentText.tool(d.harness) }
    private var secretOnHome: AgentSecretKey? {
        guard let id = draft.original?.id, let k = d.secretKey else { return nil }
        return env.keys?.first { $0.scope == AgentSecrets.accountScope && $0.agent == id && $0.key == k }
    }

    // MARK: Build

    private func build() {
        body.clear()
        let title = draft.isNew ? "New account" : "Edit \(draft.original?.displayLabel ?? "")"
        let nameText = NSTextField.text(title, size: 13, weight: .semibold)
        var head: [NSView] = [nameText]
        if let s = draft.original?.importedFrom {
            head.append(NSTextField.text("imported from \(s)", size: 11.5, color: Palette.mut))
        }
        body.addFull(NSStackView(h: head, spacing: 8))

        let name = ChangeField(draft.name, placeholder: "Personal", label: "Name of the account", mono: false)
        name.onChange = { [weak self] v in
            self?.draft.name = v
            self?.d.label = v.trimmingCharacters(in: .whitespaces).isEmpty ? nil : v.trimmingCharacters(in: .whitespaces)
            self?.refreshPreview()
        }
        name.onReturn = { [weak self] in self?.save() }
        let nameBox = AgentUI.labeled("Name", name)
        if let id = draft.id { nameBox.addArrangedSubview(NSTextField.text("id " + id, size: 11, color: Palette.dim, mono: true)) }

        let harnesses = RuntimeConfig.baseCLIs
        let harness = AgentUI.wide(PopUp(harnesses.map(AgentText.tool), selected: harnesses.firstIndex(of: d.harness) ?? 0,
                                         label: "Harness of the account") { [weak self] i in
            guard let self else { return }
            self.d.harness = harnesses[i]
            if self.d.harness == "codex", self.d.provider != .openai, self.d.provider != .custom { self.d.provider = .openai }
            if self.d.harness != "codex", self.d.provider == .openai { self.d.provider = .anthropic }
            self.d.secretKey = self.d.login == .subscription ? nil : AgentText.secretKey(harness: self.d.harness, login: self.d.login, provider: self.d.provider)
            self.build()
        })
        harness.isEnabled = draft.isNew

        let provs = d.harness == "codex" ? [AgentProvider.openai, .custom] : Self.providers
        let prov = AgentUI.wide(PopUp(provs.map { AgentText.provider($0, harness: d.harness) }, selected: provs.firstIndex(of: d.provider) ?? 0,
                                      label: "Provider of the account") { [weak self] i in
            guard let self else { return }
            let old = self.d.provider
            let p = provs[i]
            self.d.provider = p
            if let u = AgentProvider.presets[p]?.baseUrl, self.d.baseUrl == nil || AgentProvider.presets[old]?.baseUrl == self.d.baseUrl { self.d.baseUrl = u }
            else if AgentProvider.presets[p]?.baseUrl == nil, AgentProvider.presets[old]?.baseUrl == self.d.baseUrl { self.d.baseUrl = nil }
            if self.d.login != .subscription, let k = AgentText.secretKey(harness: self.d.harness, login: self.d.login, provider: p),
               self.d.secretKey == nil || self.d.secretKey == AgentText.secretKey(harness: self.d.harness, login: self.d.login, provider: old) {
                self.d.secretKey = k
            }
            self.build()
        })
        let url = ChangeField(d.baseUrl ?? "", placeholder: d.provider == .anthropic ? "Anthropic (default)" : "https://", label: "Base URL of the account", mono: true)
        url.onChange = { [weak self] v in
            let t = v.trimmingCharacters(in: .whitespaces)
            self?.d.baseUrl = t.isEmpty ? nil : t
            self?.refreshPreview()
        }
        body.addFull(AgentUI.columns([nameBox, AgentUI.labeled("Harness", harness), AgentUI.labeled("Provider", prov), AgentUI.labeled("Base URL", url)]))

        body.addFull(loginRadios())
        if d.login != .subscription { body.addFull(secretRow()) } else { body.addFull(modelsAndEnv(secret: nil)) }

        body.addFull(previewHolder)
        refreshPreview()
        body.addFull(status)
        showStatus()
        body.addFull(buttons())
    }

    private func loginRadios() -> NSView {
        let buttons = zip(Self.logins, Self.loginTitles).map { login, title -> NSButton in
            let b = NSButton(radioButtonWithTitle: title, target: self, action: #selector(pickLogin(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(login.rawValue)
            b.state = d.login == login ? .on : .off
            b.font = .systemFont(ofSize: 12)
            b.setAccessibilityLabel("Login: \(title)")
            return b
        }
        return NSStackView(v: [NSTextField.text("Login", size: 12), NSStackView(h: buttons, spacing: 18)], spacing: 5)
    }

    @objc private func pickLogin(_ b: NSButton) {
        guard let raw = b.identifier?.rawValue else { return }
        let l = AgentAccountLogin(rawValue: raw)
        d.login = l
        d.secretKey = l == .subscription ? nil : (d.secretKey.flatMap { $0.isEmpty ? nil : $0 } ?? AgentText.secretKey(harness: d.harness, login: l, provider: d.provider))
        if l == .oauth || l == .apiKey, let k = AgentText.secretKey(harness: d.harness, login: l, provider: d.provider), draft.isNew || draft.original?.login != l { d.secretKey = k }
        draft.secret = ""
        draft.replacing = false
        build()
    }

    private func secretRow() -> NSView {
        let word = AgentText.secretWord(d.login)
        let onHome = secretOnHome
        let caption = NSTextField.text("\(word) · on home", size: 12)
        let value: NSView
        if let k = onHome, !draft.replacing {
            let shown = NSTextField.text("••••••••••••  set \(AccountsModel.day(k.setAt))", size: 12, color: Palette.mut, mono: true)
            let replace = ActionButton("Replace", style: .link) { [weak self] in
                self?.draft.replacing = true
                self?.build()
            }
            replace.setAccessibilityLabel("Replace the \(word.lowercased())")
            value = NSStackView(h: [shown, replace], spacing: 8)
        } else {
            let f = SecretField(placeholder: env.places.home == nil ? "No home daemon" : "Paste the \(word.lowercased())", label: "\(word) value")
            f.stringValue = draft.secret
            f.isEnabled = env.places.home != nil
            f.onChange = { [weak self] v in self?.draft.secret = v }
            f.onReturn = { [weak self] in self?.save() }
            value = f
        }
        let key = ChangeField(d.secretKey ?? "", placeholder: "ANTHROPIC_API_KEY", label: "Env key of the \(word.lowercased())", mono: true)
        key.onChange = { [weak self] v in
            self?.d.secretKey = v.trimmingCharacters(in: .whitespaces)
            self?.refreshPreview()
        }
        let secretBox = NSStackView(v: [caption, value, NSTextField.text("Env key", size: 11, color: Palette.dim), key], spacing: 4)
        if env.places.home == nil {
            secretBox.addArrangedSubview(NSTextField.text("▲ " + AgentSecrets.Failure.noHome.localizedDescription, size: 11, color: Palette.warn, lines: 3))
        }
        return modelsAndEnv(secret: secretBox)
    }

    private func modelsAndEnv(secret: NSView?) -> NSView {
        var map = d.models ?? [:]
        let aliases = d.harness == "claude" ? AgentAccountDef.modelAliases : ["default"]
        var fields: [NSView] = []
        for a in aliases {
            let f = ChangeField(map[a] ?? "", placeholder: a == "default" ? "auto" : a, label: "Model for \(a)", mono: true)
            f.onChange = { [weak self] v in
                let t = v.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { map[a] = nil } else { map[a] = t }
                self?.d.models = map.isEmpty ? nil : map
                self?.refreshPreview()
            }
            let cap = NSTextField.text(a, size: 11, color: Palette.dim)
            fields.append(NSStackView(v: [cap, f], spacing: 2))
        }
        let models = NSStackView(v: [NSTextField.text("Model map", size: 12), AgentUI.columns(fields, spacing: 6),
                                     NSTextField.text("The model ids that the provider takes. Empty: the default of the harness.", size: 11, color: Palette.dim, lines: 2)], spacing: 4)
        let envBox = envEditor()
        var cols: [NSView] = []
        if let secret { cols.append(secret) }
        cols += [models]
        let row = AgentUI.columns(cols)
        let machines = machinesPicker()
        let last = priceBox().map { AgentUI.columns([machines, $0]) } ?? machines
        return NSStackView(v: [row, NSStackView(v: [NSTextField.text("Extra env", size: 12), envBox], spacing: 4), last], spacing: 12)
    }

    private func envEditor() -> NSView {
        let id = draft.id ?? "new"
        let ops = AgentUI.secretOps(places: env.places, keys: env.keys, scope: AgentSecrets.accountScope, agent: id,
                                    set: { [env] k, v in try await env.secrets.set(account: id, key: k, value: v) },
                                    remove: { [env] k in try await env.secrets.remove(account: id, key: k) },
                                    failed: { [weak self] what, e in self?.fail("OverSire could not \(what) the secret. \(e.localizedDescription)") })
        return EnvEditor(agent: id, env: d.env, secrets: draft.isNew ? nil : ops,
                         noSecrets: draft.isNew ? "Save the account first. Then a secret row can take a value." : AgentSecrets.Failure.noHome.localizedDescription) { [weak self] rows in
            self?.d.env = rows
            self?.refreshPreview()
        }
    }

    /// The price of a saved account, read only. The Prices tab sets it.
    private func priceBox() -> NSView? {
        guard let page = env.prices(), !draft.isNew, let id = draft.id else { return nil }
        let value = NSTextField.text(PriceText.summary(page.accounts.first { $0.account == id }?.pricing, cards: page.cards), size: 12, lines: 2)
        let box = Box(fill: Palette.raise, border: Palette.line, radius: 6)
        let pad = NSStackView(v: [value], spacing: 0)
        pad.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        box.addSubview(pad)
        NSLayoutConstraint.activate([
            pad.leadingAnchor.constraint(equalTo: box.leadingAnchor), pad.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            pad.topAnchor.constraint(equalTo: box.topAnchor), pad.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        box.setAccessibilityElement(true)
        box.setAccessibilityLabel("Price of the account. " + value.stringValue)
        let link = ActionButton("Set on the Prices tab ›", style: .link) { [env] in env.open(.settings(.agents, tab: .prices, anchor: id)) }
        link.setAccessibilityLabel("Set the price of the account on the Prices tab")
        let v = AgentUI.labeled("Price", box)
        v.addArrangedSubview(link)
        return v
    }

    private func machinesPicker() -> NSView {
        let names = env.places.machines.map(\.name)
        var items = ["All Macs of the group"] + names
        var sel = 0
        if let m = d.machines {
            if m.count == 1, let i = names.firstIndex(of: m[0]) { sel = i + 1 } else {
                items.append(m.joined(separator: ", "))
                sel = items.count - 1
            }
        }
        let p = AgentUI.wide(PopUp(items, selected: sel, label: "Machines of the account") { [weak self] i in
            guard let self else { return }
            if i == 0 { self.d.machines = nil } else if i <= names.count { self.d.machines = [names[i - 1]] }
        })
        p.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        return AgentUI.labeled("Machines", p)
    }

    private func refreshPreview() {
        previewHolder.clear()
        let rows = d.envPreview()
        var lines: [NSView] = []
        for r in rows {
            let v = r.secret || (r.from == .login) ? "«secret from home»" : (r.value ?? "")
            lines.append(AgentUI.mono("\(r.key)=\(v)", color: r.secret || r.from == .login ? Palette.mut : Palette.fg))
        }
        if lines.isEmpty { lines = [NSTextField.text("None: the login of each Mac.", size: 12, color: Palette.mut)] }
        previewHolder.addFull(AgentUI.preview(title: "The env OverSire gives \(harnessTitle) for this account", lines: lines))
    }

    private func buttons() -> NSView {
        let save = ActionButton("Save", style: .primary, key: "\r") { [weak self] in self?.save() }
        save.setAccessibilityLabel("Save the account")
        let check = ActionButton("Check login") { [weak self] in self?.check() }
        check.isEnabled = !draft.isNew && !draft.checking
        check.setAccessibilityLabel("Check the login of the account")
        let closeB = ActionButton("Close", style: .ghost, key: "\u{1b}") { [weak self] in self?.close() }
        closeB.setAccessibilityLabel("Close the editor")
        var views: [NSView] = []
        if !draft.isNew {
            let rm = ActionButton("Remove", style: .danger) { [weak self] in self?.remove() }
            rm.setAccessibilityLabel("Remove the account")
            views = [rm]
        }
        return NSStackView(h: views + [Spacer(), closeB, check, save], spacing: 8)
    }

    private func showStatus() {
        status.clear()
        if let m = draft.message { status.addFull(AgentUI.message(m.ok ? "✓" : "✕", m.text, ok: m.ok)) }
        if draft.checking { status.addFull(NSTextField.text("Check runs…", size: 11.5, color: Palette.mut)) }
    }

    private func fail(_ text: String) {
        draft.message = (false, text)
        showStatus()
    }

    // MARK: Actions

    private func save() {
        guard let id = draft.id else { return fail("Type a name with letters or digits. The id of the account comes from it.") }
        var a = d
        a.id = id
        a.label = draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : draft.name.trimmingCharacters(in: .whitespaces)
        if a.login == .subscription { a.secretKey = nil } else if a.secretKey?.isEmpty ?? true { a.secretKey = AgentText.secretKey(harness: a.harness, login: a.login, provider: a.provider) }
        if a.baseUrl?.isEmpty ?? false { a.baseUrl = nil }
        if draft.isNew, env.catalog.accounts.account(id) != nil { return fail("An account with the id \(id) is in the list. Use another name.") }
        let value = draft.secret
        let key = a.secretKey
        let old = draft.original
        let secrets = env.secrets
        let window = env.window()
        let changed = env.changed
        let catalog = env.catalog
        draft.message = nil
        showStatus()
        Task { @MainActor [weak self] in
            do {
                try await catalog.accounts.save(a)
            } catch {
                self?.fail(error.localizedDescription)
                return
            }
            AccountDraft.current = nil
            window?.makeFirstResponder(nil)
            if !value.isEmpty, let key {
                do {
                    try await secrets.set(account: id, key: key, value: value)
                    if let old, let ok = old.secretKey, ok != key { try? await secrets.remove(account: id, key: ok) }
                    AgentKeyCache.load(secrets, force: true)
                } catch {
                    AlertConfirm.tell("The account is saved, but the secret did not reach home", info: error.localizedDescription, in: window)
                }
            }
            changed()
        }
    }

    private func check() {
        guard let id = draft.original?.id else { return }
        draft.checking = true
        draft.message = nil
        showStatus()
        let calls = env.calls
        Task { @MainActor [weak self] in
            var msg: (Bool, String)
            do {
                msg = AgentText.checkLine(try await calls.check(id))
            } catch {
                msg = (false, DaemonClient.reason(error))
            }
            guard let self else { return }
            self.draft.checking = false
            self.draft.message = msg
            self.showStatus()
        }
    }

    private func remove() {
        guard let o = draft.original else { return }
        let agents = env.catalog.accounts.agents(of: o.id)
        if !agents.isEmpty {
            return fail("\(agents.count == 1 ? "The agent" : "The agents") \(agents.joined(separator: ", ")) use\(agents.count == 1 ? "s" : "") this account. Change \(agents.count == 1 ? "it" : "them") first.")
        }
        AlertConfirm.ask("Remove \(o.displayLabel)?", info: "OverSire also removes its secrets from home. The login of a Mac stays.",
                         button: "Remove", critical: true, in: env.window()) { [weak self] in
            guard let self else { return }
            let env = self.env
            Task { @MainActor [weak self] in
                do {
                    try await env.catalog.accounts.remove(o.id)
                } catch {
                    self?.fail(error.localizedDescription)
                    return
                }
                try? await env.secrets.drop(account: o.id)
                AccountDraft.current = nil
                env.changed()
            }
        }
    }
}

// MARK: Limit steps

extension SettingsPage {
    /// The last refusal of the home daemon for the Limit steps row.
    static var levelsError: String?

    // The Warn and High steps of the agent accounts. They live on the home daemon, so all Macs use them.
    func limitSteps(_ b: NSStackView) {
        let book = LIMITS
        if book.status == .idle { book.refreshSoon() }
        let levels = book.page?.levels ?? .defaults
        let warn = LimitsBook.steps(LimitsBook.warnSteps, keeping: levels.warnAt)
        let high = LimitsBook.steps(LimitsBook.highSteps, keeping: levels.highAt)
        let home = book.page?.home?.rawValue
        var note: String
        if book.page != nil {
            note = "The Limits tab marks an account at these levels. All Macs use them" + (home.map { " (kept on \($0))." } ?? ".")
        } else if book.status == .idle || book.status == .loading {
            note = "OverSire reads the steps from the home daemon."
        } else {
            note = book.status.text ?? ""
        }
        if let e = Self.levelsError { note = "▲ " + e }
        let enabled = book.page != nil
        func set(warnAt: Int, highAt: Int) {
            Task { @MainActor [weak self] in
                Self.levelsError = await book.setLevels(warnAt: warnAt, highAt: highAt)
                self?.reloadSoon()
            }
        }
        let warnPick = PopUp(warn.map { "\($0)%" }, selected: warn.firstIndex(of: levels.warnAt) ?? 0, label: "Warn at") { i in
            set(warnAt: warn[i], highAt: levels.highAt)
        }
        let highPick = PopUp(high.map { "\($0)%" }, selected: high.firstIndex(of: levels.highAt) ?? 0, label: "High at") { i in
            set(warnAt: levels.warnAt, highAt: high[i])
        }
        warnPick.isEnabled = enabled
        highPick.isEnabled = enabled
        let text = TwoLine("Levels", subView: NSTextField.text(note, size: 11.5, color: Palette.dim, lines: 2))
        text.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        b.addArrangedSubview(AlertsWatch(LimitsBook.changed) { [weak self] in self?.reloadSoon() })
        b.addFull(section(.limits, [
            Row([text, Spacer(),
                 NSTextField.text("▲ Warn at", size: 12, color: Palette.mut), warnPick,
                 NSTextField.text("◆ High at", size: 12, color: Palette.mut), highPick],
                height: 52, label: "Levels"),
        ]))
    }

    func accountsTab(_ b: NSStackView) {
        let env = agentsEnv
        AgentKeyCache.load(data.agentSecrets)
        ImportScan.shared.scanIfDue(env.calls)
        homeDefsWatch(b)
        let observed = LIMITS.page?.accounts ?? []
        let input = AccountsModel.Input(accounts: data.agentCatalog.accounts.accounts, agents: data.agentCatalog.agents, observed: observed,
                                        plan: ImportScan.shared.plan, keys: AgentKeyCache.keys, prices: PRICES.page)
        b.addFull(AccountsSection(env: env, input: input, observed: observed))
        limitSteps(b)
    }
}
