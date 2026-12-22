import Cocoa
import OverSireCore

/// The page of one conductor run (OVERSIRE-1151, OVERSIRE-1161): the boards "Run page, pace holds" and
/// "Run page, workers parked". The run lives on the home daemon. The book reads it each 10 s while the page shows,
/// and at once on a run or pace event.
final class ConductRunPage: Page {
    private var id: ConductRunID { if case .conductRun(let id) = route { return ConductRunID(rawValue: id) }; return "" }
    private var run: ConductRun? { CONDUCT.run(id) }

    /// Asks before Stop run. A test replaces it: it keeps the spec, then says yes or no.
    lazy var ask: (AlertConfirm.Spec, @escaping () -> Void) -> Void = { [weak self] spec, yes in
        AlertConfirm.show(spec, in: self?.view.window) { if $0.button == 0 { yes() } }
    }

    override var watches: DataDomains { [.conduct, .limits] }

    /// The page of a run that the home does not have builds again when the run comes.
    override func fingerprint() -> Int? { PageRow.hash([run]) }

    override var titleBar: (title: String, subtitle: String)? { run.map { (ConductActions.name($0.scope), $0.scope.title) } }

    /// The book reads the run each 10 s while the page shows.
    override func viewDidAppear() {
        super.viewDidAppear()
        CONDUCT.watch(id)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        CONDUCT.unwatch(id)
    }

    /// A run that the home does not have.
    override func build(_ col: NSStackView) {
        col.addFull(PageHeader("Run"))
        col.addFull(EmptyNote("The home daemon has no run \(id.rawValue).", symbol: "exclamationmark.triangle"))
    }

    override func sections() -> [PageSection]? {
        guard let r = run, let v = model else { return nil }
        var rows: [PageRow] = []
        if let s = v.strip { rows.append(PageRow("strip", s) { [unowned self] in self.strip(s) }) }
        // The scope tree is the tall column on the left. The other cards flow on its right, and under it on a narrow page.
        rows.append(PageRow("body", PageRow.hash([v.tree, v.workers, v.slotRows, v.slotsLine, v.next, v.waitLine, v.reserveLine, v.tokensLine, v.gateLines, v.needs, v.log])) {
            [unowned self] in
            Pair(self.scopeCard(v), Self.column([self.workersCard(v), self.nextCard(v), self.tokensCard(v), self.gatesCard(v), self.needsCard(v), self.logCard(v)]), leadWidth: 290)
        })
        return [PageSection("top", pinned: true, rows: [head(r, v)]), PageSection("run", rows: rows)]
    }

    // MARK: Head

