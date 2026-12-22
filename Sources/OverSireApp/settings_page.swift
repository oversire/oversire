import Cocoa
import OverSireAssistant
import OverSireCore

// A switch with a title and a note. It saves the config when it flips.
final class SwitchRow: Row {
    private let flip: (Bool) -> Void
    private let saves: Bool

    /// `noteLines`: a long note wraps to this many lines. `saves` false: the switch does not change config.json.
    init(_ title: String, note: String? = nil, noteLines: Int = 1, on: Bool, enabled: Bool = true, actions: [NSView] = [], saves: Bool = true,
         _ flip: @escaping (Bool) -> Void) {
        self.flip = flip
        self.saves = saves
        let sw = NSSwitch()
        sw.state = on ? .on : .off
        sw.isEnabled = enabled
        sw.controlSize = .small
        sw.setAccessibilityLabel(title)
        let text = note.map { TwoLine(title, subView: NSTextField.text($0, size: 11.5, color: Palette.dim, lines: noteLines), weight: .medium) }
            ?? TwoLine(title, nil, weight: .medium)
        super.init([text, Spacer()] + actions + [sw], height: note == nil ? 40 : 52, label: title)
        sw.target = self
        sw.action = #selector(changed(_:))
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed(_ sw: NSSwitch) {
        flip(sw.state == .on)
        guard saves else { return }
        saveConfig()
        ChangeBus.shared.post(.config())
    }
}

// A label at the left and any control at the right.
final class FieldRow: Row {
    init(_ title: String, note: String? = nil, _ control: NSView) {
        super.init([TwoLine(title, note, weight: .medium), Spacer(), control], height: note == nil ? 40 : 52, label: title)
    }
    required init?(coder: NSCoder) { fatalError() }
}

// Settings in the window: a list of pages at the left, the page at the right.
final class SettingsPage: Page, NSTextFieldDelegate {
    private static var query = ""
    private static var hit = 0
    private static var flash: String?
    private let nav = ListCard()
    private lazy var search = SettingsSearchField(Self.query)
    private var hits: [SettingsIndex.Entry] = []
    private var scrolled: Route?
    private weak var pane: NSScrollView?
    override var fillsHeight: Bool { true }
    private var branchTest = ""
    let promptView = NSTextView()
    var promptDirty = false
    let groomView = NSTextView()
    var groomDirty = false
    var plannerProject: String?

    private var page: Route.SettingsPage { if case .settings(let p, _, _) = route { return p }; return .general }
    private var tab: Route.SettingsTab {
        if case .settings(_, let t?, _) = route { return t }
        // An old link to a section, as agents#queue, opens the tab of the section.
        if page == .agents, let t = anchor.flatMap(SettingsAnchor.init(rawValue:))?.tab { return t }
        return .projects
    }
    var anchor: String? { if case .settings(_, _, let a) = route { return a }; return nil }
    var app: GHActionsBar? { NSApp.delegate as? GHActionsBar }

    // Text in the assistant panel is not an edit of the page: a change of the assistant shows at once.
    override var isEditing: Bool {
        let inPage = (view.window?.firstResponder as? NSView)?.isDescendant(of: view) ?? false
        return super.isEditing && inPage || promptDirty || groomDirty
    }
    override var watches: DataDomains { [.config, .connection] }

