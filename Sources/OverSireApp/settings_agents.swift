import Cocoa
import OverSireAI
import OverSireCore
import RuntimeDaemon

// Settings › Agents and queue: how sessions start, the queue, the intake agent and the Planner.
extension SettingsPage {
    static var commandsOpen = false
    static var intakePromptOpen = false
    static var groomPromptOpen = false
    static var areasOpen = false
    static let quietMinutes = [5, 10, 15, 30, 60]

    func agents(_ b: NSStackView) {
        orcaStatus(b)
        newSessions(b)
        queue(b)
        limits(b)
        worktrees(b)
        ci(b)
        pullRequests(b)
        intakeAndPlanner(b)
    }

    // Only when OverSire cannot reach the sessions machine. The project settings page has the workspace of each project.
    private func orcaStatus(_ b: NSStackView) {
        guard data.agentIndex.ready == nil else { return }
        b.addFull(Banner(.warning, title: "OverSire cannot reach the machine that runs the agent sessions.",
                         body: "Sessions run on \(MACHINES.sessions ?? "this Mac"). Install the OverSire daemon there, or pick another machine.",
                         actions: [ActionButton("Machines ›") { [weak self] in self?.go(.settings(.machines)) }]))
    }

    private func newSessions(_ b: NSStackView) {
        let r = PROJECTS_CFG.runtime
        let agents = r.agents
        let agent = PopUp(agents, selected: agents.firstIndex(of: r.agent) ?? 0, label: "Default agent") { i in
            PROJECTS_CFG.runtime.agent = agents[i]
            saveConfig()
            AgentCommandsCard.changed()
        }
        let prompt = TextInput(r.prompt, placeholder: RuntimeConfig.defaultPrompt, label: "Prompt", mono: true, lines: 2) { v in
            PROJECTS_CFG.runtime.prompt = v.trimmingCharacters(in: .whitespacesAndNewlines)
            saveConfig()
        }
        let promptRow = NSStackView(v: [], spacing: 6)
        promptRow.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        promptRow.addArrangedSubview(NSTextField.text("Prompt", size: 13, weight: .medium))
        promptRow.addFull(prompt)
        promptRow.addArrangedSubview(NSTextField.text("Placeholders: {url} {group} {key} {KEY} {title}. Keep {url} first.", size: 11.5, color: Palette.dim))
        let n = Set(r.commands.keys).union(r.profiles.keys).union(r.env.keys).union(r.runsOn.keys).union(RuntimeConfig.shared.defs.keys)
            .subtracting([RuntimeConfig.intakeKey]).count
        let open = Self.commandsOpen
        let edit = ActionButton(open ? "Done" : "Edit") { [weak self] in
            Self.commandsOpen.toggle()
            self?.reload()
        }
        edit.setAccessibilityLabel(open ? "Close the agents" : "Edit the agents")
        b.addFull(section(.sessions, [
            FieldRow("Default agent", note: "A project can choose another.", agent),
            promptRow,
            Row([TwoLine("Agents", "\(n == 0 ? "Default agents" : n == 1 ? "1 custom agent" : "\(n) custom agents") · command, model and effort · used by ▶, the queue and intake"),
                 Spacer(), edit], height: 52, label: "Agents"),
        ]))
        if open {
            b.addFull(AgentCommandsCard(examples: commandExamples, usedBy: commandUsers, catalog: data.agentCatalog,
                                        secrets: data.agentSecrets, places: data.agentPlaces))
        }
    }

    // The last started item, then a sample key of the first tracked project.
    private var commandExamples: [AgentCommandsCard.Example] {
        var out: [AgentCommandsCard.Example] = []
        if let k = data.agentIndex.lastStarted {
            out.append(.init(key: k, title: data.projectStore.item(key: k)?.item.title ?? k))
        }
        let project = data.projectStore.tracked.map(\.identifier).sorted().first ?? "ENG"
        out.append(.init(key: project + "-42", title: "Fix the retry on 503"))
        return out
    }

