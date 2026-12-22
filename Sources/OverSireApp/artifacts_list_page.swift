import Cocoa
import OverSireCore

// ┊ OVERSIRE-977 The Artifacts page: the Recent rows of each machine of the group ┊

/// The Artifacts page (OVERSIRE-977): the recent artifacts of the group, newest first, with the filters of the route.
/// The rows come from `ArtifactBook.recent`, on each machine. A click, or Return, opens the viewer window.
final class ArtifactsListPage: Page {
    private let table = ColumnLayout(id: "artifacts", columns: [
        TableColumn(id: "kind", title: "", width: 28, min: 22),
        TableColumn(id: "name", title: "Name", width: 260, min: 140, flexible: true),
        TableColumn(id: "tickets", title: "Tickets", width: 140, min: 70),
        TableColumn(id: "machine", title: "Machine", width: 90, min: 60),
        TableColumn(id: "changed", title: "Changed", width: 110, min: 70),
        TableColumn(id: "session", title: "Session", width: 190, min: 90),
        TableColumn(id: "state", title: "State", width: 230, min: 120),
    ])
    /// Opens the viewer of a row. Tests inject it.
    var show: (ArtifactRow) -> Void = { row in
        MainActor.assumeIsolated {
            guard let hub = ENV.machines, let l = hub.active.first(where: { $0.machine == row.machine }) else { return }
            ArtifactViewerWindow.show(row, client: l.local ? hub.local : l.client(http: hub.http))
        }
    }
    /// The projects of the filter popup: identifier and title.
    private var projects: [(String, String)] = []
    /// The parts of the page, one for each machine whose last read failed.
    private var pageParts: [PagePart] = []
    override var fillsHeight: Bool { true }
    override var buildsLater: Bool { true }
    override var watches: DataDomains { [.projects, .config] }

    init(_ filter: ArtifactsFilter?, data: AppData, router: Router) {
        super.init(.artifacts(filter?.orNil), data: data, router: router)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var parts: [PagePart] { pageParts }

    /// The filters of the route.
    private var filter: ArtifactsFilter? {
        if case .artifacts(let f) = route { return f }
        return nil
    }

    override func reload(reason: String) {
        ARTIFACTS.loadRecent()
        super.reload(reason: reason)
    }

    /// ⌘R reads the Recent rows again, also when no part failed.
    override func refresh(_ part: String?) {
        ARTIFACTS.loadRecent(force: true)
        super.refresh(part)
    }

    private func forceRead() {
        ARTIFACTS.loadRecent(force: true)
        reload(reason: "refresh")
    }

    override func sections() -> [PageSection]? {
        let filter = filter ?? nil
        projects = PROJECTS_CFG.sorted(data.projectStore.tracked).map { ($0.identifier.uppercased(), $0.title) }
        let rows = ARTIFACTS.recentRows(filter)
        let errors = ARTIFACTS.recentErrors
        let header = PageRow("header", filter) {
            PageHeader("Artifacts", caption: "The artifacts of the group, newest first. An agent makes one with oversire artifact new.",
                       actions: [ActionButton("Refresh", symbol: "arrow.clockwise") { [weak self] in self?.forceRead() }])
        }
        let filters = PageRow("filters", filter) { [weak self] in self?.filtersRow(filter) ?? NSView() }
        var top: [PageRow] = [header] + ClientBanner.rows() + [filters]

        // One part for each machine whose last read failed, so the toolbar dot and ⌘R work.
        var notes: [PageRow] = []
        pageParts = []
        for m in errors.keys.sorted() {
            let text = errors[m] ?? ""
            let part = PagePart(id: "artifacts." + m, title: "Artifacts on \(m)", state: .failed(text), retry: nil,
                                refresh: { [weak self] in self?.forceRead() })
            pageParts.append(part)
            notes.append(PageRow("error." + m, text) { ReadNote("The artifacts on \(m) did not load.", part: part) })
        }

        let waiting = data.clientLink?.isWaiting == true, name = data.clientName
        guard !rows.isEmpty, !waiting else {
            let loading = !ARTIFACTS.recentRead && !data.firstLoad
            let note = PageRow(waiting ? "waiting" : loading ? "loading" : "empty", errors.values.sorted()) {
                if waiting { return WaitingNote(name) }
                if loading { return LoadingNote("Loading artifacts") }
                return EmptyNote("No artifacts yet. An agent makes one with oversire artifact new.", symbol: "square.on.square")
            }
            return [PageSection("top", pinned: true, rows: top),
                    PageSection("artifacts", rows: notes + [PageRow.list("plain", rows: [note]) { ListCard() }])]
        }
        let table = table
        return [PageSection("top", pinned: true, rows: top),
                PageSection("artifacts", rows: notes + [PageRow.list("table", rows: rows.map { self.row($0) }) { StickyListCard.table(table) }])]
    }

    // MARK: The filters

    private func filtersRow(_ filter: ArtifactsFilter?) -> NSView {
        let project = NSPopUpButton()
        project.addItems(withTitles: ["All projects"] + projects.map(\.1))
        project.selectItem(at: filter?.project.flatMap { p in projects.firstIndex { $0.0 == p } }.map { $0 + 1 } ?? 0)
        project.target = self
        project.action = #selector(projectChanged)
        project.setAccessibilityLabel("Project of the artifacts")

        let state = NSPopUpButton()
        state.addItems(withTitles: ["Any state"] + ArtifactsStateFilter.allCases.map(\.title))
        state.selectItem(at: filter?.state.flatMap { s in ArtifactsStateFilter.allCases.firstIndex(of: s) }.map { $0 + 1 } ?? 0)
        state.target = self
        state.action = #selector(stateChanged)
        state.setAccessibilityLabel("State of the artifacts")

        let ticket = NSTextField()
        ticket.placeholderString = "Ticket"
        ticket.stringValue = filter?.ticket ?? ""
        ticket.font = .systemFont(ofSize: 12)
        ticket.translatesAutoresizingMaskIntoConstraints = false
        ticket.widthAnchor.constraint(equalToConstant: 150).isActive = true
        ticket.target = self
        ticket.action = #selector(ticketChanged)
        ticket.setAccessibilityLabel("Ticket of the artifacts")

        let row = NSStackView(h: [NSTextField.text("Project", size: 11.5, color: Palette.dim), project,
                                  NSTextField.text("State", size: 11.5, color: Palette.dim), state,
                                  NSTextField.text("Ticket", size: 11.5, color: Palette.dim), ticket, Spacer()], spacing: 8)
        row.edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 6, right: 14)
        return row
    }

