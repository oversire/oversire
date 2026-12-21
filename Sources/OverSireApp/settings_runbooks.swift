import Cocoa
import OverSireAssistant
import OverSireCore

/// The model of Settings › Runbooks. Each edit saves at once through RunbookUndo, as runbook.update does.
/// An edit that makes the runbook invalid saves too. The check line shows the problem.
/// Use it on the main thread.
final class RunbookEditor {
    static let newPrompt = "Work on {key} ({url}) in worktree group {group}. Then run {done} --verdict done --note \"<one line>\"."

    private let undo: RunbookUndo
    private(set) var selected: String?
    /// The step that shows its editor under its row.
    var open: String?
    /// The steps that the last change added. They show a "+" mark until the next change.
    private(set) var added: Set<String> = []
    private var seen: Runbook?
    private var known: Set<String> = []

    init(undo: RunbookUndo = RUNBOOK_UNDO) { self.undo = undo }

    /// The agents that Orca lists on the sessions machine (OVERSIRE-1074). Nil: no Orca warning.
    var orcaAgents: () -> Set<String>? = { nil }

    var runbooks: [Runbook] { PROJECTS_CFG.runtime.runbooks }
    var runbook: Runbook? { runbooks.first { $0.id == selected } ?? runbooks.first }
    var agents: [String] { PROJECTS_CFG.runtime.startAgents }
    var problems: [RunbookProblem] { runbook.map { RunbookCheck(runtime: PROJECTS_CFG.runtime, orcaAgents: orcaAgents()).problems($0) } ?? [] }
    var undoLabel: String? { undo.last }

    /// The line under the table when the runbook has no problems.
    var valid: String {
        let n = runbook?.steps.count ?? 0
        return "✓ Valid: \(n) step\(n == 1 ? "" : "s"), all agents exist, each prompt has {done}, each review has a fix step after it."
    }

    /// The fixes of a problem of the runbook, the fixes of runbook.fix.
    func fixes(_ p: RunbookProblem) -> [RunbookFix] {
        RunbookCheck(runtime: PROJECTS_CFG.runtime, orcaAgents: orcaAgents()).fixes(p)
    }

    /// The projects of `keys` that use `b` to plan or to ship. A project with no setting uses Plan and Ship.
    func uses(_ b: Runbook, of keys: [String]) -> [RunbookUse] {
        Set(keys.map { $0.uppercased() }).sorted().flatMap { k in
            RunbookRole.allCases.compactMap { r in PROJECTS_CFG.runbook(for: k, use: r)?.id == b.id ? RunbookUse(project: k, role: r) : nil }
        }
    }

    /// "carromator (to ship) · oversire (to ship)". The Fix runbook adds "Insights › Findings". No use gives "No project yet".
    func usedBy(_ b: Runbook, of keys: [String]) -> String {
        var parts = b.id == Runbook.fixID ? ["Insights › Findings"] : []
        let list = uses(b, of: keys)
        if !list.isEmpty { parts.append(list.text) }
        return parts.isEmpty ? "No project yet" : parts.joined(separator: " · ")
    }

    /// The model and the effort of the agent of the step: "sonnet · medium". "default" is the value of the CLI.
    /// "→ claude · default": the agent does not exist, so the step runs the default agent.
    func modelText(_ s: RunbookStep) -> String {
        let a = PROJECTS_CFG.runtime.runbookAgent(s.agent)
        let p = PROJECTS_CFG.runtime.profile(a.name)
        var parts = [p.model.isEmpty ? "default" : p.model]
        if p.hasEffort, !p.effort.isEmpty { parts.append(p.effort) }
        return (a.fallback ? "→ \(a.name) · " : "") + parts.joined(separator: " · ")
    }

    /// "↻ fix 6 · 1 round" for a review.
    func reviewText(_ s: RunbookStep) -> String? {
        guard let r = s.review, let b = runbook else { return nil }
        let fix = b.index(of: r.fix).map { String($0 + 1) } ?? r.fix
        return "↻ fix \(fix) · \(r.rounds) round\(r.rounds == 1 ? "" : "s")"
    }

