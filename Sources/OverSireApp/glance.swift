import Cocoa
import OverSireCore

// The small menu bar popover: Now, Runs, Work and Limits. A row opens the window at its page.
final class GlanceVC: NSViewController {
    enum Tab: Int, CaseIterable {
        case now, runs, work, limits
        var title: String { ["Now", "Runs", "Work", "Limits"][rawValue] }
    }

    /// Limits shows with the same rule as the full popover.
    static func tabs(showLimits: Bool) -> [Tab] { showLimits ? Tab.allCases : [.now, .runs, .work] }

    /// The stored tab, or Now when that tab does not show.
    static func shown(_ tab: Tab, showLimits: Bool) -> Tab { tabs(showLimits: showLimits).contains(tab) ? tab : .now }

    static let size = NSSize(width: 420, height: 560)
    static let watches: DataDomains = [.runs, .prs, .agents, .questions, .queue, .projects, .intake, .summaries, .planner, .config, .runbooks, .limits]
    static var tab = Tab.now

    private let data: AppData
    private let open: (Route) -> Void
    private let body = NSStackView(v: [], spacing: 10)
    private let head = NSStackView(h: [], spacing: 8)
    private let foot = NSStackView(h: [], spacing: 8)
    private var observation: ChangeBus.Observation?
    private var needsCount = 0
    private var countdownTimer: Timer?
    private lazy var commands = RowCommander(data: data, go: open)