    // Each runtime of the sessions machine, and each runtime of an online runner. Orca types a command; agent-wire does not.
    private var commandUsers: [AgentCommandsCard.User] {
        let place = data.agentIndex.place
        var out = ((ENV.runtime as? MachineRuntime)?.runtimes ?? []).filter(\.reachable).map { r in
            AgentCommandsCard.User(name: "\(r.name) · \(place)", terminal: r.id == "orca")
        }
        for r in cloudAIRecords?.runners ?? [] where r.online {
            out += r.runtimes.map { AgentCommandsCard.User(name: "Runner \(r.device) · \($0.rawValue)", terminal: $0.rawValue == "orca") }
        }
        return out
    }

    /// The last refusal of the home daemon for the Levels row.
    static var levelsError: String?

    // The Warn and High steps of the agent accounts. They live on the home daemon, so all Macs use them.
    private func limits(_ b: NSStackView) {
        let book = LIMITS
        if book.status == .idle { book.refreshSoon() }
        let levels = book.page?.levels ?? .defaults
        let warn = LimitsBook.steps(LimitsBook.warnSteps, keeping: levels.warnAt)
        let high = LimitsBook.steps(LimitsBook.highSteps, keeping: levels.highAt)
        let home = book.page?.home?.rawValue
        var note: String
        if book.page != nil {
            note = "The tab mark and the menu bar light use these steps. They live on the home daemon" + (home.map { " \($0)." } ?? ".")
        } else if book.status == .idle || book.status == .loading {
            note = "OverSire reads the steps from the home daemon."
        } else {
            note = book.status.text ?? ""
        }
        if let e = Self.levelsError { note = "▲ " + e }
        let enabled = book.page != nil
        func set(warnAt: Int, highAt: Int) {
            Task { @MainActor [weak self] in
                Self.levelsError = await book.setLevels(warnAt: warnAt, highAt: highAt)
                self?.reloadSoon()
            }
        }
        let warnPick = PopUp(warn.map { "\($0)%" }, selected: warn.firstIndex(of: levels.warnAt) ?? 0, label: "Warn at") { i in
            set(warnAt: warn[i], highAt: levels.highAt)
        }
        let highPick = PopUp(high.map { "\($0)%" }, selected: high.firstIndex(of: levels.highAt) ?? 0, label: "High at") { i in
            set(warnAt: levels.warnAt, highAt: high[i])
        }
        warnPick.isEnabled = enabled
        highPick.isEnabled = enabled
        let text = TwoLine("Levels", subView: NSTextField.text(note, size: 11.5, color: Palette.dim, lines: 2))
        text.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        b.addArrangedSubview(AlertsWatch(LimitsBook.changed) { [weak self] in self?.reloadSoon() })
        b.addFull(section(.limits, [
            Row([text, Spacer(),
                 NSTextField.text("▲ Warn at", size: 12, color: Palette.mut), warnPick,
                 NSTextField.text("◆ High at", size: 12, color: Palette.mut), highPick],
                height: 52, label: "Levels"),
        ]))
    }

