import Cocoa
import OverSireCore

// ─── Start dialog (OVERSIRE-1083) ────────────────────────────────────────────
// The Start dialog of one item: Plan, Ship or One session. It shows the steps of the runbook with the agent that runs each one,
// and where the session opens. The start goes through SessionStartMenu, so the dialog adds no action.

/// What the Start dialog shows. The controls of the dialog change `run`, `agent`, `model` and `place`.
struct StartDialogModel: Equatable {
    enum Run: String, CaseIterable {
        case plan, ship, one

        /// "Plan", "Ship", "One session".
        var title: String { self == .one ? "One session" : rawValue.capitalized }
        /// The role of the runbook of the run. Nil for one session.
        var role: RunbookRole? { self == .one ? nil : self == .plan ? .plan : .ship }
    }

    /// One step of a runbook. `runs` is the agent that runs the step: `agent`, or the default agent when `agent` does not exist.
    struct Step: Equatable {
        let index: Int
        let name: String
        let agent: String
        let runs: String
        let fallback: Bool

        /// "claude-max ▲ → claude" for a fallback, else the agent.
        var line: String { fallback ? "\(agent) ▲ → \(runs)" : agent }
    }

    private let item: Item
    private let project: ProjectSummary
    /// The config of the start. Only the comparable fields: the view fields of `ProjectsConfig` do not take part in a start.
    private let shared: ProjectsShared
    private var cfg: ProjectsConfig { var c = ProjectsConfig(); c.shared = shared; return c }
    /// The tab of the item in a start in a tab (OVERSIRE-1073). Nil: the app knows no snapshot of the item.
    private let tab: LaunchTab?

    /// The item is in Backlog or Triage.
    let unplanned: Bool
    /// The Orca workspace folder of the project. Nil: the start needs one.
    let root: String?
    var run: Run
    /// The agent of One session.
    var agent: String
    /// Nil: the model of the agent, or of the project.
    var model: String?
    /// Where the session opens. The choice of the dialog goes to the one start as the `in` arg.
    var place: SessionPlace

    /// `snap` gives the tab of the item: of its epic, else of its parent item, else its own.
    init(item: Item, project: ProjectSummary, cfg: ProjectsConfig, unplanned: Bool, run: Run? = nil, root: String?, snap: ProjectSnapshot? = nil) {
        self.item = item
        self.project = project
        shared = cfg.shared
        self.unplanned = unplanned
        self.root = root
        self.run = run ?? Self.defaultRun(unplanned: unplanned)
        agent = cfg.defaultAgent(item.key)
        place = cfg.sessionPlace(project.identifier)
        tab = snap.map { SessionTab.of(item, in: $0) }
    }

    /// Plan for an item with no spec, else Ship.
    static func defaultRun(unplanned: Bool) -> Run { unplanned ? .plan : .ship }

    /// The runbook of the project for the run: "Plan with", else Plan; "Ship with", else Ship. Nil for one session.
    var runbook: Runbook? { run.role.flatMap { cfg.runbook(for: project.identifier, use: $0) } }

    /// The steps with the agent that runs each one (OVERSIRE-1080). An agent that does not exist runs the default agent.
    var steps: [Step] {
        (runbook?.steps ?? []).enumerated().map { i, s in
            let a = cfg.runtime.runbookAgent(s.agent)
            return Step(index: i + 1, name: s.name, agent: s.agent, runs: a.name, fallback: a.fallback)
        }
    }

    var hint: String {
        switch run {
        case .plan: return "Writes the spec and the sub-items. It ends at Work › Review › Plans."
        case .ship: return "Builds and tests in \(WorktreeBinding.defaultGroup(item.key)). It ends at Work › Review › Code."
        case .one: return "One agent session with your prompt. No steps."
        }
    }

    /// The title of the pane in a tab: "Plan · CAR-165", "Ship · CAR-165", "CAR-165 · claude-sonnet".
    var paneTitle: String {
        run.role != nil ? "\(runbook?.name ?? run.title) · \(item.key)" : SessionTab.paneTitle(item.key, agent: launch.agent)
    }