    /// Marks the steps that the last change added, from the page or from the assistant. Call it before each build.
    /// A runbook that the assistant adds shows at once.
    func follow() {
        let ids = Set(runbooks.map(\.id))
        if !known.isEmpty, let new = runbooks.first(where: { !known.contains($0.id) }) { select(new.id) }
        known = ids
        guard let b = runbook else { selected = nil; seen = nil; added = []; return }
        if let s = seen, s.id == b.id {
            if s != b { added = Set(b.steps.map(\.id)).subtracting(s.steps.map(\.id)) }
        } else {
            added = []
        }
        seen = b
        selected = b.id
        if let o = open, b.step(o) == nil { open = nil }
    }

    func select(_ id: String) {
        selected = id
        open = nil
        seen = runbook
        added = []
    }

    func toggle(_ step: String) { open = open == step ? nil : step }

    // MARK: Edits of the selected runbook

    private func edit(_ body: (inout Runbook) -> Void) {
        guard let b = runbook else { return }
        var n = b
        body(&n)
        guard n != b else { return }
        undo.change("Change \(b.name)", event: RunbookEvent(runbook: b.id, action: "saved", fields: n.changedFields(from: b), actor: .user)) { c in
            guard let i = c.runtime.runbooks.firstIndex(where: { $0.id == b.id }) else { return }
            c.runtime.runbooks[i] = n
        }
    }

    func rename(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        edit { $0.name = n }
    }

    func set(_ step: String, _ body: (inout RunbookStep) -> Void) {
        edit { b in if let i = b.index(of: step) { body(&b.steps[i]) } }
    }

    func setPause(_ step: String, _ on: Bool) { set(step) { $0.pauseBefore = on ? true : nil } }

    /// A nil fix removes the review.
    func setReview(_ step: String, fix: String?, rounds: Int = 1) {
        set(step) { $0.review = fix.map { RunbookStep.Review(fix: $0, rounds: rounds) } }
    }

    /// A new id also changes the reviews that name the step as their fix.
    func setID(_ step: String, _ id: String) {
        let id = id.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, id != step else { return }
        edit { b in
            guard let i = b.index(of: step) else { return }
            b.steps[i].id = id
            for j in b.steps.indices where b.steps[j].review?.fix == step { b.steps[j].review?.fix = id }
        }
        if open == step { open = id }
        seen = runbook
        added = []
    }

    /// Moves the step `by` places. False at the top or the bottom.
    @discardableResult
    func move(_ step: String, by d: Int) -> Bool {
        guard let i = runbook?.index(of: step) else { return false }
        return move(step, to: i + d)
    }

    @discardableResult
    func move(_ step: String, to j: Int) -> Bool {
        guard let b = runbook, let i = b.index(of: step), b.steps.indices.contains(j), i != j else { return false }
        edit { $0.steps.insert($0.steps.remove(at: i), at: j) }
        return true
    }

    /// A new step after the open step, else at the end. It opens.
    @discardableResult
    func addStep() -> String? {
        guard let b = runbook else { return nil }
        let id = Self.free("step", in: Set(b.steps.map(\.id)))
        let at = open.flatMap(b.index(of:)).map { $0 + 1 } ?? b.steps.count
        let s = RunbookStep(id: id, name: "New step", agent: PROJECTS_CFG.runtime.agent, prompt: Self.newPrompt)
        edit { $0.steps.insert(s, at: at) }
        open = id
        return id
    }

    func removeStep(_ id: String) {
        edit { $0.steps.removeAll { $0.id == id } }
        if open == id { open = nil }
    }

    // MARK: Runbooks

    @discardableResult
    func addRunbook() -> String {
        let id = Self.free("runbook", in: Set(runbooks.map(\.id)))
        let step = RunbookStep(id: "implement", name: "Implement", agent: PROJECTS_CFG.runtime.agent, prompt: Runbook.Prompt.implement)
        let b = Runbook(id: id, name: "New runbook", steps: [step])
        undo.change("New \(b.name)", event: RunbookEvent(runbook: b.id, action: "created", actor: .user)) { $0.runtime.runbooks.append(b) }
        known.insert(id)
        select(id)
        return id
    }

    @discardableResult
    func duplicate() -> String? {
        guard var n = runbook else { return nil }
        n.id = Self.free(n.id + "-copy", in: Set(runbooks.map(\.id)))
        n.name += " copy"
        undo.change("New \(n.name)", event: RunbookEvent(runbook: n.id, action: "created", actor: .user)) { $0.runtime.runbooks.append(n) }
        known.insert(n.id)
        select(n.id)
        return n.id
    }