    private func queue(_ b: NSStackView) {
        let modes = AIMode.allCases
        let quiet = Self.quietMinutes
        let notices = QuestionNotice.allCases
        let label = TextInput(AGENTS.startLabel, placeholder: "agent", label: "Start label", mono: true) { v in
            AGENTS.startLabel = v.trimmingCharacters(in: .whitespaces)
            saveConfig()
        }
        let bot = TextInput(AGENTS.botUser, placeholder: "oversire-bot", label: "Bot assignee", mono: true) { v in
            AGENTS.botUser = v.trimmingCharacters(in: .whitespaces)
            saveConfig()
        }
        label.widthAnchor.constraint(equalToConstant: 120).isActive = true
        bot.widthAnchor.constraint(equalToConstant: 150).isActive = true
        label.toolTip = "A \(ENV.trackerNames()) label that adds the item to the queue."
        bot.toolTip = "A \(ENV.trackerNames()) user that adds the item to the queue when assigned."
        b.addFull(section(.queue, [
            SwitchRow("Auto start", note: "Start the next item when a slot is free and its condition holds.", on: AGENTS.autoStart) { AGENTS.autoStart = $0 },
            FieldRow("AI checks on quiet sessions", note: "Ask me shows a card. Auto acts at once.",
                     Segmented(modes.map(\.label), selected: modes.firstIndex(of: AGENTS.aiMode) ?? 1, label: "AI checks") { AGENTS.aiMode = modes[$0]; settingsChanged() }),
            FieldRow("Quiet after", note: "A session with no output this long gets a check.",
                     Segmented(quiet.map { "\($0) min" }, selected: quiet.firstIndex(of: Int(AGENTS.quietMinutes)) ?? 1, label: "Quiet after") { i in
                AGENTS.quietMinutes = Double(quiet[i])
                settingsChanged()
            }),
            FieldRow("Add to the queue by", note: "Label or assignee in \(ENV.trackerNames()).", NSStackView(h: [label, bot], spacing: 8)),
            FieldRow("Tell me about a question", note: "One notification when a session waits for an answer, or a runbook waits for you.",
                     Segmented(notices.map(\.label), selected: notices.firstIndex(of: AGENTS.questionNotice) ?? 1, label: "Tell me about a question") {
                AGENTS.questionNotice = notices[$0]
                saveConfig()
            }),
        ]))
    }

    private func worktrees(_ b: NSStackView) {
        let c = AGENTS.cleanup
        let waits = CleanupConfig.waits
        let safe = NSStackView(v: [NSTextField.text("Safe to remove means", size: 13, weight: .medium)] + [
            "The item and all its sub-items are finished.",
            "No agent works or waits in the worktree.",
            "The worktree has no changes, and its branch is merged or has no own commits.",
            "A remote branch goes only when its PR is merged. An open PR stays.",
        ].map { NSTextField.text("• " + $0, size: 12, color: Palette.mut, lines: 2) }, spacing: 4)
        safe.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        b.addFull(section(.worktrees, [
            SwitchRow("Remove finished worktrees automatically",
                      note: "Only worktrees that are safe to remove. The others stay and show the reason.", on: c.auto) { AGENTS.cleanup.auto = $0 },
            FieldRow("Wait after the item is finished", note: "OverSire does not remove a worktree before this time.",
                     Segmented(waits.map { CleanupConfig.waitText($0).replacingOccurrences(of: " minutes", with: " min") },
                               selected: waits.firstIndex(of: c.waitMinutes) ?? 1, label: "Wait after the item is finished") { i in
                AGENTS.cleanup.waitMinutes = waits[i]
                settingsChanged()
            }),
            SwitchRow("Only worktrees that OverSire started", note: "Worktrees that you made in Orca stay.", on: c.onlyOurs) { AGENTS.cleanup.onlyOurs = $0 },
            SwitchRow("Run the repo archive hooks", note: "orca worktree rm --run-hooks. A failed hook stops the removal.", on: c.runHooks) {
                AGENTS.cleanup.runHooks = $0
            },
            safe,
        ]))
    }

    private func ci(_ b: NSStackView) {
        let help = NSStackView(v: [NSTextField.text("An agent can rerun and start workflows. These switches add cancel and approve.", size: 12, color: Palette.mut, lines: 2)], spacing: 4)
        help.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        b.addFull(section(.agentCI, [
            SwitchRow("Agents can cancel runs", note: "On by default.", on: AGENTS.ci.cancel) { AGENTS.ci.cancel = $0 },
            SwitchRow("Agents can approve deployments", note: "Off by default. An approval lets a run deploy.", on: AGENTS.ci.approve) { AGENTS.ci.approve = $0 },
            help,
        ]))
    }