    init(data: AppData, open: @escaping (Route) -> Void) {
        self.data = data
        self.open = open
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = Box(fill: Palette.bg, border: nil, radius: 0)
        root.translatesAutoresizingMaskIntoConstraints = true
        root.frame = NSRect(origin: .zero, size: GlanceVC.size)
        let scroll = PageScroll(maxWidth: 10_000)
        scroll.column.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 12, right: 10)
        scroll.column.addFull(body)
        head.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 0, right: 12)
        foot.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        let line1 = Box(fill: Palette.line, border: nil, radius: 0), line2 = Box(fill: Palette.line, border: nil, radius: 0)
        for v in [head, line1, scroll, line2, foot] { root.addSubview(v) }
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: root.topAnchor),
            head.heightAnchor.constraint(equalToConstant: 40),
            line1.topAnchor.constraint(equalTo: head.bottomAnchor),
            line1.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: line1.bottomAnchor),
            line2.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            line2.heightAnchor.constraint(equalToConstant: 1),
            foot.topAnchor.constraint(equalTo: line2.bottomAnchor),
            foot.heightAnchor.constraint(equalToConstant: 40),
            foot.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ] + [head, line1, scroll, line2, foot].flatMap {
            [$0.leadingAnchor.constraint(equalTo: root.leadingAnchor), $0.trailingAnchor.constraint(equalTo: root.trailingAnchor)]
        })
        view = root
        preferredContentSize = GlanceVC.size
        rebuild()
        observation = data.bus.observe { [weak self] c in
            guard c.touches(GlanceVC.watches, repos: nil, projects: nil, items: nil) else { return }
            self?.rebuild()
        }
    }

    private var showLimits: Bool { TABS.showsLimits(paired: LIMITS.paired()) }

    override func viewDidAppear() {
        super.viewDidAppear()
        if GlanceVC.tab == .limits { LIMITS.opened() }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        countdownTimer?.invalidate()
        countdownTimer = nil
        if GlanceVC.tab == .limits { LIMITS.closed() }
    }

    func rebuild() {
        GlanceVC.tab = GlanceVC.shown(GlanceVC.tab, showLimits: showLimits)
        let needs = NeedsYou.collect(data)
        header(needs.count)
        followCountdown(GlanceVC.tab == .now && needs.contains { $0.keepGoing?.state == .planned })
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch GlanceVC.tab {
        case .now: now(needs)
        case .runs: runs()
        case .work: work()
        case .limits: limits()
        }

        foot.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let when = NetworkPath.shared.offlineSince.map(NetworkPath.offlineText)
            ?? data.clientLink?.footer(data.clientName)
            ?? (data.firstLoad ? "Loading…" : "Updated \(relativeTime(data.lastUpdate))")
        foot.addArrangedSubview(NSTextField.text(when, size: 11.5, color: Palette.dim))
        foot.addArrangedSubview(Spacer())
        foot.addArrangedSubview(ActionButton("Refresh", symbol: "arrow.clockwise") { [weak self] in self?.data.refresh(force: true, completion: nil) })
        foot.addArrangedSubview(ActionButton("", symbol: "gearshape") { [weak self] in self?.open(.settings(.general, anchor: "menubar")) }.labeled("Settings"))
    }

    // The "Keep going in m:ss" text moves each 10 s while a plan counts down.
    private func followCountdown(_ on: Bool) {
        guard on, view.window != nil else {
            countdownTimer?.invalidate()
            countdownTimer = nil
            return
        }
        guard countdownTimer == nil else { return }
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.rebuild() }
    }

    private func header(_ needs: Int) {
        needsCount = needs
        head.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let tabs = GlanceVC.tabs(showLimits: showLimits)
        let board = LIMITS.board
        let strip = TabStrip(tabs: tabs.map { t in
            switch t {
            case .now: return TabStrip.Tab(title: t.title, count: needs == 0 ? nil : needs)
            case .limits: return TabStrip.Tab(title: board.smallTabLabel, label: board.tabHelp)
            default: return TabStrip.Tab(title: t.title)
            }
        }, selected: tabs.firstIndex(of: GlanceVC.tab) ?? 0)
        strip.onSelect = { [weak self] i in self?.select(i < tabs.count ? tabs[i] : .now) }
        head.addArrangedSubview(strip)
        head.addArrangedSubview(Spacer())
        head.addArrangedSubview(ActionButton("Ask", symbol: "sparkles") { (NSApp.delegate as? GHActionsBar)?.askAssistant() }.labeled("Ask the assistant"))
        head.addArrangedSubview(ActionButton("", symbol: "macwindow") { [weak self] in self?.open(.home) }.labeled("Open the window"))
    }

    // The strip and a spinner show at once. The tab builds on the next run loop turn, so the click does not wait for it.
    private func select(_ tab: Tab) {
        guard tab != GlanceVC.tab else { return }
        if GlanceVC.tab == .limits { LIMITS.closed() }
        if tab == .limits { LIMITS.opened() }
        GlanceVC.tab = tab
        header(needsCount)
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        body.addFull(LoadingNote("Loading \(tab.title)", height: 200))
        view.displayIfNeeded()
        DispatchQueue.main.async { [weak self] in
            guard let self, GlanceVC.tab == tab else { return }
            self.rebuild()
        }
    }

    // MARK: Tabs

    private func now(_ needs: [NeedsYou]) {
        section("Needs you", count: needs.count, needs.prefix(5).map { n in needsRow(n) },
                more: needs.count > 5 ? ("\(needs.count - 5) more on Home", .home) : nil, empty: "Nothing waits for you.")
        let running = activeRuns(data.grouped).sorted { $0.run.createdAt > $1.run.createdAt }
        section("Running", count: running.count, running.prefix(6).map { runRow($0.repo, $0.run) }, empty: "No run is in progress.")
        let agents = data.agentIndex.agents.filter { $0.value.phase != .failed }.sorted { ($0.value.rank, $0.key) < ($1.value.rank, $1.key) }
        section("Sessions", count: agents.count, agents.prefix(6).map { agentRow($0.key, $0.value) },
                more: agents.count > 6 ? ("All worktrees", .work(.worktrees)) : nil, empty: "No session works now.")
    }

    private func runs() {
        let latest = data.grouped.flatMap { g in latestPerWorkflow(g.1, acrossBranches: true).map { (g.0, $0) } }
            .map { ($0, $0.1.activityRank) }.sorted { $0.1 > $1.1 }.map(\.0)
        if latest.isEmpty, data.firstLoad { body.addFull(LoadingNote("Loading runs", height: 200)); return }
        let stuck = stuckRuns(visibleGrouped(data.grouped))
        if !stuck.isEmpty {
            let now = Date()
            section("Stuck", count: stuck.count, stuck.prefix(6).map { stuckRow($0.repo, $0.stuck, now: now) },
                    more: stuck.count > 6 ? ("All runs", .runs(.all)) : nil, empty: "")
        }
        // Stuck rows keep the chip when the user ignored the run.
        let marked = Set(stuckRuns(visibleGrouped(data.grouped), ignored: { _ in false }).map { "\($0.repo)#\($0.stuck.run.id)#\($0.stuck.run.attempt ?? 1)" })
        section("Latest run of each workflow", count: latest.count,
                latest.prefix(14).map { runRow($0.0, $0.1, stuck: marked.contains("\($0.0)#\($0.1.id)#\($0.1.attempt ?? 1)")) },
                more: ("All runs", .runs(.all)), empty: data.firstLoad ? "Loading runs…" : "No runs.")
    }

    private func work() {
        var mine: [WorkPage.Entry] = []
        for snap in data.projectStore.snapshots.values {
            for i in snap.rootItems where i.isMine(snap.me) && !snap.isFinished(i) {
                mine.append((i, snap, data.workstreams.stream(i.key)))
            }
        }
        let ordered = WorkPage.order(mine, status: data.statusJob.item)
        section("My items", count: ordered.count, ordered.prefix(5).map { e in
            let status = e.snap.option(e.item.statusOptionId)?.name ?? "No status"
            let st = data.statusJob.item(e.item.key)
            let sub = [e.item.key, status, st?.label].compactMap { $0 }.joined(separator: " · ")
            let tone = st?.tone ?? Tone(symbol: "circle", color: Palette.mut, word: status)
            let row = Row([Glyph(tone), TwoLine(e.item.title, sub)], height: 40,
                          label: "\(e.item.title), \(sub)") { [weak self] in self?.open(.item(e.item.key, .overview)) }
            row.toolTip = st.map(\.tip)
            row.itemActions(url: e.item.url, key: e.item.key, tracker: data.projectStore.trackerName(of: e.item.key))
            return row
        }, more: ordered.count > 5 ? ("All my items", .work(.items)) : nil, empty: data.projectStore.snapshots.isEmpty ? "Loading projects…" : "No open items are yours.")

        let next = data.queue.lanes.compactMap { l in l.entries.first.map { (l, $0) } }
        section("Queue next", count: next.count, next.map { l, e in
            Row([Glyph("list.number", color: Palette.mut), TwoLine("\(e.key) \(e.title)", "\(l.identifier) · \(e.condition.label)" + (data.queue.state(l.project)?.error.map { " · \($0)" } ?? ""))],
                height: 40, label: "Next in \(l.identifier): \(e.key) \(e.title), \(e.condition.label)") { [weak self] in self?.open(.work(.items)) }
        }, empty: "The queue is empty.")
        // One line only when a plan change waits. No status light change, no notification.
        let plans = UIShots.cloud ?? data.relay.canRun ? data.suggestions.openPlans().reduce(0) { $0 + ($1.plan?.lines.count ?? 0) } : 0
        if plans > 0 {
            let text = "Plan: \(plans) suggestion\(plans == 1 ? "" : "s")"
            body.addFull(Row([Glyph("rectangle.split.3x1", color: Palette.intake), NSTextField.text(text, size: 12.5), Spacer(),
                              Glyph("chevron.right", color: Palette.dim, size: 11)], height: 32, label: text) { [weak self] in self?.open(.work(.items)) })
        }

        guard data.has(.intake) else { return }
        let intake = data.projectStore.snapshots.values.reduce(0) { $0 + ($1.intake?.count ?? 0) }
        let row = Row([Glyph(Tone.intake), TwoLine("Intake", intake == 0 ? "No item waits for triage." : "\(intake) item\(intake == 1 ? "" : "s") wait for triage."),
                       Spacer(), Glyph("chevron.right", color: Palette.dim, size: 11)],
                      height: 40, label: "Intake, \(intake) items wait") { [weak self] in self?.open(.intake(nil)) }
        section("Intake", count: nil, [row], empty: "")
    }

    /// The rows are frame-based views. Each keeps its height in the stack.
    private func limits() {
        let w = GlanceVC.size.width - 20
        for row in limitsRows(LIMITS, w: w, small: true) {
            row.translatesAutoresizingMaskIntoConstraints = false
            row.heightAnchor.constraint(equalToConstant: row.frame.height).isActive = true
            body.addFull(row)
        }
    }

    // MARK: Rows

    private func runRow(_ repo: String, _ r: Run, stuck: Bool = false) -> NSView {
        let t = Tone(r)
        let link = data.workstreams.link(runId: r.id)
        let sub = [repo, r.headBranch, link?.key, relativeTime(r.lastActivity)].compactMap { $0 }.joined(separator: " · ")
        // The owner is dimmer, so the repo name reads first.
        let subLabel = NSTextField.text(sub, size: 11.5, color: Palette.dim)
        if let slash = repo.firstIndex(of: "/") {
            let s = NSMutableAttributedString(attributedString: subLabel.attributedStringValue)
            s.addAttribute(.foregroundColor, value: Palette.dim.withAlphaComponent(0.6),
                           range: NSRange(repo.startIndex...slash, in: sub))
            subLabel.attributedStringValue = s
        }
        let row = Row([Glyph(t), TwoLine("\(r.workflowName ?? r.name) #\(r.number)", subView: subLabel)], height: 40,
                      label: "\(t.word): \(r.workflowName ?? r.name) #\(r.number), \(sub)") { [weak self] in self?.open(.run(repo: repo, id: r.id)) }
        row.toolTip = repo
        if stuck {
            row.stack.addArrangedSubview(Spacer())
            row.stack.addArrangedSubview(Chiplet("Stuck", symbol: Tone.stuck.symbol, color: Palette.warn))
        } else if r.status != "completed" {
            let history = data.grouped.first { $0.0 == repo }?.1 ?? []
            row.stack.addArrangedSubview(Spacer())
            row.stack.addArrangedSubview(RunClock(r, total: r.estimatedTotal(history: history)))
        }
        row.runActions(url: r.url, name: "\(r.workflowName ?? r.name) #\(r.number)")
        if let key = link?.key, data.agentIndex.agent(key)?.card != nil {
            row.stack.addArrangedSubview(orcaButton(key))
            row.hoverViews.append(orcaButton(key))
        }
        commands.attach(row) { RowMenu.run(repo: repo, run: r, linkedKey: link?.key, ignored: IGNORED.contains(r), caps: $0, stuck: stuck) }
        return row
    }

    /// The text of a row of the Stuck section.
    static func stuckLines(repo: String, _ s: StuckRun, now: Date) -> (title: String, subtitle: String, note: String?) {
        let r = s.run
        let title = "\(r.workflowName ?? r.name) #\(r.number)"
        let subtitle = [repo, r.headBranch, queuedText(now.timeIntervalSince(s.since))].filter { !$0.isEmpty }.joined(separator: " · ")
        var note: String?
        if s.reason == .superseded, let n = s.newer {
            let end = parseISO(n.updatedAt)
            let when = end.map { Calendar.current.isDate($0, inSameDayAs: now) ? clockFmt.string(from: $0) : timestampFmt.string(from: $0) }
            note = "A newer run, \(n.workflowName ?? n.name) #\(n.number), finished" + (when.map { " at \($0)" } ?? "") + ". This run did not start."
        }
        return (title, subtitle, note)
    }

    private func stuckRow(_ repo: String, _ s: StuckRun, now: Date) -> NSView {
        let r = s.run
        let lines = GlanceVC.stuckLines(repo: repo, s, now: now)
        let titleLine = NSStackView(h: [NSTextField.text(lines.title, size: 13, weight: .medium), Chiplet("Stuck", color: Palette.warn), Spacer()], spacing: 6)
        let col = NSStackView(v: [titleLine, NSTextField.text(lines.subtitle, size: 11.5, color: Palette.dim)], spacing: 2)
        col.alignment = .leading
        if let note = lines.note {
            let t = NSTextField.text(note, size: 11.5, color: Palette.dim, lines: 2)
            col.addArrangedSubview(t)
        }
        col.setContentHuggingPriority(.init(1), for: .horizontal)
        col.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let link = data.workstreams.link(runId: r.id)
        let row = Row([Glyph(Tone.stuck), col], height: lines.note == nil ? 48 : 64,
                      label: "Stuck: \(lines.title), \(lines.subtitle.replacingOccurrences(of: " · ", with: ", "))") { [weak self] in self?.open(.run(repo: repo, id: r.id)) }
        row.toolTip = repo
        row.runActions(url: r.url, name: lines.title)
        let args: [String: JSONValue] = ["repo": .string(repo), "runId": .string(r.id)]
        let cancel = ActionButton("Cancel run", action: "run.cancel", args)
        let ignore = ActionButton("Ignore", action: "run.ignore", args.merging(["on": .bool(true)]) { a, _ in a })
        [cancel, ignore].forEach { $0.controlSize = .small }
        row.hoverViews = [cancel] + row.hoverViews + [ignore]
        commands.attach(row) { RowMenu.run(repo: repo, run: r, linkedKey: link?.key, ignored: IGNORED.contains(r), caps: $0, stuck: true) }
        return row
    }

    private func agentRow(_ key: String, _ a: AgentSession) -> NSView {
        let title = data.workstreams.stream(key)?.item?.title ?? a.repo
        let msg = a.message?.replacingOccurrences(of: "\n", with: " ")
        let st = data.statusJob.item(key)
        let tone = a.phase == .limited ? Tone(SessionState.limited) : st?.tone ?? Tone(a.phase)
        let main = a.phase == .limited ? a.limitedCountdown(now: data.agentIndex.now()) : st?.label ?? a.label()
        let base = [key, main, a.phase == .waiting ? msg : nil].compactMap { $0 }
        let sub = (base + [Self.autoCounts(a.auto, short: true)].compactMap { $0 }).joined(separator: " · ")
        let longCounts = Self.autoCounts(a.auto)
        let row = Row([Glyph(tone), TwoLine(title, sub), Spacer()], height: 40,
                      label: "\(tone.word): \(title), \((base + [longCounts].compactMap { $0 }).joined(separator: " · "))") { [weak self] in self?.open(.item(key, .overview)) }
        let tips = [st?.tip, longCounts].compactMap { $0 }
        row.toolTip = tips.isEmpty ? nil : tips.joined(separator: "\n")
        if a.phase == .working || a.phase == .limited, let auto = a.auto, let id = a.paneKey, let machine = a.machine {
            row.stack.addArrangedSubview(keepGoingSwitch(auto, session: id, machine: machine, limited: a.phase == .limited))
        }
        if let url = data.projectStore.item(key: key)?.item.url { row.itemActions(url: url, key: key, tracker: data.projectStore.trackerName(of: key)) }
        if a.card != nil {
            row.stack.addArrangedSubview(orcaButton(key))
            row.hoverViews.append(orcaButton(key))
        }
        return row
    }

    /// "✓ 41 commands allowed by rule · 2 go on questions answered", or nil when both counts are 0.
    static func autoCounts(_ a: DaemonSession.Auto?, short: Bool = false) -> String? {
        let allowed = a?.allowed ?? 0, answered = a?.answered ?? 0
        if short {
            let parts = [allowed > 0 ? "\(allowed)" : nil, answered > 0 ? "\(answered) answered" : nil].compactMap { $0 }
            return parts.isEmpty ? nil : "✓ " + parts.joined(separator: " · ")
        }
        let parts = [allowed > 0 ? "\(allowed) command\(allowed == 1 ? "" : "s") allowed by rule" : nil,
                     answered > 0 ? "\(answered) go on question\(answered == 1 ? "" : "s") answered" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : "✓ " + parts.joined(separator: " · ")
    }

    /// The tooltip of the session switch.
    static func keepGoingHelp(on: Bool, afterSec: Int?, limited: Bool = false) -> String {
        if limited {
            return on ? "On: OverSire resumes this session after the limit." : "Off: OverSire does not resume this session after the limit"
        }
        guard on else { return "Off. Each request and each question waits for you." }
        let after = afterSec.map { $0 == 0 ? "at once" : "after \($0 / 60) min" } ?? "after the delay"
        return "Bash and edits by your rules, and go on questions \(after). Until the session ends."
    }

    private func keepGoingSwitch(_ auto: DaemonSession.Auto, session id: String, machine: String, limited: Bool = false) -> NSView {
        let label = "Keep going for this session"
        let after = APPROVALS.settings?.keepGoing.afterSec
        let sw = ClosureSwitch(on: auto.keepGoing, label: label) { [weak self] on in
            guard let rt = ENV.machines?.runtime(machine) else { return }
            Task {
                do { _ = try await rt.setKeepGoing(session: id, on: on) } catch {
                    let why = (error as? ProviderError)?.message ?? error.localizedDescription
                    await MainActor.run { AlertConfirm.tell("Keep going did not change", info: why, in: NSApp.keyWindow) }
                }
                await MainActor.run { self?.data.agentIndex.poll() }
            }
        }
        sw.toolTip = Self.keepGoingHelp(on: auto.keepGoing, afterSec: after, limited: limited)
        return sw
    }

    // The link buttons go before the action and Snooze of the row.
    private func needsRow(_ n: NeedsYou) -> NSView {
        var n = n
        if let p = n.keepGoing, p.state == .planned, p.answerAt != nil {
            let left = Int(max(0, p.answerAt!.timeIntervalSinceNow.rounded(.up)))
            n.reason = "Keep going in \(left / 60):\(String(format: "%02d", left % 60)) · " + n.reason
        }
        if n.kind == .runsStuck {
            let tone = n.tone
            return Row([Glyph(tone), TwoLine(n.reason, n.detail), Spacer(), Glyph("chevron.right", color: Palette.dim, size: 11)], height: 44,
                       label: "\(tone.word): \(n.reason), \(n.detail ?? "")") { [weak self] in self?.select(.runs) }
        }
        let row = NeedsYouRow(n, data: data, commands: commands) { [weak self] in self?.open($0) }
        let actions = row.hoverViews
        if case .run(let repo, let id) = n.route, let r = data.grouped.first(where: { $0.0 == repo })?.1.first(where: { $0.id == id }) {
            row.runActions(url: r.url, name: "\(r.workflowName ?? r.name) #\(r.number)")
        } else if let url = data.projectStore.item(key: n.key)?.item.url {
            row.itemActions(url: url, key: n.key, tracker: data.projectStore.trackerName(of: n.key))
        }
        if row.hoverViews != actions { row.hoverViews += actions }
        return row
    }

    private func orcaButton(_ key: String) -> NSView {
        ActionButton("", symbol: "terminal", action: "session.reveal", ["key": .string(key)]).labeled("Open \(key) in Orca")
    }

    private func section(_ title: String, count: Int?, _ rows: [NSView], more: (String, Route)? = nil, empty: String) {
        body.addFull(SectionTitle(title, count: count))
        let card = ListCard()
        rows.forEach(card.add)
        if card.isEmpty, !empty.isEmpty { card.add(EmptyNote(empty)) }
        if let (text, route) = more {
            card.add(Row([NSTextField.text(text, size: 12, color: Palette.acc)], height: 30) { [weak self] in self?.open(route) })
        }
        if !card.isEmpty { body.addFull(card) }
    }
}

private extension NSView {
    func labeled(_ s: String) -> Self { setAccessibilityLabel(s); toolTip = s; return self }
}