    override func build(_ col: NSStackView) {
        col.addFull(header())
        if let b = clientBanner() { col.addFull(b) }
        search.onChange = { [weak self] q in
            Self.query = q
            Self.hit = 0
            self?.renderNav()
        }
        search.onMove = { [weak self] d in
            guard let self else { return }
            Self.hit = max(0, min(self.hits.count - 1, Self.hit + d))
            self.renderNav()
        }
        search.onOpen = { [weak self] in
            guard let self, self.hits.indices.contains(Self.hit) else { return }
            self.open(self.hits[Self.hit])
        }
        renderNav()
        let body = NSStackView(v: [], spacing: 10)
        switch page {
        case .general: general(body)
        case .accounts: accounts(body)
        case .projects:
            let tabs = Route.SettingsTab.of(.projects)
            let strip = TabStrip(tabs.map(\.title), selected: tabs.firstIndex(of: tab) ?? 0)
            strip.onSelect = { [weak self] i in self?.go(.settings(.projects, tab: tabs[i])) }
            body.addArrangedSubview(strip)
            switch tab {
            case .projects: projects(body)
            case .repos:
                let filters: [String: RepoListModel.Filter] = ["tracked": .tracked, "problems": .problems]
                let repos = RepoListView(catalog: data.repoCatalog, setup: data.cloudSetup, filter: anchor.flatMap { filters[$0] } ?? .all) { [weak self] f in
                    self?.go(.settings(.projects, tab: .repos, anchor: filters.first { $0.value == f }?.key))
                }
                repos.identifier = SettingsAnchor.repos.id
                body.addFull(repos)
            case .linking: linking(body); writeBack(body)
            case .approvals, .accounts, .prices, .queue, .pacing: break
            }
        case .agents:
            // The Prices item shows when home announces prices, or when the route asks for it (OVERSIRE-902).
            var tabs: [Route.SettingsTab?] = [nil, .accounts, .queue, .pacing, .approvals]
            if PRICES.available || tab == .prices { tabs.insert(.prices, at: 2) }
            let strip = TabStrip(tabs.map { $0?.title ?? "Agents" }, selected: tabs.firstIndex(of: tab) ?? 0)
            strip.onSelect = { [weak self] i in self?.go(.settings(.agents, tab: tabs[i])) }
            // A spacer after the strip: else the first tab stretches over the page.
            body.addFull(NSStackView(h: [strip, Spacer()], spacing: 0, align: .bottom))
            switch tab {
            case .approvals: approvals(body)
            case .accounts: accountsTab(body)
            case .pacing: pacingTab(body)
            case .prices: pricesTab(body)
            case .queue: queueTab(body)
            default: agentsTab(body)
            }
        case .runbooks: runbooks(body)
        case .machines: machines(body)
        case .ai: ai(body)
        case .notifications: notifications(body)
        case .logs: logs(body)
        }
        lockShared(body)
        let navCol = NSStackView(v: [], spacing: 8)
        navCol.addFull(search)
        navCol.addFull(nav)
        let two = SidePane(side: navCol, body: body, sideWidth: 210, keep: "settings-\(route)")
        pane = two.pane
        col.addFull(two)
        if let a = anchor, route != scrolled {
            scrolled = route
            let flash = Self.flash
            Self.flash = nil
            DispatchQueue.main.async { [weak self] in self?.reveal(a, flash: flash) }
        }
    }

    // MARK: Client

    /// The pages with shared sections. Their changes go to the home Mac.
    private static let sharedPages: Set<Route.SettingsPage> = [.projects, .agents, .runbooks, .machines, .ai]

    private func header() -> NSView {
        guard MODE == .client else {
            return PageHeader("Settings", caption: "OverSire saves each change at once to \((CONFIG_PATH as NSString).abbreviatingWithTildeInPath).")
        }
        let name = data.clientName
        if ClientSettings.shared.state == .saving {
            let spin = Spinner()
            spin.setAccessibilityLabel("Saving")
            spin.isHidden = false
            let text = NSTextField.text("Saving on \(name)…", size: 12, color: Palette.dim, lines: 2)
            return PageHeader("Settings", captionView: NSStackView(h: [spin, text], spacing: 6))
        }
        return PageHeader("Settings", caption: "This Mac is a client of \(name). Changes to shared settings go to \(name).")
    }

    /// The link of a client that cannot change the shared settings now. nil: it can.
    var offlineLink: ClientLink? {
        guard MODE == .client, let l = data.clientLink, !l.canChange, !l.isWaiting else { return nil }
        return l
    }

    private static let sharedAnchors: Set<SettingsAnchor> = [.projects, .refresh, .repos, .linking, .writeback, .sessions, .agentsList, .agentAccounts, .importAccounts, .queue, .worktrees, .planner, .use,
                                                          .approvals, .alwaysAsk, .keepGoing, .afterLimit, .runbooks, .pacing, .paceAccounts]

    /// Turns off the controls of the shared sections. Their rows stay in view with the data of the last read.
    private func lockShared(_ body: NSStackView) {
        guard let l = offlineLink, Self.sharedPages.contains(page) else { return }
        let why = l.refusal(l.homeName ?? data.clientName) ?? ""
        let ids = Set(Self.sharedAnchors.map(\.id))
        func walk(_ v: NSView, _ on: Bool) {
            let on = on || v.identifier.map { ids.contains($0) } ?? false
            if on { v.lock(why) }
            v.subviews.forEach { walk($0, on) }
        }
        walk(body, false)
    }