    private func pullRequests(_ b: NSStackView) {
        let help = NSStackView(v: [NSTextField.text("An agent can read pull requests. A merge also needs Ship merges in the project settings.", size: 12, color: Palette.mut, lines: 2)], spacing: 4)
        help.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        b.addFull(section(.agentPR, [
            SwitchRow("Agents can comment on pull requests", note: "On by default.", on: AGENTS.pr.comment) { AGENTS.pr.comment = $0 },
            SwitchRow("Agents can approve and request changes", note: "Off by default. An approval can let a person merge.", on: AGENTS.pr.review) { AGENTS.pr.review = $0 },
            SwitchRow("Agents can merge pull requests", note: "Off by default.", on: AGENTS.pr.merge) { AGENTS.pr.merge = $0 },
            SwitchRow("Agents can close pull requests", note: "Off by default.", on: AGENTS.pr.close) { AGENTS.pr.close = $0 },
            SwitchRow("Agents can delete branches", note: "On by default. Only the branch of a merged or closed pull request.", on: AGENTS.pr.deleteBranch) { AGENTS.pr.deleteBranch = $0 },
            help,
        ]))
    }

    private func intakeAndPlanner(_ b: NSStackView) {
        let promptOpen = Self.intakePromptOpen
        let editPrompt = ActionButton(promptOpen ? "Close prompt" : "Edit prompt") { [weak self] in
            Self.intakePromptOpen.toggle()
            self?.reload()
        }
        let groomOpen = Self.groomPromptOpen
        let editGroom = ActionButton(groomOpen ? "Close Groom prompt" : "Edit Groom prompt") { [weak self] in
            Self.groomPromptOpen.toggle()
            self?.reload()
        }
        var rows: [NSView] = [
            SwitchRow("Enhance vague items", note: "Start Enhance for a new intake item with a short note.", on: AGENTS.enhanceVague) { AGENTS.enhanceVague = $0 },
            SwitchRow("Enhance in a scratch worktree", note: ".wt/enhance-<key>, not the main checkout", on: AGENTS.intakeScratch,
                      actions: [editPrompt, editGroom]) { AGENTS.intakeScratch = $0 },
        ]
        if promptOpen { rows.append(intakePrompt()) }
        if groomOpen { rows.append(groomPrompt()) }
        rows += plannerRows()
        b.addFull(section(.planner, rows))
        if Self.areasOpen, let pk = plannerKey { b.addFull(areasCard(pk)) }
        if !hasCloud {
            b.addFull(NSStackView(h: [PlannerCard.cloudMark(), NSTextField.text(
                "The Planner needs OverSire Cloud. It orders each queue lane, so that two items do not change the same code area at the same time.",
                size: 12, color: Palette.dim, lines: 2), Spacer()], spacing: 8))
        }
    }

    private func intakePrompt() -> NSView {
        promptBox(promptView, "Enhance prompt", value: AGENTS.intakePrompt, initial: AgentsConfig.defaultIntakePrompt, dirty: promptDirty,
                  help: "{{kind}}, {{key}}, {{title}}, {{url}} and {{text}} take the values of the item. {{#if vision}}…{{/if}} shows only with a value.") { [weak self] t in
            AGENTS.intakePrompt = t
            self?.promptDirty = false
        }
    }

    private func groomPrompt() -> NSView {
        promptBox(groomView, "Groom prompt", value: AGENTS.groomPrompt, initial: GroomPrompt.template, dirty: groomDirty,
                  help: "{{project}}, {{file}}, {{scope}} and {{staleDays}} take the values of the run. {{text}} gives the item count and the skipped items. {{#if vision}}…{{/if}} shows only with a value.") { [weak self] t in
            AGENTS.groomPrompt = t
            self?.groomDirty = false
        }
    }

