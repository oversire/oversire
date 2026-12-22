import Cocoa
import OverSireCore

// ─── Run start dialog (OVERSIRE-1160) ───────────────────────────────────────
// The start of a conductor run of an epic or of a parent ticket: a sheet over the epic page or the item page, as the board
// "Start a run" of the canvas. Dry run asks home for the plan (conduct.preview). Start run launches the conductor
// (conduct.start). The run page opens when the run starts.

/// What the start dialog shows and sends. No AppKit, so the tests read it with no view.
struct RunStartModel: Equatable {
    enum Scope: Equatable {
        case epic(project: String, id: EpicID, short: String, title: String)
        case parent(key: String, title: String)

        var title: String {
            switch self {
            case .epic(_, _, _, let t), .parent(_, let t): return t
            }
        }

        /// The short id of the epic, or the key of the parent: what the run book and the scope read look up.
        var key: String {
            switch self {
            case .epic(_, let id, let short, _): return short.isEmpty ? id.rawValue : short
            case .parent(let k, _): return k
            }
        }

        /// "Epic 4a44bd", or "OVERSIRE-1097".
        var name: String {
            if case .parent = self { return key }
            return "Epic \(key)"
        }
    }

    static let slotChoices = [1, 2, 3, 4, 6]

    let scope: Scope
    let project: String
    /// The item of the event rows of the scope: the event key of the epic, or the key of the parent.
    let item: String
    let leaves: Int
    let parents: Int
    let repos: [String]
    let merged: Int
    /// The agent of the conductor, as the agent menu names it. Its profile gives the harness and the model.
    var agent: String
    var machine: String
    var kind: ConductWorkerKind = .subagent
    /// Nil: the default subagent of the harness of the conductor.
    var workerAgent: String?
    var slots = 4
    var gates = ConductGates(merge: .touched, finish: .merge)
    var preview: ConductPreview?
    var pace: PacePage?
    let open: ConductRun?

    private let runtime: RuntimeConfig

    /// Counts the leaves and the parents under the scope: an item with no child is a leaf ticket. The repos come from the
    /// links of the project.
    init(scope: Scope, snap: ProjectSnapshot, cfg: ProjectsConfig, open: ConductRun?) {
        self.scope = scope
        project = snap.summary.identifier
        self.open = open
        runtime = cfg.runtime
        machine = MACHINES.sessions ?? ""
        agent = cfg.defaultAgent(project)
        repos = cfg.local(project).github.compactMap { $0.split(separator: "/", maxSplits: 1).dropFirst().first.map(String.init) }
        let parent = snap.items.first { $0.key.caseInsensitiveCompare(scope.key) == .orderedSame }
        let roots: [Item]
        switch scope {
        case .epic(_, let id, _, _):
            roots = snap.items.filter { $0.epicId == id }
            item = snap.epics?.first { $0.id == id }?.eventKey ?? ""
        case .parent(let key, _):
            roots = parent.map { snap.children(of: $0.id) } ?? []
            item = parent?.key ?? key
        }
        var stack = roots, seen = Set(roots.map(\.id))
        var (leaves, parents, merged) = (0, 0, 0)
        while let i = stack.popLast() {
            let kids = snap.children(of: i.id).filter { seen.insert($0.id).inserted }
            if kids.isEmpty {
                leaves += 1
                if snap.isClosed(i.statusOptionId) { merged += 1 }
            } else {
                parents += 1
                stack += kids
            }
        }
        self.leaves = leaves
        self.parents = parents
        self.merged = merged
    }

    // MARK: Conductor and workers

    var conductor: ConductConductor {
        let p = runtime.profile(agent)
        return ConductConductor(harness: p.cli, model: p.model.isEmpty ? nil : p.model)
    }

    /// The subagent that a conductor spawns by default: `general-purpose` in Claude, `general` in the other harnesses.
    var defaultSubagent: String { conductor.harness == "claude" ? "general-purpose" : "general" }

