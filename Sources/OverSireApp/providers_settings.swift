import Cocoa
import OverSireCore
import OverSireSync

// Settings › Accounts and sync: the accounts of each layer. The home daemon holds them: the page shows the rows of
// `vendorAccount.list` and sends each change to it. The form comes from the ConfigField list of the provider descriptor.
final class ProvidersForm {
    /// The last read of the accounts, and why the last one failed.
    var rows: [VendorAccountRow] = []
    var failure: String?
    /// The ids of the accounts with a check that runs, and with a check that the page started one time.
    var checking: Set<String> = []
    var checked: Set<String> = []
    /// The layer whose "Add account" is open, the provider and the account that the form edits.
    var layer: Layer?
    var provider: ProviderID?
    var editing: VendorAccountRow?
    var values: [String: String] = [:]
    var status: (text: String, error: Bool)?
    var testing = false
    var fields: [String: NSControl] = [:]

    func close() {
        layer = nil
        provider = nil
        editing = nil
        values = [:]
        status = nil
        fields = [:]
    }

    /// Reads the controls into `values`, so a rebuild keeps what the user typed.
    func keep() {
        for (k, c) in fields {
            if let p = c as? NSPopUpButton { values[k] = p.titleOfSelectedItem ?? "" }
            else { values[k] = c.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }
}

extension VendorAccountRow {
    /// `id` is <provider>:<id>.
    var account: AccountID { AccountID(provider: ProviderID(rawValue: provider), id: String(id.dropFirst(provider.count + 1))) }
}

extension SettingsPage {
    static let providersForm = ProvidersForm()
    private var form: ProvidersForm { SettingsPage.providersForm }

    static let layerInfo: [(Layer, String, String)] = [
        (.tracker, "Tracker", "Items, projects and comments"),
        (.codeHost, "Code host", "Repos, branches and pull requests"),
        (.ci, "CI", "Runs and logs"),
    ]

    /// The features that the UI hides without the capability.
    static let features: [(String, Capability)] = [
        ("Intake tab and intake triage", .intake), ("Item timeline", .timeline), ("Sub-items", .subItems),
        ("Re-run and cancel a run", .rerun), ("Run logs and failure reasons", .logs),
        ("Merge and approve from OverSire", .changeActions), ("Send input to a session", .sessionInput),
    ]

    func providers(_ b: NSStackView) {
        var cards: [NSView] = []
        for (layer, _, _) in Self.layerInfo {
            for d in ENV.registry.descriptors(layer) {
                let list = form.rows.filter { $0.provider == d.id.rawValue }
                if !list.isEmpty { cards.append(serviceCard(d, list)) }
            }
        }
        cards.append(ServiceCard(icon: ServiceCard.icon("+", color: nil), name: "Add a service", detail: "Tracker, code host or CI",
                                 status: nil, actions: [], dashed: true) { [weak self] in self?.openForm(.tracker) })
        let v = NSStackView(v: [SectionTitle("Services")], spacing: 6)
        v.addFull(CardGrid(cards, minWidth: 300))   // the action row of a card needs about 285 pt
        v.identifier = SettingsAnchor.services.id
        if let why = form.failure { v.addFull(Banner(.warning, title: "OverSire cannot read the accounts.", body: why)) }
        if form.layer != nil { v.addFull(formCard()) }
        v.addFull(ghLogin())
        let off = Self.features.filter { !ENV.capabilities().contains($0.1) }.map(\.0)
        if !off.isEmpty {
            v.addFull(NSTextField.text("Features off, because no account has them: " + off.joined(separator: ", ") + ".", size: 11.5, color: Palette.dim, lines: 0))
        }
        b.addFull(v)
    }

    /// A client has no accounts. It shows the services of the home Mac, with no buttons.
    func clientProviders(_ b: NSStackView) {
        let name = data.clientName
        b.addFull(Banner(.info, title: "Accounts live on \(name)",
                         body: "This Mac is a client. It uses no accounts or tokens. Add or change an account on \(name)."))
        let cards = ClientSettings.shared.accounts.map { a -> NSView in
            let layer = Layer(rawValue: a.kind)
            let d = layer.flatMap { l in ENV.registry.descriptors(l).first { $0.id.rawValue == a.provider } }
            let failed = a.status != "ok"
            let pill = Pill(failed ? Tone(symbol: Tone.bad.symbol, color: Palette.bad, word: "Failed on \(name)")
                                   : Tone(symbol: "laptopcomputer", color: Palette.dim, word: "On \(name)"))
            let kind = Self.layerInfo.first { $0.0.rawValue == a.kind }?.1 ?? ""
            let detail = failed ? a.status : [kind, a.detail].filter { !$0.isEmpty }.joined(separator: " · ")
            let icon = Box(fill: Palette.raise, border: nil, radius: 7)
            let g = Glyph(d?.symbol ?? "server.rack", size: 15)
            g.translatesAutoresizingMaskIntoConstraints = false
            icon.addSubview(g)
            NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 30), icon.heightAnchor.constraint(equalToConstant: 30),
                                         g.centerXAnchor.constraint(equalTo: icon.centerXAnchor), g.centerYAnchor.constraint(equalTo: icon.centerYAnchor)])
            return ServiceCard(icon: icon, name: a.displayName, detail: detail, status: pill, actions: [])
        }
        let v = NSStackView(v: [SectionTitle("Services")], spacing: 6)
        if !cards.isEmpty { v.addFull(CardGrid(cards, minWidth: 240)) }
        v.identifier = SettingsAnchor.services.id
        let off = Self.features.filter { !ENV.capabilities().contains($0.1) }.map(\.0)
        if !off.isEmpty {
            v.addFull(NSTextField.text("Features off, because no account has them: " + off.joined(separator: ", ") + ".", size: 11.5, color: Palette.dim, lines: 0))
        }
        b.addFull(v)
    }

    /// Reads the accounts of the home. A rebuild keeps the typed text of an open form.
    func readAccounts() {
        let actions = data.actions
        Task { @MainActor [weak self] in
            let f = SettingsPage.providersForm
            var rows = f.rows, failure: String?
            switch await actions.run("vendorAccount.list", ActionArgs(.object([:]))) {
            case .ok(_, let data): if let data, let read = try? MirrorCodec.value([VendorAccountRow].self, from: data) { rows = read }
            case .failed(let m), .notAllowed(let m): failure = m
            }
            guard rows != f.rows || failure != f.failure else { return }
            f.keep()
            f.rows = rows
            f.failure = failure
            self?.reloadSoon()
        }
    }

    private func check(_ id: String) {
        guard form.checking.insert(id).inserted else { return }
        form.checked.insert(id)
        let actions = data.actions
        Task { @MainActor [weak self] in
            _ = await actions.run("vendorAccount.check", ActionArgs(.object(["account": .string(id)])))
            SettingsPage.providersForm.checking.remove(id)
            self?.reloadSoon()
            self?.readAccounts()
        }
    }

    /// The home of the group when it is another Mac. The form is then closed, so no token leaves this Mac.
    private var otherHome: String? {
        guard let places = data.relay.group?.places(sessions: nil), let home = places.home, home != places.this else { return nil }
        return home
    }

    private func openForm(_ layer: Layer, provider: ProviderID? = nil) {
        form.close()
        form.layer = layer
        form.provider = provider ?? ENV.registry.descriptors(layer).first?.id
        reload()
    }

    private func formCard() -> NSView {
        let editing = form.editing != nil
        let c = Card(title: editing ? "Edit the account" : "Add a service",
                     trailing: [ActionButton("Close") { [weak self] in self?.form.close(); self?.reload() }])
        guard let layer = form.layer else { return c }
        if let home = otherHome {
            c.add(NSTextField.text("This Mac is a client. Run it on the home Mac \(home).", size: 12, color: Palette.dim, lines: 0))
            return c
        }
        if !editing {
            let layers = Self.layerInfo.map(\.0)
            c.add(FieldRow("Layer", note: Self.layerInfo.first { $0.0 == layer }?.2,
                           Segmented(Self.layerInfo.map(\.1), selected: layers.firstIndex(of: layer) ?? 0, label: "Layer") { [weak self] i in
                self?.openForm(layers[i])
            }))
        }
        formViews(layer).forEach(c.add)
        return c
    }

    // gh owns the GitHub login. OverSire keeps no GitHub token.
    private func ghLogin() -> NSView {
        let cat = app?.catalog
        let user = cat?.user
        let text = user.map { "Signed in as \($0)" } ?? (cat?.authChecked == true ? "Not signed in. GitHub pages stay empty." : "Checks the gh login…")
        let act = user == nil ? ActionButton("Sign in…") { runInTerminal("gh auth login --web -p https") }
                              : ActionButton("Sign out…") { runInTerminal("gh auth logout") }
        let c = ListCard()
        c.add(Row([Glyph(user == nil ? .warning : .ok, size: 14), TwoLine("GitHub CLI login", text, weight: .medium), Spacer(), act], height: 52,
                  label: "GitHub CLI login"))
        return c
    }

    // One card for each provider. Edit and Remove ask for the account when the provider has more than one.
    private func serviceCard(_ d: ProviderDescriptor, _ list: [VendorAccountRow]) -> NSView {
        var detail = [Self.layerInfo.first { $0.0 == d.layer }?.1 ?? "", list.map(\.account.id).joined(separator: ", ")]
        if list.count == 1, let a = list.first {
            for f in d.fields where f.kind != .secret {
                guard let v = a.values[f.key], !v.isEmpty, v != a.account.id, v != f.help else { continue }
                let n = v.split(separator: ",").count
                detail.append(n > 1 ? "\(n) \(f.label.lowercased())" : v.hasPrefix("/") ? (v as NSString).abbreviatingWithTildeInPath : v)
            }
        }
        if case .cli(let name)? = d.auth.first(where: { if case .cli = $0 { return true }; return false }) { detail.append("\(name) login") }
        let feedWord = Self.feedWord(list.map(\.account).filter(ENV.hasLiveFeed).map { data.relay.feedState($0) },
                                     pollMinutes: PROJECTS_CFG.pollMinutes)
        if let feedWord { detail.append(feedWord) }
        var errors: [String] = [], who: [String] = []
        for a in list {
            switch a.state {
            case "ok": who.append("\(a.account.id): \(a.user ?? "")")
            case "failed": errors.append("\(a.account.id): \(a.error ?? "")")
            default: if !form.checked.contains(a.id) { check(a.id) }
            }
        }
        let status: Pill
        if list.contains(where: { form.checking.contains($0.id) }) { status = Pill(.running, text: "Testing") }
        else if !errors.isEmpty { status = Pill(.bad, text: list.count == 1 ? "Failed" : "\(errors.count) failed") }
        else if who.count == list.count { status = Pill(.ok, text: "OK") }
        else { status = Pill(.queued, text: "Not tested") }
        status.toolTip = (errors + who.map { "Connected as \($0)" }).joined(separator: "\n")
        if !errors.isEmpty { detail = [errors.joined(separator: " · ")] }

        let edit: (VendorAccountRow) -> Void = { [weak self] a in
            guard let self else { return }
            self.form.close()
            self.form.layer = d.layer
            self.form.provider = d.id
            self.form.editing = a
            self.form.values = a.values
            self.reload()
        }
        let remove: (VendorAccountRow) -> Void = { [weak self] a in self?.removeAccount(a, d) }
        func pick(_ title: String, _ run: @escaping (VendorAccountRow) -> Void) -> NSView {
            if list.count == 1 { return ActionButton(title) { run(list[0]) } }
            return MenuChip(title + "…") { list.map { a in ClosureItem(a.account.id) { run(a) } } }
        }
        let actions: [NSView] = [
            ActionButton("Test") { [weak self] in
                list.forEach { self?.check($0.id) }
                self?.reload()
            },
            pick("Edit", edit), pick("Remove", remove),
            ActionButton("Add account", style: .link) { [weak self] in
                self?.openForm(d.layer, provider: d.id)
            },
        ]
        let icon = Box(fill: Palette.raise, border: nil, radius: 7)
        let g = Glyph(d.symbol, size: 15)
        g.translatesAutoresizingMaskIntoConstraints = false
        icon.addSubview(g)
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 30), icon.heightAnchor.constraint(equalToConstant: 30),
                                     g.centerXAnchor.constraint(equalTo: icon.centerXAnchor), g.centerYAnchor.constraint(equalTo: icon.centerYAnchor)])
        return ServiceCard(icon: icon, name: d.displayName, detail: detail.filter { !$0.isEmpty }.joined(separator: " · "), status: status, actions: actions)
    }

    /// The live part of the detail line of a service card. The states are those of the accounts that have a live feed.
    /// Nil when no account has one.
    static func feedWord(_ states: [LiveFeedState], pollMinutes: Int) -> String? {
        guard !states.isEmpty else { return nil }
        let live = states.filter { $0 == .live }.count
        if states.count > 1, live > 0 { return "\(live) of \(states.count) live" }
        if live > 0 { return "Live" }
        if states.contains(.connecting) { return "Connecting…" }
        return "Polls every \(pollMinutes) min"
    }

    private func removeAccount(_ a: VendorAccountRow, _ d: ProviderDescriptor) {
        let r = AlertConfirm.run(.init(title: "Remove the \(d.displayName) account \(a.account.id)?",
                                       info: d.layer == .codeHost || d.layer == .ci
                                           ? "OverSire stops to track the repos of \(a.account.id), for GitHub and GitHub Actions."
                                           : "OverSire deletes its secrets from the Keychain and stops to read this account.",
                                       buttons: ["Remove", "Cancel"]))
        guard r.button == 0 else { return }
        data.actions.click("vendorAccount.remove", ["account": .string(a.id)], in: view.window, asked: true) { [weak self] _ in self?.readAccounts() }
    }

    // MARK: Form

    private func formViews(_ layer: Layer) -> [NSView] {
        let all = ENV.registry.descriptors(layer)
        var out: [NSView] = []
        if form.editing == nil {
            let picks = all.map { d in
                ActionButton(d.displayName, symbol: d.symbol, style: d.id == form.provider ? .primary : .plain) { [weak self] in
                    self?.form.keep()
                    self?.form.provider = d.id
                    self?.form.values = [:]
                    self?.form.status = nil
                    self?.reload()
                } as NSView
            }
            out.append(NSStackView(h: [NSTextField.text("Provider", size: 12, color: Palette.dim)] + picks + [Spacer()], spacing: 6))
        }
        guard let d = all.first(where: { $0.id == form.provider }) else { return out }
        form.fields = [:]
        let head = form.editing.map { "Edit \(d.displayName) · \($0.account.id)" } ?? "New \(d.displayName) account"
        out.append(NSStackView(h: [Glyph(d.symbol, size: 14), NSTextField.text(head, size: 13, weight: .semibold), Spacer()], spacing: 6))
        for f in d.fields { out.append(fieldRow(f)) }
        var acts: [NSView] = [
            ActionButton(form.testing ? "Testing…" : form.editing == nil ? "Test & Add" : "Test & Save", style: .primary) { [weak self] in self?.submit(d) },
            ActionButton("Cancel") { [weak self] in self?.form.close(); self?.reload() },
        ]
        if let url = d.docsURL { acts.append(ActionButton("Help", symbol: "questionmark.circle") { NSWorkspace.shared.open(url) }) }
        if let s = form.status { acts.append(NSTextField.text(s.text, size: 12, color: s.error ? Palette.bad : Palette.ok, lines: 0)) }
        out.append(NSStackView(h: acts + [Spacer()], spacing: 8))
        return out
    }

    private func fieldRow(_ f: ConfigField) -> NSView {
        let value = form.values[f.key] ?? ""
        let control: NSControl
        let inPlaceholder = f.kind == .url || f.help?.hasPrefix("/") == true
        switch f.kind {
        case .choice(let options):
            let p = NSPopUpButton()
            p.addItems(withTitles: options)
            p.selectItem(withTitle: value)
            control = p
        case .secret:
            let s = NSSecureTextField()
            s.placeholderString = form.editing == nil || form.editing?.secret == "missing" ? "" : "Unchanged"
            s.stringValue = value
            control = s
        case .text, .url:
            let t = NSTextField()
            t.stringValue = value
            if inPlaceholder { t.placeholderString = f.help }
            control = t
        }
        control.setAccessibilityLabel(f.label)
        control.widthAnchor.constraint(equalToConstant: 280).isActive = true
        form.fields[f.key] = control
        var note = f.kind == .secret ? "OverSire keeps it in the Keychain." : nil
        if let h = f.help, !inPlaceholder { note = [h, note].compactMap { $0 }.joined(separator: " ") }
        return FieldRow(f.required ? f.label : f.label + " (optional)", note: note, control)
    }

    private func submit(_ d: ProviderDescriptor) {
        form.keep()
        var values: [String: String] = [:]
        var token: String?
        for f in d.fields {
            // The token leaves the form here: the field is empty after the call.
            if f.kind == .secret { token = form.values.removeValue(forKey: f.key) }
            else { values[f.key] = form.values[f.key] }
        }
        let args = VendorAccountAddArgs(provider: d.id.rawValue, values: values, token: token.flatMap { $0.isEmpty ? nil : $0 },
                                        replacing: form.editing?.id)
        form.testing = true
        form.status = ("Testing…", false)
        reload()
        data.actions.run("vendorAccount.add", JSONValue(encoding: args)?.object ?? [:]) { [weak self] r in
            let f = SettingsPage.providersForm
            f.testing = false
            switch r {
            case .ok: f.close()
            case .failed(let m), .notAllowed(let m): f.status = (m, true)
            }
            self?.reload()
            self?.readAccounts()
        }
    }
}