    private func promptBox(_ view: NSTextView, _ label: String, value: String, initial: String, dirty: Bool, help: String,
                           set: @escaping (String) -> Void) -> NSView {
        if !dirty { view.string = value }
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.isRichText = false
        view.textColor = Palette.fg
        view.backgroundColor = Palette.raise
        view.delegate = self
        view.setAccessibilityLabel(label)
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 180).isActive = true
        let reset = ActionButton("Reset") { [weak self] in
            set(initial)
            saveConfig()
            self?.reload()
        }
        reset.setAccessibilityLabel("Reset the \(label.lowercased())")
        let save = ActionButton("Save", style: .primary) { [weak self] in
            set(view.string)
            saveConfig()
            self?.reload()
        }
        let v = NSStackView(v: [], spacing: 8)
        if !value.contains(EnhanceResult.fence) {
            v.addFull(NSTextField.text("This prompt has no \(EnhanceResult.fence) block. OverSire reads the result from it. Reset the prompt or add the block.",
                                       size: 12, color: Palette.bad, lines: 2))
        }
        v.addFull(scroll)
        v.addFull(NSStackView(h: [NSTextField.text(help, size: 11.5, color: Palette.dim, lines: 2), Spacer(), reset, save], spacing: 8))
        return Padded(v)
    }

    private var plannerKey: String? {
        let projects = data.projectStore.tracked
        return projects.first { $0.ref.storeKey == plannerProject }?.ref.storeKey ?? projects.first?.ref.storeKey
    }

    private func plannerRows() -> [NSView] {
        let projects = data.projectStore.tracked
        guard let pk = plannerKey else { return [Padded(EmptyNote("Track a project first.", symbol: "folder"))] }
        let book = data.planner
        let s = book.settings(pk)
        let p = projects.first { $0.ref.storeKey == pk }
        let pick = MenuChip(p?.identifier ?? pk, symbol: "folder") { [weak self] in
            projects.map { p in ClosureItem(p.title) { self?.plannerProject = p.ref.storeKey; self?.reload() } }
        }
        pick.setAccessibilityLabel("Planner project")
        let modes: [PlannerSettings.Mode] = [.off, .hourly, .live]
        let modeNote: String
        switch s.mode {
        case .off: modeNote = "Off: no plan changes. The queue still holds items whose area is busy."
        case .live: modeNote = "Live: a check about 2 minutes after a change."
        default: modeNote = "Hourly: at most one check each hour. A held item gets a check at once."
        }
        let n = book.catalog(pk).areas.count
        let areas = ActionButton(Self.areasOpen ? "Close areas" : "Areas") { [weak self] in
            Self.areasOpen.toggle()
            self?.reload()
        }
        let shared: [PlannerSettings.SharedFeature] = [.serial, .parallel]
        let mode = Segmented(["Off", "Hourly", "Live"], selected: modes.firstIndex(of: s.mode) ?? 1, label: "Planner") { i in book.update(pk) { $0.mode = modes[i] } }
        mode.toolTip = modeNote
        return [
            Row([TwoLine("Planner", "\(p?.identifier ?? pk) · \(n == 1 ? "1 area" : "\(n) areas")"), Spacer(), pick, mode, areas], height: 52, label: "Planner"),
            FieldRow("Feature areas", note: "Core areas are always one at a time.",
                     Segmented(["One at a time", "Allow two at once"], selected: shared.firstIndex(of: s.sharedFeature) ?? 0, label: "Feature areas") { i in
                book.update(pk) { $0.sharedFeature = shared[i] }
            }),
        ]
    }

    private func areasCard(_ pk: String) -> NSView {
        let book = data.planner
        let catalog = book.catalog(pk)
        let add = ActionButton("Add area…", symbol: "plus") { [weak self] in self?.addArea(pk) }
        let scan = ActionButton("Scan imports", symbol: "arrow.triangle.branch") { [weak self] in self?.app?.scanImportGraphs(force: true) }
        scan.toolTip = "Read the imports of the repo and propose areas. Only paths go to the cloud."
        scan.isEnabled = hasCloud
        let rows: [NSView] = catalog.areas.map { a in
            let rules = a.rules.map { $0.source == .user ? $0.glob : "\($0.glob) (\($0.source.rawValue))" }.joined(separator: ", ")
            let kind = MenuChip(a.kind.isCore ? "◆ Core" : "◇ Feature") {
                [(AreaKind.core, "◆ Core"), (.feature, "◇ Feature")].map { k, t in
                    ClosureItem(t) { book.update(catalog: pk) { c in if let i = c.areas.firstIndex(where: { $0.name == a.name }) { c.areas[i].kind = k } } }
                }
            }
            kind.setAccessibilityLabel("Kind of \(a.name)")
            var views: [NSView] = [TwoLine(a.name, rules.isEmpty ? "No path rules" : rules, weight: .medium), Spacer()]
            if a.proposed {
                views += [NSTextField.text("From the import graph", size: 11.5, color: Palette.dim), kind,
                          ActionButton("Accept") { book.update(catalog: pk) { c in if let i = c.areas.firstIndex(where: { $0.name == a.name }) { c.areas[i].proposed = false } } },
                          ActionButton("Dismiss") { book.update(catalog: pk) { c in c.areas.removeAll { $0.name == a.name } } }]
            } else {
                views += [kind, ActionButton("Rules…") { [weak self] in self?.editRules(pk, a) }]
            }
            return Row(views, height: 52, label: "\(a.name), \(a.kind.isCore ? "core" : "feature")\(a.proposed ? ", proposed" : ""). \(rules)")
        }
        let v = NSStackView(v: [SectionTitle("Areas", count: catalog.areas.count, action: NSStackView(h: [scan, add], spacing: 6))], spacing: 6)
        let c = ListCard()
        rows.forEach { c.add($0) }
        if rows.isEmpty { c.add(EmptyNote("No areas yet. The Planner proposes areas from the import graph of the repos.", symbol: "square.dashed")) }
        v.addFull(c)
        v.addFull(NSTextField.text("A path rule is a glob: * is one part of a path, ** is any number of parts. Your rules win over learned and graph rules.",
                                   size: 11.5, color: Palette.dim, lines: 2))
        return v
    }

    private func addArea(_ pk: String) {
        let name = NSTextField(frame: NSRect(x: 0, y: 30, width: 300, height: 24))
        name.placeholderString = "status-page"
        let globs = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        globs.placeholderString = "Sources/OverSireApp/status_*.swift"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 54))
        box.addSubview(name)
        box.addSubview(globs)
        let r = AlertConfirm.run(.init(title: "New area", info: "An area has lower-case letters, digits and hyphens. Use commas between the path rules.",
                                       buttons: ["Add", "Cancel"], accessory: box, focus: name))
        guard r.button == 0, let n = ItemAreas.clean([name.stringValue]).first else { return }
        let rules = globs.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { AreaRule(glob: $0, source: .user) }
        data.planner.update(catalog: pk) { c in
            c.areas.removeAll { $0.name == n }
            c.areas.append(AreaDef(name: n, kind: .core, rules: rules))
        }
        reload()
    }

    private func editRules(_ pk: String, _ area: AreaDef) {
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        f.stringValue = area.rules.filter { $0.source == .user }.map(\.glob).joined(separator: ", ")
        let r = AlertConfirm.run(.init(title: "Path rules of \(area.name)", info: "Use commas between the rules. Learned and graph rules stay.",
                                       buttons: ["Save", "Cancel"], accessory: f, focus: f))
        guard r.button == 0 else { return }
        let user = f.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { AreaRule(glob: $0, source: .user) }
        data.planner.update(catalog: pk) { c in
            guard let i = c.areas.firstIndex(where: { $0.name == area.name }) else { return }
            c.areas[i].rules = user + c.areas[i].rules.filter { $0.source != .user }
        }
        reload()
    }

}