    func delete(_ id: String) {
        guard let b = runbooks.first(where: { $0.id == id }) else { return }
        undo.change("Delete \(b.name)", event: RunbookEvent(runbook: b.id, action: "deleted", actor: .user)) { $0.removeRunbook(id) }
        if selected == id { selected = nil; open = nil; seen = nil }
    }

    /// Full, Small and Plan only, for an empty list.
    func restoreDefaults() {
        let restored = PROJECTS_CFG.runtime.defaultRunbooks.map(\.id).joined(separator: ", ")
        undo.change("Default runbooks", event: RunbookEvent(runbook: restored, action: "restored", actor: .user)) { $0.runtime.runbooks = $0.runtime.defaultRunbooks }
    }

    /// The label of the change that it reverted.
    func undoLast() -> String? { undo.undo() }

    // MARK: Assistant

    /// What the assistant sees: each runbook, the steps of the selected one and the check line.
    func context(route: Route, projects: [String]) -> PageContext {
        var rows = runbooks.map { b in
            let uses = self.uses(b, of: projects)
            return PageContext.Row(id: "runbook:\(b.id)", text: "\(b.name) · \(b.steps.count) steps" + (uses.isEmpty ? "" : " · used by " + uses.text))
        }
        if let b = runbook {
            for (i, s) in b.steps.enumerated() {
                var t = "\(i + 1). \(s.name) · agent \(s.agent) · model \(modelText(s))"
                if s.pauses { t += " · pause before" }
                if let r = s.review { t += " · review: fix \(r.fix), \(r.rounds) round\(r.rounds == 1 ? "" : "s")" }
                rows.append(PageContext.Row(id: "step:\(s.id)", text: t))
            }
            // "! " is an error, "▲ " a warning. The fixes follow.
            let text = problems.isEmpty ? valid : problems.map { p in
                let labels = self.fixes(p).map(\.label)
                return (p.level == .error ? "! " : "▲ ") + p.text + (labels.isEmpty ? "" : " Fix: " + labels.joined(separator: ", "))
            }.joined(separator: " ")
            rows.append(PageContext.Row(id: "check", text: text))
        }
        let sel = [runbook.map { "runbook:\($0.id)" }, open.map { "step:\($0)" }].compactMap { $0 }
        return PageContext(route: route.path, title: "Settings › Runbooks", rows: rows, selection: sel)
    }

    /// `base`, else `base-2`, `base-3`, …
    static func free(_ base: String, in ids: Set<String>) -> String {
        guard ids.contains(base) else { return base }
        return (2...).lazy.map { "\(base)-\($0)" }.first { !ids.contains($0) }!
    }
}

/// A project and the role in which it uses a runbook (OVERSIRE-1081).
struct RunbookUse: Equatable {
    let project: String
    let role: RunbookRole

    /// "carromator (to plan)".
    var text: String { "\(project) (to \(role.rawValue))" }
}

extension Array where Element == RunbookUse {
    /// "carromator (to plan) · oversire (to ship)".
    var text: String { map(\.text).joined(separator: " · ") }
}

extension ProjectsConfig {
    /// Sets the runbook of a project for a role ("Ship with", or "Plan with"). Nil goes back to the default of the role.
    mutating func setRunbook(_ id: String?, for key: String, use: RunbookRole = .ship) {
        var l = local(key)
        switch use {
        case .ship: l.runbook = id
        case .plan: l.planRunbook = id
        }
        setLocal(key, l)
    }
}

/// A step row. ⌥↑ and ⌥↓ move it. A drag drops it at another place.
final class RunbookStepRow: Row {
    var onMove: ((Int) -> Void)?
    var onDrop: ((NSPoint) -> Void)?
    private var dragging = false

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option), event.keyCode == 126 || event.keyCode == 125 {
            onMove?(event.keyCode == 126 ? -1 : 1)
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard onDrop != nil else { return }
        if !dragging { dragging = true; alphaValue = 0.55; NSCursor.closedHand.push() }
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { super.mouseUp(with: event); return }
        dragging = false
        alphaValue = 1
        NSCursor.pop()
        onDrop?(event.locationInWindow)
    }
}

