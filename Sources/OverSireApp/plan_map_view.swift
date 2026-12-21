import Cocoa
import OverSireCore

// ─── Plan › Map ──────────────────────────────────────────────────────────────
// One graph of the project on a canvas (OVERSIRE-1064). The user zooms and pans. The ruler stays on top and the gutter
// on the left. Each state has a glyph and each edge kind a line style, so color is never the only signal.
// The user selects one item or many (OVERSIRE-1085). A bar at the bottom of the canvas shows the selection.
// A right-click menu acts on the selection (OVERSIRE-1086).

/// The Map segment of the Plan tab: the critical strip, the canvas in a framed box, the bar of the selection and the legend.
final class PlanMapPane: NSView, PlanToolbarProviding {
    /// For `--uishots`: the key whose tip stays open.
    static var preset: String?
    /// The zoom and pan of the canvas, by project identifier. A new build keeps it. A shot sets it.
    static var views: [String: PlanCanvasTransform] = [:]

    private let model: PlanModel
    private let controls: PlanControls
    private weak var host: PlanHost?
    private let geometry: PlanMapModel
    private let map: PlanMapView
    private let mapMenu: MapMenu
    private let box = Box(fill: Palette.bg, border: Palette.line, radius: 10)
    /// Nil when no node is critical.
    private var strip: PlanCriticalStrip?
    private let bar = MapSelectionBar()
    private var tips: PlanTipPresenter!
    private weak var percent: ActionButton?
    private var placed = false
    /// The content rect to show after the first layout: the place of a jump from another view.
    private var pending: CGRect?

    init(_ model: PlanModel, controls: PlanControls, host: PlanHost) {
        self.model = model
        self.controls = controls
        self.host = host
        let ident = model.ident
        var target: (key: String?, epic: EpicID?)?
        if let f = controls.focus, f.segment == .map {
            target = (f.key?.uppercased(), f.epic)
            controls.focus = nil
        }
        let layout = PlanMapLayout.build(model.graph, schedule: model.schedule, grouping: controls.grouping)
        geometry = PlanMapModel.build(layout, graph: model.graph, schedule: model.schedule, signals: model.signals,
                                      label: { PlanMapModel.spoken($0, plan: model) })
        if let t = target {
            if let k = t.key, let n = geometry.node(k) { pending = n.frame }
            else if let e = t.epic, let l = geometry.lanes.first(where: { $0.id == .epic(e) }) {
                pending = CGRect(x: 0, y: l.y, width: 1, height: l.height)
            }
        }
        map = PlanMapView(geometry, plan: model, transform: .identity)
        mapMenu = MapMenu(host: host, snap: model.snap, graph: model.graph, schedule: model.schedule)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.init(1), for: .vertical)
        tips = PlanTipPresenter(container: self)
        let path = model.schedule.criticalPath(in: model.graph)
        if !path.isEmpty {
            strip = PlanCriticalStrip(path: path, days: model.schedule.end, end: model.endText(model.schedule.end) ?? "", onPick: { [weak self] in self?.jump($0) })
        }

        // The selection stays when the pane builds again. With none, the Timeline selects. A jump from another view selects its key.
        var selection = PlanSelection.many[ident] ?? MapSelection()
        if selection.isEmpty, let k = PlanSelection.keys[ident] { selection.click(k, extend: false) }
        if let k = target?.key { selection.click(k, extend: false) }
        selection.keep(Set(geometry.nodes.map(\.key)))
        map.criticalOnly = controls.criticalOnly
        map.onSelection = { [weak self] s in self?.apply(s) }
        map.onHover = { [weak self] target, rect in self?.hover(target, rect) }
        map.onOpen = { [weak self] k, inTracker in self?.open(k, inTracker: inTracker) }
        map.onTransform = { [weak self] t in self?.transformed(t) }
        map.onMenu = { [weak self] s, node, point in self?.showMenu(s, node: node, at: point) }
        map.onCopyKeys = { [weak self] keys in
            guard let self else { return }
            self.mapMenu.perform(.copyKeys(keys), anchor: self.map)
        }
        bar.onClear = { [weak self] in self?.apply(MapSelection()) }
        bar.actions = { [weak self] ordered, many in self?.barButtons(ordered, many: many) ?? [] }
        // The menu changes the selection through the pane, and its alerts open on the window of the map.
        mapMenu.anchor = map
        mapMenu.selection = { [weak self] in self?.map.selection ?? MapSelection() }
        mapMenu.onSelect = { [weak self] in self?.apply($0) }

