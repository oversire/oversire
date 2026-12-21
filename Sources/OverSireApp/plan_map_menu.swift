import Cocoa
import OverSireCore

// ─── Map menu (OVERSIRE-1086) ────────────────────────────────────────────────
// The menu of the Map: one item, many items, or an item of another project. `MapMenuModel` is pure and gives the entries.
// `MapMenu` makes the native menu and runs the actions. The bar of the selection shows the same entries as buttons.

/// One action of the Map menu. The keys are in upper case and in map order.
enum MapAction: Equatable {
    case open(String)
    case openInTracker(String)
    case plan(String)
    case ship(String)
    case oneSession(String)
    case addToQueue([String])
    case pin([String])
    case selectChains([String])
    case addBlocker(String)
    /// `from` waits for `to`.
    case removeLink(from: String, to: String)
    case copyKeys([String])
    case planTogether([String])
    case shipInOrder([String])
    case clear

    /// The name of the case, for the identifiers `map-menu-<action>`.
    var name: String {
        switch self {
        case .open: return "open"
        case .openInTracker: return "openInTracker"
        case .plan: return "plan"
        case .ship: return "ship"
        case .oneSession: return "oneSession"
        case .addToQueue: return "addToQueue"
        case .pin: return "pin"
        case .selectChains: return "selectChains"
        case .addBlocker: return "addBlocker"
        case .removeLink: return "removeLink"
        case .copyKeys: return "copyKeys"
        case .planTogether: return "planTogether"
        case .shipInOrder: return "shipInOrder"
        case .clear: return "clear"
        }
    }

    /// Each key of the action, in order.
    var keys: [String] {
        switch self {
        case .open(let k), .openInTracker(let k), .plan(let k), .ship(let k), .oneSession(let k), .addBlocker(let k): return [k]
        case .removeLink(let from, let to): return [from, to]
        case .addToQueue(let ks), .pin(let ks), .selectChains(let ks), .copyKeys(let ks), .planTogether(let ks), .shipInOrder(let ks): return ks
        case .clear: return []
        }
    }
}

/// One line of the Map menu. A nil action is a separator.
struct MapMenuEntry: Equatable {
    let title: String
    let action: MapAction?
    let enabled: Bool
    /// The key equivalent, shown only: "c" for Copy keys, "esc" for Clear. Empty for none.
    let key: String
    let help: String?
}

/// A blocker link between an item of the project and an item of another project: `from` waits for `to`.
struct MapLink: Equatable {
    let from: String
    let to: String
}

enum MapMenuModel {
    /// "Plan N together" takes at most this many items (OVERSIRE-1088).
    static let maxTogether = 20
    /// The help of a command that this build does not run.
    static let unavailable = "This command is not available."
    static let copyKey = "c"
    static let clearKey = "esc"
    static let separator = MapMenuEntry(title: "", action: nil, enabled: false, key: "", help: nil)

    /// The entries of the menu, top to bottom. `selection` is in map order. `external`: the node is an item of another project.
    /// `together`, `shipMany` and `queueMany`: the commands for many items are in this build. The keys of other projects in
    /// a selection of many items stay out of the commands: the entries act on the keys of `project`.
    static func entries(selection: [String], external: Bool, project: String, plan: Runbook?, ship: Runbook?, tracker: String, canPin: Bool,
                        live: (String) -> Bool, queued: (String) -> Bool, maxTogether: Int, together: Bool = false, shipMany: Bool = false,
                        queueMany: Bool = false, links: [MapLink] = []) -> [MapMenuEntry] {
        guard let first = selection.first else { return [] }
        if external { return externalMenu(first, project: project, tracker: tracker, links: links) }
        if selection.count > 1 {
            return manyMenu(selection, project: project, canPin: canPin, live: live, queued: queued, maxTogether: maxTogether,
                            together: together, shipMany: shipMany, queueMany: queueMany)
        }
        return oneMenu(first, project: project, plan: plan, ship: ship, tracker: tracker, canPin: canPin, queued: queued, queueMany: queueMany)
    }

    /// The project of a key: the part before the last hyphen. "OVERSIRE-432" gives "OVERSIRE".
    static func project(of key: String) -> String {
        let k = key.uppercased()
        guard let dash = k.lastIndex(of: "-") else { return k }
        return String(k[..<dash])
    }

