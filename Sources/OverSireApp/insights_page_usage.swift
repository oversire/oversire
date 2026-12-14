import Cocoa
import OverSireCore

// ─── Insights › Usage ────────────────────────────────────────────────────────
// The tokens of the last 7 or 30 days against the period before (OVERSIRE-895). The data comes from USAGE.
// Two filters pick one project or one machine.

extension InsightsPage {
    /// The machines of the group. Tests and `--uishots` set their own.
    nonisolated(unsafe) static var machineNames: () -> [String] = { MainActor.assumeIsolated { ENV.machines?.active.map(\.machine) ?? [] } }
    /// Names for `--uishots`. They win over the tracker names.
    nonisolated(unsafe) static var nameOverrides: (project: [String: String], item: [String: String]) = ([:], [:])
    /// The tab of an epic that a row opens.
    static let epicTab: Route.EpicTab = .overview

    var usageQueries: InsightsUsageQueries {
        InsightsUsageQueries(days: days, project: usageProject, machine: usageMachine, segment: usageSegment, now: Date(), zone: .current)
    }

    private var snaps: [ProjectSnapshot] { data.projectStore.snapshots.values.sorted { $0.summary.identifier < $1.summary.identifier } }

    /// The name of the tracker project of a key prefix, for example "oversire" gives "OverSire".
    private func projectName(_ key: String) -> String {
        Self.nameOverrides.project[key.lowercased()]
            ?? snaps.first { $0.summary.identifier.lowercased() == key.lowercased() }?.summary.title ?? key.uppercased()
    }

    /// An item as "KEY · title", an epic as its title.
    private func itemName(_ key: String) -> String? {
        if let n = Self.nameOverrides.item[key.uppercased()] { return n }
        if let (_, _, item) = data.projectStore.item(key: key) { return key + " · " + item.title }
        for s in snaps { if let e = (s.epics ?? []).first(where: { $0.eventKey.caseInsensitiveCompare(key) == .orderedSame }) { return e.title } }
        return nil
    }

    private func route(of key: String) -> Route? {
        if data.projectStore.item(key: key) != nil { return .item(key, .usage) }
        for s in snaps {
            if let e = (s.epics ?? []).first(where: { $0.eventKey.caseInsensitiveCompare(key) == .orderedSame }) {
                return .epic(s.summary.identifier, e.id.rawValue, Self.epicTab)
            }
        }
        return nil
    }

    func pick(project p: String?) {
        usageProject = p
        UserDefaults.standard.set(p, forKey: "insightsUsageProject")
        reload()
    }

    func pick(machine m: String?) {
        usageMachine = m
        UserDefaults.standard.set(m, forKey: "insightsUsageMachine")
        reload()
    }

    // MARK: Header

    func usageActions() -> [NSView] {
        let projects = snaps.map(\.summary)
        let projectText = usageProject.map { p in projects.first { $0.identifier.lowercased() == p }?.title ?? p } ?? "All projects"
        let project = MenuChip(projectText, symbol: "chevron.down") { [weak self] in
            [ClosureItem("All projects") { self?.pick(project: nil) }] + projects.map { p in ClosureItem(p.title) { self?.pick(project: p.identifier.lowercased()) } }
        }
        project.setAccessibilityLabel("Project: \(usageProject == nil ? "all" : projectText)")
        let machines = Self.machineNames()
        let machine = MenuChip(usageMachine ?? "All machines", symbol: "chevron.down") { [weak self] in
            [ClosureItem("All machines") { self?.pick(machine: nil) }] + machines.map { m in ClosureItem(m) { self?.pick(machine: m) } }
        }
        machine.setAccessibilityLabel("Machine: \(usageMachine ?? "all")")
        return [project, machine]
    }

    // MARK: Rows