        box.addSubview(map)
        // The bar floats at the bottom of the canvas, in the middle.
        box.addSubview(bar, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: box.centerXAnchor), bar.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            bar.widthAnchor.constraint(lessThanOrEqualTo: box.widthAnchor, constant: -24),
        ])
        let legend = Self.legend()
        var views: [NSView] = [box, legend]
        if let strip { views.insert(strip, at: 0) }
        for v in views { addSubview(v) }
        // With no critical node there is no strip, and the box goes to the top.
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: strip?.bottomAnchor ?? topAnchor, constant: strip == nil ? 0 : 8),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor), box.heightAnchor.constraint(greaterThanOrEqualToConstant: 320),
            map.topAnchor.constraint(equalTo: box.topAnchor, constant: 1), map.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -1),
            map.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 1), map.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -1),
            legend.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 10), legend.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            legend.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor), legend.bottomAnchor.constraint(equalTo: bottomAnchor),
            strip?.topAnchor.constraint(equalTo: topAnchor), strip?.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            strip?.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ].compactMap { $0 })
        setAccessibilityElement(false)
        apply(selection)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The first layout sets the zoom and the pan: the saved ones, else the fit.
    override func layout() {
        super.layout()
        guard !placed, map.bounds.width > 0, map.bounds.height > 0 else { return }
        placed = true
        map.place(saved: Self.views[model.ident], show: pending)
        pending = nil
        if let k = Self.preset, let n = geometry.node(k) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.tips.pinned = true
                self.map.preset(.node(n.key))
            }
        }
    }

    // MARK: Toolbar

    /// "Epic lanes | One graph", "◆ Critical only", the Find field, "Links N + M external", then −, the percent, + and Fit.
    func toolbarViews() -> [NSView] {
        let c = controls
        let grouping = Segmented(["Epic lanes", "One graph"], selected: c.grouping == .epicLanes ? 0 : 1, label: "Map grouping", saves: false) { [weak self] i in
            c.grouping = i == 0 ? .epicLanes : .oneGraph
            self?.host?.planChanged()
        }
        let only = ToggleChip("◆ Critical only", on: c.criticalOnly) { [weak self] in
            c.criticalOnly.toggle()
            self?.host?.planChanged()
        }
        let find = PlanFindField(placeholder: "Find · 432 or SLING-940", label: "Find an item on the map") { [weak self] text in
            guard let self, self.find(text) != nil else { return }
            // The map takes the focus, so the arrow keys continue from the found node.
            DispatchQueue.main.async { self.window?.makeFirstResponder(self.map) }
        }
        let links = Self.links(geometry)
        let out = Self.small("−", "Zoom out") { [weak self] in self?.map.zoom(by: 1 / 1.25) }
        let percent = Self.small(Self.percentText(map.transform.k), "Zoom to 100 %") { [weak self] in self?.map.zoomTo(1) }
        // A fixed width, so the toolbar does not move at each zoom. Under the compression resistance: a wider title still wins.
        let width = percent.widthAnchor.constraint(equalToConstant: 72)
        width.priority = .init(999)
        width.isActive = true
        self.percent = percent
        let zoomIn = Self.small("+", "Zoom in") { [weak self] in self?.map.zoom(by: 1.25) }
        let fit = Self.small("Fit", "Fit the map in the view") { [weak self] in self?.map.fit() }
        return [grouping, only, find, links, out, percent, zoomIn, fit]
    }

    private static func small(_ title: String, _ label: String, _ run: @escaping () -> Void) -> ActionButton {
        let b = ActionButton(title, style: .plain) { run() }
        b.controlSize = .small
        b.setAccessibilityLabel(label)
        b.toolTip = label
        return b
    }

    private static func percentText(_ k: CGFloat) -> String { "\(Int((k * 100).rounded())) %" }

    /// "Links 14 + 2 external": the drawn edges between the items of the project, then the links to other projects.
    private static func links(_ g: PlanMapModel) -> NSTextField {
        let outer = g.edges.filter { $0.line == .outside }.count
        let inner = g.edges.count - outer
        let text = "Links \(inner)" + (outer > 0 ? " + \(outer) external" : "")
        let spoken = "\(inner) links between the items of this project"
            + (outer > 0 ? ", \(outer) links to items of other projects. The links through other items do not draw." : "")
        let t = NSTextField.text(text, size: 12, color: Palette.dim)
        t.toolTip = spoken
        t.setAccessibilityLabel(spoken)
        return t
    }

    private func transformed(_ t: PlanCanvasTransform) {
        Self.views[model.ident] = t
        percent?.title = Self.percentText(t.k)
    }

    // MARK: Select, open, hover

    /// Keeps a new selection of the map: the project store, the strip and the bar.
    private func apply(_ s: MapSelection) {
        PlanSelection.many[model.ident] = s
        PlanSelection.keys[model.ident] = s.anchor
        map.selection = s
        strip?.selected = s.keys
        bar.show(s, ordered: s.ordered(graph: model.graph, schedule: model.schedule), title: barTitle)
    }

    /// The second text of the bar for one key: the title of the item. An item of another project names its project.
    private func barTitle(_ key: String) -> String {
        if model.graph.nodes[key] != nil { return model.title(key) }
        guard let f = PlanOutsideFacts(key: key, model: model) else { return key }
        return (f.title.map { $0 + " · " } ?? "") + (f.watched ? "item of \(f.project)" : "\(f.project) · \(f.state)")
    }

    /// "Select its chain": the blockers and the dependents of the key join the selection.
    func selectChain(of key: String) {
        var s = map.selection
        s.add(model.graph.chain(of: key))
        apply(s)
    }

    /// "432" selects OVERSIRE-432. "SLING-940" selects the node with that key, also in another project.
    /// An unknown key changes nothing. The node comes into the middle of the canvas.
    @discardableResult
    func find(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard !t.isEmpty else { return nil }
        let key = t.allSatisfy(\.isNumber) ? model.ident.uppercased() + "-" + t : t
        guard geometry.node(key) != nil else { return nil }
        jump(key)
        return key
    }

    private func open(_ key: String, inTracker: Bool) {
        if inTracker, let url = trackerURL(key) { NSWorkspace.shared.open(url); return }
        host?.go(.item(key, .overview))
    }

    /// The page of the item in the tracker, when a snapshot holds its address.
    private func trackerURL(_ key: String) -> URL? {
        let k = key.uppercased()
        let address = model.graph.nodes[k] != nil ? model.snap.items.first { $0.key == k }?.url : model.outsideItem(k)?.item.url
        return address.flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    // MARK: Menu

    /// The menu of the selection at a node: a right-click, ⇧F10, the context menu key or VoiceOver (OVERSIRE-1086).
    private func showMenu(_ s: MapSelection, node: String, at p: CGPoint) {
        tips.hide()
        mapMenu.menu(for: s, external: model.graph.nodes[node] == nil).popUp(positioning: nil, at: p, in: map)
    }

    /// The buttons of the bar: Open, Plan and Ship for one key; Plan N together, Ship N in map order and Add N to the queue
    /// for many keys. A button shows only when its entry is on (OVERSIRE-1086).
    private func barButtons(_ ordered: [String], many: Bool) -> [NSView] {
        let entries = mapMenu.entries(for: map.selection, external: model.graph.nodes[ordered.first ?? ""] == nil)
        /// The button of the entry with that action name. It runs the action of the entry.
        func button(_ id: String, _ title: (Int) -> String, _ name: String, primary: Bool = false, help: String) -> NSView? {
            guard let e = entries.first(where: { $0.action?.name == name }), e.enabled, let a = e.action else { return nil }
            let b = ActionButton(title(a.keys.count), style: primary ? .primary : .plain) { [weak self] in
                guard let self else { return }
                self.mapMenu.perform(a, anchor: self.map)
            }
            b.controlSize = .small
            b.identifier = NSUserInterfaceItemIdentifier(id)
            b.toolTip = help
            b.setAccessibilityLabel("\(b.title): \(help)")
            return b
        }
        guard !ordered.isEmpty else { return [] }
        if many {
            return [
                button("map-sel-together", { "Plan \($0) together" }, "planTogether", primary: true, help: "One session plans the items together."),
                button("map-sel-ship", { "Ship \($0) in map order" }, "shipInOrder", help: "One group for each item, in map order."),
                button("map-sel-queue", { "Add \($0) to the queue" }, "addToQueue", help: "The items go into the queue in map order."),
            ].compactMap { $0 }
        }
        return [
            button("map-sel-open", { _ in "Open" }, "open", help: "Opens the item page."),
            button("map-sel-plan", { _ in "Plan" }, "plan", help: "Runs the Plan runbook of the project."),
            button("map-sel-ship", { _ in "Ship" }, "ship", primary: true, help: "Runs the Ship runbook of the project."),
        ].compactMap { $0 }
    }

    /// For `--uishots`: the menu of the selection as a plain view at the node. A native menu is not in a window snapshot.
    /// The view stays in the canvas above the bar, so the strip, the bar and the legend stay visible.
    @discardableResult
    func showMenuPreview(at key: String) -> MapMenuPreview {
        // A new pane has no place for its nodes before the first layout.
        window?.contentView?.layoutSubtreeIfNeeded()
        let v = MapMenuPreview(mapMenu.entries(for: map.selection, external: model.graph.nodes[key] == nil))
        addSubview(v, positioned: .above, relativeTo: nil)
        // The bottom right of the node, where the native menu opens. The node stays visible.
        let r = map.convert(map.rect(of: key), to: self)
        let bottom = bar.isHidden ? box.frame.maxY - 4 : bar.convert(bar.bounds, to: self).minY - 8
        let c = CGRect(x: box.frame.minX + 4, y: box.frame.minY + 4, width: box.frame.width - 8, height: bottom - box.frame.minY - 4)
        v.frame.origin = NSPoint(x: min(max(c.minX, r.maxX + 4), max(c.minX, c.maxX - v.frame.width)),
                                 y: min(max(c.minY, r.maxY - 4), max(c.minY, c.maxY - v.frame.height)))
        return v
    }

    /// A jump to a key: the Find field, a chip of the strip or a link of a tip. It is a click on the node.
    private func jump(_ key: String) {
        tips.hide()
        var s = MapSelection()
        s.click(key, extend: false)
        apply(s)
        map.focus(key: key)
    }

    private func hover(_ target: PlanMapView.Target?, _ rect: CGRect) {
        guard case .node(let k)? = target, model.graph.nodes[k] != nil || PlanOutsideFacts(key: k, model: model) != nil else {
            tips.release()
            return
        }
        let rect = map.convert(rect, to: self)
        // A node of another project has its own tip: the project, the state and its links to this project.
        let content: PlanItemTip.Content = model.graph.nodes[k] != nil ? .item(k) : .outside(k)
        tips.show(content, model: model, showCritical: true, near: rect, jump: { [weak self] k in self?.jump(k) })
    }

    // MARK: Legend

    private static func legend() -> NSView {
        func entry(_ views: [NSView], _ word: String) -> NSView {
            let v = NSStackView(h: views, spacing: 6)
            v.setAccessibilityElement(true)
            v.setAccessibilityRole(.staticText)
            v.setAccessibilityLabel("Legend: " + word)
            return v
        }
        func part(_ kind: MapSwatch.Kind, _ word: String) -> NSView { entry([MapSwatch(kind), NSTextField.text(word, size: 12, color: Palette.mut)], word) }
        func mark(_ glyph: String, _ word: String) -> NSView {
            entry([NSTextField.text(glyph, size: 12, color: Palette.mut), NSTextField.text(word, size: 12, color: Palette.mut)], word)
        }
        return Wrap([
            part(.blocks, "blocks"), part(.crosses, "crosses epics"), part(.outside, "link to another project"), part(.critical, "critical path"),
            part(.noSpec, "no spec: dashed"),
            mark("↗", "item of another project"), mark("●", "runs"), mark("◇", "planning"), mark("◐", "you"), mark("○", "ready"),
            mark("◌", "waits"), mark("▲", "needs your answer"), mark("▲", "in the corner: waits on another project"),
            NSTextField.text("Double-click opens the item · ⌥ double-click opens the tracker · ⌃scroll or pinch zooms · drag pans",
                             size: 12, color: Palette.dim),
            NSTextField.text("⇧click, ⌘click or ⇧drag selects more · Esc clears · right-click or ⇧F10 opens the menu", size: 12, color: Palette.dim),
        ])
    }
}

