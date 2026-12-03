import Cocoa
import OverSireCore

/// The `finding.actions` row of the finding detail.
enum FindingButtons {
    enum Action: Equatable {
        case fix, ask, makeItem, copy, ignore, openMap
        case openItem(String)
        case openURL(String)
    }

    /// "OVERSIRE-412 · Fix runbook · step 2 of 4". Nil without an item.
    static func progress(_ f: VerifyFinding, run: RunbookRun?) -> String? {
        guard let key = f.item else { return nil }
        guard let run, run.item.key == key else { return key }
        var text = "\(key) · \(run.runbook.name) runbook"
        if let cur = run.current, let i = run.runbook.steps.firstIndex(where: { $0.id == cur }) {
            text += " · step \(i + 1) of \(run.runbook.steps.count)"
        } else if !run.state.isOpen {
            text += " · \(run.state.rawValue)"
        }
        return text
    }

    /// The fix buttons, or the links of an `inProgress` finding.
    /// The row wraps in a narrow detail. It never makes the page wider.
    static func row(_ f: VerifyFinding, run: RunbookRun?, act: @escaping (Action) -> Void) -> NSView {
        var views: [NSView] = []
        if f.state == .inProgress {
            if let text = progress(f, run: run), let key = f.item {
                let chip = Chiplet(text, symbol: "arrow.triangle.branch", color: Palette.acc) { act(.openItem(key)) }
                chip.setAccessibilityLabel("Open \(text)")
                views.append(chip)
            }
            if let pr = f.pr {
                let chip = Chiplet("Pull request", symbol: "arrow.up.right.square", color: Palette.acc) { act(.openURL(pr)) }
                chip.setAccessibilityLabel("Open the pull request")
                views.append(chip)
            }
            if let key = f.item { views.append(ActionButton("Open item", style: .primary) { act(.openItem(key)) }) }
            views.append(ActionButton("Ask the assistant") { act(.ask) })
        } else {
            let primary = f.fix == .mapChange ? ActionButton("Open the test map", style: .primary) { act(.openMap) }
                : ActionButton("Fix in a session", style: .primary) { act(.fix) }
            primary.keyEquivalent = "\r"
            primary.keyEquivalentModifierMask = [.command]
            primary.toolTip = "⌘Return"
            views += [primary, ActionButton("Ask the assistant") { act(.ask) }]
            if [.new, .open].contains(f.state) { views.append(ActionButton("Make item only") { act(.makeItem) }) }
            views.append(ActionButton("Copy prompt") { act(.copy) })
            if f.state != .ignored { views.append(ActionButton("Ignore…") { act(.ignore) }) }
        }
        let row = Wrap(views)
        // The card keeps its own height next to a longer list.
        row.setContentHuggingPriority(.required, for: .vertical)
        row.identifier = NSUserInterfaceItemIdentifier(InsightsFindings.actionsID)
        row.setAccessibilityIdentifier(InsightsFindings.actionsID)
        return row
    }
}

/// Asks for the reason and the time of an Ignore. Return confirms, Escape cancels.
final class IgnoreFindingSheet: NSViewController, NSTextFieldDelegate {
    static let days = [30, nil] as [Int?]

    let finding: VerifyFinding
    let reason = NSTextField()
    let period = NSPopUpButton(frame: .zero, pullsDown: false)
    private(set) var ignoreButton: ActionButton!
    private let done: (_ reason: String, _ days: Int?) -> Void

    init(_ f: VerifyFinding, done: @escaping (String, Int?) -> Void) {
        finding = f
        self.done = done
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField.text("Ignore “\(finding.title)”?", size: 15, weight: .semibold, lines: 2)
        let info = NSTextField.text("The detector does not show this finding again for the time that you choose.", size: 12.5, color: Palette.mut, lines: 0)
        reason.placeholderString = "Why? For example: the release must run long."
        reason.setAccessibilityLabel("Reason")
        reason.delegate = self
        period.addItems(withTitles: ["For 30 days", "Always"])
        period.setAccessibilityLabel("Time")
        let cancel = ActionButton("Cancel", key: "\u{1b}") { [weak self] in self?.close() }
        ignoreButton = ActionButton("Ignore", style: .primary, key: "\r") { [weak self] in self?.confirm() }
        ignoreButton.isEnabled = false
        let form = NSStackView(h: [NSTextField.text("Reason", size: 12.5, color: Palette.mut), reason], spacing: 10)
        let time = NSStackView(h: [NSTextField.text("Time", size: 12.5, color: Palette.mut), period, Spacer()], spacing: 10)
        let foot = NSStackView(h: [Spacer(), cancel, ignoreButton], spacing: 8)
        let stack = NSStackView(v: [title, info, form, time, foot], spacing: 12)
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 22, bottom: 22, right: 22)
        stack.widthAnchor.constraint(equalToConstant: 440).isActive = true
        reason.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        view = stack
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(reason)
    }

    var text: String { reason.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    func controlTextDidChange(_ obj: Notification) { ignoreButton.isEnabled = !text.isEmpty }

    func confirm() {
        guard !text.isEmpty else { return }
        let days = Self.days[max(0, period.indexOfSelectedItem)]
        close()
        done(text, days)
    }

    private func close() { presentingViewController?.dismiss(self) }
}