    /// The conflict or the failure of the last change to a shared section.
    private func clientBanner() -> NSView? {
        guard MODE == .client, Self.sharedPages.contains(page) else { return nil }
        let name = data.clientName
        if let l = offlineLink, let b = l.settingsBanner { return b }
        switch ClientSettings.shared.state {
        case .idle, .saving: return nil
        case .conflict:
            return Banner(.warning, title: "Changed on \(name)", body: "Changed on \(name). Look again.")
        case .failed(let text):
            return Banner(.warning, title: "Not saved", body: text, actions: [Spacer(), ActionButton("Try again") { ClientSettings.shared.retry() }])
        }
    }

    // MARK: Search

    // The 6 pages, or the matches while the field has text.
    private func renderNav() {
        nav.list.clear()
        hits = SettingsIndex.search(Self.query)
        if Self.query.trimmingCharacters(in: .whitespaces).isEmpty {
            for p in Route.SettingsPage.allCases {
                let n = p == .logs ? data.openProblems.count ?? 0 : 0
                var cells: [NSView] = [Glyph(p.symbol, size: 13), NSTextField.text(p.title, size: 12.5, weight: p == page ? .semibold : .regular), Spacer()]
                if n > 0 { cells.append(NSTextField.text("▲ \(n)", size: 11.5, weight: .semibold, color: Palette.warn)) }
                let r = Row(cells, height: 32, label: n > 0 ? "\(p.title), \(n) problem\(n == 1 ? "" : "s")" : p.title) { [weak self] in self?.go(.settings(p)) }
                r.selected = p == page && !(p == .agents && tab == .approvals)
                nav.add(r)
                if p == .agents, page == .agents { nav.add(approvalsNav()) }
            }
        } else if hits.isEmpty {
            nav.add(Padded(NSTextField.text("No setting matches.", size: 12, color: Palette.dim), vertical: 10, side: 12))
        } else {
            for (i, e) in hits.enumerated() {
                let r = Row([TwoLine(e.title, e.anchor.path, titleSize: 12.5, lines: 1)], height: 44, label: "\(e.title), \(e.anchor.path)") { [weak self] in self?.open(e) }
                r.selected = i == Self.hit
                nav.add(r)
            }
        }
    }

    // The row of the Approvals tab, under Agents.
    private func approvalsNav() -> Row {
        let on = tab == .approvals
        let indent = NSView()
        indent.translatesAutoresizingMaskIntoConstraints = false
        indent.widthAnchor.constraint(equalToConstant: 21).isActive = true
        let r = Row([indent, NSTextField.text("Approvals", size: 12.5, weight: on ? .semibold : .regular), Spacer()], height: 30,
                    label: "Approvals, in Agents") { [weak self] in self?.go(.settings(.agents, tab: .approvals)) }
        r.selected = on
        return r
    }

    private func open(_ e: SettingsIndex.Entry) {
        Self.query = ""
        Self.hit = 0
        search.stringValue = ""
        Self.flash = e.title
        scrolled = nil
        if e.anchor.route == route { reload() } else { go(e.anchor.route) }
    }

    @objc func focusSearch(_ sender: Any?) {
        view.window?.makeFirstResponder(search)
    }

    // Scrolls to the section, and flashes the row with the title.
    @discardableResult
    private func reveal(_ anchor: String, flash: String?) -> Bool {
        guard let scroll = pane, let doc = scroll.documentView, let section = doc.descendant({ $0.identifier == NSUserInterfaceItemIdentifier("anchor-" + anchor) }) else { return false }
        let target = flash.flatMap { t in section.descendant { ($0 as? Box).map { $0.accessibilityLabel() == t } ?? false } as? Box }
        scroll.reveal(target ?? section, top: section)
        (target ?? (flash != nil ? section.descendant { $0 is ListCard } as? Box : nil))?.flash()
        return true
    }

    override var context: PageContext {
        guard page == .runbooks else { return super.context }
        return Self.runbookEditor.context(route: route, projects: data.projectStore.tracked.map(\.identifier))
    }

    /// A settings row id is a section anchor.
    override func reveal(_ id: String) -> Bool { reveal(id, flash: nil) }