/// The bar of a selection on the Map (OVERSIRE-1085): a panel that floats at the bottom of the canvas. One key shows its
/// key and its title. Many keys show the count and the keys in map order, at most 6, then "+N".
/// `actions` gives the buttons of the selection from the entries of the menu (OVERSIRE-1086): `map-sel-open`, `map-sel-plan`
/// and `map-sel-ship` for one key; `map-sel-together`, `map-sel-ship` and `map-sel-queue` for many keys.
private final class MapSelectionBar: Box {
    /// The keys in map order, then true when many keys are selected.
    var actions: ([String], Bool) -> [NSView] = { _, _ in [] }
    var onClear: () -> Void = {}
    private let row = NSStackView(h: [], spacing: 8)

    init() {
        super.init(fill: Palette.raise, border: Palette.line, radius: 10)
        identifier = NSUserInterfaceItemIdentifier("map-sel-bar")
        shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 18
            s.shadowOffset = NSSize(width: 0, height: -6)
            s.shadowColor = NSColor.black.withAlphaComponent(0.3)
            return s
        }()
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    /// An empty selection hides the bar. `ordered` is the selection in map order. `title` names the key of one item.
    func show(_ s: MapSelection, ordered: [String], title: (String) -> String) {
        row.clear()
        isHidden = s.isEmpty
        setAccessibilityLabel(nil)
        guard let first = ordered.first else { return }
        let lead = NSTextField.text(s.isMany ? "\(s.keys.count) selected" : first, size: 12.5, weight: .semibold,
                                    color: Palette.fg, mono: !s.isMany)
        lead.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(lead)
        let shown = ordered.prefix(6).joined(separator: ", ") + (ordered.count > 6 ? " +\(ordered.count - 6)" : "")
        let text = NSTextField.text(s.isMany ? shown : title(first), size: 11.5, color: Palette.mut, mono: s.isMany)
        if !s.isMany { text.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true }
        row.addArrangedSubview(text)
        setAccessibilityLabel(s.isMany ? "\(s.keys.count) selected: \(ordered.joined(separator: ", "))" : "Selected: \(first), \(title(first))")
        for v in actions(ordered, s.isMany) { row.addArrangedSubview(v) }
        let clear = IconButton("xmark", label: "Clear the selection", tip: "Clear the selection (Esc)") { [weak self] in self?.onClear() }
        clear.identifier = NSUserInterfaceItemIdentifier("map-sel-clear")
        row.addArrangedSubview(clear)
    }
}

/// A small drawn sample for the Map legend.
private final class MapSwatch: NSView {
    enum Kind { case blocks, crosses, outside, critical, noSpec }
    private let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let w: CGFloat = kind == .noSpec ? 22 : 26
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: w), heightAnchor.constraint(equalToConstant: 12)])
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if kind == .noSpec {
                let p = NSBezierPath(roundedRect: NSRect(x: 2, y: 1.5, width: 18, height: 9), xRadius: 3, yRadius: 3)
                p.setLineDash([4, 3], count: 2, phase: 0)
                p.lineWidth = 1
                Palette.mut.setStroke()
                p.stroke()
                return
            }
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 0, y: 6))
            p.line(to: NSPoint(x: 24, y: 6))
            p.lineWidth = kind == .critical ? 3 : 1.5
            p.lineCapStyle = .round
            if kind == .crosses { p.setLineDash([5, 3], count: 2, phase: 0) }
            if kind == .outside { p.setLineDash([1.5, 3.5], count: 2, phase: 0) }
            (kind == .critical ? PlanColor.critical : PlanMapView.edgeColor).setStroke()
            p.stroke()
        }
    }
}

/// The chain of the critical path under the toolbar: "◆ Critical path · 14 days · ends Jan 2", then one button for each
/// key. A "→" joins two start days. A long chain wraps to the next line. A click selects the key and brings its node into view.
final class PlanCriticalStrip: NSView {
    private static let semi = NSFont.systemFont(ofSize: 12, weight: .semibold)
    /// "◆ Critical path · 14 days · ends Jan 2".
    let text: String
    /// The keys of the buttons, in group order.
    private(set) var keys: [String] = []
    var onPick: (String) -> Void
    private var chips: [String: StripKey] = [:]
    /// The keys that are selected on the map. Their chips show a tint and the accent border.
    var selected: Set<String> = [] {
        didSet { for (k, c) in chips { c.on = selected.contains(k) } }
    }

    init(path: [[String]], days: Int, end: String, onPick: @escaping (String) -> Void) {
        self.onPick = onPick
        let span = "\(days) day\(days == 1 ? "" : "s")"
        text = "◆ Critical path · \(span) · ends \(end)"
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Critical path, \(span), ends \(end)")

        let title = NSMutableAttributedString(string: "◆ Critical path", attributes: [.font: Self.semi, .foregroundColor: PlanColor.critical])
        title.append(NSAttributedString(string: " · \(span) · ends \(end)", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Palette.dim]))
        let label = NSTextField.text("", size: 12, color: Palette.fg)
        label.attributedStringValue = title
        label.setAccessibilityElement(false)
        var views: [NSView] = [label, Spacer(8)]
        for (i, group) in path.enumerated() {
            if i > 0 {
                let arrow = NSTextField.text("→", size: 12, color: Palette.dim)
                arrow.setAccessibilityElement(false)
                views.append(arrow)
            }
            for k in group {
                let chip = StripKey(k) { [weak self] in self?.onPick(k) }
                chip.toolTip = "Show \(k) in the middle of the map"
                chip.setAccessibilityHelp("Shows the item in the middle of the map")
                chips[k] = chip
                keys.append(k)
                views.append(chip)
            }
        }
        let row = Wrap(views)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Presses the button of the key. False when the strip has no such key.
    @discardableResult
    func press(_ key: String) -> Bool {
        guard let c = chips[key] else { return false }
        c.onClick?()
        return true
    }
}