    /// The default subagent, then the agent definitions that the dry run lists for session workers.
    var agentChoices: [String] {
        ([defaultSubagent] + (preview?.agents ?? [])).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    // MARK: Text

    /// "33 leaf tickets in 7 parents · repos oversire, cli, cloud · 0 merged". The repos are those of the dry run when it ran.
    var headline: String {
        let n = leaves == 1 ? "leaf ticket" : "leaf tickets"
        let scope = "\(leaves) \(n)" + (parents > 0 ? " in \(parents) parent\(parents == 1 ? "" : "s")" : "")
        let repos = (preview?.run.repos ?? self.repos).filter { !$0.isEmpty }
        let parts = [scope] + (repos.isEmpty ? [] : ["repos " + repos.joined(separator: ", ")]) + ["\(merged) merged"]
        return parts.joined(separator: " · ")
    }

    /// The run branch, as `conduct.RunBranch` in the CLI: epic-<short id>, or the key of the parent in lower case.
    var branch: String {
        switch scope {
        case .epic: return "epic-" + scope.key.lowercased()
        case .parent: return scope.key.lowercased()
        }
    }

    var branchLine: String { "Branch \(branch) from main. Each worker branch from \(branch)." }

    var kindHint: String {
        kind == .subagent
            ? "Subagents use the harness of the conductor. Use Sessions to cross harnesses, accounts or machines."
            : "An oversire worker session for each ticket, with the agent below. It can use another harness, account or machine."
    }

    /// "pace allows 2 now", from the dry run. Nil before it.
    var slotsNote: String? {
        guard let p = preview else { return nil }
        return p.hold == nil ? "pace allows \(p.allowed) now" : "pace holds the new starts"
    }

    /// The mark tells the state, not only the color: ● on, ○ off, ? not read.
    var pacingLine: String {
        guard let s = pace?.settings else { return "? Not read" }
        return s.on ? "● On · keep \(s.reserve.fiveHour)% of 5 h for you" : "○ Off"
    }

    /// The forecast of the dry run. Nil before it.
    var forecastLine: String? {
        guard let p = preview else { return nil }
        return p.run.forecast?.text ?? "No forecast until 3 tickets are merged."
    }

    var problems: [String] { preview?.problems ?? [] }

    /// Why Start run is off: an open run of the scope, no leaf ticket, or the first problem of the dry run. Nil: the start can go.
    var refusal: String? {
        if open != nil { return "\(scope.name) has an open run." }
        if leaves == merged { return "The scope has no leaf ticket." }
        return problems.first
    }

    // MARK: The start

    /// The choices as the body of a start. The action fills the root, the repos and the tickets from the scope.
    var start: ConductStart {
        var wire = ConductScope(kind: .epic, project: project, item: item, title: scope.title)
        switch scope {
        case .epic(_, let id, let short, _):
            wire.epic = id.rawValue
            wire.shortID = short
        case .parent(let key, _):
            wire.kind = .parent
            wire.key = key
        }
        return ConductStart(scope: wire, machine: MachineName(rawValue: machine), root: "", slots: slots, workers: kind, gates: gates,
                            conductor: conductor, agent: workerAgent ?? defaultSubagent)
    }

    /// The args of conduct.preview and conduct.start: the flags of `oversire conduct start`, and the scope. With no machine and
    /// no harness, the action takes the sessions machine and the default agent of the runtime.
    var args: [String: JSONValue] {
        let s = start
        var a: [String: JSONValue] = ["project": .string(project), "slots": .int(s.slots), "workers": .string(s.workers.rawValue),
                                      "gateMerge": .string(s.gates.merge.rawValue), "finish": .string(s.gates.finish.rawValue), "agent": .string(s.agent ?? "")]
        if let e = s.scope.epic { a["epic"] = .string(e) } else if let k = s.scope.key { a["key"] = .string(k) }
        if let h = s.conductor.harness { a["conductor"] = .string(h + (s.conductor.model.map { ":" + $0 } ?? "")) }
        if !s.machine.rawValue.isEmpty { a["machine"] = .string(s.machine.rawValue) }
        return a
    }
}

/// The start dialog of a conductor run: a sheet over the window, as the other dialogs. Return starts, Escape cancels.
final class RunStartDialog: NSObject {
    /// The open dialog. It holds the dialog while the sheet shows.
    private(set) static var open: RunStartDialog?

    private let actions: QueueActionRunning
    /// Opens a route: the run page, or the Pacing tab.
    private let go: (Route) -> Void
    private(set) var model: RunStartModel
    let sheet: DialogSheet
    /// The text of the last failed action.
    private var failure: String?
    /// The machine of the conductor after the launch. Nil: the launch did not happen, so the dialog waits for no event.
    private var launchedOn: String?
    private var conductorPop: NSPopUpButton!
    private var headline: NSTextField!
    private var kindHint: NSTextField!
    private var agentPop: PopUp!
    private var slotsNote: NSTextField!
    private var pacingLine: NSTextField!
    private var forecastLine: NSTextField!
    private var plan = NSStackView(v: [], spacing: 0)
    private var message = NSStackView(h: [], spacing: 6)