/// Settings › Runbooks: the list, the step table with agent, model, gate and review, the check line with Fix, and Undo.
/// The assistant panel of the window sees the runbook (RunbookEditor.context).
final class RunbookEditorView: NSStackView {
    /// The control that had the focus before a rebuild. The new view gives it back.
    private static var focus: String?

    private let editor: RunbookEditor
    private let projects: [String]
    private let refusal: (Runbook) -> String?
    private let ask: () -> Void
    /// Runs a fix of a problem with the index of the fix in the fixes of the problem.
    private let fix: (RunbookProblem, Int) -> Void
    private var stepRows: [(id: String, row: NSView)] = []
    private var targets: [ClosureTarget] = []

    init(editor: RunbookEditor, projects: [String], refusal: @escaping (Runbook) -> String?, ask: @escaping () -> Void,
         fix: @escaping (RunbookProblem, Int) -> Void = { _, _ in }) {
        self.editor = editor
        self.projects = projects
        self.refusal = refusal
        self.ask = ask
        self.fix = fix
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        translatesAutoresizingMaskIntoConstraints = false
        identifier = SettingsAnchor.runbooks.id
        editor.follow()
        render()
    }
    required init(coder: NSCoder) { fatalError() }

    private func render() {
        let add = ActionButton("Add runbook", symbol: "plus", style: .primary) { [weak self] in self?.editor.addRunbook() }
        let assistant = ActionButton("Ask the assistant", symbol: "sparkles") { [weak self] in self?.ask() }
        assistant.toolTip = "The assistant sees this runbook. It can change it, check it and start it."
        let head = NSStackView(h: [NSTextField.text("Runbooks", size: 15, weight: .semibold), Spacer(), assistant, add], spacing: 8)
        head.distribution = .fill
        addFull(head)
        addFull(NSTextField.text("A runbook takes an item from plan to merge in fixed steps. Each step is a fresh agent session. "
                                 + "A project picks one runbook to plan and one to ship (Settings › Projects).", size: 11.5, color: Palette.dim, lines: 2))
        if let note = PROJECTS_CFG.runtime.runbookNote {
            let close = ActionButton("Close") { [weak self] in
                PROJECTS_CFG.runtime.runbookNote = nil
                saveConfig()
                self?.rebuild()
            }
            addFull(Banner(.info, title: "Plan and Ship", body: note, actions: [close]))
        }
        guard let b = editor.runbook else { empty(); return }
        addFull(runbookList(b))
        addFull(usedByRow(b))
        addFull(nameRow(b))
        addFull(table(b))
        addFull(checkLine())
        addFull(undoRow())
        addFull(NSTextField.text("Click a step to edit its name and prompt. The Agent list is Settings › Agents. Drag a step or press ⌥↑ ⌥↓ to move it. "
                                 + "Each change saves at once. Undo reverts the last change, also a change of the assistant.", size: 11.5, color: Palette.dim, lines: 3))
    }

    private func empty() {
        let card = ListCard()
        card.add(EmptyNote("There are no runbooks. Add one, or ask the assistant to make one.", symbol: "list.number"))
        card.add(Row([Spacer(), ActionButton("Add Plan and Ship") { [weak self] in self?.editor.restoreDefaults() }], height: 40))
        addFull(card)
    }

    // MARK: List

    // One chip for each runbook. The chip of the selected runbook has a check mark. "· plan" and "· ship" mark the
    // roles in which projects use the runbook.
    private func runbookList(_ sel: Runbook) -> NSView {
        let chips: [NSView] = editor.runbooks.map { b in
            let uses = editor.uses(b, of: projects)
            let roles = RunbookRole.allCases.filter { r in uses.contains { $0.role == r } }
            let marks = roles.map { "· \($0.rawValue)" }.joined(separator: " ")
            let text = "\(b.name.isEmpty ? "No name" : b.name) · \(b.steps.count)" + (marks.isEmpty ? "" : " " + marks)
            let c = ToggleChip(text, on: b.id == sel.id) { [weak self] in
                Self.focus = "rb-list-\(b.id)"
                self?.editor.select(b.id)
                self?.rebuild()
            }
            c.identifier = NSUserInterfaceItemIdentifier("rb-list-\(b.id)")
            c.setAccessibilityLabel("\(b.name), \(b.steps.count) steps" + (roles.isEmpty ? "" : ", used to " + roles.map(\.rawValue).joined(separator: " and ")))
            c.toolTip = uses.isEmpty ? nil : "Used by " + uses.text
            return c
        }
        return Wrap(chips)
    }

