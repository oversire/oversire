import Cocoa
import OverSireCore
import OverSireAI

// An API key field with Show and Hide. It commits on end editing only.
final class KeyField: NSStackView, NSTextFieldDelegate {
    private let secure = NSSecureTextField()
    private let plain = NSTextField()
    private let show = ActionButton("Show")
    private let commit: (String) -> Void

    init(_ value: String, label: String, _ commit: @escaping (String) -> Void) {
        self.commit = commit
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        for f in [secure, plain] {
            f.stringValue = value
            f.placeholderString = "Stored in the Keychain"
            f.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            f.delegate = self
            f.setAccessibilityLabel(label)
            f.widthAnchor.constraint(equalToConstant: 220).isActive = true
            addArrangedSubview(f)
        }
        plain.isHidden = true
        show.onClick = { [weak self] in self?.toggle() }
        show.setAccessibilityLabel("Show the API key")
        addArrangedSubview(show)
    }
    required init(coder: NSCoder) { fatalError() }

    private func toggle() {
        let showing = plain.isHidden
        (showing ? plain : secure).stringValue = (showing ? secure : plain).stringValue
        plain.isHidden = !showing
        secure.isHidden = showing
        show.title = showing ? "Hide" : "Show"
        show.setAccessibilityLabel(showing ? "Hide the API key" : "Show the API key")
    }