    /// `actions`: nil gives the catalog of the app. `go`: nil goes through the window of the app. A test gives its own.
    init(data: AppData, scope: RunStartModel.Scope, snap: ProjectSnapshot, actions: QueueActionRunning? = nil, go: ((Route) -> Void)? = nil) {
        self.actions = actions ?? data.actions
        self.go = go ?? { [weak data] in data?.pages?.go($0) }
        var m = RunStartModel(scope: scope, snap: snap, cfg: PROJECTS_CFG, open: MainActor.assumeIsolated { CONDUCT.open(scope: scope.key) })
        // With no machine set, the sessions run on this Mac, as the start action does.
        if m.machine.isEmpty { m.machine = data.agentPlaces.sessions }
        model = m
        sheet = DialogSheet(title: "Start a run", width: 600)
        super.init()
        build()
    }

    func show(in window: NSWindow?) {
        Self.open = self
        sheet.onClose = { [weak self] in if Self.open === self { Self.open = nil } }
        sheet.present(over: window)
    }

    func close() { sheet.dismiss() }

    // MARK: Rows

    /// The rows that stay. `render` updates the text that depends on the choices and on the dry run.
    private func build() {
        let m = model
        _ = sheet.note("\(m.scope.name) · \(m.scope.title)")
        let scope = Card(title: nil, padding: 10, spacing: 4, fill: Palette.raise, border: .clear)
        headline = NSTextField.text(m.headline, size: 12.5, lines: 2)
        scope.add(headline)
        scope.add(NSTextField.text(m.branchLine, size: 11.5, color: Palette.mut, lines: 2))
        sheet.stack.addFull(scope)

        conductorPop = NSPopUpButton(frame: .zero, pullsDown: true)
        conductorPop.menu = NSMenu()
        conductorPop.controlSize = .regular
        conductorPop.font = .systemFont(ofSize: 12.5)
        conductorPop.translatesAutoresizingMaskIntoConstraints = false
        conductorPop.setContentHuggingPriority(.init(1), for: .horizontal)
        conductorPop.setAccessibilityLabel("Conductor")
        fillConductor()
        sheet.stack.addFull(field("Conductor", conductorPop, hint: Self.hint("An LLM session that follows the run playbook. It does not edit code.")))
        sheet.stack.addFull(Self.rule())

        let workers = Segmented(["Subagents of the conductor", "Sessions"], selected: m.kind == .subagent ? 0 : 1, label: "Workers are", saves: false) { [weak self] i in
            self?.set { $0.kind = i == 0 ? .subagent : .session }
        }
        kindHint = Self.hint("")
        sheet.stack.addFull(field("Workers are", workers, hint: kindHint))
        agentPop = AgentUI.wide(PopUp([], selected: 0, label: "Worker agent") { [weak self] i in self?.set { $0.workerAgent = self?.model.agentChoices[i] } })
        sheet.stack.addFull(field("Worker agent", agentPop))
        let slots = Segmented(RunStartModel.slotChoices.map(String.init), selected: RunStartModel.slotChoices.firstIndex(of: m.slots) ?? 3, label: "Slots", saves: false) { [weak self] i in
            self?.set { $0.slots = RunStartModel.slotChoices[i] }
        }
        slotsNote = NSTextField.text("", size: 12, color: Palette.mut)
        sheet.stack.addFull(field("Slots", NSStackView(h: [slots, slotsNote], spacing: 10)))
        sheet.stack.addFull(Self.rule())

        sheet.stack.addFull(field("Gate 1 · worker", NSTextField.text("Localized tests of the spec, through Verify", size: 12.5)))
        let merge = [ConductMergeGate.touched, .each, .off]
        sheet.stack.addFull(field("Gate 2 · merge", AgentUI.wide(PopUp(["After a merge that touches merged files", "After each merge", "Off"], selected: merge.firstIndex(of: m.gates.merge) ?? 0,
                                                                        label: "Gate 2, merge") { [weak self] i in self?.set { $0.gates.merge = merge[i] } })))
        let finish = [ConductFinishMode.merge, .stop]
        sheet.stack.addFull(field("Gate 3 · finish", AgentUI.wide(PopUp(["Full suites and selftest, then merge to main", "Full suites and selftest, then stop for me"],
                                                                        selected: finish.firstIndex(of: m.gates.finish) ?? 0, label: "Gate 3, finish") { [weak self] i in self?.set { $0.gates.finish = finish[i] } }),
                                   hint: Self.hint("A local merge on this Mac. Nothing is pushed.")))
        sheet.stack.addFull(Self.rule())

        pacingLine = NSTextField.text("", size: 12.5)
        let settings = ActionButton("Settings", style: .link) { [weak self] in
            self?.close()
            self?.go(.settings(.agents, tab: .pacing))
        }
        settings.toolTip = "The Pacing tab of Settings › Agents"
        sheet.stack.addFull(field("Pacing", NSStackView(h: [pacingLine, settings, Spacer()], spacing: 6)))
        forecastLine = NSTextField.text("", size: 12.5, lines: 3)
        forecastLine.setContentHuggingPriority(.init(1), for: .horizontal)
        sheet.stack.addFull(field("Forecast", forecastLine))
        sheet.stack.addFull(plan)
        sheet.stack.addFull(message)
        sheet.buttons(cancel: "Cancel", primary: "Start run", extra: "Dry run", onCancel: { [weak self] in self?.close() },
                      onExtra: { [weak self] in self?.dryRun() }, onPrimary: { [weak self] in self?.start() })
        render()
    }