/// One key of the critical strip. It takes key focus, so Tab reaches each key of the chain.
private final class StripKey: Chiplet {
    var on = false {
        didSet {
            fill = on ? Palette.acc.withAlphaComponent(0.18) : Palette.raise
            border = on ? Palette.acc : Palette.line
            setAccessibilityValue(on ? "selected" : nil)
        }
    }

    init(_ key: String, _ pick: @escaping () -> Void) {
        super.init(key, color: Palette.fg, mono: true, onClick: pick)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The Find field of the Map toolbar. Return starts the find. A click elsewhere does not start one, so a click on the
/// canvas never moves the canvas under the pointer. Esc clears the field.
final class PlanFindField: NSTextField, NSTextFieldDelegate {
    private let onFind: (String) -> Void

    init(placeholder: String, label: String, _ onFind: @escaping (String) -> Void) {
        self.onFind = onFind
        super.init(frame: .zero)
        placeholderString = placeholder
        font = .systemFont(ofSize: 12)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
        delegate = self
        usesSingleLineMode = true
        setContentHuggingPriority(.init(1), for: .horizontal)
        // A fixed width. It gives way only to a required constraint.
        let w = widthAnchor.constraint(equalToConstant: 168)
        w.priority = .init(999)
        w.isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            textView.insertNewlineIgnoringFieldEditor(nil)
            onFind(stringValue)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            stringValue = ""
            return true
        default: return false
        }
    }
}

/// The drawn map: a canvas of content points, with a ruler on top and a gutter on the left. The ruler and the gutter
/// stay in place when the canvas pans. Hover or keyboard focus dims the nodes that are not linked and shows the tip.
/// A click selects. ⇧ or ⌘ with a click, Space and a ⇧ drag select many items. A double-click opens the item, with ⌥
/// in the tracker. Return opens the focused node. A right-click, ⇧F10 and the context menu key open the menu of the
/// selection at a node. ⌘C copies the selected keys in map order.
final class PlanMapView: NSView {
    enum Target: Equatable { case node(String) }

    static let edgeColor = NSColor(name: nil) { a in
        Palette.isDark(a) ? NSColor(srgbRed: 0x6F / 255.0, green: 0x73 / 255.0, blue: 0x7C / 255.0, alpha: 1)
                          : NSColor(srgbRed: 0x8A / 255.0, green: 0x8E / 255.0, blue: 0x96 / 255.0, alpha: 1)
    }

    let model: PlanMapModel
    let plan: PlanModel
    var transform: PlanCanvasTransform { didSet { needsDisplay = true } }
    /// True: only the critical nodes and edges draw in full.
    var criticalOnly = false { didSet { if criticalOnly != oldValue { needsDisplay = true } } }
    /// Each new selection of the map, after a click, a key or a rectangle.
    var onSelection: (MapSelection) -> Void = { _ in }
    /// The target and its rect in view points. Nil when the pointer leaves the target.
    var onHover: (Target?, CGRect) -> Void = { _, _ in }
    /// Opens the key: in the app, or in the tracker when the second value is true (⌥).
    var onOpen: (String, Bool) -> Void = { _, _ in }
    /// Each change of the zoom or the pan.
    var onTransform: (PlanCanvasTransform) -> Void = { _ in }
    /// The menu of the selection opens at a node (OVERSIRE-1086): the selection, the key of the node and a point of the view.
    var onMenu: (MapSelection, String, NSPoint) -> Void = { _, _, _ in }
    /// ⌘C: the selected keys in map order.
    var onCopyKeys: ([String]) -> Void = { _ in }
    /// The selected keys. Each draws a ring.
    var selection = MapSelection() { didSet { if selection != oldValue { needsDisplay = true } } }
    /// The keyboard place. It also dims like a hover.
    var focusKey: String? { didSet { if focusKey != oldValue { needsDisplay = true } } }
    /// The rectangle of a ⇧ drag, in view points. Nil when no rectangle draws.
    private(set) var rubberBand: CGRect?

    private var hover: Target? { didSet { if hover != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    /// A drag on the background that pans: the point of the mouse down and the last point of the pointer.
    /// `clears` is true when a click with no move clears the selection.
    private var pan: (down: CGPoint, last: CGPoint, clears: Bool)?
    /// The start point of the rectangle of a ⇧ drag. Nil when the drag does not draw one.
    private var bandFrom: CGPoint?
    private typealias M = PlanMapModel

    /// For `--uishots`: hover the target and show its tip.
    func preset(_ t: Target) {
        hover = t
        onHover(t, rect(t))
    }

    init(_ model: PlanMapModel, plan: PlanModel, transform: PlanCanvasTransform) {
        self.model = model
        self.plan = plan
        self.transform = transform
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Dependency map. Arrow keys move between items. Tab goes to the next item. Return opens an item. "
                              + "Space adds it to the selection or removes it. Shift click and Shift drag select many items. Escape clears "
                              + "the selection. Plus and minus zoom. Zero fits the map. Shift F10 shows a menu of actions.")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    private typealias Node = PlanMapModel.Node
    private typealias Edge = PlanMapModel.Edge

    // MARK: Zoom and pan

    /// The part of the view that shows the content: right of the gutter and under the ruler.
    var canvas: CGRect { CGRect(x: M.gutterW, y: M.rulerH, width: max(0, bounds.width - M.gutterW), height: max(0, bounds.height - M.rulerH)) }

    /// The middle of the canvas, in canvas points.
    private var mid: CGPoint { CGPoint(x: canvas.width / 2, y: canvas.height / 2) }

    /// A content rect in view points.
    private func view(_ r: CGRect) -> CGRect {
        let a = CGPoint(x: canvas.minX + transform.tx, y: canvas.minY + transform.ty)
        return CGRect(x: a.x + r.minX * transform.k, y: a.y + r.minY * transform.k, width: r.width * transform.k, height: r.height * transform.k)
    }

    /// The saved zoom and pan, else the fit. Then it shows `pending`.
    func place(saved: PlanCanvasTransform?, show pending: CGRect?) {
        transform = saved ?? .fit(content: model.size, in: canvas.size)
        settle()
        if let pending { reveal(pending) }
    }

    func fit() {
        transform = .fit(content: model.size, in: canvas.size)
        settle()
    }

    /// Zooms at the middle of the canvas.
    func zoom(by f: CGFloat) {
        transform.zoom(by: f, at: mid)
        settle()
    }

    func zoomTo(_ k: CGFloat) { zoom(by: k / transform.k) }

    /// Brings the node of the key to the middle of the canvas. The keyboard place goes to it.
    func focus(key: String) {
        guard let n = model.node(key) else { return }
        focusKey = n.key
        let v = view(n.frame)
        transform.pan(dx: canvas.midX - v.midX, dy: canvas.midY - v.midY)
        settle()
    }

    /// Pans when the rect is not fully in the canvas, past the gutter and the ruler.
    func reveal(_ r: CGRect) {
        let c = canvas, v = view(r), m: CGFloat = 12
        var dx: CGFloat = 0, dy: CGFloat = 0
        if v.minX < c.minX + m { dx = c.minX + m - v.minX } else if v.maxX > c.maxX - m { dx = c.maxX - m - v.maxX }
        if v.minY < c.minY + m { dy = c.minY + m - v.minY } else if v.maxY > c.maxY - m { dy = c.maxY - m - v.maxY }
        guard dx != 0 || dy != 0 else { return }
        transform.pan(dx: dx, dy: dy)
        settle()
    }

    /// Keeps the content in the canvas, then draws and tells the change.
    private func settle() {
        transform.clamp(content: model.size, in: canvas.size)
        needsDisplay = true
        onTransform(transform)
    }

    // MARK: Draw

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let lit = self.lit
            let chain = lit.map { model.chain(of: $0, graph: plan.graph) }
            let emphasis = criticalOnly ? Set(model.nodes.filter(\.critical).map(\.key)) : nil
            let c = canvas
            fill(bounds, Palette.bg)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: c).addClip()
            let cg = NSGraphicsContext.current!.cgContext
            cg.translateBy(x: c.minX + transform.tx, y: c.minY + transform.ty)
            cg.scaleBy(x: transform.k, y: transform.k)
            drawLanes()
            drawGrid()
            drawEdges(lit: lit, emphasis: emphasis)
            drawNodes(chain: chain, emphasis: emphasis)
            NSGraphicsContext.restoreGraphicsState()
            drawMarks()
            drawBand()
            drawTitles(chain: chain, emphasis: emphasis)
            if model.nodes.isEmpty {
                let t = text("No open items on the map.", size: 13, color: Palette.mut), s = t.size()
                t.draw(at: NSPoint(x: c.midX - s.width / 2, y: c.midY - s.height / 2))
            }
            drawGutter()
            drawRuler()
        }
    }

