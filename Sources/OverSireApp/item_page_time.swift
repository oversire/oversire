import Cocoa
import OverSireCore

// ─── Item › Time ─────────────────────────────────────────────────────────────
// Where the agent time of an item went (OVERSIRE-920): the five kinds, the lanes of the agents with their spans, the longest spans,
// the phases and the subs. A click on a turn opens the turn detail with each span in ms. The data comes from TIME.

extension ItemPage {
    func timeQuery(item: Item) -> AgentTimeQuery { AgentTimeQuery(key: item.key, tree: timeTree, agent: timeAgent) }

    func spanQuery(item: Item) -> AgentSpanQuery { AgentSpanQuery(key: item.key, tree: timeTree, agent: timeAgent) }

    /// The query of all agents: its page names the agents of the picker.
    func timeAllQuery(item: Item) -> AgentTimeQuery { AgentTimeQuery(key: item.key, tree: timeTree) }

    func timeRows(snap: ProjectSnapshot, item: Item) -> [PageRow] {
        let q = timeQuery(item: item), sq = spanQuery(item: item)
        let go: (Route) -> Void = { [weak self] in self?.go($0) }
        guard let page = TIME.page(q) else { return [Self.timeNote(TIME.status(q), go: go)] }
        let spans = TIME.spans(sq)
        let lanes = TimeFigures.lanes(page, spans: spans ?? [])
        let turns = TimeFigures.turns(lanes)
        if let want = timeWantedTurn, spans != nil {
            timeWantedTurn = nil
            timeTurn = TimeFigures.turn(for: want, in: turns)?.id
        }
        if let id = timeTurn, let t = turns.first(where: { $0.id == id }) {
            return turnDetailRows(t, lanes: lanes)
        }
        let all = TIME.page(timeAllQuery(item: item)) ?? page
        let names = TimeFigures.titles(all)
        let agents = all.agents.filter { $0.subagent != nil }.map { (id: $0.subagent!, title: names[TimeFigures.laneID($0.session, $0.subagent)] ?? "Subagent") }
        let range = Self.timeRange(page)
        var rows = [PageRow("time-controls", agents.map(\.id), agents.map(\.title), all.agents.count, timeAgent, timeTree, range) { [unowned self] in
            self.timeControls(agents: agents, count: all.agents.count, range: range)
        }]
        if page.activeMs == 0, page.agents.isEmpty {
            let text = "No agent time yet. Agent time shows here when an agent works on \(item.key)." + (TIME.spanStatus(sq).text.map { " " + $0 } ?? "")
            return rows + [PageRow("time-empty", text) { EmptyNote(text, symbol: "clock") }]
        }
        let tiles = TimeFigures.tiles(page, spans: spans)
        rows.append(PageRow("time-tiles", tiles) { InsightTile.line(Self.timeTiles(tiles)) })
        rows.append(PageRow("time-bar", page.total) {
            let c = Card(title: "Where the agent time went", trailing: [TimeLegend()], spacing: 8)
            c.add(TimeBar(page.total))
            return c
        })
        if let row = timeTieRow(snap: snap, item: item, page: page) { rows.append(row) }
        if let spans, !lanes.isEmpty {
            rows.append(PageRow("time-lanes", lanes) { [weak self] in
                let view = TimeLanesView(lanes, zone: .current) { t in self?.openTurn(t.id) }
                let note = NSTextField.text("each mark is one span with a start and an end · a gap is idle · a dashed box is a wait on a subagent"
                                            + (view.cut.isCut ? " · idle days cut" : ""), size: 11.5, color: Palette.dim)
                let c = Card(title: "Spans by agent", trailing: [note], spacing: 8)
                c.add(view)
                CutNote(view.cut).map(c.add)
                if spans.isEmpty { c.add(NSTextField.text("No spans in this range.", size: 12.5, color: Palette.dim)) }
                return c
            })
        } else if spans == nil {
            let st = TIME.spanStatus(sq)
            rows.append(PageRow("time-lanes", st.text ?? "loading") { Card(title: "Spans by agent").with(st.text.map { NSTextField.text($0, size: 12.5, color: Palette.mut, lines: 2) } ?? LoadingNote("Loading spans")) })
        }
        if !page.longest.isEmpty {
            rows.append(PageRow("time-longest", page.longest, names) { StatTable.timeLongest(page.longest, agents: names, zone: .current) })
        }
        let phases = TimeFigures.phases(page)
        if !phases.isEmpty { rows.append(PageRow("time-phases", phases) { StatTable.timePhases(phases) }) }
        if !page.machine.isEmpty || !page.remote.isEmpty {
            rows.append(PageRow("time-subs", page.machine, page.remote) {
                let m = Card(title: "Machine by command", spacing: 6), r = Card(title: "Remote by source", spacing: 6)
                m.add(SubBars(page.machine, kind: .machine))
                r.add(SubBars(page.remote, kind: .remote))
                return Grid([m, r], columns: 2)
            })
        }
        rows.append(PageRow("time-foot") {
            NSTextField.text("Letters and patterns mark each kind: M model, P machine (slanted stripes), R remote (flat lines), Y you (dots), T tools. "
                             + "Remote is a wait on another host: CI, git push, gh, web tools, Verify on another Mac. A time with ≈ includes the run of the tool "
                             + "after an approval. Agent time adds the time of each agent, so it can be more than the open time.",
                             size: 11.5, color: Palette.dim, lines: 4)
        })
        return rows
    }