    /// The rows again: the slot note, the hints, the agents, the plan, the message and the buttons.
    private func render() {
        model.pace = MainActor.assumeIsolated { LIMITS.pace }
        headline.stringValue = model.headline
        kindHint.stringValue = model.kindHint
        slotsNote.stringValue = model.slotsNote ?? "Dry run reads the pace."
        showPacing()
        forecastLine.stringValue = model.forecastLine ?? "Dry run reads the forecast."
        let choices = model.agentChoices, picked = model.workerAgent ?? model.defaultSubagent
        agentPop.removeAllItems()
        agentPop.addItems(withTitles: choices)
        agentPop.selectItem(at: choices.firstIndex(of: picked) ?? 0)

        plan.clear()
        if let lines = model.preview?.lines, !lines.isEmpty { plan.addFull(Self.mono(lines)) }
        plan.isHidden = plan.arrangedSubviews.isEmpty

        message.clear()
        let why = failure ?? model.refusal
        if let on = launchedOn {
            message.addArrangedSubview(NSStackView(h: [Spinner(size: .mini), NSTextField.text("Starting the conductor on \(on)…", size: 12, color: Palette.dim)], spacing: 6))
        } else if let why {
            message.addArrangedSubview(EnvEditor.message(failure == nil ? "▲" : "✕", why, failure == nil ? Palette.warn : Palette.bad))
        }
        message.isHidden = message.arrangedSubviews.isEmpty
        sheet.primaryButton?.isEnabled = launchedOn == nil && why == nil
        sheet.extraButton?.isEnabled = launchedOn == nil
        sheet.recalculateKeyViewLoop()
    }

