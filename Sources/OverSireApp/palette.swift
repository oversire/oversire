import Cocoa
import OverSireCore
import OverSireAI

// ⌘K: type to find a page, a project, an item, a run or an action. Return opens it.
final class CommandPalette: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    struct Entry {
        let title: String
        let detail: String
        let symbol: String
        let kind: String         // "Page", "Item", "Intake", "Run", "Action", or "Label" for a section label
        var key = ""             // the item key, for kind "Item" and "Intake"
        var favorite = false
        let run: () -> Void

        static func label(_ title: String, star: Bool = false) -> Entry {
            Entry(title: title, detail: "", symbol: star ? "star.fill" : "", kind: "Label") {}
        }
        var isLabel: Bool { kind == "Label" }
    }

    private static var current: CommandPalette?

    static func show(over owner: AppWindow, query: String = "") {
        current?.close()
        let p = CommandPalette(owner: owner)
        current = p
        p.open()
        if !query.isEmpty { p.field.stringValue = query; p.filter(query) }
    }

    /// The palette as an item picker: it lists only items, by key or title. Return calls `chosen` with the key.
    static func pickItem(over owner: AppWindow, prompt: String, exclude: Set<String>, _ chosen: @escaping (String) -> Void) {
        current?.close()
        let p = CommandPalette(owner: owner, picking: true)
        current = p
        p.field.placeholderString = prompt
        p.field.setAccessibilityLabel(prompt)
        p.all = p.all.filter { $0.kind == "Item" && !exclude.contains($0.key) }.map { e in
            Entry(title: e.title, detail: e.detail, symbol: e.symbol, kind: e.kind, key: e.key, favorite: e.favorite) { chosen(e.key) }
        }
        p.filter("")
        p.open()
    }

    static func dismiss() { current?.close() }
    static var windowNumber: Int? { current?.panel.windowNumber }

    private weak var owner: AppWindow?
    private let panel: NSPanel
    private let field = NSSearchField()
    private let table = NSTableView()
    private var all: [Entry] = []
    private var shown: [Entry] = []
    private let picking: Bool

    private init(owner: AppWindow, picking: Bool = false) {
        self.owner = owner
        self.picking = picking
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 400),
                        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.setAccessibilityTitle("Command palette")
        let root = Box(fill: Palette.raise, border: Palette.line, radius: 0)
        field.placeholderString = "Search items, runs and pages, or type a command"
        field.font = .systemFont(ofSize: 15)
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        field.focusRingType = .none
        field.setAccessibilityLabel("Search")
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.rowHeight = 34
        table.addTableColumn(NSTableColumn(identifier: .init("e")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(pick)
        table.setAccessibilityLabel("Results")
        scroll.documentView = table
        let hint = NSTextField.text(picking ? "↑↓ move · ↩ choose · esc close" : "↑↓ move · ↩ open · esc close", size: 11, color: Palette.dim)
        root.addSubview(field); root.addSubview(scroll); root.addSubview(hint)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: root.topAnchor, constant: 30),
            field.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -6),
            hint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            hint.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])
        panel.contentView = root
        all = entries()
        filter("")
        if !picking { loadIntakeKeys() }
    }

    // Intake keys load late. The entries then get the keys.
    private func loadIntakeKeys() {
        guard let store = owner?.data.projectStore else { return }
        for (pk, s) in store.snapshots where s.intake?.isEmpty == false {
            store.loadIntakeKeys(projectKey: pk) { [weak self] in
                guard let self, CommandPalette.current === self else { return }
                self.all = self.entries()
                self.filter(self.field.stringValue)
            }
        }
    }

    private func open() {
        guard let w = owner?.window else { return }
        let f = w.frame
        panel.setFrameOrigin(NSPoint(x: f.midX - 310, y: f.maxY - 140 - 400))
        w.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    private func close() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if CommandPalette.current === self { CommandPalette.current = nil }
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    // MARK: Entries

    private func entries() -> [Entry] {
        guard let owner else { return [] }
        let data = owner.data
        func go(_ r: Route) -> () -> Void { { [weak owner] in owner?.show(r) } }
        var out: [Entry] = []
        // The catalog actions of this page come first.
        for (spec, args) in data.actions.palette(owner.router.current, data: data) {
            let on = args.values.compactMap(\.string).joined(separator: " · ")
            out.append(Entry(title: spec.title, detail: on.isEmpty ? spec.help : on, symbol: spec.kind == .outward ? "arrow.up.forward.circle" : "bolt",
                             kind: "Action") { [weak owner] in data.actions.click(spec.id, args, in: owner?.window) })
        }
        let route = owner.router.current
        let movable = data.has(.epics) && { if case .item(let k, _) = route { return data.projectStore.item(key: k)?.snap.epics != nil }; return false }()
        if let e = Self.moveToEpicEntry(route: route, capable: movable, run: { [weak owner] in (owner?.page as? ItemPage)?.showEpicPicker() }) { out.append(e) }
        let pages: [(Route, String, String)] = [
            (.home, "Home", "house"), (.work(.items), "Work › Items", "person.crop.circle"),
            (.work(.epics), "Work › Epics", "target"),
            (.work(.worktrees), "Work › Worktrees", "cpu"), (.work(.lanes), "Work › Lane board", "list.number"),
            (.intake(nil), "Intake", "tray.and.arrow.down"),
            (.runs(.all), "Runs", "play.circle"), (.prs, "Pull requests", "arrow.triangle.pull"), (.artifacts(nil), "Artifacts", "square.on.square"),
            (.insights(.overview), "Insights", "chart.bar"),
            (.insights(.findings), "Insights › Findings", "exclamationmark.triangle"), (.insights(.load), "Insights › Test load", "gauge"),
            (.activity, "Activity", "clock.arrow.circlepath"), (.runs(.failed), "Failing runs", "xmark.octagon"),
            (.runs(.unlinked), "Unlinked runs", "link.badge.plus"),
        ]
        for (r, t, s) in pages { out.append(Entry(title: t, detail: r.url.absoluteString, symbol: s, kind: "Page", run: go(r))) }
        for p in Route.SettingsPage.allCases {
            let r = Route.settings(p)
            out.append(Entry(title: "Settings › " + p.title, detail: r.url.absoluteString, symbol: p.symbol, kind: "Page", run: go(r)))
        }
        for p in data.projectStore.tracked {
            let r = Route.project(p.identifier.uppercased())
            out.append(Entry(title: p.title, detail: "\(p.ref.workspace) · \(p.identifier)", symbol: "folder", kind: "Project", run: go(r)))
        }
        for s in data.projectStore.snapshots.values {
            for i in s.sortedItems {
                let st = s.statusName(i.statusOptionId) ?? ""
                out.append(Entry(title: "\(i.key)  \(i.title)", detail: st, symbol: "circle.dashed", kind: "Item", key: i.key,
                                 favorite: FAVORITES.contains(i.key), run: go(.item(i.key, .overview))))
            }
        }
        out += Self.epicEntries(data.projectStore.snapshots) { go(.epic($0, $1.rawValue, .overview))() }
        out += Self.intakeEntries(data.projectStore.snapshots, keys: data.projectStore.intakeKeys) { pk, id in
            go(data.projectStore.intakeRoute(pk, id: id))()
        }
        for (repo, runs) in data.grouped {
            for r in runs.prefix(8) {
                out.append(Entry(title: "\(r.workflowName ?? r.name) · \(r.headBranch)", detail: "\(repo) · \(Tone(r).word)",
                                 symbol: Tone(r).symbol, kind: "Run", run: go(.run(repo: repo, id: r.id))))
            }
        }
        out.append(Entry(title: "Refresh now", detail: "⌘R", symbol: "arrow.clockwise", kind: "Action") { [weak owner] in owner?.refreshNow() })
        for t in Theme.allCases {
            out.append(Entry(title: "Theme: \(t.label)", detail: "Settings › General", symbol: "circle.lefthalf.filled", kind: "Action") {
                GENERAL.theme = t
                saveConfig()
                (NSApp.delegate as? GHActionsBar)?.applySystemAppearance()
            })
        }
        out.append(Entry(title: "Copy link to this page", detail: owner.router.current.url.absoluteString, symbol: "link", kind: "Action") { [weak owner] in
            guard let owner else { return }
            RowActions.copy(owner.router.current.url.absoluteString)
        })
        return out
    }

    /// "Move to epic…" on the page of an item whose project has epics.
    static func moveToEpicEntry(route: Route, capable: Bool, run: @escaping () -> Void) -> Entry? {
        guard capable, case .item = route else { return nil }
        return Entry(title: "Move to epic…", detail: "Pick the epic of this item", symbol: "target", kind: "Action", run: run)
    }

    /// One entry for each epic. `open` gets the identifier of the project and the epic id.
    static func epicEntries(_ snapshots: [String: ProjectSnapshot], open: @escaping (String, EpicID) -> Void) -> [Entry] {
        var out: [Entry] = []
        for s in snapshots.values.sorted(by: { $0.summary.identifier < $1.summary.identifier }) {
            for e in s.epics ?? [] {
                let r = s.rollup(e)
                let progress = r.total == 0 ? "No items" : "\(r.done) of \(r.total) done"
                out.append(Entry(title: e.title, detail: "\(s.summary.identifier) · \(progress)", symbol: "target", kind: "Epic") {
                    open(s.summary.identifier, e.id)
                })
            }
        }
        return out
    }

    /// One entry for each pending intake item. The item page does not know intake items, so `open` gets the project key and the work item id.
    static func intakeEntries(_ snapshots: [String: ProjectSnapshot], keys: [String: Int], open: @escaping (String, String) -> Void) -> [Entry] {
        var out: [Entry] = []
        for (pk, s) in snapshots {
            for i in s.intake ?? [] {
                let key = keys[i.workItemId].map { "\(s.summary.identifier)-\($0)" } ?? ""
                let detail = ["Intake", i.priority].compactMap { $0 }.joined(separator: " · ")
                out.append(Entry(title: key.isEmpty ? i.name : "\(key)  \(i.name)", detail: detail, symbol: "tray.and.arrow.down",
                                 kind: "Intake", key: key) { open(pk, i.workItemId) })
            }
        }
        return out
    }

    // Every word must appear in the title or the detail. Favorites come first, then items whose key starts with the query.
    // The empty query shows the favorites, the pages, the projects and the actions.
    static func match(_ all: [Entry], query q: String, picking: Bool) -> [Entry] {
        let words = q.lowercased().split(separator: " ").map(String.init)
        var shown: [Entry]
        if words.isEmpty && picking {
            shown = all
        } else if words.isEmpty {
            shown = all.filter { $0.favorite || $0.kind == "Page" || $0.kind == "Action" || $0.kind == "Project" }
        } else {
            shown = all.filter { e in
                let hay = (e.title + " " + e.detail + " " + e.kind).lowercased()
                return words.allSatisfy { hay.contains($0) }
            }
        }
        let first = words.first
        shown = shown.enumerated().sorted { a, b in
            func rank(_ e: Entry) -> Int { (e.favorite ? 0 : 2) + (first.map { e.title.lowercased().hasPrefix($0) } == true ? 0 : 1) }
            return (rank(a.element), a.offset) < (rank(b.element), b.offset)
        }.map(\.element)
        return Array(shown.prefix(60))
    }

    /// The FAVORITES and RESULTS labels around the favorites. No labels without a favorite.
    static func labeled(_ list: [Entry]) -> [Entry] {
        guard list.first?.favorite == true else { return list }
        let n = list.firstIndex { !$0.favorite } ?? list.count
        let rest = list[n...]
        return [.label(Favorites.title.uppercased(), star: true)] + list[..<n] + (rest.isEmpty ? [] : [.label("RESULTS")] + rest)
    }

    private func filter(_ q: String) {
        shown = Self.labeled(Self.match(all, query: q, picking: picking))
        table.reloadData()
        if let i = shown.firstIndex(where: { !$0.isLabel }) { table.selectRowIndexes([i], byExtendingSelection: false) }
    }

    func controlTextDidChange(_ obj: Notification) { filter(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): move(1); return true
        case #selector(NSResponder.moveUp(_:)): move(-1); return true
        case #selector(NSResponder.insertNewline(_:)): pick(); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        default: return false
        }
    }

    private func move(_ d: Int) {
        guard !shown.isEmpty else { return }
        var i = max(0, min(shown.count - 1, table.selectedRow + d))
        while shown[i].isLabel, i + d >= 0, i + d < shown.count { i += d }
        guard !shown[i].isLabel else { return }
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
    }

    @objc private func pick() {
        let i = table.selectedRow
        guard i >= 0, i < shown.count, !shown[i].isLabel else { return }
        let e = shown[i]
        close()
        e.run()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = shown[row]
        let v = NSTableCellView()
        if e.isLabel {
            let lead: [NSView] = e.symbol.isEmpty ? [] : [Favorites.glyph(size: 10)]
            let s = NSStackView(h: lead + [NSTextField.text(e.title, size: 10.5, weight: .semibold, color: Palette.dim)], spacing: 5)
            v.addSubview(s)
            NSLayoutConstraint.activate([
                s.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 8),
                s.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -3),
            ])
            v.setAccessibilityLabel(e.title)
            return v
        }
        let s = NSStackView(h: [Glyph(e.symbol, color: Palette.mut, size: 13),
                                NSTextField.text(e.title, size: 13),
                                NSTextField.text(e.detail, size: 11.5, color: Palette.dim),
                                Spacer(),
                                Chiplet(e.kind, color: Palette.dim)], spacing: 8)
        v.addSubview(s)
        NSLayoutConstraint.activate([
            s.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 8),
            s.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -8),
            s.centerYAnchor.constraint(equalTo: v.centerYAnchor),
        ])
        v.setAccessibilityLabel("\(e.kind): \(e.title), \(e.detail)")
        return v
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { !shown[row].isLabel }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { shown[row].isLabel ? 24 : 34 }
}
