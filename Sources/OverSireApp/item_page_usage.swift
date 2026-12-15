import Cocoa
import OverSireCore

// ─── Item › Usage ────────────────────────────────────────────────────────────
// The tokens of an item and its sub-items (OVERSIRE-892). The data comes from USAGE. Three queries are joined in the app:
// tokens by item and phase, by session and item, and by session and account. An optional fourth query adds the share of the epic work.

extension ItemPage {
    /// The epic of the item: its event key and its member count.
    private func usageEpic(_ item: Item, _ snap: ProjectSnapshot) -> (key: String, members: Int)? {
        guard let id = item.epicId, let e = snap.epic(id) else { return nil }
        return (e.eventKey, snap.members(of: id).count)
    }

    /// The queries of the tab. The first three are the item. The fourth is the active days of each agent, for the cut of the lanes.
    /// The fifth is the epic share, when it is on.
    func usageQueries(item: Item, snap: ProjectSnapshot) -> [UsageQuery] {
        UsageFigures.itemQueries(key: item.key, created: item.createdAt, account: usageAccount,
                                 epicKey: usageEpicShare ? usageEpic(item, snap)?.key : nil, now: Date(), zone: .current)
    }

    func usageRows(snap: ProjectSnapshot, item: Item) -> [PageRow] {
        let qs = usageQueries(item: item, snap: snap)
        let key = item.key
        let go: (Route) -> Void = { [weak self] in self?.go($0) }
        guard let a = USAGE.page(qs[0]), let b = USAGE.page(qs[1]), let c = USAGE.page(qs[2]) else {
            return [Self.usageNote(USAGE.status(qs[0]), go: go)]
        }
        let epic = usageEpic(item, snap)
        let days = USAGE.page(qs[3])
        let share = qs.count > 4 ? USAGE.page(qs[4]) : nil
        let subs = snap.subItemsByKey(of: item.id).map { (key: $0.key, title: $0.title) }
        let labels = UsageLabels.current
        let fig = UsageFigures.item(key: key, subs: subs, byItemPhase: a, bySessionItem: b, bySessionAccount: c,
                                    epicShare: share.flatMap { p in epic.map { (p, $0.members) } }, labels: labels)
        if usageAccount == nil { usageAccounts = fig.accounts }
        let measure = fig.hasCost ? usageMeasure : .tokens
        let accountSig = fig.accounts.map { labels.account($0) }
        let print: [AnyHashable] = [a, b, c, share, measure, usageAccount, usageEpicShare, accountSig]

        var rows = [PageRow("usage-controls", print, epic != nil, fig.hasCost, usageAccounts) { [unowned self] in
            self.usageControls(hasCost: fig.hasCost, measure: measure, inEpic: epic != nil, labels: labels)
        }]
        if fig.isEmpty {
            let none = usageAccount == nil ? "No token usage for \(key) yet. Usage shows here when an agent works on it."
                                           : "No token usage for \(labels.account(usageAccount)) on \(key)."
            return rows + [PageRow("usage-empty", none) { EmptyNote(none, symbol: "chart.bar") }]
        }
        rows.append(PageRow("usage-tiles", print) { InsightTile.line(Self.usageTiles(fig.tiles, hasCost: fig.hasCost)) })
        rows.append(PageRow("usage-phases", print) {
            let c = Card(title: measure == .cost ? "Cost by phase" : "Tokens by phase", spacing: 10)
            c.add(PhaseBar(fig.phases, measure: measure))
            c.add(PhaseLegend(fig.phases, measure: measure))
            return c
        })
        if let span = fig.span {
            let active = UsageFigures.activity(fig.agents, page: days)
            rows.append(PageRow("usage-lanes", print, active) { [weak self] in
                let lanes = AgentLanes(fig.agents, span: span, active: active, measure: measure, zone: .current) { self?.focus($0) }
                let when = UsageFormat.moment(span.start, zone: .current) + " to " + UsageFormat.moment(span.end, zone: .current) + " · bar = active time"
                    + (lanes.axis.isCut ? " · idle days cut" : "")
                let c = Card(title: "Agents over time", trailing: [NSTextField.text(when, size: 11.5, color: Palette.dim)], spacing: 8)
                c.add(lanes)
                CutNote(lanes.axis).map(c.add)
                return c
            })
        }
        if !fig.split.isEmpty {
            rows.append(PageRow("usage-split", print) {
                StatTable.usageItems(title: "Tokens by item", rows: fig.split, measure: measure, hasCost: fig.hasCost, go: go)
            })
        }
        rows.append(PageRow("usage-agents", print) { Self.usageAgents(fig, measure: measure, labels: labels) })
        return rows
    }