    /// With sub-items: the time with no item, and "Tie to item…" when home ties. The choices are the item and its sub-items.
    private func timeTieRow(snap: ProjectSnapshot, item: Item, page: AgentTimePage) -> PageRow? {
        guard timeTree, TIME.canTie, let loose = page.items.first(where: { $0.item.isEmpty }), loose.activeMs > 0 else { return nil }
        let agents = TimeTie.agents(page)
        guard !agents.isEmpty else { return nil }
        let members = [(key: item.key, title: item.title)] + snap.subItemsByKey(of: item.id).map { (key: $0.key, title: $0.title) }
        let text = "\(TimeFigures.duration(loose.activeMs)) of agent time in these sessions has no item. "
            + "\(agents.count) agent\(agents.count == 1 ? "" : "s") worked mostly with no item."
        return PageRow("time-tie", loose, agents) { [weak self] in
            let c = Card(padding: 12, spacing: 8)
            let tie = ActionButton(StatTable.tieTitle, symbol: "link") {
                guard let self else { return }
                presentTimeTie(from: self, page: page, epicKey: nil, members: members) { [weak self] in self?.reload() }
            }
            tie.setAccessibilityLabel("Tie the agent time with no item to an item")
            let note = NSTextField.text(text, size: 12.5, color: Palette.mut, lines: 2)
            note.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            let head = NSTextField.text(EpicTime.notTiedTitle, size: 12.5, weight: .semibold)
            c.add(NSStackView(h: [Glyph("link.badge.plus", color: Palette.dim, size: 13), head, note, Spacer(), tie], spacing: 8))
            return c
        }
    }

    /// "Dec 13 19:31 → Dec 14 00:45 · open 5h 14m", or nil with no time.
    static func timeRange(_ p: AgentTimePage) -> String? {
        guard let a = p.first, let b = p.last else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d HH:mm"
        return "\(f.string(from: a)) → \(f.string(from: b)) · open \(TimeFigures.duration(p.openMs))"
    }

    // MARK: Controls

    private func timeControls(agents: [(id: String, title: String)], count: Int, range: String?) -> NSView {
        let labels = ["All \(count)", "Main"] + agents.map(\.title)
        let values = ["", AgentTimeQuery.main] + agents.map(\.id)
        let picker = Segmented(labels, selected: values.firstIndex(of: timeAgent) ?? 0, label: "Agent", saves: false) { [weak self] i in
            self?.pickTimeAgent(values[i])
        }
        let tree = Segmented(["Include", "This item only"], selected: timeTree ? 0 : 1, label: "Sub-items", saves: false) { [weak self] i in
            self?.setTimeTree(i == 0)
        }
        var views: [NSView] = [NSTextField.text("Agent", size: 12, color: Palette.mut), picker, Spacer(8),
                               NSTextField.text("Sub-items", size: 12, color: Palette.mut), tree, Spacer()]
        if let range { views.append(NSTextField.text(range, size: 12, color: Palette.mut)) }
        return NSStackView(h: views, spacing: 8)
    }

    func pickTimeAgent(_ agent: String) {
        timeAgent = agent
        timeTurn = nil
        reload()
    }

    func setTimeTree(_ on: Bool) {
        timeTree = on
        timeTurn = nil
        reload()
    }

    func openTurn(_ id: String?) {
        timeTurn = id
        reload()
    }

    // MARK: Notes and tiles