    private static func oneMenu(_ k: String, project: String, plan: Runbook?, ship: Runbook?, tracker: String, canPin: Bool,
                                queued: (String) -> Bool, queueMany: Bool) -> [MapMenuEntry] {
        var out = [open(k), openInTracker(k, tracker), separator, runbook("Plan", plan, on: k), runbook("Ship", ship, on: k),
                   MapMenuEntry(title: "One session…", action: .oneSession(k), enabled: true, key: "", help: "Opens the Start dialog: one agent session on the item.")]
        if queueMany {
            let inQueue = queued(k)
            out.append(MapMenuEntry(title: "Add to the queue", action: .addToQueue([k]), enabled: !inQueue, key: "",
                                    help: inQueue ? "\(k) is in the queue." : "Adds \(k) to the queue."))
        }
        if canPin { out.append(pin(k, project: project)) }
        out += [separator,
                MapMenuEntry(title: "Select its chain", action: .selectChains([k]), enabled: true, key: "", help: "Adds the blockers and the dependents of \(k) to the selection."),
                MapMenuEntry(title: "Add a blocker…", action: .addBlocker(k), enabled: true, key: "",
                             help: "Asks for a key of any project of the tracker workspace. \(k) waits for that item."),
                copy("Copy key", [k])]
        return out
    }

    /// The menu of many items. The commands act on the keys of the project, in map order.
    private static func manyMenu(_ selection: [String], project: String, canPin: Bool, live: (String) -> Bool, queued: (String) -> Bool,
                                 maxTogether: Int, together: Bool, shipMany: Bool, queueMany: Bool) -> [MapMenuEntry] {
        let id = project.uppercased()
        let own = selection.filter { Self.project(of: $0) == id }
        let others = selection.filter { Self.project(of: $0) != id }
        let n = own.count, leftOut = Self.leftOut(others)
        var out: [MapMenuEntry] = []
        if together {
            let busy = own.first(where: live), fits = n >= 2 && n <= maxTogether
            let help = busy.map { "\($0) has a live session" }
                ?? (fits ? "One session plans the \(n) items together." : n < 2 ? "Select two items of \(project) or more." : "Plan at most \(maxTogether) items together. Deselect some items.")
            out.append(MapMenuEntry(title: "Plan \(n) together" + leftOut, action: .planTogether(own), enabled: fits && busy == nil, key: "", help: help))
        }
        if shipMany {
            out.append(MapMenuEntry(title: "Ship \(n) in map order" + leftOut, action: .shipInOrder(own), enabled: n > 0, key: "",
                                    help: n == 0 ? "Select an item of \(project)." : "\(n) group\(n == 1 ? "" : "s"), one for each item, in map order."))
        }
        if queueMany {
            let fresh = own.filter { !queued($0) }, inQueue = n - fresh.count
            let title: String
            if n == 0 { title = "Add to the queue" + leftOut }
            else if fresh.isEmpty { title = "Add to the queue (all \(n) are in it)" }
            else {
                let note = leftOut.isEmpty ? (inQueue > 0 ? " (\(inQueue) \(inQueue == 1 ? "is" : "are") in it)" : " (in map order)") : leftOut
                title = "Add \(fresh.count) to the queue" + note
            }
            let help = n == 0 ? "Select an item of \(project)." : inQueue == 0 ? "The items go into the queue in map order." : inQueue == n ? "All \(n) items are in the queue."
                : "The items go into the queue in map order. \(inQueue) \(inQueue == 1 ? "is" : "are") in the queue already."
            out.append(MapMenuEntry(title: title, action: .addToQueue(fresh), enabled: !fresh.isEmpty, key: "", help: help))
        }
        if canPin, let first = own.first { out.append(pin(first, project: project)) }
        out += [separator,
                MapMenuEntry(title: "Select their chains", action: .selectChains(selection), enabled: true, key: "", help: "Adds the blockers and the dependents of each item to the selection."),
                copy("Copy keys", selection),
                MapMenuEntry(title: "Clear the selection", action: .clear, enabled: true, key: clearKey, help: nil)]
        return out
    }