    /// The key that dims the map: the hover, else the keyboard place when the map has focus.
    private var lit: String? {
        if case .node(let k)? = hover { return k }
        return window?.firstResponder === self ? focusKey : nil
    }

    private var oneGraph: Bool { model.lanes.contains { $0.id == .all } }

    private func fill(_ r: CGRect, _ c: NSColor) {
        c.setFill()
        r.fill()
    }

    private func vline(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat, _ c: NSColor, width: CGFloat = 1) {
        c.setStroke()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: x, y: y0))
        p.line(to: NSPoint(x: x, y: y1))
        p.lineWidth = width
        p.stroke()
    }

    private static let truncating: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()

    private static let semi = NSFont.systemFont(ofSize: 11, weight: .semibold)

    private func text(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, mono: Bool = false,
                      kern: CGFloat = 0) -> NSAttributedString {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .kern: kern, .paragraphStyle: Self.truncating])
    }

    /// Draws the string with its middle at `y`.
    private func draw(_ s: NSAttributedString, at x: CGFloat, midY y: CGFloat) {
        s.draw(at: NSPoint(x: x, y: y - s.size().height / 2))
    }

    /// The epic hue at 7 percent in each lane. Other projects take the grey at 4 percent.
    private func drawLanes() {
        for l in model.lanes {
            let r = CGRect(x: 0, y: l.y, width: model.size.width, height: l.height)
            switch l.id {
            case .epic(let id): fill(r, plan.epicHue(id).withAlphaComponent(0.07))
            case .noEpic: fill(r, plan.epicHue(nil).withAlphaComponent(0.07))
            case .other: fill(r, plan.epicHue(nil).withAlphaComponent(0.04))
            case .all: break
            }
        }
    }

    /// A line each 2 days. The line of today and the line of the end draw in view points.
    private func drawGrid() {
        let color = Palette.line.withAlphaComponent(0.7), h = model.size.height, hair = 1 / transform.k
        var d = 2
        while d < model.end {
            vline(M.x0 + CGFloat(d) * M.dayW, 0, h, color, width: hair)
            d += 2
        }
    }

    private func drawEdges(lit: String?, emphasis: Set<String>?) {
        func weak(_ e: Edge) -> Bool {
            if emphasis != nil, !e.critical { return true }
            return lit.map { !(e.from == $0 || e.to == $0) } ?? false
        }
        // The weak edges go first, so the others draw on top.
        for e in model.edges where weak(e) { drawEdge(e, alpha: 0.12, near: false) }
        for e in model.edges where !weak(e) { drawEdge(e, alpha: 1, near: lit != nil) }
    }

    private func drawEdge(_ e: Edge, alpha: CGFloat, near: Bool) {
        var color = Self.edgeColor, width: CGFloat = 1.5
        if e.critical { color = PlanColor.critical; width = 3 }
        else if near { color = Palette.acc; width = 2.5 }
        let p = NSBezierPath()
        p.move(to: e.path[0])
        p.curve(to: e.path[3], controlPoint1: e.path[1], controlPoint2: e.path[2])
        p.lineWidth = width
        p.lineCapStyle = .round
        switch e.line {
        case .within: break
        case .crossEpic: p.setLineDash([5, 3], count: 2, phase: 0)
        case .outside: p.setLineDash([1.5, 3.5], count: 2, phase: 0)
        }
        color.withAlphaComponent(alpha).setStroke()
        p.stroke()
        // The head follows the end tangent, so an edge that goes back also points the right way.
        let end = e.path[3], prev = e.path[2]
        var dx = end.x - prev.x, dy = end.y - prev.y
        let len = max(0.001, hypot(dx, dy))
        dx /= len
        dy /= len
        let head = NSBezierPath()
        head.move(to: end)
        head.line(to: NSPoint(x: end.x - dx * 7 - dy * 3.75, y: end.y - dy * 7 + dx * 3.75))
        head.line(to: NSPoint(x: end.x - dx * 7 + dy * 3.75, y: end.y - dy * 7 - dx * 3.75))
        head.close()
        color.withAlphaComponent(alpha).setFill()
        head.fill()
    }

    private func drawNodes(chain: Set<String>?, emphasis: Set<String>?) {
        func weak(_ n: Node) -> Bool {
            if emphasis != nil, !n.critical { return true }
            return chain.map { !$0.contains(n.key) } ?? false
        }
        for n in model.nodes where weak(n) { drawNode(n, alpha: 0.18) }
        for n in model.nodes where !weak(n) { drawNode(n, alpha: 1) }
        // The marks go on top of all the nodes: a node of the next day can cover the end of the one before it.
        for n in model.nodes where n.critical { drawMark("◆", PlanColor.critical, size: 9, of: n, alpha: weak(n) ? 0.18 : 1, left: false) }
        for n in model.nodes where n.waitsOutside { drawMark("▲", Palette.warn, size: 8, of: n, alpha: weak(n) ? 0.18 : 1, left: true) }
    }

    /// The glyph of a state, so color is never the only signal.
    private static func glyphColor(_ g: PlanMapModel.Glyph) -> NSColor {
        switch g {
        case .runs: return Palette.run
        case .planning: return EpicColor.accent
        case .you: return Palette.acc
        case .ready, .outside: return Palette.mut
        case .waits: return Palette.dim
        case .input: return Palette.warn
        }
    }

    private func drawNode(_ n: Node, alpha: CGFloat) {
        let r = n.frame, hue = plan.epicHue(n.epic)
        let sel = selection.keys.contains(n.key), hot = hover == .node(n.key)
        let shape = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        hue.withAlphaComponent(alpha * (n.outside ? 0.12 : 0.24)).setFill()
        shape.fill()
        if sel || (n.key == focusKey && window?.firstResponder === self) {
            Palette.acc.withAlphaComponent(alpha).setStroke()
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: -3, dy: -3), xRadius: 8, yRadius: 8)
            ring.lineWidth = 2
            ring.stroke()
        }
        if n.critical {
            PlanColor.critical.withAlphaComponent(alpha).setStroke()
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: -0.5, dy: -0.5), xRadius: 6, yRadius: 6)
            ring.lineWidth = 2
            ring.stroke()
        } else {
            shape.lineWidth = hot || sel ? 1.5 : 1
            if n.noSpec { shape.setLineDash([4, 3], count: 2, phase: 0) }
            if n.outside { shape.setLineDash([6, 3], count: 2, phase: 0) }
            (hot || sel ? Palette.fg : hue).withAlphaComponent(alpha).setStroke()
            shape.stroke()
        }
        // Under 55 percent the text is too small to read.
        guard transform.k >= 0.55 else { return }
        draw(NSAttributedString(string: n.glyph.mark, attributes: [.font: NSFont.systemFont(ofSize: 12),
                                                                  .foregroundColor: Self.glyphColor(n.glyph).withAlphaComponent(alpha)]), at: r.minX + 6, midY: r.midY)
        let room = r.width - 24 - (n.critical ? 10 : 0)
        let number = plan.short(n.key)
        let prefix = number.count < n.key.count && !n.outside ? String(n.key.dropLast(number.count)) : ""
        let line = NSMutableAttributedString()
        if prefix.isEmpty {
            line.append(NSAttributedString(string: number, attributes: [.font: Self.keyFont(number, width: room, size: 11),
                                                                       .foregroundColor: (n.outside ? Palette.mut : Palette.fg).withAlphaComponent(alpha)]))
        } else {
            // The number stays at 11 points. The project prefix takes the room that is left, so a long key still shows in full.
            let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
            let w = (number as NSString).size(withAttributes: [.font: font]).width
            line.append(NSAttributedString(string: prefix, attributes: [.font: Self.keyFont(prefix, width: max(12, room - w), size: 8),
                                                                       .foregroundColor: Palette.mut.withAlphaComponent(alpha)]))
            line.append(NSAttributedString(string: number, attributes: [.font: font, .foregroundColor: Palette.fg.withAlphaComponent(alpha)]))
        }
        draw(line, at: r.minX + 20 + max(0, (room - line.size().width) / 2), midY: r.midY)
    }

    /// A small mark at a top corner of a node: ◆ at the right, ▲ at the left. The mark of the left sits above the state glyph.
    private func drawMark(_ mark: String, _ color: NSColor, size: CGFloat, of n: Node, alpha: CGFloat, left: Bool) {
        let s = NSAttributedString(string: mark, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: color.withAlphaComponent(alpha)])
        let w = s.size()
        s.draw(at: NSPoint(x: left ? n.frame.minX + 2 : n.frame.maxX - w.width - 3, y: n.frame.minY + 1))
    }

    /// The mono font of a text that fits `width`, at most `max` points and at least 5.
    private static func keyFont(_ text: String, width: CGFloat, size: CGFloat) -> NSFont {
        let full = NSFont.monospacedSystemFont(ofSize: size, weight: .medium)
        let w = (text as NSString).size(withAttributes: [.font: full]).width
        return w <= width || w == 0 ? full : NSFont.monospacedSystemFont(ofSize: max(5, size * width / w), weight: .medium)
    }

    /// The line of today and the line of the end, in view points. Each stays 2 points wide at each zoom.
    private func drawMarks() {
        let c = canvas
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: c).addClip()
        let today = c.minX + transform.tx + transform.k * M.x0 - 1
        if today >= c.minX - 2 { fill(CGRect(x: today, y: c.minY, width: 2, height: c.height), Palette.acc.withAlphaComponent(0.7)) }
        let end = c.minX + transform.tx + transform.k * (M.x0 + CGFloat(model.end) * M.dayW)
        let p = NSBezierPath()
        p.move(to: NSPoint(x: end, y: c.minY))
        p.line(to: NSPoint(x: end, y: c.maxY))
        p.setLineDash([3, 3], count: 2, phase: 0)
        p.lineWidth = 1
        PlanColor.critical.withAlphaComponent(0.6).setStroke()
        p.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The rectangle of a ⇧ drag: a dashed accent box, in view points.
    private func drawBand() {
        guard let r = rubberBand else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: canvas).addClip()
        let p = NSBezierPath(rect: r)
        Palette.acc.withAlphaComponent(0.1).setFill()
        p.fill()
        p.setLineDash([4, 3], count: 2, phase: 0)
        p.lineWidth = 1
        Palette.acc.setStroke()
        p.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// From 160 percent the title shows under each node. In one-graph mode the epic code shows right of each node.
    private func drawTitles(chain: Set<String>?, emphasis: Set<String>?) {
        let c = canvas, k = transform.k
        func weak(_ n: Node) -> Bool {
            if emphasis != nil, !n.critical { return true }
            return chain.map { !$0.contains(n.key) } ?? false
        }
        if transform.showsTitles {
            for n in model.nodes {
                let vr = view(n.frame)
                guard vr.maxX > c.minX, vr.minX < c.maxX, vr.maxY > c.minY - 14, vr.minY < c.maxY else { continue }
                let title = n.outside ? (plan.outsideTitle(n.key) ?? n.key) : plan.title(n.key)
                let color = (n.outside ? Palette.mut : Palette.fg).withAlphaComponent(weak(n) ? 0.35 : 1)
                text(title, size: 10, color: color).draw(in: NSRect(x: vr.minX, y: vr.maxY + 1, width: max(vr.width, 120), height: 12))
            }
        }
        guard oneGraph, k * M.rowH >= 14 else { return }
        for n in model.nodes where !n.outside && n.epic != nil {
            let vr = view(n.frame)
            guard vr.maxX > c.minX, vr.minX < c.maxX, vr.maxY > c.minY, vr.minY < c.maxY else { continue }
            text(plan.epicCode(n.epic), size: 10, weight: .semibold, color: Palette.mut.withAlphaComponent(weak(n) ? 0.35 : 1))
                .draw(in: NSRect(x: vr.maxX + 5, y: vr.midY - 7, width: 44, height: 13))
        }
    }

    /// The title, the count line, the hue and the VoiceOver label of a lane.
    private func laneText(_ l: M.Lane) -> (title: String, count: NSAttributedString, spoken: String, hue: NSColor) {
        func count(_ open: String, _ critical: Int) -> NSAttributedString {
            let s = NSMutableAttributedString(string: open, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Palette.dim])
            if critical > 0 {
                s.append(NSAttributedString(string: "  ·  ", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Palette.dim]))
                s.append(NSAttributedString(string: "◆ \(critical) critical", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: PlanColor.critical]))
            }
            return s
        }
        switch l.id {
        case .epic(let id): return (plan.name(id), count("\(l.open) open", l.critical), "\(plan.name(id)), \(l.open) open, \(l.critical) critical", plan.epicHue(id))
        case .noEpic: return ("No epic", count("\(l.open) open", l.critical), "No epic, \(l.open) open, \(l.critical) critical", plan.epicHue(nil))
        case .other:
            let n = model.nodes.filter(\.outside).count
            return ("Other projects", count("\(n) external", 0), "Other projects, \(n) external", plan.epicHue(nil))
        case .all: return ("", NSAttributedString(), "All items", plan.epicHue(nil))
        }
    }

    /// The gutter names each lane at its top. The names move up and down with the lanes.
    private func drawGutter() {
        let v = bounds
        let g = CGRect(x: 0, y: M.rulerH, width: M.gutterW, height: v.height - M.rulerH)
        fill(g, Palette.bg)
        fill(CGRect(x: M.gutterW - 1, y: M.rulerH, width: 1, height: v.height - M.rulerH), Palette.line)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: g).addClip()
        if oneGraph {
            drawLegend()
        } else {
            for l in model.lanes { drawLane(l) }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawLane(_ l: M.Lane) {
        let y = canvas.minY + transform.ty + transform.k * l.y, h = transform.k * l.height
        guard y + h > M.rulerH, y < bounds.maxY else { return }
        let t = laneText(l)
        fill(CGRect(x: 0, y: y + h - 1, width: M.gutterW - 1, height: 1), Palette.line.withAlphaComponent(0.8))
        guard h >= 15 else { return }
        t.hue.setFill()
        NSBezierPath(roundedRect: NSRect(x: 10, y: y + 9, width: 8, height: 8), xRadius: 2, yRadius: 2).fill()
        text(t.title, size: 13, weight: .bold, color: Palette.fg).draw(in: NSRect(x: 24, y: y + 4, width: M.gutterW - 34, height: 17))
        guard h >= 32 else { return }
        t.count.draw(in: NSRect(x: 24, y: y + 22, width: M.gutterW - 34, height: 15))
    }

    /// In one-graph mode the gutter holds the legend of the epics: the hue, the code and the title.
    private func drawLegend() {
        var y = M.rulerH + 8
        let w = M.gutterW
        func row(_ hue: NSColor, code: String, title: String) {
            hue.setFill()
            NSBezierPath(roundedRect: NSRect(x: 10, y: y + 5, width: 8, height: 8), xRadius: 2, yRadius: 2).fill()
            text(code, size: 10.5, color: Palette.mut, mono: true).draw(in: NSRect(x: 24, y: y, width: 36, height: 17))
            text(title, size: 12, color: Palette.fg).draw(in: NSRect(x: 62, y: y, width: w - 72, height: 17))
            y += 18
        }
        for e in plan.graph.epics where model.nodes.contains { $0.epic == e.id } { row(plan.epicHue(e.id), code: plan.epicCode(e.id), title: plan.name(e.id)) }
        if model.nodes.contains(where: { !$0.outside && $0.epic == nil }) { row(plan.epicHue(nil), code: "—", title: "No epic") }
        if model.nodes.contains(where: \.outside) { row(plan.epicHue(nil), code: "↗", title: "Other projects") }
    }

    /// The ruler names today, each second day and the end. The names move left and right with the days.
    private func drawRuler() {
        let v = bounds, c = canvas
        fill(CGRect(x: 0, y: 0, width: v.width, height: M.rulerH), Palette.side)
        fill(CGRect(x: 0, y: M.rulerH - 1, width: v.width, height: 1), Palette.line)
        func x(_ day: PlanDay) -> CGFloat { c.minX + transform.tx + transform.k * (M.x0 + CGFloat(day) * M.dayW) }
        var taken: [CGRect] = []
        /// Draws at `px`. Nil when the text is out of the view or meets a text that is already there.
        func place(_ t: NSAttributedString, at px: CGFloat) -> CGRect? {
            let r = CGRect(x: px, y: 5, width: ceil(t.size().width), height: 15)
            guard r.minX >= M.gutterW, r.maxX <= v.maxX, !taken.contains(where: { $0.insetBy(dx: -5, dy: 0).intersects(r) }) else { return nil }
            t.draw(at: r.origin)
            taken.append(r)
            return r
        }
        let today = place(text("Today · " + plan.date(0), size: 11, weight: .semibold, color: Palette.acc), at: x(0) + 4)
        let end = NSMutableAttributedString(string: "◆ ", attributes: [.font: Self.semi, .foregroundColor: PlanColor.critical])
        end.append(NSAttributedString(string: "ends " + (plan.endText(model.end) ?? ""), attributes: [.font: Self.semi, .foregroundColor: Palette.fg]))
        let endX = x(model.end), endW = ceil(end.size().width)
        // Near the right edge the marker goes left of its line.
        if endX + endW + 4 <= v.maxX { _ = place(end, at: max(endX - 5, (today?.maxX ?? 0) + 8)) }
        else { _ = place(end, at: endX - endW - 6) }
        var d = 2
        while d < model.end {
            _ = place(text(plan.date(d), size: 11, color: Palette.mut), at: x(d) + 4)
            d += 2
        }
        // The corner stays at the top left.
        fill(CGRect(x: 0, y: 0, width: M.gutterW, height: M.rulerH - 1), Palette.side)
        fill(CGRect(x: M.gutterW - 1, y: 0, width: 1, height: M.rulerH), Palette.line)
        text(oneGraph ? "EPICS" : "EPIC · OPEN", size: 11, weight: .semibold, color: Palette.dim, kern: 0.5).draw(at: NSPoint(x: 14, y: 6))
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    /// A view point to a content point.
    private func content(_ p: NSPoint) -> CGPoint {
        transform.toContent(CGPoint(x: p.x - canvas.minX, y: p.y - canvas.minY))
    }

    private func hit(_ p: NSPoint) -> Target? { model.hit(content(p)).map(Target.node) }

    private func rect(_ t: Target) -> CGRect {
        switch t {
        case .node(let k): return model.node(k).map { view($0.frame) } ?? .zero
        }
    }

    /// The frame of the node of a key, in the points of the view.
    func rect(of key: String) -> CGRect { rect(.node(key)) }

    override func mouseMoved(with event: NSEvent) {
        guard PlanMapPane.preset == nil else { return }
        let h = hit(convert(event.locationInWindow, from: nil))
        guard h != hover else { return }
        hover = h
        onHover(h, h.map(rect) ?? .zero)
    }

    override func mouseExited(with event: NSEvent) {
        guard PlanMapPane.preset == nil, hover != nil else { return }
        hover = nil
        onHover(nil, .zero)
    }

    /// A right-click or a ⌃ click on a node: the menu of the selection at that point (OVERSIRE-1086). The pane pops the
    /// menu up, so AppKit gets none. Empty space gives no menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard case .node(let k)? = hit(p) else { return nil }
        offerMenu(at: k, point: p)
        return nil
    }

    /// The menu of the selection at a node: a right-click, ⇧F10, the context menu key or VoiceOver. A node that is not
    /// selected becomes the only selected key, as a click on it. False when the key is not a node.
    @discardableResult
    func offerMenu(at key: String, point p: CGPoint) -> Bool {
        guard model.node(key) != nil else { return false }
        window?.makeFirstResponder(self)
        focusKey = key
        if !selection.keys.contains(key) {
            selection.click(key, extend: false)
            onSelection(selection)
        }
        onMenu(selection, key, p)
        return true
    }

    /// Where the menu opens at a node with no pointer: its bottom right corner.
    private func menuPoint(_ key: String) -> CGPoint {
        let r = rect(of: key)
        return CGPoint(x: r.maxX - 10, y: r.maxY - 4)
    }

    /// A click on a node selects it. ⇧ or ⌘ with the click adds the node or removes it. A double-click opens the node,
    /// with ⌥ in the tracker. A drag on the rest pans. ⇧ and a drag on the canvas draws a rectangle that adds the nodes in it.
    /// A ⌃ click opens the menu of the node: `menu(for:)` selects, as a right-click does.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let flags = event.modifierFlags
        pan = nil
        endBand()
        guard case .node(let k)? = hit(p) else {
            if flags.contains(.shift), canvas.contains(p) { bandFrom = p } else { pan = (p, p, !flags.contains(.command)) }
            return
        }
        focusKey = k
        if flags.contains(.control) { return }
        if event.clickCount == 2 { onOpen(k, flags.contains(.option)); return }
        selection.click(k, extend: flags.contains(.shift) || flags.contains(.command))
        onSelection(selection)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let o = bandFrom {
            rubberBand = CGRect(x: min(o.x, p.x), y: min(o.y, p.y), width: abs(p.x - o.x), height: abs(p.y - o.y))
            needsDisplay = true
            return
        }
        guard let last = pan?.last else { return }
        transform.pan(dx: p.x - last.x, dy: p.y - last.y)
        pan?.last = p
        settle()
    }

    /// The end of a ⇧ drag adds each node that the rectangle touches. A click on the canvas with no move clears the
    /// selection. A pan does not.
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer {
            pan = nil
            endBand()
        }
        if bandFrom != nil {
            let c = canvas
            let inside = model.nodes.filter { view($0.frame).intersection(c).intersects(rubberBand ?? .zero) }.map(\.key)
            if !inside.isEmpty {
                selection.add(inside)
                onSelection(selection)
            }
            return
        }
        guard let d = pan, d.clears, abs(p.x - d.down.x) + abs(p.y - d.down.y) <= 3 else { return }
        selection.clear()
        onSelection(selection)
    }

    /// Ends the rectangle of a ⇧ drag and draws again.
    private func endBand() {
        bandFrom = nil
        guard rubberBand != nil else { return }
        rubberBand = nil
        needsDisplay = true
    }

    override func resetCursorRects() {
        let c = canvas
        for n in model.nodes {
            let r = view(n.frame).intersection(c)
            if !r.isNull, !r.isEmpty { addCursorRect(r, cursor: .pointingHand) }
        }
    }

    // MARK: Keys

    override func becomeFirstResponder() -> Bool {
        if focusKey == nil || model.node(focusKey!) == nil { focusKey = selection.anchor ?? model.order.first }
        showFocus()
        return true
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        if PlanMapPane.preset == nil, hover == nil { onHover(nil, .zero) }
        return true
    }

    private func move(to key: String?) {
        guard let key, let n = model.node(key) else { return }
        focusKey = key
        reveal(n.frame)
        showFocus()
    }

    private func showFocus() {
        needsDisplay = true
        guard let k = focusKey, let n = model.node(k) else { return }
        onHover(.node(k), view(n.frame))
    }

    /// A click on a node with no pointer: VoiceOver.
    private func press(_ key: String) {
        focusKey = key
        selection.click(key, extend: false)
        onSelection(selection)
    }

    override func keyDown(with event: NSEvent) {
        let order = model.order
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 123: move(to: focusKey.flatMap { model.next(from: $0, .left) })
        case 124: move(to: focusKey.flatMap { model.next(from: $0, .right) })
        case 125: move(to: focusKey.flatMap { model.next(from: $0, .down) })
        case 126: move(to: focusKey.flatMap { model.next(from: $0, .up) })
        case 48:
            // Tab and Shift-Tab go through the items, then leave the map.
            let i = focusKey.flatMap { order.firstIndex(of: $0) }
            let j = i.map { $0 + (shift ? -1 : 1) } ?? 0
            if order.indices.contains(j) { move(to: order[j]) }
            else if shift { window?.selectPreviousKeyView(nil) } else { window?.selectNextKeyView(nil) }
        case 36, 76:                                                   // Return, Enter: select only it, then open it
            if let k = focusKey {
                selection.click(k, extend: false)
                onSelection(selection)
                onOpen(k, false)
            }
        case 49: if let k = focusKey { selection.click(k, extend: true); onSelection(selection) }   // Space: add or remove
        case 24, 69: zoom(by: 1.25)                                 // = (+), keypad +
        case 27: zoom(by: 1 / 1.25)                                 // −
        case 29: fit()                                              // 0
        case 53:                                                    // Esc clears the selection and the tip
            selection.clear()
            onSelection(selection)
            onHover(nil, .zero)
        case 109 where shift, 110:                                  // ⇧F10 and the context menu key: the menu at the focused node
            if let k = focusKey { offerMenu(at: k, point: menuPoint(k)) }
        default: super.keyDown(with: event)
        }
    }

    /// ⌘C copies the selected keys in map order. With no selected key, the command goes on to the next responder.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard window?.firstResponder === self, mods == .command, event.charactersIgnoringModifiers?.lowercased() == "c", !selection.isEmpty else {
            return super.performKeyEquivalent(with: event)
        }
        onCopyKeys(selection.ordered(graph: plan.graph, schedule: plan.schedule))
        return true
    }

    // MARK: Scroll

    /// A plain scroll pans. ⌃ or ⌘ with the scroll zooms at the pointer.
    override func scrollWheel(with event: NSEvent) {
        let flags = event.modifierFlags
        let p = convert(event.locationInWindow, from: nil)
        if flags.contains(.control) || flags.contains(.command) {
            let f = event.hasPreciseScrollingDeltas ? exp(event.scrollingDeltaY / 120) : (event.scrollingDeltaY > 0 ? 1.15 : 1 / 1.15)
            transform.zoom(by: f, at: CGPoint(x: p.x - canvas.minX, y: p.y - canvas.minY))
        } else {
            // A wheel gives lines: each line is 16 points.
            let s: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
            transform.pan(dx: event.scrollingDeltaX * s, dy: event.scrollingDeltaY * s)
        }
        settle()
    }

    /// A pinch zooms at the pointer.
    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        transform.zoom(by: 1 + event.magnification, at: CGPoint(x: p.x - canvas.minX, y: p.y - canvas.minY))
        settle()
    }

    // MARK: Accessibility

    /// One group for each lane, one button for each node. The press of a button is a click on the node: it selects the
    /// key. The menu action of a button opens the menu of the selection, which has "Open". A node that gets the focus
    /// comes into view.
    override func accessibilityChildren() -> [Any]? {
        let c = canvas
        var out: [Any] = []
        for (i, l) in model.lanes.enumerated() {
            let laneRect = CGRect(x: 0, y: c.minY + transform.ty + transform.k * l.y, width: bounds.width, height: transform.k * l.height)
            let buttons: [Any] = model.nodes.filter { $0.lane == i }.map { n in
                MapElement(role: .button, label: n.label, frame: view(n.frame), parent: self, selected: selection.keys.contains(n.key),
                           press: { [weak self] in self?.press(n.key) }, focus: { [weak self] in self?.reveal(n.frame) },
                           showMenu: { [weak self] in self?.offerMenu(at: n.key, point: self?.menuPoint(n.key) ?? .zero) ?? false })
            }
            guard !buttons.isEmpty else { continue }
            out.append(MapElement(role: .group, label: laneText(l).spoken, frame: laneRect, parent: self, children: buttons))
        }
        return out
    }
}