    // "Used by  carromator (to ship) · oversire (to ship)"
    private func usedByRow(_ b: Runbook) -> NSView {
        let row = NSStackView(h: [label("Used by"), NSTextField.text(editor.usedBy(b, of: projects), size: 12, lines: 2)], spacing: 10)
        row.distribution = .fill
        return row
    }

    private func confirmDelete(_ b: Runbook) {
        if let why = refusal(b) { AlertConfirm.tell("\(b.name) cannot go.", info: why, in: window); return }
        AlertConfirm.ask("Delete the runbook \(b.name)?", info: "The projects that use it go back to Plan and Ship. Undo brings it back.",
                         button: "Delete", critical: true, in: window) { [weak self] in self?.editor.delete(b.id) }
    }

    // MARK: Table

    private func nameRow(_ b: Runbook) -> NSView {
        let name = TextInput(b.name, placeholder: "Name", label: "Runbook name") { [weak self] v in self?.editor.rename(v) }
        name.identifier = NSUserInterfaceItemIdentifier("rb-name")
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        let id = NSTextField.text("id \(b.id)", size: 11.5, color: Palette.dim, mono: true)
        id.setContentCompressionResistancePriority(.required, for: .horizontal)
        let dup = ActionButton("Duplicate") { [weak self] in self?.editor.duplicate() }
        let del = ActionButton("Delete", style: .danger) { [weak self] in self?.confirmDelete(b) }
        dup.setAccessibilityLabel("Duplicate \(b.name)")
        del.setAccessibilityLabel("Delete \(b.name)")
        let row = NSStackView(h: [name, id, dup, del], spacing: 10)
        row.distribution = .fill
        return row
    }