    /// The menu of an item of another project: one "Remove the link" entry for each link to the project.
    private static func externalMenu(_ k: String, project: String, tracker: String, links: [MapLink]) -> [MapMenuEntry] {
        var out = [open(k), openInTracker(k, tracker), separator,
                   MapMenuEntry(title: "Select its chain", action: .selectChains([k]), enabled: true, key: "", help: "Adds the items of \(project) that link to it to the selection.")]
        for l in links {
            let other = l.from == k ? l.to : l.from
            out.append(MapMenuEntry(title: links.count == 1 ? "Remove the link" : "Remove the link to \(other)", action: .removeLink(from: l.from, to: l.to),
                                    enabled: true, key: "", help: "\(l.from) no longer waits for \(l.to)."))
        }
        out.append(copy("Copy key", [k]))
        return out
    }

    /// " (1 of SLING is left out)": the keys of other projects in a selection of many items.
    private static func leftOut(_ others: [String]) -> String {
        guard !others.isEmpty else { return "" }
        let names = Set(others.map { project(of: $0) }).sorted().joined(separator: ", ")
        return " (\(others.count) of \(names) \(others.count == 1 ? "is" : "are") left out)"
    }

    private static func open(_ k: String) -> MapMenuEntry {
        MapMenuEntry(title: "Open", action: .open(k), enabled: true, key: "", help: "Opens the item page. A double-click does the same.")
    }

    private static func openInTracker(_ k: String, _ tracker: String) -> MapMenuEntry {
        MapMenuEntry(title: "Open in \(tracker)", action: .openInTracker(k), enabled: true, key: "", help: "Opens the item in \(tracker). ⌥ and a double-click does the same.")
    }

    /// "Plan (runbook Plan)". No runbook: the entry is off and the help names the setting.
    private static func runbook(_ role: String, _ book: Runbook?, on k: String) -> MapMenuEntry {
        MapMenuEntry(title: book.map { "\(role) (runbook \($0.name))" } ?? "\(role) (no runbook)", action: role == "Plan" ? .plan(k) : .ship(k),
                     enabled: book != nil, key: "", help: book.map { "Runs \($0.name) on \(k)." } ?? "Pick a \(role) runbook in the project settings")
    }

    /// "Pin first in the queue": the first key in map order.
    private static func pin(_ k: String, project: String) -> MapMenuEntry {
        MapMenuEntry(title: "Pin first in the queue", action: .pin([k]), enabled: true, key: "", help: "Pins \(k) to the top of the queue of \(project).")
    }

    private static func copy(_ title: String, _ keys: [String]) -> MapMenuEntry {
        MapMenuEntry(title: title, action: .copyKeys(keys), enabled: true, key: copyKey, help: "Copies the keys in map order, separated by spaces.")
    }
}

/// The native menu of the Map, and the actions of its entries. The pane of the Map holds one.
final class MapMenu: NSObject, NSMenuDelegate {
    private weak var host: PlanHost?
    private let snap: ProjectSnapshot
    private let graph: PlanGraph
    private let schedule: PlanSchedule?
    /// The view under the menu. Its window gets the alerts and the dialogs.
    weak var anchor: NSView?
    /// The selection of the map, and the way to change it: "Select its chain" and "Clear the selection".
    var selection: () -> MapSelection = { MapSelection() }
    var onSelect: (MapSelection) -> Void = { _ in }
    /// Asks before a link is removed. The tests replace it.
    var confirmRemove: (String, NSWindow?, @escaping () -> Void) -> Void = { info, window, yes in
        AlertConfirm.ask("Remove the link?", info: info, button: "Remove", in: window, yes)
    }
    /// For the tests: a private pasteboard.
    var pasteboard = NSPasteboard.general

    init(host: PlanHost, snap: ProjectSnapshot, graph: PlanGraph, schedule: PlanSchedule?) {
        self.host = host
        self.snap = snap
        self.graph = graph
        self.schedule = schedule
        super.init()
    }

    /// The entries of the menu for the selection, in map order. `external`: the node is an item of another project.
    func entries(for s: MapSelection, external: Bool) -> [MapMenuEntry] {
        let keys = s.ordered(graph: graph, schedule: schedule)
        return MapMenuModel.entries(selection: keys, external: external, project: snap.summary.identifier, plan: runbook(.plan), ship: runbook(.ship),
                                    tracker: ENV.trackerName(snap.summary.ref.account), canPin: true, live: live, queued: queued, maxTogether: MapMenuModel.maxTogether,
                                    together: MapMany.planTogether != nil, shipMany: MapMany.shipInOrder != nil, queueMany: MapMany.addToQueue != nil,
                                    links: external ? keys.first.map { links(of: $0) } ?? [] : [])
    }