    // MARK: Controls

    private func usageControls(hasCost: Bool, measure: UsageMeasure, inEpic: Bool, labels: UsageLabels) -> NSView {
        var views: [NSView] = []
        if hasCost {
            views.append(Segmented(["Tokens", "Cost"], selected: measure == .cost ? 1 : 0, label: "Measure", saves: false) { [weak self] i in
                self?.usageMeasure = i == 1 ? .cost : .tokens
                UsageMeasure.saved = i == 1 ? .cost : .tokens
                self?.reload()
            })
        }
        if inEpic {
            views.append(ToggleChip("Include epic share", on: usageEpicShare) { [weak self] in
                guard let self else { return }
                self.usageEpicShare.toggle()
                UserDefaults.standard.set(self.usageEpicShare, forKey: "usageEpicShare")
                self.reload()
            })
        }
        let accounts = Array(Set(usageAccounts + [usageAccount].compactMap { $0 })).sorted { labels.account($0) < labels.account($1) }
        let chip = MenuChip(usageAccount.map { labels.account($0) } ?? "All accounts", symbol: "chevron.down") { [weak self] in
            [ClosureItem("All accounts") { self?.pickUsageAccount(nil) }] + accounts.map { id in ClosureItem(labels.account(id)) { self?.pickUsageAccount(id) } }
        }
        chip.setAccessibilityLabel("Account: \(usageAccount.map { labels.account($0) } ?? "all")")
        return NSStackView(h: views + [Spacer(), chip], spacing: 8)
    }

    func pickUsageAccount(_ id: String?) {
        usageAccount = id
        reload()
    }

    // MARK: Notes

    /// A state with no page: loading, no daemon, an old daemon or a failed read.
    static func usageNote(_ s: UsageStatus, go: @escaping (Route) -> Void) -> PageRow {
        let text = s.text
        return PageRow("usage-note", text ?? "loading") {
            guard let text else { return LoadingNote("Loading token usage") }
            let machines: Bool
            let symbol: String
            switch s {
            case .noDaemon: (machines, symbol) = (true, "desktopcomputer")
            case .oldDaemon: (machines, symbol) = (true, "arrow.up.circle")
            case .homeOffline: (machines, symbol) = (false, "wifi.slash")
            default: (machines, symbol) = (false, "exclamationmark.triangle")
            }
            let c = Card(padding: 12, spacing: 8)
            var views: [NSView] = [Glyph(symbol, color: Palette.dim, size: 13), NSTextField.text(text, size: 12.5, color: Palette.mut, lines: 2), Spacer()]
            if machines { views.append(ActionButton("Machines ›", style: .ghost) { go(.settings(.machines)) }) }
            c.add(NSStackView(h: views, spacing: 8))
            return c
        }
    }

    // MARK: Tiles

    static func usageTiles(_ t: UsageFigures.Tiles, hasCost: Bool) -> [InsightTile] {
        var out: [InsightTile] = []
        if hasCost {
            let note = UsageFormat.costNote(t.cost)
            out.append(InsightTile(UsageFormat.cost(t.cost) ?? "–", "est. cost" + (note.map { " · " + $0 } ?? "")))
        }
        out += [InsightTile(UsageFormat.tokens(t.tokens), "tokens, all kinds"),
                InsightTile(UsageFormat.tokens(t.cacheRead), "cache read · \(t.cacheReadShare)"),
                InsightTile(UsageFormat.tokens(t.cacheWrite), "cache write · 5m and 1h"),
                InsightTile(UsageFormat.tokens(t.output), "output"),
                InsightTile(UsageFormat.tokens(t.freshInput), "fresh input")]
        return out
    }

    // MARK: Agents