/// Runs the buttons of the finding detail with the sheets: the project choice, the Fix confirmation, Ignore and the errors.
@MainActor
final class FindingFlow {
    static let projectKey = "findingProject"

    let fixer: FindingFixer
    private weak var page: Page?
    var busy: Set<String> = []

    init(fixer: FindingFixer, page: Page) {
        self.fixer = fixer
        self.page = page
    }

    private var window: NSWindow? { page?.view.window }

    func run(_ a: FindingButtons.Action, _ f: VerifyFinding) {
        switch a {
        case .fix: project(for: f) { [weak self] p in self?.confirmFix(f, project: p) }
        case .makeItem: project(for: f) { [weak self] p in self?.work(f, "Make item") { _ = try await $0.makeItem(f, project: p) } }
        case .ask: (window?.windowController as? AppWindow)?.ask(about: f)
        case .copy: fixer.copyPrompt(f); UILog.write("Copy", "prompt of \(f.id)")
        case .ignore:
            let sheet = IgnoreFindingSheet(f) { [weak self] reason, days in
                self?.work(f, "Ignore") { try await $0.ignore(f, reason: reason, days: days) }
            }
            page?.presentAsSheet(sheet)
        case .openMap:
            guard let key = (try? fixer.snapshot(f, project: nil))?.summary.identifier else { tell(FindingFixError.noProject(f.repo), "Open the test map"); return }
            page?.go(.projectSettings(key, .tests))
        case .openItem(let key): page?.go(.item(key, .runbook))
        case .openURL(let s): URL(string: s).map { _ = NSWorkspace.shared.open($0) }
        }
    }

    /// The project of the repo, else the choice of the user, with the last choice selected.
    private func project(for f: VerifyFinding, _ go: @escaping (String) -> Void) {
        if let snap = try? fixer.snapshot(f, project: nil) { go(snap.summary.identifier); return }
        let all = fixer.data.projectStore.snapshots.values.map(\.summary.identifier).sorted()
        guard !all.isEmpty else { tell(FindingFixError.noProject(f.repo), "Fix the finding"); return }
        let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
        pop.addItems(withTitles: all)
        if let last = UserDefaults.standard.string(forKey: Self.projectKey) { pop.selectItem(withTitle: last) }
        pop.setAccessibilityLabel("Project")
        AlertConfirm.show(.init(title: "Which project gets the item?", info: "No project links \(f.repo).", buttons: ["Choose", "Cancel"],
                                accessory: pop, focus: pop), in: window) { ans in
            guard ans.button == 0, let p = pop.titleOfSelectedItem else { return }
            UserDefaults.standard.set(p, forKey: Self.projectKey)
            go(p)
        }
    }

    private func confirmFix(_ f: VerifyFinding, project: String) {
        guard let book = fixer.runbook() else { tell(FindingFixError.noFixRunbook, "Fix in a session"); return }
        let machine = fixer.starter.runtime()?.account.id ?? "the sessions machine"
        let info = "Project: \(project)\nRunbook: \(book.name), \(book.steps.count) steps\nMachine: \(machine)\nNew item: \(FindingText.itemTitle(f))"
        AlertConfirm.ask("Fix in a session?", info: info, button: "Start", in: window) { [weak self] in
            self?.work(f, "Fix in a session") { _ = try await $0.fixInSession(f, project: project) }
        }
    }

    private func work(_ f: VerifyFinding, _ what: String, _ body: @escaping (FindingFixer) async throws -> Void) {
        guard !busy.contains(f.id) else { return }
        busy.insert(f.id)
        page?.pageBusy = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do { try await body(self.fixer) } catch { self.tell(error, what) }
            self.busy.remove(f.id)
            self.page?.pageBusy = !self.busy.isEmpty
        }
    }

    private func tell(_ e: Error, _ what: String) {
        AlertConfirm.tell("\(what) did not work", info: RunbookActions.why(e), in: window)
    }
}