    /// The native menu of the entries. Each item has the identifier `map-menu-<action>`.
    func menu(for s: MapSelection, external: Bool) -> NSMenu {
        let m = NSMenu()
        // The entries say themselves when they are off.
        m.autoenablesItems = false
        m.delegate = self
        for e in entries(for: s, external: external) {
            guard let a = e.action else { m.addItem(.separator()); continue }
            let item = ClosureItem(e.title) { [weak self] in
                guard let self, let anchor = self.anchor else { return }
                self.perform(a, anchor: anchor)
            }
            item.isEnabled = e.enabled
            item.toolTip = e.help
            item.identifier = NSUserInterfaceItemIdentifier("map-menu-" + a.name)
            // The keys show only: the menu itself takes Esc, and ⌘C is a key of the map.
            if e.key == MapMenuModel.copyKey { item.keyEquivalent = e.key; item.keyEquivalentModifierMask = .command }
            else if e.key == MapMenuModel.clearKey { item.keyEquivalent = "\u{1b}" }
            m.addItem(item)
        }
        return m
    }

    func menuDidClose(_ menu: NSMenu) {
        // The map keeps the key focus: the arrow keys go on from the node.
        anchor?.window?.makeFirstResponder(anchor)
    }

    /// Runs one entry. `anchor` is in the window of the map: alerts and dialogs open there.
    func perform(_ a: MapAction, anchor: NSView) {
        guard let host else { return }
        let data = host.data, window = anchor.window
        switch a {
        case .open(let k): host.go(.item(k, .overview))
        case .openInTracker(let k):
            let address = item(k)?.url ?? ""
            if let url = URL(string: address), !address.isEmpty { NSWorkspace.shared.open(url) }
            else { AlertConfirm.tell("OverSire has no page of \(k)", in: window) }
        case .plan(let k): if let book = runbook(.plan) { run(book, k, anchor: anchor) }
        case .ship(let k): if let book = runbook(.ship) { run(book, k, anchor: anchor) }
        case .oneSession(let k):
            if let found = item(k) { StartDialog(data: data, item: found, snap: snap, run: .one).show(in: window) }
        case .addToQueue(let keys): MapMany.addToQueue.map { $0(keys, snap.summary, window) } ?? unavailable(anchor)
        case .shipInOrder(let keys): MapMany.shipInOrder.map { $0(keys, snap.summary, window) } ?? unavailable(anchor)
        case .planTogether(let keys): MapMany.planTogether.map { $0(keys, snap.summary, snap, window) } ?? unavailable(anchor)
        case .pin(let keys):
            guard let k = keys.first else { return }
            data.actions.click("queue.pin", ["key": .string(k), "off": .bool(false)], in: window, done: { r in
                if case .ok = r { self.toast(r.summary, in: window) }
            })
        case .selectChains(let keys):
            var s = selection()
            for k in keys { s.add(chain(of: k)) }
            onSelect(s)
        case .addBlocker(let k):
            guard let found = item(k) else { return }
            MapBlockerSheet.present(over: window, item: found, snap: snap, graph: graph) { [weak self] other in self?.relate(k, blockedBy: other, anchor: anchor) }
        case .removeLink(let from, let to):
            confirmRemove("\(from) no longer waits for \(to).", window) { [weak self] in self?.removeLink(from, to: to, anchor: anchor) }
        case .copyKeys(let keys):
            let text = keys.joined(separator: " ")
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            toast("Copied " + text, in: window)
        case .clear: onSelect(MapSelection())
        }
    }

    /// A toast in the window of the map. The callers run on the main thread.
    private func toast(_ text: String, action: (title: String, run: () -> Void)? = nil, in window: NSWindow?) {
        _ = MainActor.assumeIsolated { PageToast.show(text, action: action, in: window) }
    }

    private func runbook(_ role: RunbookRole) -> Runbook? { PROJECTS_CFG.runbook(for: snap.summary.identifier, use: role) }

    /// A session of the key is starting, works, or waits for the agent.
    private func live(_ k: String) -> Bool {
        guard let a = host?.data.agentIndex.agent(k) else { return false }
        return a.phase == .starting || a.phase == .working || a.phase == .waiting
    }

    private func queued(_ k: String) -> Bool { host?.data.queue.contains(k) ?? false }