/// One lane group or one node button of the map for VoiceOver.
private final class MapElement: NSAccessibilityElement {
    private let press: (() -> Void)?
    private let focus: (() -> Void)?
    private let showMenu: (() -> Bool)?
    private let selected: Bool

    init(role: NSAccessibility.Role, label: String, frame: CGRect, parent: NSView, children: [Any] = [],
         selected: Bool = false, press: (() -> Void)? = nil, focus: (() -> Void)? = nil, showMenu: (() -> Bool)? = nil) {
        self.press = press
        self.focus = focus
        self.showMenu = showMenu
        self.selected = selected
        super.init()
        setAccessibilityRole(role)
        setAccessibilityLabel(label)
        setAccessibilityParent(parent)
        setAccessibilityChildren(children)
        setAccessibilityFrame(parent.window.map { $0.convertToScreen(parent.convert(frame, to: nil)) } ?? frame)
    }

    override func isAccessibilitySelected() -> Bool { selected }

    override func accessibilityPerformPress() -> Bool {
        press?()
        return press != nil
    }

    override func accessibilityPerformShowMenu() -> Bool {
        let shown = showMenu?()
        return shown == true
    }

    override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        super.setAccessibilityFocused(accessibilityFocused)
        if accessibilityFocused { focus?() }
    }
}