    /// The pacing line. The mark takes the color of the state; its shape tells the state too.
    private func showPacing() {
        let line = model.pacingLine
        let color: NSColor = line.hasPrefix("●") ? Palette.ok : line.hasPrefix("?") ? Palette.warn : Palette.dim
        let text = NSMutableAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: Palette.fg])
        text.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: 1))
        pacingLine.attributedStringValue = text
    }

    private func set(_ change: (inout RunStartModel) -> Void) {
        change(&model)
        failure = nil
        render()
    }

    /// The conductor: the agent menu of the Start menu (OVERSIRE-1077), as a pull-down. Its title names the harness, the model
    /// and the machine. A pick that changes the harness moves the default subagent with it.
    private func fillConductor() {
        let m = model, r = PROJECTS_CFG.runtime, book = AgentModelBook.shared, p = r.profile(m.agent)
        let title = [p.cli, book.detail(p).replacingOccurrences(of: " · ", with: " "), m.machine].compactMap { $0 }.joined(separator: " · ")
        let menu = conductorPop.menu!
        menu.removeAllItems()
        // The first item is the title of the pull-down. A pick of it changes nothing. An enabled item keeps the title readable.
        menu.addItem(ClosureItem(title) {})
        let old = m.defaultSubagent, on = m.machine, project = m.project
        AgentMenu.build(into: menu, picked: m.agent, standard: PROJECTS_CFG.defaultAgent(project), machine: on) { [weak self] a in
            guard let self else { return }
            self.model.agent = a
            if self.model.workerAgent == old, self.model.defaultSubagent != old { self.model.workerAgent = nil }
            self.fillConductor()
            self.render()
        }
    }

    // MARK: Parts

    /// A label column and a content column that fills the row, with a hint under the content: the grid of the canvas board.
    /// A control that stretches (a popup, a text) takes the width of the column. A segmented control keeps its width.
    private func field(_ title: String, _ content: NSView, hint: NSView? = nil) -> NSView {
        let l = NSTextField.text(title, size: 12.5, color: Palette.dim)
        l.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let column = NSStackView(v: [content] + (hint.map { [$0] } ?? []), spacing: 5)
        for v in column.arrangedSubviews where v.contentHuggingPriority(for: .horizontal) == .init(1) {
            v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        column.setContentHuggingPriority(.init(1), for: .horizontal)
        return NSStackView(h: [l, column], spacing: 10, align: .firstBaseline)
    }

    /// The hint line under a control of the grid. It takes the width of the column and wraps.
    private static func hint(_ text: String) -> NSTextField {
        let f = NSTextField.text(text, size: 11.5, color: Palette.dim, lines: 3)
        f.setContentHuggingPriority(.init(1), for: .horizontal)
        return f
    }

    private static func rule() -> NSView {
        let v = Box(fill: Palette.line, border: nil, radius: 0)
        v.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return v
    }

    /// The lines of the dry run in a mono box, as `conduct start --dry-run` prints them. The text is selectable.
    private static func mono(_ lines: [String]) -> NSView {
        let f = NSTextField.text(lines.joined(separator: "\n"), size: 11.5, lines: 0, mono: true)
        f.isSelectable = true
        f.setAccessibilityLabel("Plan of the dry run")
        let box = Box(fill: Palette.raise, border: Palette.line, radius: 8)
        box.addSubview(f)
        NSLayoutConstraint.activate([
            f.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10), f.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            f.topAnchor.constraint(equalTo: box.topAnchor, constant: 8), f.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
        ])
        return box
    }

    /// The `data` of an action answer, with the dates of the daemon.
    private static func value<T: Decodable>(_ data: JSONValue) throws -> T { try DaemonClient.decode(JSONEncoder().encode(data)) }

    // MARK: Dry run and start

    /// Dry run: the home daemon plans the run and starts nothing.
    private func dryRun() {
        guard launchedOn == nil else { return }
        actions.run("conduct.preview", model.args) { [weak self] r in
            guard let self else { return }
            switch r {
            case .ok(_, let data?, _):
                do { self.show(try Self.value(data)) } catch { self.failure = "The daemon sent a plan that OverSire cannot read." }
            case .ok: self.failure = "The daemon sent no plan."
            case .failed(let t), .notAllowed(let t): self.failure = t
            }
            self.render()
        }
    }

    /// Shows the plan of a dry run: the slot note, the forecast and the lines. The Dry run button calls it, and `--uishots`.
    func show(_ p: ConductPreview) {
        model.preview = p
        failure = nil
        render()
    }

    /// Start run: the daemon of the conductor machine launches the conductor. The conductor runs the start itself, so the
    /// dialog waits for the start event of the run.
    private func start() {
        guard launchedOn == nil, failure == nil, model.refusal == nil else { return }
        actions.run("conduct.start", model.args) { [weak self] r in
            guard let self else { return }
            switch r {
            case .ok(_, let data?, _):
                let launched: ConductLaunched? = try? Self.value(data)
                self.launchedOn = launched?.machine.rawValue ?? self.model.machine
            case .ok: self.launchedOn = self.model.machine
            case .failed(let t), .notAllowed(let t): self.failure = t
            }
            self.render()
        }
    }

    /// A `conduct.started` event of the scope ends the wait: the run page opens.
    func received(_ e: Event) {
        guard launchedOn != nil, e.kind == "conduct.started", e.item?.caseInsensitiveCompare(model.item) == .orderedSame else { return }
        let open = MainActor.assumeIsolated { CONDUCT.open(scope: model.scope.key)?.id.rawValue }
        guard let id = e.payload?["run"]?.string ?? open else { return }
        close()
        go(.conductRun(id))
    }
}