    /// The item of a key of the project, else the loaded item of another project.
    private func item(_ key: String) -> Item? {
        let k = key.uppercased()
        return snap.items.first { $0.key == k } ?? host?.data.projectStore.item(key: k)?.item
    }

    /// The chain of a key for "Select its chain". A key of another project has no node: its chain is the key and the chains
    /// of the items of the project that link to it.
    private func chain(of key: String) -> [String] {
        let c = graph.chain(of: key)
        if !c.isEmpty { return c }
        let k = key.uppercased()
        let linked = graph.order.filter { graph.nodes[$0]?.external.contains(k) == true || graph.nodes[$0]?.outsideDependents.contains(k) == true }
        return [k] + linked.flatMap { graph.chain(of: $0) }
    }

    /// The links of an item of another project to the items of the project: `from` waits for `to`.
    private func links(of key: String) -> [MapLink] {
        let k = key.uppercased()
        let blocks = graph.order.filter { graph.nodes[$0]?.external.contains(k) == true }.map { MapLink(from: $0, to: k) }
        let waits = graph.order.filter { graph.nodes[$0]?.outsideDependents.contains(k) == true }.map { MapLink(from: k, to: $0) }
        return blocks + waits
    }

    /// "Plan" and "Ship": the runbook of the project on the item, as on the item page. An unplanned item gets the ship gate.
    private func run(_ book: Runbook, _ key: String, anchor: NSView) {
        guard let host, let found = item(key) else { return }
        SessionStartMenu(host.data).runbook(book, found, snap: snap, at: anchor) { [weak self] _ in
            self?.toast("\(book.name) runs on \(key)", action: ("Open", { [weak host] in host?.go(.item(key, .runbook)) }), in: anchor.window)
        }
    }

    private func unavailable(_ anchor: NSView) { AlertConfirm.tell(MapMenuModel.unavailable, in: anchor.window) }

    private func relate(_ key: String, blockedBy other: String, anchor: NSView) {
        host?.data.actions.click("item.relate", ["key": .string(key), "kind": .string(RelationKind.blockedBy.rawValue), "other": .string(other)], in: anchor.window)
    }

    /// The link is on the item of the project: it waits for the other item, or the other item waits for it.
    private func removeLink(_ from: String, to: String, anchor: NSView) {
        let own = graph.nodes[from] != nil ? (key: from, kind: RelationKind.blockedBy, other: to) : (key: to, kind: RelationKind.blocks, other: from)
        host?.data.actions.click("item.relate", ["key": .string(own.key), "kind": .string(own.kind.rawValue), "other": .string(own.other), "remove": .bool(true)],
                                 in: anchor.window, asked: true)
    }
}

/// "Add a blocker…": a sheet with a key field and the open items of the project. A click on an item puts its key in the field.
/// Add gives the key to `done`.
final class MapBlockerSheet: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var open: MapBlockerSheet?

    private let item: Item
    private let project: String
    private let done: (String) -> Void
    private let sheet = DialogSheet(title: "", width: 480)
    private let field = NSTextField()
    private let table = NSTableView()
    private let all: [Item]
    private var shown: [Item] = []

    /// The list has the open items of the project, with no item that is already a blocker of `item`.
    static func present(over window: NSWindow?, item: Item, snap: ProjectSnapshot, graph: PlanGraph, done: @escaping (String) -> Void) {
        let node = graph.nodes[item.key.uppercased()]
        let linked = Set((node?.blockers ?? []) + (node?.external ?? []))
        let all = snap.items.filter { $0.key != item.key && !snap.isFinished($0) && !linked.contains($0.key.uppercased()) }
            .sorted { PlanGraph.keyOrder($0.key, $1.key) }
        let s = MapBlockerSheet(item: item, project: snap.summary.identifier, all: all, done: done)
        open = s
        s.show(over: window)
    }

    private init(item: Item, project: String, all: [Item], done: @escaping (String) -> Void) {
        self.item = item
        self.project = project
        self.all = all
        self.done = done
        super.init()
    }

    private func show(over window: NSWindow?) {
        sheet.setTitle("Add a blocker to \(item.key)")
        _ = sheet.note("\(item.key) waits for the blocker. Type a key of any project of the tracker workspace, or pick an open item of \(project).")
        field.placeholderString = "KEY, for example \(project)-166"
        field.font = .systemFont(ofSize: 13)
        field.setAccessibilityLabel("Blocker key")
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        sheet.stack.addFull(field)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        table.headerView = nil
        table.rowHeight = 24
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(add)
        table.setAccessibilityLabel("Open items of \(project)")
        scroll.documentView = table
        scroll.heightAnchor.constraint(equalToConstant: 150).isActive = true
        sheet.stack.addFull(scroll)
        sheet.onClose = { if MapBlockerSheet.open === self { MapBlockerSheet.open = nil } }
        sheet.buttons(cancel: "Cancel", primary: "Add", onCancel: { [weak self] in self?.sheet.dismiss() }, onPrimary: { [weak self] in self?.add() })
        sheet.primaryButton?.isEnabled = false
        sheet.present(over: window)
        sheet.makeFirstResponder(field)
        filter()
    }

    /// The list shows the open items that match the field.
    private func filter() {
        let q = field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        shown = q.isEmpty ? all : all.filter { $0.key.lowercased().contains(q) || $0.title.lowercased().contains(q) }
        table.reloadData()
        sheet.primaryButton?.isEnabled = !q.isEmpty
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("item")
        let v = (tableView.makeView(withIdentifier: id, owner: self) as? NSTextField) ?? {
            let t = NSTextField(labelWithString: "")
            t.identifier = id
            t.font = .systemFont(ofSize: 12.5)
            t.lineBreakMode = .byTruncatingTail
            return t
        }()
        let i = shown[row]
        v.stringValue = "\(i.key) · \(i.title)"
        v.toolTip = i.title
        return v
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard shown.indices.contains(table.selectedRow) else { return }
        field.stringValue = shown[table.selectedRow].key
        filter()
    }

    @objc private func add() {
        let other = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !other.isEmpty else { return }
        sheet.dismiss()
        done(other)
    }
}