    /// The title opens the epic or the parent of the run. Pause run is one button: it runs `conduct.pause` at once.
    private func head(_ r: ConductRun, _ v: ConductRunView) -> PageRow {
        let name = ConductActions.name(r.scope), scope = r.scope
        return PageRow("head", v.head, v.canPause, v.canResume, v.canStop) { [unowned self] in
            let title = ActionButton(name, style: .link) { [weak self] in
                guard let self else { return }
                if scope.kind == .epic, let e = scope.epic { self.go(.epic(scope.project, e, .overview)) } else { self.go(.item(scope.key ?? scope.item, .overview)) }
            }
            title.attributedTitle = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: Palette.acc])
            title.contentTintColor = Palette.acc
            title.toolTip = "Open \(name)"
            let text = NSStackView(v: [title, NSTextField.text(v.head, size: 12, color: Palette.dim, lines: 2)], spacing: 3)
            text.setContentHuggingPriority(.init(1), for: .horizontal)
            var actions: [NSView] = [ActionButton("Open conductor") { [weak self] in self?.act("conduct.openConductor") }]
            if v.canResume { actions.append(ActionButton("Resume run") { [weak self] in self?.act("conduct.resume") }) }
            else if v.canPause { actions.append(ActionButton("Pause run") { [weak self] in self?.act("conduct.pause") }) }
            if v.canStop { actions.append(ActionButton("Stop run", style: .danger) { [weak self] in self?.stop() }) }
            return NSStackView(h: [text, Spacer()] + actions, spacing: 8)
        }
    }

    /// A `conduct.*` action of this run, from a click. A failure shows its reason.
    private func act(_ action: String) {
        data.actions.click(action, ["run": .string(id.rawValue)], in: view.window, asked: true)
    }

    private func stop() {
        let spec = Self.stopConfirm(id)
        ask(spec) { [weak self] in self?.act("conduct.stop") }
    }

    static func stopConfirm(_ id: ConductRunID) -> AlertConfirm.Spec {
        .init(title: "Stop run \(id.rawValue)?", info: "Workers stop at their next safe point. The run branch and the groups stay.",
              buttons: ["Stop run", "Cancel"], destructive: true)
    }

    // MARK: Model

    /// The pace states that hold the starts of runs. Pacing off, or off for runs, holds nothing.
    private var pace: [PaceState] { LIMITS.pace.map { $0.settings.on && $0.settings.applies.runs ? $0.accounts : [] } ?? [] }

    private var project: String { run?.scope.project ?? "" }

    private var model: ConductRunView? {
        run.map { r in ConductRunView(run: r, pace: pace, now: Date()) { [data] in data.projectStore.item(key: $0)?.item.title } }
    }

    // MARK: Cards

    /// The pace or pause strip: the mark and the title in its tone, what it holds, and when it ends.
    private func strip(_ s: ConductRunView.Strip) -> NSView {
        let tone = Self.tint(s.mark)
        let box = Box(fill: tone.withAlphaComponent(0.1), border: tone.withAlphaComponent(0.5), radius: 10)
        let text = NSStackView(v: [NSStackView(h: [Self.mark(s.mark), NSTextField.text(s.title, size: 13, weight: .semibold, color: tone)], spacing: 8),
                                   NSTextField.text(s.body, size: 12, color: Palette.mut, lines: 3)], spacing: 3)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        text.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let next = NSTextField.text(s.next, size: 12, color: Palette.dim, lines: 2)
        next.setContentCompressionResistancePriority(.required, for: .horizontal)
        next.setContentHuggingPriority(.required, for: .horizontal)
        next.alignment = .right
        let row = NSStackView(h: [text, next], spacing: 16)
        next.isHidden = s.next.isEmpty
        box.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
        ])
        box.setAccessibilityElement(true)
        box.setAccessibilityRole(.group)
        box.setAccessibilityLabel([s.title, s.body, s.next].filter { !$0.isEmpty }.joined(separator: ". "))
        return box
    }

    /// The scope tree: the parents with their merged count, the tickets under them with their state in words.
    private func scopeCard(_ v: ConductRunView) -> NSView {
        let c = Card(title: nil, padding: 0, spacing: 0)
        c.add(Padded(SectionTitle("Scope", action: NSTextField.text(v.scopeLine, size: 11.5, color: Palette.mut)), vertical: 10, side: 14))
        let tree = NSStackView(v: [], spacing: 0)
        tree.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        for r in v.tree { tree.addFull(treeRow(r)) }
        c.add(tree)
        return c
    }

    private func treeRow(_ r: ConductRunView.TreeRow) -> NSView {
        let lead = r.depth == 0
        let number = ConductRunView.short(r.key, project: project)
        let key = NSTextField.text(number, size: 12, weight: lead ? .semibold : .regular, color: lead ? Palette.fg : Palette.mut, mono: true)
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        let tail = NSTextField.text(r.tail, size: 11.5, color: r.mark == "○" ? Palette.dim : Palette.mut)
        tail.setContentCompressionResistancePriority(.required, for: .horizontal)
        // A parent row keeps its count at the right. A ticket row shows its state after its title.
        var views: [NSView] = [Self.mark(r.mark), key, Self.growing(r.title, color: lead ? Palette.fg : Palette.mut)]
        if lead { views.append(Spacer()) }
        let row = Row(views + [tail], height: lead ? 30 : 25,
                      inset: 14 + CGFloat(r.depth) * 18, label: ([number, r.title].filter { !$0.isEmpty }.joined(separator: " ")) + ", " + Self.words(r.tail)) {
            [weak self] in self?.go(.item(r.key, .overview))
        }
        row.stack.spacing = 6
        return row
    }

    /// The tickets that hold a slot, then one line for each free slot. The columns are shares of the width (`ColumnTable`), so
    /// the table fits beside the scope tree, and under it on a narrow page.
    private func workersCard(_ v: ConductRunView) -> NSView {
        let c = Card(title: nil, padding: 0, spacing: 0)
        let kind = run?.workers == .session ? "session workers" : "subagents of the conductor"
        c.add(Padded(SectionTitle("Workers · \(kind)", count: v.workers.count, action: NSTextField.text(v.slotsLine, size: 11.5, color: Palette.mut)),
                     vertical: 10, side: 14))
        if !v.workers.isEmpty {
            let table = ColumnTable(shares: [0.29, 0.19, 0.14, 0.11, 0.09, 0.18])
            table.head(["Ticket", "Step", "Account", "Tokens", "Time", "State"])
            for w in v.workers {
                let number = ConductRunView.short(w.ticket, project: project), title = ticketTitle(of: w.ticket, in: v)
                let key = NSTextField.text(number, size: 12, weight: .semibold, mono: true)
                key.setContentCompressionResistancePriority(.required, for: .horizontal)
                let word = NSTextField.text(w.step, size: 11.5, color: Palette.dim)
                word.setContentHuggingPriority(.init(1), for: .horizontal)
                let step = NSStackView(h: [StepBar(w.step), word], spacing: 6)
                let cells: [NSView] = [NSStackView(h: [Self.mark(w.mark), key, Self.growing(title)], spacing: 6), step,
                                       Self.growing(w.account, color: Palette.mut), NSTextField.text(w.tokens, size: 12, mono: true),
                                       NSTextField.text(w.time, size: 12, color: Palette.dim, mono: true),
                                       NSTextField.text("\(w.mark) \(w.state)", size: 12, weight: .semibold, color: Self.tint(w.mark))]
                let row = Row(cells, height: 30, inset: ColumnTable.inset,
                              label: "\(number) \(title), \(w.step), \(w.account), \(w.tokens) tokens, \(w.time), \(w.state)") {
                    [weak self] in self?.go(.item(w.ticket, .overview))
                }
                table.add(row, cells: row.stack.arrangedSubviews)
            }
            c.add(table)
        }
        for s in v.slotRows { c.add(slotRow(s)) }
        c.add(Self.pad(8))
        return c
    }

    /// The title of a ticket of the run. A worker row has the key only.
    private func ticketTitle(of key: String, in v: ConductRunView) -> String { v.tree.first { $0.key == key }?.title ?? key }

    private func slotRow(_ s: String) -> NSView {
        let held = s.contains("held by the pace")
        let row = NSStackView(h: [Self.mark(held ? "▲" : "○"), NSTextField.text(s, size: 12, color: Palette.mut, lines: 2)], spacing: 6)
        row.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.staticText)
        row.setAccessibilityLabel(s)
        return row
    }

    /// The ready tickets in plan order, with the repos of each and why it does not start.
    private func nextCard(_ v: ConductRunView) -> NSView {
        let c = Card(title: nil, padding: 0, spacing: 0)
        c.add(Padded(SectionTitle("Up next · when a slot and the pace allow", count: v.next.count), vertical: 10, side: 14))
        for n in v.next { c.add(Self.line()); c.add(nextRow(n, v)) }
        if v.next.isEmpty { c.add(Self.note("Nothing is ready. A ticket that waits on a blocker joins when the blocker merges.")) }
        else { c.add(Self.note(v.waitLine)) }
        if let r = v.reserveLine { c.add(Self.note(r)) }
        c.add(Self.pad(4))
        return c
    }

    private func nextRow(_ n: ConductRunView.NextRow, _ v: ConductRunView) -> NSView {
        let rank = NSTextField.text("\(n.rank)", size: 12, weight: .semibold, color: Palette.dim, mono: true)
        rank.alignment = .right
        rank.widthAnchor.constraint(equalToConstant: 20).isActive = true
        let number = ConductRunView.short(n.key, project: project)
        let key = NSTextField.text(number, size: 12, color: Palette.dim, mono: true)
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        var views: [NSView] = [rank, key, Self.growing(n.title)]
        if !n.repos.isEmpty { views.append(Chiplet(n.repos.joined(separator: " · "), color: Palette.mut)) }
        views += [Self.heldTag(n, v)].compactMap { $0 }
        let label = "Number \(n.rank): \(number) \(n.title), " + n.repos.joined(separator: ", ") + (n.held.map { ", held by \($0)" } ?? ", can start")
        let row = Row(views, height: 34, inset: 14, label: label) { [weak self] in self?.go(.item(n.key, .overview)) }
        row.stack.spacing = 8
        return row
    }

    /// Why a ready ticket does not start: a shape and words, so the color is not the only signal.
    private static func heldTag(_ n: ConductRunView.NextRow, _ v: ConductRunView) -> NSView? {
        switch n.held {
        case "pace"?: return v.reserveLine == nil ? Chiplet("held by the pace", symbol: "exclamationmark.triangle", color: Palette.warn) : Chiplet("after the reset", symbol: "pause.circle", color: Palette.bad)
        case "slots"?: return Chiplet("waits for a slot", symbol: "clock", color: Palette.mut)
        case nil: return n.rank == 1 ? Chiplet("starts next", symbol: "arrow.right", color: Palette.ok) : nil
        case let why?: return Chiplet("waits while the run is \(why)", symbol: "pause.circle", color: Palette.mut)
        }
    }

    private func tokensCard(_ v: ConductRunView) -> NSView {
        let c = Card(title: nil, padding: 0, spacing: 0)
        c.add(Padded(SectionTitle("Tokens of this run"), vertical: 10, side: 14))
        c.add(Self.note(v.tokensLine))
        c.add(Self.pad(4))
        return c
    }

    /// Gates 1, 2 and 3: the number, the name, and what the gate does or did.
    private func gatesCard(_ v: ConductRunView) -> NSView {
        let c = Card(title: nil, padding: 0, spacing: 0)
        c.add(Padded(SectionTitle("Gates"), vertical: 10, side: 14))
        let inks = [Palette.ok, Palette.acc, PlanColor.critical]
        for (i, line) in v.gateLines.enumerated() {
            let parts = line.components(separatedBy: " · ")
            let n = NSTextField.text("\(i + 1)", size: 11, weight: .semibold, color: inks[i % inks.count])
            n.alignment = .center
            n.widthAnchor.constraint(equalToConstant: 14).isActive = true
            n.setContentHuggingPriority(.required, for: .horizontal)
            n.setContentCompressionResistancePriority(.required, for: .horizontal)
            let name = NSTextField.text(parts[0], size: 12.5, weight: .semibold)
            name.setContentCompressionResistancePriority(.required, for: .horizontal)
            let detail = NSTextField.text(parts.dropFirst().joined(separator: " · "), size: 12, color: Palette.mut, lines: 3)
            detail.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            detail.setContentHuggingPriority(.init(1), for: .horizontal)
            let row = NSStackView(h: [n, name, detail], spacing: 8)
            row.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.staticText)
            row.setAccessibilityLabel("Gate \(i + 1), \(line)")
            c.add(row)
        }
        c.add(Self.pad(8))
        return c
    }

    /// What needs the user. Empty: nothing now.
    private func needsCard(_ v: ConductRunView) -> NSView {
        let c = Card(title: nil, padding: 0, spacing: 0)
        c.add(Padded(SectionTitle("Needs you", count: v.needs.count), vertical: 10, side: 14))
        if v.needs.isEmpty { c.add(Self.note("Nothing now.")) }
        for need in v.needs {
            let row = NSStackView(h: [Self.mark("▲"), NSTextField.text(need, size: 12, color: Palette.mut, lines: 4)], spacing: 8)
            row.edgeInsets = NSEdgeInsets(top: 2, left: 14, bottom: 6, right: 14)
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.staticText)
            row.setAccessibilityLabel(need)
            c.add(row)
        }
        c.add(Self.pad(6))
        return c
    }

    /// The newest lines of the log, the newest first.
    private func logCard(_ v: ConductRunView) -> NSView {
        let c = Card(title: nil, padding: 0, spacing: 0)
        c.add(Padded(SectionTitle("Log", count: v.log.count), vertical: 10, side: 14))
        if v.log.isEmpty { c.add(Self.note("No line yet.")) }
        for line in v.log {
            let space = line.firstIndex(of: " ") ?? line.endIndex
            let clock = NSTextField.text(String(line[..<space]), size: 11.5, color: Palette.dim, mono: true)
            clock.setContentCompressionResistancePriority(.required, for: .horizontal)
            clock.setContentHuggingPriority(.required, for: .horizontal)
            let text = NSTextField.text(space < line.endIndex ? String(line[line.index(after: space)...]) : "", size: 12, color: Palette.mut, lines: 3)
            text.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            text.setContentHuggingPriority(.init(1), for: .horizontal)
            let row = NSStackView(h: [clock, text], spacing: 8, align: .firstBaseline)
            row.edgeInsets = NSEdgeInsets(top: 3, left: 14, bottom: 3, right: 14)
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.staticText)
            row.setAccessibilityLabel(line)
            c.add(row)
        }
        c.add(Self.pad(8))
        return c
    }

    // MARK: Kit

    /// The three steps of a worker: implement, tests, shots. A filled square is done, a ring is the step now.
    private final class StepBar: NSStackView {
        init(_ step: String) {
            super.init(frame: .zero)
            orientation = .horizontal
            spacing = 3
            translatesAutoresizingMaskIntoConstraints = false
            // The bar keeps the width of its three steps. The label of the step takes the rest of the cell.
            setContentHuggingPriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .horizontal)
            let at = ["implement", "start"].contains(step) ? 0 : step == "tests" ? 1 : step == "shots" ? 2 : 3
            for i in 0..<3 {
                let b = Box(fill: i < at ? Palette.ok : .clear, border: i < at ? Palette.ok : i == at ? Palette.acc : Palette.dim, radius: i == at ? 4 : 2)
                b.borderWidth = 1.5
                NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 8), b.heightAnchor.constraint(equalToConstant: 8)])
                addArrangedSubview(b)
            }
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    /// Two views side by side: the first keeps its width and the second takes the rest. Below 890 pt (the scope tree, the gap,
    /// and a readable workers table), the second goes under the first. The page always sets the width of the pair: the fixed
    /// width is below required, so `setFrameSize` reads the width of the page and stacks the two views.
    private final class Pair: NSView {
        private let stackBelow: CGFloat = 890
        private var wide = true
        private var side: [NSLayoutConstraint] = []
        private var stacked: [NSLayoutConstraint] = []

        init(_ lead: NSView, _ trail: NSView, leadWidth: CGFloat) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            for v in [lead, trail] {
                v.translatesAutoresizingMaskIntoConstraints = false
                addSubview(v)
            }
            let width = lead.widthAnchor.constraint(equalToConstant: leadWidth)
            width.priority = .init(999)
            side = [width,
                    lead.leadingAnchor.constraint(equalTo: leadingAnchor),
                    trail.leadingAnchor.constraint(equalTo: lead.trailingAnchor, constant: 14),
                    trail.trailingAnchor.constraint(equalTo: trailingAnchor),
                    trail.topAnchor.constraint(equalTo: topAnchor)]
            stacked = [lead.leadingAnchor.constraint(equalTo: leadingAnchor), lead.trailingAnchor.constraint(equalTo: trailingAnchor),
                       trail.leadingAnchor.constraint(equalTo: leadingAnchor), trail.trailingAnchor.constraint(equalTo: trailingAnchor),
                       trail.topAnchor.constraint(equalTo: lead.bottomAnchor, constant: 14)]
            // The pair is as short as its views let it: the taller view sets the height, and neither view grows.
            let short = heightAnchor.constraint(equalToConstant: 0)
            short.priority = .init(250)
            NSLayoutConstraint.activate([lead.topAnchor.constraint(equalTo: topAnchor), lead.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
                                         trail.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor), short] + side)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            guard (size.width >= stackBelow) != wide else { return }
            wide.toggle()
            NSLayoutConstraint.deactivate(wide ? stacked : side)
            NSLayoutConstraint.activate(wide ? side : stacked)
            needsLayout = true
            superview?.needsLayout = true
        }
    }

    /// A shape mark in its tone. The words next to it say the state.
    private static func mark(_ m: String) -> NSView {
        let t = NSTextField.text(m, size: 12, weight: .semibold, color: tint(m))
        t.alignment = .center
        t.widthAnchor.constraint(equalToConstant: 14).isActive = true
        t.setContentHuggingPriority(.required, for: .horizontal)
        t.setContentCompressionResistancePriority(.required, for: .horizontal)
        t.setAccessibilityElement(false)
        return t
    }

    /// The tail of a tree row without its separator, for the label of the row.
    private static func words(_ tail: String) -> String { tail.hasPrefix("· ") ? String(tail.dropFirst(2)) : tail }

    /// The tone of a mark: the shape carries the state, the color helps.
    private static func tint(_ mark: String) -> NSColor {
        switch mark {
        case "✓": return Palette.ok
        case "●": return Palette.run
        case "‖", "■": return Palette.bad
        case "▲", "?", "◐": return Palette.warn
        default: return Palette.mut
        }
    }

    /// A title that gives way to the tags and cuts with an ellipsis.
    private static func growing(_ title: String, color: NSColor = Palette.fg) -> NSTextField {
        let t = NSTextField.text(title, size: 12.5, color: color)
        t.lineBreakMode = .byTruncatingTail
        t.toolTip = title
        t.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        t.setContentHuggingPriority(.init(1), for: .horizontal)
        return t
    }

    private static func note(_ text: String) -> NSView {
        let row = NSStackView(v: [], spacing: 0)
        row.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        row.addFull(NSTextField.text(text, size: 12, color: Palette.dim, lines: 3))
        return row
    }

    private static func line() -> NSView {
        let l = Box(fill: Palette.line, border: nil, radius: 0)
        l.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return l
    }

    private static func pad(_ h: CGFloat) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: h).isActive = true
        return v
    }

    /// Cards one under the other. Each fills the width of the column.
    private static func column(_ cards: [NSView]) -> NSStackView {
        let s = NSStackView(v: [], spacing: 14)
        cards.forEach(s.addFull)
        return s
    }
}