    func controlTextDidEndEditing(_ n: Notification) {
        guard let f = n.object as? NSTextField else { return }
        commit(f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// Settings › AI: the engine of the home daemon (agent CLI or API key), a Test for each, and the jobs that use AI. Each change saves at once.
// AI stays off until Test passes for the chosen engine.
extension SettingsPage {
    static var aiTesting = false
    static var aiTestResult: (ok: Bool, text: String)?
    static var cliTesting = false
    static var cliTestResult: (ok: Bool, text: String)?

    func ai(_ b: NSStackView) {
        Task { await AIHome.shared.refresh() }
        if !(AI_CFG.enabled && passed(AI_CFG.engine)) {
            b.addFull(Banner(.idle, title: "AI is off.",
                             body: "Pick the engine and press Test. The switches take effect when AI is on. The intake agent and flaky marks work without it."))
        }
        engine(b)
        if AI_CFG.engine == .localCLI { localCLI(b) }
        apiKey(b)
        useAIFor(b)
        let cloud = CloudAICard(cloudAIRecords)
        cloud.identifier = SettingsAnchor.cloudAI.id
        b.addFull(cloud)
    }

    private var aiKey: String { UIShots.aiKey ?? AIHome.shared.key() ?? "" }

    /// The Test passed for the engine. A client has no key, so the home tells it.
    private func passed(_ engine: AIEngineChoice) -> Bool {
        if MODE == .client { return AIHome.shared.status?.engines.contains { $0.id == engine.id && $0.ready } == true }
        return engine == .localCLI ? AI_CFG.cliVerifiedNow : AI_CFG.keyVerified(aiKey)
    }

    /// Saves a change of the AI settings here, then sends the changed engine settings to the home.
    private func saveAI(_ change: (inout AIConfig) -> Void) {
        let before = AI_CFG.engineValues
        change(&AI_CFG)
        saveConfig()
        let new = AI_CFG.engineValues.filter { before[$0.key] != $0.value }
        if new.isEmpty { return }
        Task { @MainActor in
            if let why = await AIHome.shared.send(new) { ClickToast.show(why, bad: true) }
        }
    }

    private func engine(_ b: NSStackView) {
        let cfg = AI_CFG
        let local = cfg.engine == .localCLI
        let pick = Segmented(["Local CLI · Free", "API key", "Cloud credits · Pro"], selected: local ? 0 : 1, label: "Engine") { [weak self] i in
            if i < 2 { self?.saveAI { $0.engine = i == 0 ? .localCLI : .apiKey } }
            self?.reloadSoon()
        }
        pick.setEnabled(false, forSegment: 2)
        pick.setToolTip("Later. Cloud credits need OverSire Cloud.", forSegment: 2)
        let verified = passed(cfg.engine)
        var rows: [NSView] = [
            FieldRow("Engine", note: local ? "Your coding agent CLI with its own login and plan." : "Your own endpoint and key.", pick),
            SwitchRow("Use AI", note: verified ? "Turn off to stop all AI jobs." : "Test must pass first.", on: cfg.enabled && verified, enabled: verified,
                      saves: false) { [weak self] on in
                self?.saveAI { $0.enabled = on }
                ChangeBus.shared.post(.config())
            },
        ]
        let extra = TextInput(cfg.extraContext, placeholder: "Titles start with a verb.", label: "Extra context", lines: 3) { [weak self] v in
            self?.saveAI { $0.extraContext = v }
        }
        let extraRow = NSStackView(v: [], spacing: 6)
        extraRow.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        extraRow.addArrangedSubview(NSTextField.text("Extra context", size: 13, weight: .medium))
        extraRow.addFull(extra)
        extraRow.addArrangedSubview(NSTextField.text("Sent with each request. For example: the product names and how titles start.", size: 11.5, color: Palette.dim))
        rows.append(extraRow)
        b.addFull(section(.engine, rows))
    }

    // The CLIs of the home, the model, the effort, the plan limits, the fallback and a Test.
    private func localCLI(_ b: NSStackView) {
        let home = AIHome.shared
        for name in [AIHome.clisChanged, AgentModelBook.changed, LimitsBook.changed] {
            b.addArrangedSubview(AlertsWatch(name) { [weak self] in self?.reloadWhenIdle() })
        }
        b.addFull(localCLICard())
        if home.clis == nil, home.clisError == nil { Task { await home.loadCLIs() } }
        if LIMITS.due(now: Date()) { LIMITS.refreshSoon() }
    }

    private func localCLICard() -> NSView {
        let home = AIHome.shared
        if MODE == .full, AI_CFG.cliHarness.isEmpty, let first = home.clis?.first(where: { $0.ready && $0.jobs }) {
            saveAI { $0.cliHarness = first.harness }
        }
        let cfg = AI_CFG
        let h = cfg.cliHarness
        let book = AgentModelBook.shared
        book.load(h)
        let changed: ((inout AIConfig) -> Void) -> Void = { [weak self] change in
            Self.cliTestResult = nil
            self?.saveAI(change)
            self?.reloadSoon()
        }
        var rows: [NSView] = [Padded(NSTextField.text(
            "The daemon runs your coding agent CLI. Each job runs with no tools, in an empty folder, and uses your own login and plan. "
                + "The text goes only to the vendor of that CLI. A call takes 4 to 10 s in the background.",
            size: 12, color: Palette.mut, lines: 3), vertical: 8)]
        if let why = home.clisError { rows.append(Padded(NSTextField.text(why, size: 12, color: Palette.warn, lines: 2), vertical: 8)) }
        rows.append(cliTable(h, pick: { name in
            guard name != AI_CFG.cliHarness else { return }
            changed {
                $0.cliHarness = name
                $0.cliModel = ""
            }
        }))

        let models = book.lists[h]?.models ?? []
        var ids = [""] + models.map(\.id)
        if !cfg.cliModel.isEmpty, !ids.contains(cfg.cliModel) { ids.append(cfg.cliModel) }
        let titles = ids.map { $0.isEmpty ? "Default of the CLI" : book.name($0, cli: h) }
        rows.append(FieldRow("Model", note: book.lists[h]?.warning ?? "From the model list of the CLI. Pick a small, fast model.",
                             PopUp(titles, selected: ids.firstIndex(of: cfg.cliModel) ?? 0, label: "Model") { [weak self] i in
            self?.saveAI { $0.cliModel = ids[i] }
        }))
        let efforts = ["", "low", "medium", "high"]
        rows.append(FieldRow("Effort", note: "For CLIs that have an effort level.",
                             PopUp(["Default", "Low", "Medium", "High"], selected: efforts.firstIndex(of: cfg.cliEffort) ?? 0, label: "Effort") { [weak self] i in
            self?.saveAI { $0.cliEffort = efforts[i] }
        }))
        rows.append(limitsRow(Self.account(h)?.limits))
        let fallbacks: [AIFallback] = [.apiKey, .wait, .skip]
        rows.append(FieldRow("If it fails", note: cfg.fallback == .apiKey && !passed(.apiKey)
                                ? "The API key has no passed Test, so the job is skipped. Each fallback goes to the log."
                                : "Wait tries once more after 2 min. Each fallback goes to the log.",
                             PopUp(["Use the API key", "Wait and try again", "Skip the job"], selected: fallbacks.firstIndex(of: cfg.fallback) ?? 0,
                                   label: "If it fails") { [weak self] i in
            self?.saveAI { $0.fallback = fallbacks[i] }
            self?.reloadSoon()
        }))
        rows.append(testRow(note: "Asks the CLI for one short answer.", testing: Self.cliTesting, result: Self.cliTestResult,
                            verified: passed(.localCLI), tested: !cfg.cliVerified.isEmpty, enabled: !h.isEmpty) { [weak self] in self?.runTest(.localCLI) })
        let again: NSView = home.detecting ? InlineSpinner("Detecting…")
            : ActionButton("Detect again", symbol: "arrow.clockwise") { Task { await home.loadCLIs(again: true) } }
        rows.append(Row([TwoLine("Detection", "The daemon finds each CLI on PATH and reads its login. Press after you install or log in.", lines: 2),
                         Spacer(), again], height: 52, label: "Detection"))
        return section(.localCLI, rows, title: MODE == .client ? "Agent CLIs on \(data.clientName)" : nil)
    }

    private func cliTable(_ selected: String, pick: @escaping (String) -> Void) -> NSView {
        let v = NSStackView(v: [], spacing: 0)
        let head = Row([NSTextField.text("CLI", size: 11, weight: .semibold, color: Palette.dim), NSTextField.text("VERSION", size: 11, weight: .semibold, color: Palette.dim),
                        NSTextField.text("LOGIN", size: 11, weight: .semibold, color: Palette.dim), NSTextField.text("PLAN", size: 11, weight: .semibold, color: Palette.dim),
                        Spacer()], height: 28)
        Self.columns(head)
        v.addFull(head)
        for c in AIHome.shared.clis ?? [] {
            let program = RuntimeConfig.program(c.harness)
            let login = Self.login(c)
            // A CLI that cannot do short jobs shows its reason in place of the plan.
            let plan = c.jobs ? NSTextField.text(Self.account(c.harness).map(Self.planText) ?? (c.ready ? "—" : ""), size: 12, color: Palette.mut)
                : NSTextField.text(c.detail ?? "", size: 11, color: Palette.dim, lines: 3)
            let row = Row([NSTextField.text(program, size: 12.5, weight: .medium, mono: true),
                           NSTextField.text(c.version.flatMap { v in v.split(separator: " ").first { $0.first?.isNumber == true }.map(String.init) } ?? "—", size: 12, color: Palette.mut, mono: true),
                           NSStackView(h: [Glyph(login.symbol, color: login.color, size: 11),
                                           TwoLine(login.text, login.hint, titleSize: 12, weight: .regular)], spacing: 5),
                           plan, Spacer()],
                          height: 46, label: [program, login.text, c.jobs ? nil : c.detail].compactMap { $0 }.joined(separator: ", "))
            Self.columns(row)
            if c.supported, c.jobs {
                row.selected = c.harness == selected
                row.onClick = { pick(c.harness) }
                row.toolTip = c.harness == selected ? "OverSire uses this CLI" : "Use this CLI"
            } else {
                row.alphaValue = 0.6
            }
            v.addFull(row)
        }
        if AIHome.shared.clis == nil, AIHome.shared.detecting { v.addFull(InlineSpinner("Detecting…")) }
        return v
    }

    private static func columns(_ r: Row) {
        for (v, w) in zip(r.stack.arrangedSubviews, [120, 80, 200, 250] as [CGFloat]) {
            v.widthAnchor.constraint(equalToConstant: w).isActive = true
        }
    }

    // A shape and a word for the login state. Color is not the only signal.
    private static func login(_ c: AICLI) -> (symbol: String, color: NSColor, text: String, hint: String?) {
        guard c.supported else {
            return c.version == nil ? ("circle", Palette.dim, "Not installed", nil)
                : ("exclamationmark.triangle.fill", Palette.warn, "Not available", "Update the CLI")
        }
        switch c.login {
        case "ok": return ("checkmark.circle.fill", Palette.ok, "Logged in", nil)
        case "missing": return ("exclamationmark.triangle.fill", Palette.warn, "Not logged in", "Run \(RuntimeConfig.program(c.harness)) once")
        default: return ("questionmark.circle", Palette.dim, "Login not known", "Test to check")
        }
    }

    /// The account of a CLI from the agent accounts of the home. The one of the home machine comes first.
    private static func account(_ harness: String) -> AgentAccount? {
        let page = LIMITS.page
        let all = page?.accounts.filter { $0.harness == harness } ?? []
        return all.first { a in page?.home.map(a.machines.contains) == true } ?? all.first
    }

    private static func planText(_ a: AgentAccount) -> String {
        let keys = Set(a.limits?.windows.map(\.key) ?? [])
        let windows = [(AgentLimitWindowKey.fiveHour, "5 h"), (.weekly, "weekly")].filter { keys.contains($0.0) }.map(\.1)
        let plan = a.plan.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
        let limits = windows.isEmpty ? "" : windows.joined(separator: " and ") + " limits"
        return [plan, limits].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func limitsRow(_ l: AgentLimits?) -> NSView {
        let steps = [70, 80, 90, 95]
        let pause = PopUp(steps.map { "\($0)%" }, selected: steps.firstIndex(of: AI_CFG.cliLimitPause) ?? 2, label: "Jobs pause above") { [weak self] i in
            self?.saveAI { $0.cliLimitPause = steps[i] }
        }
        var bars: [NSView] = []
        for w in (l?.windows ?? []).filter({ $0.key != .custom }).prefix(3) {
            let over = w.usedPercent >= Double(AI_CFG.cliLimitPause)
            bars.append(NSStackView(h: [NSTextField.text(w.title, size: 12, color: Palette.mut),
                                        UsageBar(w.usedPercent / 100, color: over ? Palette.warn : Palette.acc),
                                        NSTextField.text("\(Int(w.usedPercent))%" + (over ? " ▲" : ""), size: 12, color: over ? Palette.warn : Palette.mut, mono: true)],
                                    spacing: 6))
        }
        if bars.isEmpty { bars = [NSTextField.text("No limits read yet.", size: 12, color: Palette.dim)] }
        return Row([TwoLine("Plan limits", "Jobs pause above", lines: 2), Spacer()] + bars + [pause], height: 52, label: "Plan limits")
    }

    private func testRow(note: String, testing: Bool, result: (ok: Bool, text: String)?, verified: Bool, tested: Bool, enabled: Bool,
                         run: @escaping () -> Void) -> NSView {
        let test = ActionButton(testing ? "Testing…" : "Test", run)
        test.isEnabled = !testing && enabled
        let pill: Pill
        if testing { pill = Pill(.running, text: "Testing") }
        else if let r = result { pill = Pill(r.ok ? .ok : .bad, text: r.ok ? r.text : "Failed"); pill.toolTip = r.text }
        else if verified { pill = Pill(.ok, text: "Passed") }
        else { pill = Pill(.idle, text: tested ? "Changed · test again" : "Not tested") }
        return Row([TwoLine("Test", result.flatMap { $0.ok ? nil : $0.text } ?? note, lines: 2), Spacer(), pill, test], height: 52, label: "Test")
    }

    private func apiKey(_ b: NSStackView) {
        let cfg = AI_CFG
        let openai = cfg.format == .openai
        let changed: ((inout AIConfig) -> Void) -> Void = { [weak self] change in
            Self.aiTestResult = nil
            self?.saveAI(change)
            self?.reloadSoon()
        }
        let format = Segmented(["OpenAI compatible", "Anthropic"], selected: openai ? 0 : 1, label: "Format") { i in
            changed { $0.format = i == 1 ? .anthropic : .openai }
        }
        let urlHint = openai ? "https://api.openai.com/v1" : "https://api.anthropic.com"
        let url = TextInput(cfg.baseURL, placeholder: urlHint, label: "Endpoint", mono: true) { v in
            changed { $0.baseURL = v.trimmingCharacters(in: .whitespaces) }
        }
        let model = TextInput(cfg.model, placeholder: openai ? "gpt-5-mini" : "claude-haiku-5-5", label: "Model", mono: true) { v in
            changed { $0.model = v.trimmingCharacters(in: .whitespaces) }
        }
        for f in [url, model] { f.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        let key: NSView = MODE == .client
            ? NSTextField.text("The key is on \(data.clientName).", size: 12, color: Palette.mut)
            : KeyField(aiKey, label: "API key") { v in
                let old = AIClient.keyStore.get(AIClient.keyName) ?? ""
                if v.isEmpty { AIClient.keyStore.delete(AIClient.keyName) } else { AIClient.keyStore.set(AIClient.keyName, v) }
                changed { _ in }
                Task {
                    if v.isEmpty, !old.isEmpty { await AIHome.shared.removeKey() } else { await AIHome.shared.sendKey() }
                }
            }
        let base = cfg.baseURL.isEmpty ? urlHint : cfg.baseURL
        var rows: [NSView] = []
        if cfg.engine == .localCLI {
            rows.append(Padded(NSTextField.text("The fallback for Local CLI. A call takes 1 to 3 s and bills your key.", size: 12, color: Palette.mut, lines: 2), vertical: 8))
        }
        rows += [
            FieldRow("Format", format),
            FieldRow("Endpoint", note: "POST " + Self.endpoint(base, openai: openai), url),
            FieldRow("Model", model),
            FieldRow("API key", note: "The key stays in the Keychain.", key),
        ]
        if openai {
            let efforts = ["none", "minimal", "low", "medium", "high"]
            rows.append(FieldRow("Reasoning effort", PopUp(efforts, selected: efforts.firstIndex(of: cfg.effort) ?? efforts.firstIndex(of: "low") ?? 0,
                                                          label: "Reasoning effort") { [weak self] i in
                self?.saveAI { $0.effort = efforts[i] }
            }))
        } else {
            let tokens = TextInput("\(cfg.maxTokens)", placeholder: "1024", label: "Max tokens", mono: true) { v in
                changed { $0.maxTokens = min(32000, max(64, Int(v) ?? 1024)) }
            }
            tokens.widthAnchor.constraint(equalToConstant: 100).isActive = true
            rows.append(FieldRow("Max tokens", tokens))
        }
        rows.append(testRow(note: "Sends one short request to the endpoint.", testing: Self.aiTesting, result: Self.aiTestResult,
                            verified: passed(.apiKey), tested: !cfg.verified.isEmpty, enabled: !cfg.baseURL.isEmpty && !cfg.model.isEmpty) { [weak self] in
            self?.runTest(.apiKey)
        })
        b.addFull(section(.apiKey, rows))
    }

    // The URL that the daemon calls, for the note of the endpoint.
    private static func endpoint(_ base: String, openai: Bool) -> String {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        if openai { return b.hasSuffix("/chat/completions") ? b : b + "/chat/completions" }
        if b.hasSuffix("/v1/messages") { return b }
        return b + (b.hasSuffix("/v1") ? "/messages" : "/v1/messages")
    }

    // Sends the settings and the key to the home, then asks it to test the engine.
    private func runTest(_ engine: AIEngineChoice) {
        let local = engine == .localCLI
        if local { (Self.cliTesting, Self.cliTestResult) = (true, nil) } else { (Self.aiTesting, Self.aiTestResult) = (true, nil) }
        reload()
        let sent = AI_CFG
        let key = aiKey
        var tested = sent
        tested.engine = engine
        let done: (Result<TimeInterval, AIError>) -> Void = { [weak self] r in
            let result: (ok: Bool, text: String)
            switch r {
            case .success(let t):
                // A pass counts only for the values that were tested.
                let same = local ? tested.cliFingerprint == AI_CFG.cliFingerprint
                    : tested.fingerprint(key: key) == AI_CFG.fingerprint(key: self?.aiKey ?? "")
                if same {
                    self?.saveAI { c in
                        if (local ? c.cliVerified : c.verified).isEmpty, c.engine == engine { c.enabled = true }
                        if local { c.cliVerified = c.cliFingerprint } else { c.verified = c.fingerprint(key: key) }
                    }
                }
                result = (true, String(format: "Passed in %.1f s", t))
            case .failure(let e):
                self?.saveAI { if local { $0.cliVerified = "" } else { $0.verified = "" } }
                result = (false, e.message)
            }
            if local { (Self.cliTesting, Self.cliTestResult) = (false, result) } else { (Self.aiTesting, Self.aiTestResult) = (false, result) }
            if local { LIMITS.refreshSoon() }
            ChangeBus.shared.post(.config())
            self?.reload()
        }
        Task { @MainActor in
            if let why = await AIHome.shared.send(sent.engineValues) { return done(.failure(.unavailable(why))) }
            AIHome.shared.client(tested)?.test(done: done)
        }
    }

    private func useAIFor(_ b: NSStackView) {
        func card(_ title: String, _ rows: [NSView]) -> NSView {
            let c = ListCard()
            c.add(Row([NSTextField.text(title, size: 12.5, weight: .semibold, color: Palette.mut)], height: 34))
            rows.forEach { c.add($0) }
            return c
        }
        func sw(_ title: String, _ tip: String, _ on: Bool, _ flip: @escaping (Bool) -> Void) -> NSView {
            let r = SwitchRow(title, on: on, flip)
            r.toolTip = tip
            return r
        }
        let hour = MenuChip(String(format: "%02d:00", AI_CFG.digestHour), symbol: "sunrise") {
            (5...11).map { h in ClosureItem(String(format: "%02d:00", h)) { AI_CFG.digestHour = h; settingsChanged() } }
        }
        hour.setAccessibilityLabel("Digest time")
        let v = NSStackView(v: [SectionTitle("Use AI for")], spacing: 6)
        v.identifier = SettingsAnchor.use.id
        v.addFull(CardGrid([
            card("Sessions", [
                sw("Session status", "Read the history of a session at a turn end and after it goes quiet. Say where the work stands.", AI_CFG.agentChecks) { AI_CFG.agentChecks = $0 },
                sw("Intake agent", "Check intake items in an Orca terminal in plan mode. Needs Orca, not an AI key.", AI_CFG.intakeAgent) { AI_CFG.intakeAgent = $0 },
                sw("Session summary", "Summarize the session on the item page.", AI_CFG.sessionSummary) { AI_CFG.sessionSummary = $0 },
            ]),
            card("CI", [
                sw("Explain failures", "A short cause for a failed run that no session watches.", AI_CFG.ciExplain) { AI_CFG.ciExplain = $0 },
                sw("Flaky workflows", "Mark a workflow that failed and then passed on the same commit. Re-run its next failure once before the alert.", AI_CFG.flaky) { AI_CFG.flaky = $0 },
                sw("Morning digest", "A short digest on Home once a day.", AI_CFG.digest) { AI_CFG.digest = $0 },
                Row([NSTextField.text("Digest time", size: 13, weight: .medium), Spacer(), hour], height: 40, label: "Digest time"),
            ]),
            card("New items", [
                sw("Title and fields", "Write the title, then set Size, Priority and other single-select fields.", AI_CFG.titleAndFields) { AI_CFG.titleAndFields = $0 },
                sw("Tidy the text", "Rewrite a rough paste as a clear description.", AI_CFG.tidy) { AI_CFG.tidy = $0 },
                sw("Pick the project", "With ⌘N, choose the project from your tracked projects.", AI_CFG.pickProject) { AI_CFG.pickProject = $0 },
            ]),
        ], minWidth: 240))
        b.addFull(v)
    }
}
