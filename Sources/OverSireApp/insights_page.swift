import Cocoa
import OverSireCore

// Insights: the tabs Overview, CI, Test load and Findings, for one organization or all, over 7 or 30 days.
// The stats come from the home daemon. A home with no `ci-stats` feature shows the deploy log on Overview.
final class InsightsPage: Page {
    static let orgKey = "insightsOrg"
    static let daysKey = "insightsDays"

    private var org: String? = UserDefaults.standard.string(forKey: InsightsPage.orgKey)
    var days: Int = UserDefaults.standard.integer(forKey: InsightsPage.daysKey) == 30 ? 30 : 7
    private var repo: String?
    private var filter: VerifyFindingState?
    /// The finding that the arrow keys picked in the list.
    private(set) var cursor: String?
    private var stats: (key: String, ci: CIStats?, load: VerifyStats?, error: String?)?
    private var loading: String?
    private var keyMonitor: Any?
    var usageProject: String? = UserDefaults.standard.string(forKey: "insightsUsageProject")
    var usageMachine: String? = UserDefaults.standard.string(forKey: "insightsUsageMachine")
    var usageSegment = UsageSegment.saved
    var usageMeasure = UsageMeasure.saved

    private var insights: InsightsData { data.insights }
    var tab: Route.InsightsTab { if case .insights(let t, _) = route { return t }; return .overview }
    private var focus: String? { if case .insights(_, let f) = route { return f }; return nil }
    private var statsKey: String { "\(days)|\(org ?? "")" }
    /// True when the home daemon gives the stats of the tabs.
    var hasStats: Bool { insights.available.contains(DaemonInfo.ciStats) }

    override var watches: DataDomains { [.runs, .config, .verify, .runbooks, .usage] }

    override var parts: [PagePart] { tab == .usage ? usageQueries.all.map { USAGE.part($0, title: "Token usage") } : [] }

    /// The fix flow of the finding buttons. Tests and `--uishots` set their own.
    lazy var flow: FindingFlow = MainActor.assumeIsolated { FindingFlow(fixer: FindingFixer(data: data), page: self) }

    private func legacyPrint() -> Int {
        let recs = DeployLog.shared.all()
        return PageRow.hash([recs.count, recs.last?.completedAt, repo, Calendar.current.startOfDay(for: Date())])
    }