    /// The table of the agents: one row for each session or subagent, and a total row.
    static func usageAgents(_ fig: UsageFigures.ItemUsage, measure: UsageMeasure, labels: UsageLabels) -> StatTable {
        var columns: [StatTable.Column] = [
            .init(title: "Agent", right: false), .init(title: "Type", width: 84, right: false), .init(title: "Phase", width: 92, right: false),
            .init(title: "Account · model", width: 128, right: false), .init(title: "Messages", width: 66), .init(title: "Input", width: 48),
            .init(title: "Cache write", width: 88), .init(title: "Cache read", width: 92), .init(title: "Output", width: 68),
        ]
        if fig.hasCost { columns.append(.init(title: "Est. cost", width: 96)) }
        func two(_ top: String, _ bottom: String, weight: NSFont.Weight = .regular) -> NSView {
            let a = NSTextField.text(top, size: 12.5, weight: weight), b = NSTextField.text(bottom, size: 11, color: Palette.dim)
            a.toolTip = top
            b.toolTip = bottom
            return NSStackView(v: [a, b], spacing: 0)
        }
        func costCell(_ c: UsageCostView) -> NSView {
            let text = UsageFormat.cost(c) ?? "–"
            guard let note = UsageFormat.costNote(c) else { return StatTable.num(text) }
            return NSStackView(v: [StatTable.num(text), NSTextField.text(note, size: 11, color: Palette.dim)], spacing: 0)
        }
        let lines = fig.agents.map { r -> StatTable.Line in
            let look = PhaseLook.of(r.phase)
            let mark = look.hatch ? "▨" : "●"
            let phase = NSTextField.text("\(mark) \(look.word)", size: 12, weight: .semibold, color: UsageColor.phase(r.phase))
            let accounts = r.accounts.isEmpty ? "–" : r.accounts.map { labels.account($0) }.joined(separator: ", ")
            let models = r.models.map(UsageLabels.model).joined(separator: ", ")
            var cells: [NSView] = [
                two(r.title, r.detail, weight: .medium), NSTextField.text(r.type, size: 12, color: Palette.mut), phase,
                two(accounts, models.isEmpty ? "–" : models), StatTable.num(UsageFormat.full(r.messages) + (r.share.map { " · " + $0.text } ?? "")),
                StatTable.num(UsageFormat.full(r.tokens.input)), StatTable.num(UsageFormat.full(r.tokens.cacheWrite5m + r.tokens.cacheWrite1h)),
                StatTable.num(UsageFormat.full(r.tokens.cacheRead)), StatTable.num(UsageFormat.full(r.tokens.output)),
            ]
            if fig.hasCost { cells.append(costCell(r.cost)) }
            let label = "\(r.title), \(look.word), \(UsageFormat.words(r.tokens.total))" + (r.share.map { ", \($0.text) share of the epic" } ?? "")
            return StatTable.Line(cells: cells, label: label, height: 46, id: r.id)
        }
        let t = fig.tiles
        var foot: [NSView] = [NSTextField.text("Total", size: 12.5, weight: .semibold), NSView(), NSView(), NSView(),
                              StatTable.num(UsageFormat.full(fig.agents.reduce(0) { $0 + $1.messages }), weight: .semibold),
                              StatTable.num(UsageFormat.full(t.freshInput), weight: .semibold), StatTable.num(UsageFormat.full(t.cacheWrite), weight: .semibold),
                              StatTable.num(UsageFormat.full(t.cacheRead), weight: .semibold), StatTable.num(UsageFormat.full(t.output), weight: .semibold)]
        if fig.hasCost { foot.append(costCell(t.cost)) }
        let footer = StatTable.Line(cells: foot, label: "Total, \(UsageFormat.words(t.tokens))")
        return StatTable(title: "Agents", trailing: [NSTextField.text("one row per session or subagent · each message counted once", size: 11.5, color: Palette.dim)],
                         columns: columns, lines: lines, footer: footer)
    }

    // MARK: Focus

    /// Scrolls to the row of an agent and flashes it. Returns false when the table has no such row.
    func revealAgent(_ id: String) -> Bool {
        guard let table = scroll.row("usage-agents"), let v = table.descendant({ $0.identifier?.rawValue == id }) else { return false }
        v.enclosingScrollView?.reveal(v)
        v.flash()
        return true
    }
}