    // A titled card. A route anchor and the search scroll to it.
    func section(_ anchor: SettingsAnchor, _ rows: [NSView]) -> NSView {
        let c = ListCard()
        rows.forEach { c.add($0) }
        let v = NSStackView(v: [SectionTitle(anchor.title)], spacing: 6)
        v.addFull(c)
        v.identifier = anchor.id
        return v
    }

    // MARK: Pages

    private func linking(_ b: NSStackView) {
        let rules = ChipGroup([
            .init("Orca card is the key", on: LINKING.card) { LINKING.card = $0 },
            .init("Worktree .wt/<key>", on: LINKING.folder) { LINKING.folder = $0 },
            .init("Branch starts with the key", on: LINKING.prefix) { LINKING.prefix = $0 },
            .init("PR names the key", on: LINKING.pr) { LINKING.pr = $0 },
            .init("Commit title names the key", on: LINKING.trailer) { LINKING.trailer = $0 },
            .init("Run branch = checkout", on: LINKING.branch) { LINKING.branch = $0 },
            .init("Run commit = HEAD", on: LINKING.head) { LINKING.head = $0 },
        ], label: "Link an item to code when")
        let f = NSTextField()
        f.placeholderString = "fritz-28/desktop-app"
        f.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        f.stringValue = branchTest
        f.delegate = self
        f.identifier = NSUserInterfaceItemIdentifier("branchTest")
        f.setAccessibilityLabel("Test a name")
        f.setContentHuggingPriority(.init(1), for: .horizontal)
        f.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        let known = Set(data.projectStore.tracked.map { $0.identifier.uppercased() })
        let t = branchTest.trimmingCharacters(in: .whitespaces)
        let result: NSView
        if t.isEmpty { result = NSTextField.text("Shows the item that a branch, card or folder name links to.", size: 11.5, color: Palette.dim) }
        else if let k = WorkstreamIndex.key(inBranch: t, known: known) { result = Pill(.ok, text: "→ \(k) · branch prefix") }
        else if let k = WorkstreamIndex.key(in: t, known: known, whole: true) { result = Pill(.ok, text: "→ \(k) · card or folder name") }
        else {
            let p = Pill(.idle, text: "No link")
            p.toolTip = "The name does not start with the key of a tracked project (\(known.sorted().prefix(6).joined(separator: ", ")))."
            result = p
        }
        let test = NSStackView(h: [NSTextField.text("Test a name", size: 12, color: Palette.dim), f, result], spacing: 8)
        let body = NSStackView(v: [], spacing: 14)
        body.addFull(rules)
        body.addFull(test)
        b.addFull(section(.linking, [Padded(body)]))
    }

    func controlTextDidChange(_ n: Notification) {
        guard let f = n.object as? NSTextField, f.identifier?.rawValue == "branchTest" else { return }
        branchTest = f.stringValue
        reload()
        if let nf = view.descendant({ ($0 as? NSTextField)?.identifier?.rawValue == "branchTest" }) as? NSTextField { view.window?.makeFirstResponder(nf); nf.currentEditor()?.selectedRange = NSRange(location: nf.stringValue.count, length: 0) }
    }

    private func writeBack(_ b: NSStackView) {
        let on = AGENTS.writeBack.enabled
        b.addFull(section(.writeback, [
            SwitchRow("Write back", note: "Off keeps your trackers read only. OverSire never edits text that people wrote.", on: on) { AGENTS.writeBack.enabled = $0 },
            Padded(ChipGroup([
                .init("Links", on: AGENTS.writeBack.links) { AGENTS.writeBack.links = $0 },
                .init("Session labels", on: AGENTS.writeBack.labels) { AGENTS.writeBack.labels = $0 },
                .init("OverSire block", on: AGENTS.writeBack.block) { AGENTS.writeBack.block = $0 },
                .init("Session comment · AI", on: AGENTS.writeBack.sessionComment) { AGENTS.writeBack.sessionComment = $0 },
                .init("Move to In review on PR", on: AGENTS.writeBack.moveToReview) { AGENTS.writeBack.moveToReview = $0 },
            ], label: "What OverSire writes", enabled: on,
               note: "Links and labels go in once. The OverSire block sits between markers at the end of the body.")),
        ]))
    }
}

extension SettingsPage: NSTextViewDelegate {
    func textDidChange(_ n: Notification) {
        if n.object as? NSTextView === groomView { groomDirty = true } else { promptDirty = true }
    }
}

// An action target for controls that take a selector.
final class ClosureTarget: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}