    /// The tab of the session: of the epic, of the parent item, or of the item (OVERSIRE-1073). Nil: an own workspace.
    var tabName: String? { place == .tab ? tab?.title : nil }

    /// The folder where the agent starts. Plan reads the repo in place. The other runs work in the group of the item in a tab.
    var folder: String? {
        guard let root, !root.isEmpty else { return nil }
        guard place == .tab, run != .plan else { return root }
        return cfg.workDir(root: root, binding: nil, key: item.key)
    }

    /// The preview of the first call: the command of the agent, the folder, the first line of the prompt, then where the session opens.
    var firstCall: String {
        var lines = [command]
        if let folder { lines.append("in \(folder)") }
        lines.append(promptLine)
        lines.append("# pane title: \(paneTitle)" + (tabName.map { " in tab: \($0)" } ?? " in an own workspace"))
        return lines.joined(separator: "\n")
    }

    var startLabel: String { run == .one ? "Start" : "Run \(run.title)" }

    /// "Project default: Plan, then Ship" (with no spec) or "Project default: Ship".
    var defaultLine: String { "Project default: " + (Self.defaultRun(unplanned: unplanned) == .plan ? "Plan, then Ship" : "Ship") }

    /// The problems of the runbook that block the start. A warning about an agent does not block (OVERSIRE-1080).
    var errors: [RunbookProblem] { runbook?.validate(agents: cfg.runtime.runbookAgents, fallback: cfg.runtime.agent).errors ?? [] }

    /// Why the start is off: no Orca workspace folder, no runbook of the role, or problems in the runbook. Nil: the run can start.
    /// The dialog has no picker for the folder, so the start needs a saved one.
    var refusal: String? {
        guard let root, !root.isEmpty else { return SessionStartError.noRoot(project.identifier).errorDescription }
        guard run != .one else { return nil }
        guard let book = runbook else { return "There is no \(run.title) runbook." }
        return errors.isEmpty ? nil : "\(book.name) has problems."
    }

    /// The launch of the first step of the runbook, or of the one agent, and the prompt template of the step.
    private var launch: (agent: AgentLaunch, prompt: String) {
        if run == .one {
            var l = cfg.launch(for: item, agent: agent, group: nil)
            if let model, !model.isEmpty { l.agent.model = model }
            return l
        }
        let first = runbook?.steps.first
        let runs = first.map { cfg.runtime.runbookAgent($0.agent).name } ?? cfg.runtime.agent
        let a = cfg.runtime.launch(runs, name: item.key, key: item.key, title: item.title).withArtifactAccount(cfg.artifactTarget(project.identifier)?.raw)
        return (a, first?.prompt ?? "")
    }

    /// The command of the launch with the flags that the daemon adds. An agent kind of Orca starts with the Orca command of the driver.
    private var command: String {
        let a = launch.agent
        let p = AgentProfile(cli: a.cli, model: a.model ?? "", effort: a.effort ?? "")
        if a.runtimeAgent != nil {
            return (["orca agent launch --agent \(a.cli)"] + (a.model.map { ["--model", $0] } ?? []) + (a.effort.map { ["--effort", $0] } ?? []))
                .joined(separator: " ")
        }
        return ([a.command ?? a.cli] + p.flags(for: LaunchCommand(a.command ?? a.cli))).joined(separator: " ")
    }

    /// The first line of the prompt, cut at 140 characters. The app fills the placeholders that it knows. The daemon fills the
    /// rest, as `{done}`.
    private var promptLine: String {
        let group = WorktreeBinding.defaultGroup(item.key)
        let values = ["key": item.key, "url": item.url, "title": item.title, "item": item.id, "workspace": project.ref.account.id,
                      "project": project.identifier, "round": "1", "notes": "", "group": group, "worktree": group]
        let line = SessionPrompt.resolve(launch.prompt, values).split(separator: "\n").first.map(String.init) ?? ""
        return Self.cut(line, at: 140)
    }