    @objc private func projectChanged(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem
        var f = filter ?? ArtifactsFilter()
        f.project = i > 0 && i - 1 < projects.count ? projects[i - 1].0 : nil
        router.go(.artifacts(f.orNil))
    }

    @objc private func stateChanged(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem
        var f = filter ?? ArtifactsFilter()
        f.state = i > 0 && i - 1 < ArtifactsStateFilter.allCases.count ? ArtifactsStateFilter.allCases[i - 1] : nil
        router.go(.artifacts(f.orNil))
    }

    @objc private func ticketChanged(_ sender: NSTextField) {
        var f = filter ?? ArtifactsFilter()
        f.ticket = sender.stringValue.trimmingCharacters(in: .whitespaces).uppercased()
        if f.ticket?.isEmpty == true { f.ticket = nil }
        router.go(.artifacts(f.orNil))
    }

    // MARK: The rows

    private func row(_ row: ArtifactRow) -> PageRow {
        let m = ArtifactRowModel(row, thisMachine: data.agentPlaces.this,
                                    targets: ArtifactsPopupModel(current: row.target, accounts: data.agentCatalog.accounts.claudeDefined))
        let link = row.live ?? row.local
        let data = self.data
        return PageRow(row.id, row, m.state.text) { [weak self] in
            let table = self?.table ?? ColumnLayout(id: "artifacts", columns: [])
            let name = NSTextField.text(row.name, size: 13, weight: .medium)
            name.lineBreakMode = .byTruncatingTail
            let nameCell = NSStackView(h: [NSTextField.text(m.kindGlyph, size: 12, weight: .semibold, color: Palette.mut, mono: true), name], spacing: 6)
            nameCell.setAccessibilityElement(false)
            let changed = RelativeTimeLabel({ max(row.draft?.at ?? row.updatedAt, row.updatedAt) }, size: 11.5, color: Palette.mut)
            let cells: [String: NSView] = [
                "kind": NSView(),
                "name": nameCell,
                "tickets": NSTextField.text(row.tickets.isEmpty ? "—" : row.tickets.joined(separator: ", "), size: 12, color: Palette.mut),
                "machine": NSTextField.text(row.machine, size: 12, color: Palette.mut),
                "changed": changed,
                "session": m.link?.view ?? NSView(),
                "state": m.state.view,
            ]
            let r = TableRow(table, cells: cells, height: 44,
                             label: "\(row.name), \(m.kindWord), \(m.state.text)" + (m.link.map { ", \($0.text)" } ?? "")
                                    + ", \(row.tickets.joined(separator: ", ")), \(row.machine)") { self?.show(row) }
            r.copyID = row.id
            r.copyLink = link
            r.menuItems = { [weak self, weak r] in
                guard let r else { return [] }
                let item = NSMenuItem(title: "Open in Browser", action: #selector(ArtifactsListPage.openInBrowser(_:)), keyEquivalent: "o")
                item.keyEquivalentModifierMask = .command
                item.target = self
                item.representedObject = r
                // The picker of the running sessions on the machine of the row (OVERSIRE-1124).
                guard m.link != nil else { return [item] }
                return [item, ClosureItem("Link a session…") { Task { await ArtifactActions.live(data: data).linkSession(row, from: r) } }]
            }
            return r
        }
    }

    /// The menu entry of a row: the link of the row in the browser, with ⌘O.
    @objc private func openInBrowser(_ sender: NSMenuItem) {
        guard let r = sender.representedObject as? TableRow, let link = r.copyLink, let u = URL(string: link) else { return }
        NSWorkspace.shared.open(u)
    }
}