    func usageRows() -> [PageRow] {
        let q = usageQueries
        let pages = Dictionary(q.all.compactMap { k in USAGE.page(k).map { (k, $0) } }, uniquingKeysWith: { a, _ in a })
        let required = [q.byDay, q.byProject, q.byPhase, q.byAccount, q.byItem, q.byEpicItem, q.byEpic]
        guard required.allSatisfy({ pages[$0] != nil }) else {
            let status = q.all.map { USAGE.status($0) }.first { $0.text != nil } ?? .loading
            return [usageNote(status)]
        }
        let labels = UsageLabels.current
        let fig = UsageFigures.insights(q, pages: pages, names: (project: { [unowned self] in self.projectName($0) }, item: { [unowned self] in self.itemName($0) }),
                                        labels: labels, measure: usageMeasure)
        let measure = fig.measure
        let print: [AnyHashable] = [q.all.map { pages[$0] }, measure, usageSegment, fig.top.map(\.title), fig.projects.map(\.name), fig.series.map(\.name), days]
        let go: (Route) -> Void = { [weak self] in self?.go($0) }
        let zone = q.zone, days = self.days
        guard (pages[q.byDay]?.total.tokens.total ?? 0) > 0 else {
            let none = "No token usage in the last \(days) days" + (usageProject == nil && usageMachine == nil ? "." : " for this filter.")
            return [PageRow("usage-empty", none) { EmptyNote(none, symbol: "chart.bar") }]
        }
        var rows = [PageRow("usage-tiles", print) {
            InsightTile.line(fig.tiles.map { InsightTile($0.value, $0.caption, delta: $0.delta) })
        }]
        rows.append(PageRow("usage-days", print) { [weak self] in
            var trailing: [NSView] = []
            if fig.hasCost {
                trailing.append(Segmented(["Tokens", "Cost"], selected: measure == .cost ? 1 : 0, label: "Measure", saves: false) { i in
                    self?.usageMeasure = i == 1 ? .cost : .tokens
                    UsageMeasure.saved = i == 1 ? .cost : .tokens
                    self?.reload()
                })
            }
            let all = UsageSegment.allCases
            trailing.append(Segmented(all.map(\.title), selected: all.firstIndex(of: self?.usageSegment ?? .model) ?? 0, label: "Stack by", saves: false) { i in
                self?.usageSegment = all[i]
                UsageSegment.saved = all[i]
                self?.reload()
            })
            let c = Card(title: measure == .cost ? "Est. cost each day" : "Tokens each day", trailing: trailing, spacing: 8)
            c.add(StackedDayBars(fig.days, series: fig.series, measure: measure, zone: zone))
            c.add(SeriesLegend(fig.series, measure: measure, peak: fig.peak, zone: zone))
            return c
        })
        rows.append(PageRow("usage-cards", print) {
            Grid([Self.barCard("By project", note: "\(days) days", fig.projects, measure: measure, color: { _ in Palette.acc }, extra: false),
                  Self.barCard("By phase", note: "\(days) days", fig.phases, measure: measure, color: { UsageColor.phase($0.phase ?? .other) }, extra: false),
                  Self.barCard("By account", note: measure == .cost ? "cost" : "tokens", fig.accounts, measure: measure, color: { _ in Palette.acc },
                               extra: fig.hasCost)], columns: 3)
        })
        rows.append(PageRow("usage-top", print) { Self.topTable(fig, measure: measure, route: { [weak self] in self?.route(of: $0) }, go: go) })
        return rows
    }

    private static func barCard(_ title: String, note: String, _ bars: [InsightsUsage.Bar], measure: UsageMeasure,
                                color: (InsightsUsage.Bar) -> NSColor, extra: Bool) -> Card {
        let c = Card(title: title, trailing: [NSTextField.text(note, size: 11.5, color: Palette.dim)], spacing: 7)
        let top = bars.map { $0.value(measure) }.max() ?? 0
        if bars.isEmpty { c.add(NSTextField.text("No data.", size: 12, color: Palette.dim)) }
        for b in bars {
            let none = b.tokens == 0 && b.phase != nil
            var money = UsageFormat.cost(b.cost) ?? "–"
            if b.cost == .notPriced { money = "—" }
            let value = measure == .cost ? money : UsageFormat.tokens(b.tokens)
            let second = extra ? (measure == .cost ? UsageFormat.tokens(b.tokens) : money) : nil
            let fill = b.dim ? Palette.dim : color(b)
            c.add(UsageBarRow(name: b.name, fraction: top > 0 ? b.value(measure) / top : 0, value: none ? "—" : value, extra: second, color: fill,
                              hatch: b.phase.map { PhaseLook.of($0).hatch } ?? false, dim: b.dim || none, note: none ? "none yet" : nil))
        }
        return c
    }

    private static func topTable(_ fig: InsightsUsage, measure: UsageMeasure, route: @escaping (String) -> Route?, go: @escaping (Route) -> Void) -> StatTable {
        var columns: [StatTable.Column] = [.init(title: "Item", right: false), .init(title: "Kind", width: 104, right: false), .init(title: "Agents", width: 64),
                                           .init(title: "Tokens", width: 74), .init(title: "Epic work", width: 80)]
        if fig.hasCost { columns.append(.init(title: "Est. cost", width: 96)) }
        let lines = fig.top.map { r -> StatTable.Line in
            let title = NSTextField.text(r.title, size: 12.5, weight: .medium)
            title.lineBreakMode = .byTruncatingTail
            title.toolTip = r.title
            var cells: [NSView] = [title, NSTextField.text(r.kind, size: 12, color: Palette.mut),
                                   StatTable.num(r.agents.map(String.init) ?? "—", color: r.agents == nil ? Palette.dim : Palette.fg),
                                   StatTable.num(UsageFormat.tokens(r.tokens), weight: measure == .tokens ? .semibold : .regular),
                                   StatTable.num(r.epicWork ?? "—", color: r.epicWork == nil ? Palette.dim : Palette.fg)]
            var spoken = "\(r.title), \(r.kind), \(UsageFormat.words(r.tokens))"
            if let n = r.agents { spoken += ", \(n) agent\(n == 1 ? "" : "s")" }
            if fig.hasCost {
                let c = UsageFormat.cost(r.cost) ?? "–"
                cells.append(StatTable.num(UsageFormat.costNote(r.cost).map { c + " · " + $0 } ?? c, weight: measure == .cost ? .semibold : .regular))
                spoken += ", \(c)"
            }
            let target = route(r.key)
            return StatTable.Line(cells: cells, label: spoken, onClick: target.map { t in { go(t) } })
        }
        return StatTable(title: "Top items", columns: columns, lines: lines)
    }

    // MARK: Notes

    /// A state with no page: loading, no daemon, an old daemon or a failed read.
    private func usageNote(_ s: UsageStatus) -> PageRow {
        let text = s.text
        return PageRow("usage-note", text ?? "loading") { [weak self] in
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
            if machines { views.append(ActionButton("Machines ›", style: .ghost) { self?.go(.settings(.machines)) }) }
            c.add(NSStackView(h: views, spacing: 8))
            return c
        }
    }
}