    /// The start of the text up to `n` characters, cut at a space, with an ellipsis.
    private static func cut(_ text: String, at n: Int) -> String {
        guard text.count > n else { return text }
        let head = text.prefix(n)
        guard let space = head.lastIndex(of: " ") else { return String(head) + "…" }
        return head[..<space].trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// The Start dialog of one item: a sheet over the window, as the other dialogs. Return starts, Escape cancels.
final class StartDialog: NSObject {
    /// The open dialog. It holds the dialog while the sheet shows.
    private(set) static var open: StartDialog?

    private let data: AppData
    private let item: Item
    private let snap: ProjectSnapshot
    private(set) var model: StartDialogModel
    let sheet: DialogSheet
    private weak var parent: NSWindow?
    /// The rows that change with the run.
    private let body = NSStackView(v: [], spacing: 10)
    private var keep: [ClosureTarget] = []

    init(data: AppData, item: Item, snap: ProjectSnapshot, run: StartDialogModel.Run? = nil) {
        self.data = data
        self.item = item
        self.snap = snap
        let cfg = PROJECTS_CFG
        model = StartDialogModel(item: item, project: snap.summary, cfg: cfg, unplanned: snap.unplanned(item) != nil, run: run,
                                 root: cfg.orcaRoot(snap.summary), snap: snap)
        sheet = DialogSheet(title: "Start \(item.key)", width: 560)
        super.init()
        head()
        sheet.stack.addFull(body)
        sheet.buttons(cancel: "Cancel", primary: model.startLabel, onCancel: { [weak self] in self?.close() }, onPrimary: { [weak self] in self?.start() })
        rebuild()
    }

    func show(in window: NSWindow?) {
        parent = window
        Self.open = self
        sheet.onClose = { [weak self] in if Self.open === self { Self.open = nil } }
        sheet.present(over: window)
    }

    func close() { sheet.dismiss() }

    /// The rows that stay: the state of the item, and the Run control.
    private func head() {
        let m = model
        let state = snap.unplanned(item).map { "\(item.key) is in \($0), not planned. " } ?? ""
        _ = sheet.note(state + m.defaultLine + ".")
        let runs = StartDialogModel.Run.allCases
        let control = Segmented(runs.map(\.title), selected: runs.firstIndex(of: m.run) ?? 0, label: "Run", saves: false) { [weak self] i in
            guard let self else { return }
            self.model.run = runs[i]
            self.rebuild()
        }
        sheet.stack.addFull(field("Run", control))
    }

    /// Draws the rows of the run again.
    private func rebuild() {
        keep = []
        body.clear()
        let m = model
        body.addFull(NSTextField.text(m.hint, size: 12.5, color: Palette.mut, lines: 3))
        if m.run == .one {
            body.addFull(field("Agent", agentPopup()))
            body.addFull(field("Model", modelPopup()))
        } else {
            body.addFull(field("Steps", stepsCard()))
        }
        body.addFull(field("Where", placeRadios()))
        body.addFull(firstCallBox(m.firstCall))
        let why = refusal
        if let why { body.addFull(message("▲", why, Palette.warn)) }
        sheet.primaryButton?.title = m.startLabel
        sheet.primaryButton?.isEnabled = why == nil
        sheet.primaryButton?.toolTip = why == nil ? m.errors.first?.text : nil
        sheet.recalculateKeyViewLoop()
    }

    /// Why the start is off: the refusal of the model, or an open run of the item. The menu of the split button hides the
    /// runbooks in that state too.
    private var refusal: String? {
        if let why = model.refusal { return why }
        guard model.run != .one else { return nil }
        if let r = RUNBOOKS.run(for: item.key), r.state.isOpen { return "\(item.key) has an open run of \(r.runbook.name). Stop it first." }
        return nil
    }

    /// The agent of One session: the agents of the Start menu, then the agent kinds of Orca (OVERSIRE-1077).
    private func agentPopup() -> NSView {
        let r = PROJECTS_CFG.runtime, book = AgentModelBook.shared
        OrcaAgentBook.shared.refresh()
        var agents = r.startAgents + OrcaAgentBook.shared.pickable(config: r).map { OrcaAgentName.name($0.id) }
        if !agents.contains(model.agent) { agents.append(model.agent) }
        let titles = agents.map { book.label($0, r.profile($0)) }
        let popup = AgentUI.wide(PopUp(titles, selected: agents.firstIndex(of: model.agent) ?? 0, label: "Agent") { [weak self] i in
            // Another agent starts with the default model.
            self?.model.agent = agents[i]
            self?.model.model = nil
            self?.rebuild()
        })
        popup.toolTip = "The agent of this one session. Settings › Projects has the agent of the project."
        return popup
    }

    /// The model of the agent: the default first, then the models that the sessions machine lists (OVERSIRE-1077).
    private func modelPopup() -> NSView {
        let book = AgentModelBook.shared, a = model.agent, m = model
        let orca = OrcaAgentName.id(a) != nil
        let key = AgentModelBook.key(a, PROJECTS_CFG.runtime.profile(a))
        // The models of an Orca agent can differ by workspace, so the read names the workspace of the project.
        if let key { book.load(key, repo: orca ? m.root : nil) }
        var ids = [""]
        var titles = [orca ? "Orca default" : "Agent default"]
        for list in book.lists[key ?? ""]?.models ?? [] where list.id != "default" && !ids.contains(list.id) {
            ids.append(list.id)
            titles.append(book.title(list))
        }
        if let cur = m.model, !ids.contains(cur) { ids.append(cur); titles.append(cur) }
        if key != nil, book.lists[key!] == nil { ids.append(""); titles.append("Loading the models…") }
        let popup = AgentUI.wide(PopUp(titles, selected: m.model.flatMap { ids.firstIndex(of: $0) } ?? 0, label: "Model") { [weak self] i in
            self?.model.model = ids[i].isEmpty ? nil : ids[i]
            self?.rebuild()
        })
        popup.toolTip = "The model of this one start. Default: the model of the agent, or of the project."
        return popup
    }

    /// The steps of the runbook with the agent that runs each one. Read only.
    private func stepsCard() -> NSView {
        let c = Card(title: nil, padding: 10, spacing: 6, fill: Palette.raise, border: .clear)
        for s in model.steps {
            let n = NSTextField.text("\(s.index)", size: 12, color: Palette.dim, mono: true)
            n.alignment = .right
            n.widthAnchor.constraint(equalToConstant: 14).isActive = true
            let name = NSTextField.text(s.name, size: 12.5)
            name.toolTip = s.name
            c.add(NSStackView(h: [n, name, Spacer(), agentView(s)], spacing: 8))
        }
        if model.steps.contains(where: \.fallback) {
            c.add(NSTextField.text("▲ The agent does not exist. The step runs the default agent. Settings › Runbooks has the fix.",
                                  size: 11.5, color: Palette.dim, lines: 2))
        }
        c.setAccessibilityElement(true)
        c.setAccessibilityRole(.group)
        c.setAccessibilityLabel("Steps")
        return c
    }

    /// The agent of a step: "claude-max ▲ → claude" when the agent does not exist. The mark tells it, not only the color.
    private func agentView(_ s: StartDialogModel.Step) -> NSView {
        let color = s.fallback ? Palette.warn : Palette.fg
        let name = NSTextField.text(s.agent, size: 12.5, weight: .medium, color: color)
        guard s.fallback else { return name }
        let mark = NSTextField.text("▲", size: 11, weight: .bold, color: Palette.warn)
        mark.setAccessibilityLabel("agent not found, runs \(s.runs)")
        let runs = NSTextField.text("→ \(s.runs)", size: 12.5, color: Palette.mut)
        runs.setAccessibilityElement(false)
        return NSStackView(h: [name, mark, runs], spacing: 4)
    }

    /// The Where row: a pane of a tab in the main workspace, or an own Orca workspace (OVERSIRE-1073). The project setting is on.
    private func placeRadios() -> NSView {
        let m = model
        let tab = radio("Tab in the main workspace", note: m.tabName.map { "A pane of the tab \($0)." } ?? "A pane of a tab in the main workspace.",
                        on: m.place == .tab) { [weak self] in
            self?.model.place = .tab
            self?.rebuild()
        }
        let own = radio("Own Orca workspace", note: "A new workspace for \(item.key).", on: m.place == .workspace) { [weak self] in
            self?.model.place = .workspace
            self?.rebuild()
        }
        return NSStackView(v: [tab, own], spacing: 4)
    }

    private func radio(_ title: String, note: String, on: Bool, _ pick: @escaping () -> Void) -> NSView {
        let t = ClosureTarget(pick)
        keep.append(t)
        let b = NSButton(radioButtonWithTitle: title, target: t, action: #selector(ClosureTarget.fire))
        b.controlSize = .small
        b.font = .systemFont(ofSize: 12.5)
        b.state = on ? .on : .off
        let n = NSTextField.text(note, size: 11, color: Palette.dim, lines: 2)
        n.setAccessibilityElement(false)
        let v = NSStackView(v: [b, n], spacing: 1)
        v.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        n.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 18).isActive = true
        return v
    }

    /// The first call in a mono box. The text is selectable.
    private func firstCallBox(_ text: String) -> NSView {
        let f = NSTextField.text(text, size: 11.5, color: Palette.fg, lines: 6, mono: true)
        f.isSelectable = true
        f.setAccessibilityLabel("First call")
        let box = Box(fill: Palette.raise, border: Palette.line, radius: 8)
        box.addSubview(f)
        NSLayoutConstraint.activate([
            f.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10), f.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            f.topAnchor.constraint(equalTo: box.topAnchor, constant: 8), f.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
        ])
        return box
    }

    /// A line with a mark and a text in the color of the level. The mark tells the level, not only the color.
    private func message(_ mark: String, _ text: String, _ color: NSColor) -> NSView {
        let t = NSTextField.text(text, size: 12, color: color, lines: 3)
        t.alignment = .left
        t.toolTip = text
        return NSStackView(h: [NSTextField.text(mark, size: 11.5, weight: .bold, color: color), t, Spacer()], spacing: 6, align: .firstBaseline)
    }

    private func field(_ title: String, _ content: NSView) -> NSView {
        let l = NSTextField.text(title, size: 12.5, color: Palette.dim)
        l.widthAnchor.constraint(equalToConstant: 60).isActive = true
        return NSStackView(h: [l, content, Spacer()], spacing: 10, align: .top)
    }

    // MARK: Start

    /// Plan and Ship run the runbook of the project, then the Runbook tab of the item opens. One session starts one agent session.
    /// The Where choice goes to the start as the `in` arg. A failure shows its reason.
    private func start() {
        let m = model
        guard refusal == nil else { return }
        close()
        // The anchor of the start is in the window of the item: the notes and the errors of the start show there.
        guard let anchor = parent?.contentView ?? sheet.contentView else { return }
        let menu = SessionStartMenu(data)
        // The project setting needs no arg. Only a different choice of the dialog goes as the `in` arg.
        let place = m.place == PROJECTS_CFG.sessionPlace(snap.summary.identifier) ? nil : m.place
        if m.run == .one {
            menu.start(item, snap: snap, at: anchor, agent: m.agent, model: m.model, place: place)
            return
        }
        guard let book = m.runbook else { return }
        menu.runbook(book, item, snap: snap, at: anchor, asked: m.run == .plan, place: place) { [weak self] _ in
            guard let self else { return }
            self.data.pages?.go(.item(self.item.key, .runbook))
        }
    }
}