    // Pass rate of each day, oldest first. Nil for a day with no finished run. Pure, for the selftest.
    static func daily(_ recs: [DeployRecord], days: Int = 14, now: Date = Date()) -> [(day: Date, rate: Double?)] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        // Parse each date one time. A parse per day and record is slow.
        let byDay = Dictionary(grouping: recs.compactMap { r in parseISO(r.completedAt).map { (day: cal.startOfDay(for: $0), rec: r) } }, by: \.day)
        return (0..<days).reversed().map { back in
            let start = cal.date(byAdding: .day, value: -back, to: today)!
            return (start, computeWindow(byDay[start]?.map(\.rec) ?? []).passRate)
        }
    }

    /// The tabs. The Findings count shows only when new findings wait.
    static func tabs(newCount: Int) -> [TabStrip.Tab] {
        Route.InsightsTab.allCases.map { t in
            switch t {
            case .overview: return TabStrip.Tab(title: "Overview")
            case .ci: return TabStrip.Tab(title: "CI")
            case .load: return TabStrip.Tab(title: "Test load")
            case .findings:
                guard newCount > 0 else { return TabStrip.Tab(title: "Findings") }
                let badge = Pill(Tone(symbol: "exclamationmark.circle.fill", color: Palette.warn, word: "New"), text: "\(newCount)")
                badge.setAccessibilityElement(false)
                return TabStrip.Tab(title: "Findings", trail: [badge], label: "Findings, \(newCount) new finding\(newCount == 1 ? "" : "s")")
            case .usage: return TabStrip.Tab(title: "Usage")
            }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isShown, e.window === self.view.window, e.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  !(self.view.window?.firstResponder is NSText) else { return e }
            return self.key(e.keyCode) ? nil : e
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        keyMonitor.map(NSEvent.removeMonitor)
        keyMonitor = nil
    }

    /// The keys of the Findings tab: ↑ ↓ move in the list, Return opens the detail, Esc goes back to the list.
    @discardableResult
    func key(_ code: UInt16) -> Bool {
        guard tab == .findings else { return false }
        let list = InsightsFindings.shown(insights.findings, filter: filter).map(\.id)
        switch code {
        case 125, 126:
            guard !list.isEmpty else { return false }
            let at = (cursor ?? focus).flatMap { list.firstIndex(of: $0) }
            let next = at.map { max(0, min(list.count - 1, $0 + (code == 125 ? 1 : -1))) } ?? (code == 125 ? 0 : list.count - 1)
            cursor = list[next]
            reload(reason: "key")
            return true
        case 36, 76:
            guard let c = cursor, c != focus else { return false }
            go(.insights(.findings, focus: c))
            return true
        case 53:
            guard focus != nil else { return false }
            go(.insights(.findings))
            return true
        default: return false
        }
    }

    override func show(_ r: Route) {
        if case .insights(let t, let f) = r, t == .findings, let f { cursor = f }
        super.show(r)
    }

    // The stats load here, not in `sections()`: the window calls `sections()` for each change.
    override func reload(reason: String) {
        if tab == .usage { usageQueries.all.forEach { USAGE.load($0) } }
        if tab != .findings, tab != .usage, hasStats, stats?.key != statsKey, loading != statsKey { load() }
        if tab == .findings, let id = focus, insights.findings.first(where: { $0.id == id })?.state == .new { insights.open(id) }
        super.reload(reason: reason)
    }

    private func load() {
        let key = statsKey, days = days, org = org, source = insights
        loading = key
        pageBusy = true
        Task { [weak self] in
            let r = await source.stats(days: days, org: org)
            await MainActor.run {
                guard let self, self.loading == key else { return }
                self.loading = nil
                self.pageBusy = false
                self.stats = (key, r.ci, r.load, r.error)
                self.reload(reason: "stats")
            }
        }
    }

    private func pick(org o: String?) {
        org = o
        UserDefaults.standard.set(o, forKey: Self.orgKey)
        reload()
    }

    private func pick(days d: Int) {
        days = d
        UserDefaults.standard.set(d, forKey: Self.daysKey)
        reload()
    }

    /// The organizations of the runs and the findings, the most runs first.
    private var orgs: [String] {
        let fromRuns = RunsPage.orgs(data.grouped.map(\.0)).map(\.org)
        let fromFindings = insights.findings.map { RunsPage.split($0.repo).org }
        var seen = Set<String>()
        return (fromRuns + fromFindings).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    override func sections() -> [PageSection]? {
        let tab = self.tab, newCount = insights.newCount, orgs = self.orgs, org = self.org, days = self.days
        let legacy = tab == .overview && !hasStats
        let top = [
            PageRow("header", orgs, org, days, legacy, tab.rawValue, usageProject, usageMachine, tab == .usage ? Self.machineNames() : []) { [unowned self] in self.header(orgs: orgs, legacy: legacy) },
            PageRow("tabs", tab.rawValue, newCount) { [weak self] in
                let all = Route.InsightsTab.allCases
                let strip = TabStrip(tabs: InsightsPage.tabs(newCount: newCount), selected: all.firstIndex(of: tab) ?? 0)
                strip.onSelect = { i in self?.go(.insights(all[i])) }
                return NSStackView(h: [strip, Spacer()], spacing: 8)
            },
        ]
        return [PageSection("top", pinned: true, rows: top), PageSection(tab.rawValue, rows: body(tab, legacy: legacy))]
    }

    private func body(_ tab: Route.InsightsTab, legacy: Bool) -> [PageRow] {
        let go: (Route) -> Void = { [weak self] in self?.go($0) }
        if tab == .findings {
            let all = insights.findings.filter { f in org.map { RunsPage.split(f.repo).org == $0 } ?? true }
            let counts = all.reduce(into: [VerifyFindingState: Int]()) { $0[$1.state, default: 0] += 1 }
            guard insights.available.contains(DaemonInfo.verifyFindings) || !all.isEmpty else {
                return [PageRow("none", 0) { EmptyNote("The home daemon has no findings. Update oversire on the home Mac.", symbol: "exclamationmark.circle") }]
            }
            let run = focus.flatMap { id in all.first { $0.id == id }?.item }.flatMap { RUNBOOKS.run(for: $0) }
            let actions: (VerifyFinding) -> NSView? = { [weak self] f in
                guard let self else { return nil }
                return FindingButtons.row(f, run: f.item.flatMap { RUNBOOKS.run(for: $0) }) { [weak self] a in
                    MainActor.assumeIsolated { self?.flow.run(a, f) }
                }
            }
            return InsightsFindings.rows(findings: all, counts: counts, filter: filter, focus: focus, cursor: cursor, actions: actions,
                                         actionsPrint: run.hashValue, go: go) { [weak self] s in
                self?.filter = s
                self?.cursor = nil
                self?.reload()
            }
        }
        if tab == .usage { return usageRows() }
        if legacy { return [PageRow("legacy", legacyPrint()) { [unowned self] in self.legacyView() }] }
        guard let s = stats, s.key == statsKey else {
            return [PageRow("loading", statsKey) { LoadingNote("Loading the stats of the home daemon") }]
        }
        switch tab {
        case .overview, .ci:
            guard let ci = s.ci else { return [errorRow(s.error ?? "The home daemon gave no CI stats.")] }
            return tab == .overview ? InsightsOverview.rows(stats: ci, findings: insights.findings, note: insights.note.map(InsightsNote.init),
                                                                 rank: insights.mayRank ? { [weak self] in self?.insights.rankAgain() } : nil, go: go)
                : InsightsCI.rows(stats: ci, focus: focus, go: go)
        case .load:
            guard let load = s.load else { return [errorRow("The home daemon gave no test load stats. Verify runs give them.")] }
            return InsightsLoad.rows(stats: load)
        case .findings, .usage: return []
        }
    }

    private func errorRow(_ text: String) -> PageRow {
        PageRow("error", text) { EmptyNote(text, symbol: "exclamationmark.circle") }
    }

    private func header(orgs: [String], legacy: Bool) -> NSView {
        let chip = MenuChip(org ?? "All organizations", symbol: "chevron.down") { [weak self] in
            [ClosureItem("All organizations") { self?.pick(org: nil) }] + orgs.map { o in ClosureItem(o) { self?.pick(org: o) } }
        }
        chip.setAccessibilityLabel("Organization: \(org ?? "all")")
        let seg = Segmented(["7 d", "30 d"], selected: days == 30 ? 1 : 0, label: "Period: last \(days) days") { [weak self] i in self?.pick(days: i == 1 ? 30 : 7) }
        seg.setToolTip("Last 7 days", forSegment: 0)
        seg.setToolTip("Last 30 days", forSegment: 1)
        var caption = "Last \(days) days against the \(days) days before."
        if let p = stats?.ci?.previousDays, p < days { caption += " The period before has \(p) of \(days) days." }
        if legacy { caption = "Last 7 days against the 7 days before. OverSire logs each finished run it sees." }
        var actions: [NSView] = [chip, seg]
        if tab == .usage {
            caption = "Last \(days) days against the \(days) days before. Tokens of all agents of the group."
            actions = usageActions() + [seg]
        }
        if legacy { actions = legacyActions() + actions }
        return PageHeader("Insights", caption: caption, actions: actions)
    }

    // MARK: The deploy log (a home with no CI stats)

    private func legacyActions() -> [NSView] {
        let recs = DeployLog.shared.all()
        let repos = Array(Set(recs.map(\.repo))).sorted()
        let filter = MenuChip(repo.map { $0.split(separator: "/").last.map(String.init) ?? $0 } ?? "All repos", symbol: "line.3.horizontal.decrease") { [weak self] in
            [ClosureItem("All repos") { self?.repo = nil; self?.reload() }] + repos.map { r in ClosureItem(r) { self?.repo = r; self?.reload() } }
        }
        let copy = ActionButton("Copy report for AI", symbol: "sparkles") { [weak self] in
            guard let self else { return }
            let w = self.windows()
            RowActions.copy(buildAIReport(this: w.this, last: w.last, insights: generateInsights(this: w.this, last: w.last), thisRecs: w.recs))
        }
        return [filter, copy]
    }

    private func windows() -> (this: WindowStats, last: WindowStats, recs: [DeployRecord]) {
        var recs = DeployLog.shared.all()
        if let repo { recs = recs.filter { $0.repo == repo } }
        let now = Date(), day = 86_400.0
        let dated = recs.compactMap { r in parseISO(r.completedAt).map { (rec: r, at: $0) } }
        func window(_ from: Date, _ to: Date) -> [DeployRecord] { dated.filter { $0.at >= from && $0.at < to }.map(\.rec) }
        let thisR = window(now.addingTimeInterval(-7 * day), now.addingTimeInterval(1))
        return (computeWindow(thisR), computeWindow(window(now.addingTimeInterval(-14 * day), now.addingTimeInterval(-7 * day))), thisR)
    }

    private func legacyView() -> NSView {
        let col = NSStackView(v: [], spacing: 16)
        var recs = DeployLog.shared.all()
        if let repo { recs = recs.filter { $0.repo == repo } }
        guard !recs.isEmpty else {
            col.addFull(EmptyNote("No run history yet. Keep OverSire open, and look again after some runs finish.", symbol: "chart.bar"))
            col.addFull(CloudAICard(cloudAIRecords))
            return col
        }
        let (tw, lw, _) = windows()
        let insights = generateInsights(this: tw, last: lw)

        func prev(_ v: String?) -> String { "was " + (v ?? "—") }
        let delta = (tw.passRate ?? 0) - (lw.passRate ?? 0)
        let passTone: Tone = abs(delta) < 0.01 ? .info : delta > 0 ? .ok : .bad
        col.addFull(Grid([
            Tile(tw.passRate.map(pct) ?? "—", "Pass rate · " + prev(lw.passRate.map(pct)), tone: passTone, onClick: nil),
            Tile(tw.avgDuration.map(fmtDuration) ?? "—", "Run time · " + prev(lw.avgDuration.map(fmtDuration)), tone: .info, onClick: nil),
            Tile("\(tw.total)", "Runs · was \(lw.total)", tone: .info, onClick: nil),
            Tile("\(tw.failure)", "Failed · was \(lw.failure)", tone: tw.failure > 0 ? .bad : .ok) { [weak self] in self?.go(.runs(.failed)) },
            Tile(tw.deployPassRate.map(pct) ?? "—", "Deploys · " + prev(lw.deployPassRate.map(pct)), tone: .info, onClick: nil),
        ], columns: 5))

        let days = InsightsPage.daily(recs)
        let chart = Card(title: "Daily pass rate, all workflows")
        chart.add(PassRateChart(days))
        col.addFull(chart)

        let wf = Card(title: "Pass rate by workflow, last 7 days", spacing: 10)
        for w in tw.byWorkflow.values.filter({ $0.success + $0.failure > 0 }).sorted(by: { $0.total > $1.total }).prefix(12) {
            let rate = Double(w.success) / Double(w.success + w.failure)
            wf.add(RateBar(w.workflow, rate: rate, note: "\(w.total) runs" + (w.avgDuration.map { " · " + fmtDuration($0) } ?? "")))
        }
        col.addFull(wf)

        let notes = Card(title: "What changed")
        for i in insights { notes.add(NSStackView(h: [Glyph("lightbulb", color: Palette.warn, size: 12), NSTextField.text(i, size: 12.5, lines: 0)], spacing: 8, align: .top)) }
        col.addFull(notes)
        col.addFull(CloudAICard(cloudAIRecords))
        return col
    }
}

// A bar with the rate as text. The bar color and a glyph give the state, so it does not depend on color only.
final class RateBar: NSStackView {
    init(_ title: String, rate: Double, note: String) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false
        let tone: Tone = rate >= 0.9 ? .ok : rate >= 0.8 ? .warning : .bad
        let name = TwoLine(title, note)
        name.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let track = Box(fill: Palette.raise, border: nil, radius: 4)
        let bar = Box(fill: tone.color, border: nil, radius: 4)
        track.addSubview(bar)
        NSLayoutConstraint.activate([
            track.heightAnchor.constraint(equalToConstant: 9),
            bar.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            bar.topAnchor.constraint(equalTo: track.topAnchor), bar.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            bar.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: max(0.01, rate)),
        ])
        track.setContentHuggingPriority(.init(1), for: .horizontal)
        let value = NSTextField.text(pct(rate), size: 12.5, weight: .medium)
        value.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        value.alignment = .right
        value.widthAnchor.constraint(equalToConstant: 44).isActive = true
        [name, track, Glyph(tone, size: 12), value].forEach(addArrangedSubview)
        setAccessibilityElement(true)
        setAccessibilityLabel("\(title): \(pct(rate)) passed, \(note)")
    }
    required init(coder: NSCoder) { fatalError() }
}