/// The entries of the Map menu as a plain view, for `--uishots`: a native menu is not in a window snapshot.
/// The first entry shows the highlight of an open menu.
final class MapMenuPreview: Box {
    static let minWidth: CGFloat = 260

    init(_ entries: [MapMenuEntry]) {
        super.init(fill: Palette.raise, border: Palette.line, radius: 8)
        translatesAutoresizingMaskIntoConstraints = true
        shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 18
            s.shadowOffset = NSSize(width: 0, height: -6)
            s.shadowColor = NSColor.black.withAlphaComponent(0.35)
            return s
        }()
        let rows = NSStackView(v: [], spacing: 0)
        var lit = true
        for e in entries {
            guard e.action != nil else { rows.addArrangedSubview(Self.rule()); continue }
            var views: [NSView] = [NSTextField.text(e.title, size: 13, color: e.enabled ? Palette.fg : Palette.dim)]
            if !e.key.isEmpty { views.append(NSTextField.text(Self.shown(e.key), size: 13, color: e.enabled ? Palette.mut : Palette.dim, mono: true)) }
            let text = NSStackView(h: views + [Spacer()], spacing: 24)
            text.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
            let row: NSView
            if lit {
                let b = Box(fill: Palette.acc.withAlphaComponent(0.22), border: nil, radius: 6)
                b.addSubview(text)
                NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: b.leadingAnchor), text.trailingAnchor.constraint(equalTo: b.trailingAnchor),
                                             text.topAnchor.constraint(equalTo: b.topAnchor), text.bottomAnchor.constraint(equalTo: b.bottomAnchor)])
                row = b
            } else { row = text }
            lit = false
            row.toolTip = e.help
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.menuItem)
            row.setAccessibilityLabel(e.title)
            row.setAccessibilityEnabled(e.enabled)
            rows.addFull(row)
        }
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), rows.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            rows.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minWidth - 8),
        ])
        layoutSubtreeIfNeeded()
        let s = rows.fittingSize
        frame.size = NSSize(width: max(Self.minWidth, ceil(s.width) + 8), height: ceil(s.height) + 8)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Map menu")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// "⌘C" for "c" and "esc" for the Esc key, as a native menu shows them.
    private static func shown(_ key: String) -> String { key == "esc" ? "esc" : "⌘" + key.uppercased() }

    /// A line across the menu, with room above and below.
    private static func rule() -> NSView {
        let line = Box(fill: Palette.line, border: nil, radius: 0)
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        let pad = NSStackView(v: [line], spacing: 0)
        pad.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        line.widthAnchor.constraint(equalTo: pad.widthAnchor, constant: -12).isActive = true
        pad.setAccessibilityElement(false)
        return pad
    }
}