    private func table(_ b: Runbook) -> NSView {
        let card = ListCard()
        func head(_ s: String, _ w: CGFloat?) -> NSView {
            let t = NSTextField.text(s, size: 10.5, weight: .semibold, color: Palette.dim)
            if let w { t.widthAnchor.constraint(equalToConstant: w).isActive = true }
            return t
        }
        let header = NSStackView(h: [head("#", 20), head("STEP", nil), Spacer(), head("AGENT", 130), head("MODEL · EFFORT", 110), head("GATE", 44), head("REVIEW", 100)], spacing: 10)
        header.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 4, right: 14)
        header.distribution = .fill
        header.setAccessibilityElement(false)
        card.add(header)
        let problems = Dictionary(grouping: editor.problems.filter { $0.step != nil }, by: { $0.step! })
        stepRows = []
        for (i, s) in b.steps.enumerated() {
            let r = stepRow(i, s, problems: problems[s.id] ?? [])
            stepRows.append((s.id, r))
            card.add(r)
            if editor.open == s.id { card.add(stepEditor(b, i, s)) }
        }
        let add = ActionButton("Add step", symbol: "plus", style: .link) { [weak self] in
            if let id = self?.editor.addStep() { Self.focus = "rb-step-name-\(id)" }
        }
        card.add(Row([add, Spacer()], height: 36))
        return card
    }

    private func stepRow(_ i: Int, _ s: RunbookStep, problems: [RunbookProblem]) -> NSView {
        let num = NSTextField.text("\(i + 1)", size: 12, color: Palette.dim, mono: true)
        num.widthAnchor.constraint(equalToConstant: 20).isActive = true
        var cells: [NSView] = [num, NSTextField.text(s.name.isEmpty ? "No name" : s.name, size: 12.5, weight: .medium)]
        let new = editor.added.contains(s.id)
        if new {
            let plus = NSTextField.text("+", size: 13, weight: .bold, color: Palette.ok)
            plus.setAccessibilityLabel("new")
            cells.insert(plus, at: 1)
        }
        // The popup marks an agent that does not exist (the problem with a fallback). The other problems keep the mark here.
        let others = problems.filter { $0.fallback == nil }
        if !others.isEmpty {
            let g = Glyph("exclamationmark.circle.fill", color: Palette.warn, size: 13, label: "problem")
            g.toolTip = others.map(\.text).joined(separator: "\n")
            cells.append(g)
        }
        cells.append(Spacer())
        var names = editor.agents
        if !names.contains(s.agent) { names.append(s.agent) }
        let unknown = !editor.agents.contains(s.agent)
        let runs = PROJECTS_CFG.runtime.runbookAgent(s.agent)
        let agent = PopUp(names.map { editor.agents.contains($0) ? $0 : "\($0) ▲" }, selected: names.firstIndex(of: s.agent) ?? 0,
                          label: "Agent of \(s.name)" + (unknown ? ", not found, runs \(runs.name)" : "")) { [weak self] k in
            Self.focus = "rb-step-\(s.id)"
            self?.editor.set(s.id) { $0.agent = names[k] }
        }
        agent.widthAnchor.constraint(equalToConstant: 130).isActive = true
        if unknown { agent.toolTip = "Not an agent. The step runs \(runs.name)." }
        let model = editor.modelText(s)
        let modelCell = NSTextField.text(model, size: 12, color: Palette.dim)
        modelCell.identifier = NSUserInterfaceItemIdentifier("rb-model-\(s.id)")
        modelCell.toolTip = model
        modelCell.setContentCompressionResistancePriority(.required, for: .horizontal)
        modelCell.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let sw = NSSwitch()
        sw.controlSize = .small
        sw.state = s.pauses ? .on : .off
        sw.setAccessibilityLabel("Gate before \(s.name)")
        let t = ClosureTarget { [weak self, weak sw] in
            Self.focus = "rb-step-\(s.id)"
            self?.editor.setPause(s.id, sw?.state == .on)
        }
        targets.append(t)
        sw.target = t
        sw.action = #selector(ClosureTarget.fire)
        let swBox = NSStackView(h: [sw], spacing: 0)
        swBox.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let review = editor.reviewText(s)
        let reviewCell = NSTextField.text(review ?? "—", size: 12, color: review == nil ? Palette.dim : Palette.fg)
        reviewCell.toolTip = review == nil ? "Off: the step ends with done." : review
        reviewCell.setContentCompressionResistancePriority(.required, for: .horizontal)
        reviewCell.widthAnchor.constraint(equalToConstant: 100).isActive = true
        cells += [agent, modelCell, swBox, reviewCell]
        var label = "Step \(i + 1), \(s.name), agent \(s.agent), model \(model)"
        if unknown { label += ", agent not found, runs \(runs.name)" }
        if s.pauses { label += ", gate before" }
        if let review { label += ", \(review)" }
        if new { label += ", new" }
        let r = RunbookStepRow(cells, height: 44, label: label) { [weak self] in
            Self.focus = "rb-step-\(s.id)"
            self?.editor.toggle(s.id)
            self?.rebuild()
        }
        r.identifier = NSUserInterfaceItemIdentifier("rb-step-\(s.id)")
        r.selected = editor.open == s.id
        if new { r.restFill = Palette.ok.withAlphaComponent(0.12) }
        r.onMove = { [weak self] d in
            Self.focus = "rb-step-\(s.id)"
            self?.editor.move(s.id, by: d)
        }
        r.onDrop = { [weak self] p in self?.drop(s.id, at: p) }
        return r
    }

    // The row under the point gets the step. Above the first row is the top, below the last row is the end.
    private func drop(_ step: String, at p: NSPoint) {
        let frames = stepRows.map { $0.row.convert($0.row.bounds, to: nil) }
        guard let first = frames.first else { return }
        let j = frames.firstIndex { p.y >= $0.minY && p.y <= $0.maxY } ?? (p.y > first.maxY ? 0 : frames.count - 1)
        Self.focus = "rb-step-\(step)"
        editor.move(step, to: j)
    }

    private func stepEditor(_ b: Runbook, _ i: Int, _ s: RunbookStep) -> NSView {
        let name = TextInput(s.name, placeholder: "Name", label: "Step name") { [weak self] v in
            self?.editor.set(s.id) { $0.name = v.trimmingCharacters(in: .whitespaces) }
        }
        name.identifier = NSUserInterfaceItemIdentifier("rb-step-name-\(s.id)")
        let id = TextInput(s.id, placeholder: "id", label: "Step id", mono: true) { [weak self] v in self?.editor.setID(s.id, v) }
        id.identifier = NSUserInterfaceItemIdentifier("rb-step-id-\(s.id)")
        id.widthAnchor.constraint(equalToConstant: 150).isActive = true
        id.toolTip = "a-z, 0-9 and -. A review names its fix step by the id."
        let prompt = TextInput(s.prompt, placeholder: RunbookEditor.newPrompt, label: "Prompt of \(s.name)", mono: true, lines: 6) { [weak self] v in
            self?.editor.set(s.id) { $0.prompt = v.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        prompt.identifier = NSUserInterfaceItemIdentifier("rb-prompt-\(s.id)")
        let help = "Placeholders: " + Runbook.placeholders.map { "{\($0)}" }.joined(separator: " ")
            + ". {done} is the command that ends the step. Each prompt needs it."
        let v = NSStackView(v: [], spacing: 8)
        v.edgeInsets = NSEdgeInsets(top: 10, left: 44, bottom: 12, right: 14)
        let names = NSStackView(h: [label("Name"), name, label("ID"), id], spacing: 8)
        names.distribution = .fill
        v.addFull(names)
        v.addArrangedSubview(label("Prompt"))
        v.addFull(prompt)
        v.addFull(NSTextField.text(help, size: 11.5, color: Palette.dim, lines: 2))
        v.addFull(reviewRow(b, i, s))
        let remove = ActionButton("Remove step", style: .danger) { [weak self] in self?.editor.removeStep(s.id) }
        remove.controlSize = .small
        remove.setAccessibilityLabel("Remove \(s.name)")
        v.addFull(NSStackView(h: [Spacer(), remove], spacing: 8))
        let box = Box(fill: Palette.raise, border: Palette.line, radius: 8)
        box.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: box.leadingAnchor), v.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            v.topAnchor.constraint(equalTo: box.topAnchor), v.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    // Review: the fix step is a step after the review. Gaps runs it, then the review again, up to the rounds.
    private func reviewRow(_ b: Runbook, _ i: Int, _ s: RunbookStep) -> NSView {
        let after = Array(b.steps.dropFirst(i + 1)).filter { $0.review == nil }
        let sw = NSSwitch()
        sw.controlSize = .small
        sw.state = s.review == nil ? .off : .on
        sw.isEnabled = s.review != nil || !after.isEmpty
        sw.setAccessibilityLabel("\(s.name) is a review")
        let t = ClosureTarget { [weak self, weak sw] in
            Self.focus = "rb-step-\(s.id)"
            self?.editor.setReview(s.id, fix: sw?.state == .on ? after.first?.id : nil)
        }
        targets.append(t)
        sw.target = t
        sw.action = #selector(ClosureTarget.fire)
        var cells: [NSView] = [label("Review"), sw]
        if let r = s.review {
            var fixes = after.map(\.id)
            if !fixes.contains(r.fix) { fixes.insert(r.fix, at: 0) }
            let fix = PopUp(fixes.map { id in b.step(id).map { "\(b.index(of: id)! + 1). \($0.name)" } ?? "\(id) (missing)" },
                            selected: fixes.firstIndex(of: r.fix) ?? 0, label: "Fix step of \(s.name)") { [weak self] k in
                self?.editor.setReview(s.id, fix: fixes[k], rounds: r.rounds)
            }
            let rounds = PopUp((0...Runbook.maxRounds).map { "\($0) round\($0 == 1 ? "" : "s")" }, selected: r.rounds,
                               label: "Rounds of \(s.name)") { [weak self] k in
                self?.editor.setReview(s.id, fix: r.fix, rounds: k)
            }
            cells += [label("fix step"), fix, rounds]
        } else {
            cells.append(NSTextField.text(after.isEmpty ? "A review needs a step after it to fix the gaps." : "Off: the step ends with done.",
                                          size: 11.5, color: Palette.dim))
        }
        cells.append(Spacer())
        let row = NSStackView(h: cells, spacing: 8)
        row.distribution = .fill
        return row
    }

    private func label(_ s: String) -> NSTextField {
        let t = NSTextField.text(s, size: 12, weight: .medium, color: Palette.mut)
        t.setContentCompressionResistancePriority(.required, for: .horizontal)
        return t
    }

    // MARK: Check line and Undo

    // The glyph and the word tell the level: "!" and Problem for an error, "▲" and Warning for a warning. Each fix is a button.
    private func checkLine() -> NSView {
        let card = ListCard()
        // The text takes the width that the glyph and the buttons leave, as the body of a Banner does. It wraps when the row is narrow.
        func line(_ symbol: String, _ text: String, _ color: NSColor, _ label: String, buttons: [NSView] = [], _ click: (() -> Void)? = nil) -> Row {
            let t = NSTextField.text(text, size: 12, color: color, lines: 3)
            t.setContentHuggingPriority(.init(1), for: .horizontal)
            return Row([Glyph(symbol, color: color, size: 13, label: label), t] + buttons, height: 36, label: "\(label): \(text)", onClick: click)
        }
        func fixButtons(_ p: RunbookProblem) -> [NSView] {
            guard let step = p.step else { return [] }
            return editor.fixes(p).enumerated().map { i, f in
                let b = ActionButton(f.label) { [weak self] in
                    Self.focus = "rb-step-\(step)"
                    self?.fix(p, i)
                }
                b.identifier = NSUserInterfaceItemIdentifier("rb-fix-\(step)-\(i)")
                b.controlSize = .small
                return b
            }
        }
        let problems = editor.problems
        if problems.isEmpty { card.add(line("checkmark.circle.fill", editor.valid, Palette.ok, "Valid")) }
        for p in problems {
            let warning = p.level == .warning
            card.add(line(warning ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill", p.text, warning ? Palette.warn : Palette.bad,
                          warning ? "Warning" : "Problem", buttons: fixButtons(p)) { [weak self] in
                guard let step = p.step else { return }
                Self.focus = "rb-step-\(step)"
                self?.editor.open = step
                self?.rebuild()
            })
        }
        return card
    }

    private func undoRow() -> NSView {
        let last = editor.undoLabel
        let undo = ActionButton("Undo", symbol: "arrow.uturn.backward") { [weak self] in _ = self?.editor.undoLast() }
        undo.isEnabled = last != nil
        undo.toolTip = last.map { "Undo: \($0)" } ?? "There is no change to undo."
        undo.setAccessibilityLabel(last.map { "Undo \($0)" } ?? "Undo")
        let note = NSTextField.text(last.map { "Last change: \($0)" } ?? "", size: 11.5, color: Palette.dim)
        let row = NSStackView(h: [undo, note, Spacer()], spacing: 8)
        row.distribution = .fill
        return row
    }

    // MARK: Builds

    // An edit saves and posts .config, so the page builds again. A selection builds only this view.
    private func rebuild() {
        editor.follow()
        targets = []
        clear()
        render()
        restoreFocus()
    }

    override func viewWillMove(toWindow w: NSWindow?) {
        if w == nil, let fr = window?.firstResponder as? NSView, fr.isDescendant(of: self) {
            let v = (fr as? NSTextView).flatMap { $0.delegate as? NSView } ?? fr
            if let id = v.identifier?.rawValue, id.hasPrefix("rb-"), Self.focus == nil { Self.focus = id }
        }
        super.viewWillMove(toWindow: w)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in self?.restoreFocus() } }
    }

    private func restoreFocus() {
        guard let id = Self.focus, let w = window, let v = descendant({ $0.identifier?.rawValue == id }) else { return }
        Self.focus = nil
        w.makeFirstResponder(v)
    }
}

extension SettingsPage {
    static let runbookEditor = RunbookEditor()

    func runbooks(_ b: NSStackView) {
        let book = RUNBOOKS, queue = data.queue
        b.addFull(RunbookEditorView(editor: Self.runbookEditor, projects: data.projectStore.tracked.map(\.identifier),
                                    refusal: { RunbookActions.deleteRefusal($0, book: book, queue: queue) },
                                    ask: { [weak self] in (self?.view.window?.windowController as? AppWindow)?.showAssistant() },
                                    fix: { [weak self] p, pick in self?.fix(p, pick: pick) }))
    }

    /// Runs fix `pick` of the problem on the selected runbook, as `oversire runbook fix` does. The page builds again after the change.
    private func fix(_ p: RunbookProblem, pick: Int) {
        guard let id = Self.runbookEditor.runbook?.id, let step = p.step else { return }
        data.actions.run("runbook.fix", ["id": .string(id), "step": .string(step), "pick": .int(pick)]) { [weak self] r in
            switch r {
            case .ok: break
            case .failed(let m), .notAllowed(let m): AlertConfirm.tell("The fix did not work.", info: m, in: self?.view.window)
            }
        }
    }
}