// A line chart of the daily pass rate, 0–100 %.
final class PassRateChart: NSView {
    private let days: [(day: Date, rate: Double?)]

    init(_ days: [(day: Date, rate: Double?)]) {
        self.days = days
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 180).isActive = true
        let known = days.compactMap(\.rate)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(known.isEmpty ? "Pass rate: no data" :
            "Pass rate over \(days.count) days, from \(pct(known.first!)) to \(pct(known.last!))")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let left: CGFloat = 40, bottom: CGFloat = 22, top: CGFloat = 8, right: CGFloat = 8
        let w = bounds.width - left - right, h = bounds.height - bottom - top
        func x(_ i: Int) -> CGFloat { left + CGFloat(i) * w / CGFloat(max(1, days.count - 1)) }
        func y(_ v: Double) -> CGFloat { bottom + CGFloat(v) * h }
        let font = NSFont.systemFont(ofSize: 10.5)
        let label: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Palette.dim]
        for v in [0.0, 0.5, 1.0] {
            Palette.line.setStroke()
            let p = NSBezierPath(); p.move(to: NSPoint(x: left, y: y(v))); p.line(to: NSPoint(x: left + w, y: y(v))); p.lineWidth = 1; p.stroke()
            let s = NSAttributedString(string: pct(v), attributes: label)
            s.draw(at: NSPoint(x: left - 6 - s.size().width, y: y(v) - s.size().height / 2))
        }
        let f = DateFormatter(); f.dateFormat = "MMM d"
        if let first = days.first, let last = days.last {
            NSAttributedString(string: f.string(from: first.day), attributes: label).draw(at: NSPoint(x: left, y: 2))
            let e = NSAttributedString(string: f.string(from: last.day), attributes: label)
            e.draw(at: NSPoint(x: left + w - e.size().width, y: 2))
        }
        // One segment for each run of days with data. A day with no runs makes a gap.
        let line = NSBezierPath(); line.lineWidth = 2; line.lineJoinStyle = .round
        var open = false
        for (i, d) in days.enumerated() {
            guard let r = d.rate else { open = false; continue }
            let pt = NSPoint(x: x(i), y: y(r))
            if open { line.line(to: pt) } else { line.move(to: pt); open = true }
        }
        Palette.acc.setStroke(); line.stroke()
        for (i, d) in days.enumerated() {
            guard let r = d.rate else { continue }
            let dot = NSBezierPath(ovalIn: NSRect(x: x(i) - 3, y: y(r) - 3, width: 6, height: 6))
            (r < 0.8 ? Palette.bad : Palette.acc).setFill(); dot.fill()
        }
    }
}