    /// A state with no page: loading, no daemon, an old daemon or a failed read.
    static func timeNote(_ s: TimeStatus, go: @escaping (Route) -> Void) -> PageRow {
        let text = s.text
        return PageRow("time-note", text ?? "loading") {
            guard let text else { return LoadingNote("Loading agent time") }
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

    static func timeTiles(_ t: TimeFigures.Tiles, active: String = "active agent time") -> [InsightTile] {
        var out = [InsightTile(TimeFigures.duration(t.active), active, captionLines: 3)]
        for k in TimeKind.allCases {
            var value = TimeFigures.duration(k.ms(t.split))
            if k == .you, t.youApprox { value = TimeFigures.approx(value) }
            let caption = ["\(k.title) · \(t.share(k))%", k.ms(t.split) > 0 ? t.notes[k] : nil].compactMap { $0 }.joined(separator: " · ")
            out.append(InsightTile(value, caption, captionLines: 3))
        }
        out.append(InsightTile(TimeFigures.duration(t.idle), "idle · not counted"))
        for tile in out { tile.stack.alignment = .top }
        return out
    }

    // MARK: Turn detail

    func turnDetailRows(_ t: TimeFigures.TurnSlice, lanes: [TimeFigures.TimeLane]) -> [PageRow] {
        let zone = TimeZone.current
        let pieces = TimeFigures.flatten(t.spans)
        let split = TimeFigures.split(pieces)
        let waits = lanes.first { $0.id == t.lane }?.waits.filter { $0.end > t.window.start && $0.start < t.window.end } ?? []
        let head = "\(StatTable.clockMs(t.window.start, zone: zone)) → \(StatTable.clockMs(t.window.end, zone: zone)) · "
            + TimeFigures.precise(Int((t.window.duration * 1000).rounded())) + " · \(t.spans.count) span\(t.spans.count == 1 ? "" : "s")"
        let detail = (lanes.first { $0.id == t.lane }?.detail).map { $0.isEmpty ? head : $0 + " · " + head } ?? head
        var rows = [PageRow("time-turn-head", t.id, detail) { [weak self] in
            let back = ActionButton("‹ Time", style: .link) { self?.openTurn(nil) }
            back.setAccessibilityLabel("Back to Time")
            return NSStackView(h: [back, NSTextField.text(t.title, size: 17, weight: .semibold), NSTextField.text(detail, size: 12, color: Palette.mut), Spacer()],
                               spacing: 10)
        }]
        rows.append(PageRow("time-turn-tiles", split) {
            let total = max(1, split.active)
            return InsightTile.line(TimeKind.allCases.map { k in
                let ms = k.ms(split)
                return InsightTile(TimeFigures.precise(ms), String(format: "%@ · %.1f%%", k.title, Double(ms) * 100 / Double(total)))
            })
        })
        rows.append(PageRow("time-turn-scale", t.id, t.spans, waits) {
            let c = Card(title: "The turn, to scale", trailing: [TimeLegend()], spacing: 8)
            c.add(TurnScaleView(t, waits: waits))
            return c
        })
        rows.append(PageRow("time-turn-spans", t.id, t.spans) { Self.turnSpans(t.spans, zone: zone) })
        rows.append(PageRow("time-turn-foot") {
            NSTextField.text("The times come to the millisecond from the transcript of the harness. The hooks add the waits on you. "
                             + "The oversire commands add their own remote waits. A time with ≈ includes the run of the tool after the approval.",
                             size: 11.5, color: Palette.dim, lines: 3)
        })
        return rows
    }

    /// The span table of a turn: #, start, end, time, kind · sub-kind, what and source.
    static func turnSpans(_ spans: [AgentSpan], zone: TimeZone) -> StatTable {
        let columns: [StatTable.Column] = [.init(title: "#", right: false), .init(title: "Start", width: 96, right: false), .init(title: "End", width: 96, right: false),
                                           .init(title: "Time", width: 84), .init(title: "Kind", width: 160, right: false),
                                           .init(title: "What", width: 300, right: false), .init(title: "Source", width: 90, right: false)]
        let lines = spans.enumerated().map { i, s -> StatTable.Line in
            let time = StatTable.spanTime(s, precise: true)
            var whatViews: [NSView] = [NSTextField.text(StatTable.spanWhat(s), size: 12, mono: s.name != nil)]
            if s.approx == true { whatViews.append(NSTextField.text("includes the run of the tool", size: 11, color: Palette.dim)) }
            let what = NSStackView(v: whatViews, spacing: 0)
            let counted = TimeKind(s.kind) != nil
            let label = "\(i + 1), \(StatTable.clockMs(s.start, zone: zone)) to \(StatTable.clockMs(s.end, zone: zone)), \(time), "
                + "\(TimeKind(s.kind)?.title ?? "subagent wait, not counted") \(counted ? TimeFigures.subLabel(s.sub) : ""), \(StatTable.spanWhat(s)), \(s.source)"
                + (s.approx == true ? ", includes the run of the tool" : "")
            return StatTable.Line(cells: [StatTable.num("\(i + 1)", color: Palette.dim), StatTable.num(StatTable.clockMs(s.start, zone: zone), color: Palette.mut),
                                          StatTable.num(StatTable.clockMs(s.end, zone: zone), color: Palette.mut),
                                          StatTable.num(time, color: counted ? Palette.fg : Palette.dim, weight: .semibold), StatTable.kindCell(s), what,
                                          NSTextField.text(s.source, size: 11.5, color: Palette.dim)],
                                  label: label, height: s.approx == true ? 42 : nil)
        }
        return StatTable(title: "Spans", columns: columns, lines: lines, empty: "No spans in this turn.")
    }

    // MARK: Focus

    /// Opens the turn of a Timeline row: "time-turn:<startMs>-<endMs>". The detail opens when the spans are there.
    func revealTurn(_ id: String) -> Bool {
        guard let w = TimeFigures.window(id) else { return false }
        timeWantedTurn = w
        timeTurn = nil
        reload()
        return true
    }
}

private extension Card {
    func with(_ v: NSView) -> Card {
        add(v)
        return self
    }
}
