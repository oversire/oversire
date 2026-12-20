import Cocoa
import OverSireCore

/// The state of Settings › Agents › Approvals. The home daemon keeps the settings and the counts.
/// Use it on the main thread.
@MainActor
final class ApprovalsModel {
    nonisolated static let changed = Notification.Name("ApprovalsModel.changed")
    /// The page reads again when the last read is older than this.
    static let stale: TimeInterval = 30

    enum State: Equatable {
        case loading, ready, noHome
        /// The home daemon has no Approvals. The text is its machine name.
        case oldDaemon(String)
        case failed(String)
    }

    private(set) var state: State = .loading
    private(set) var settings: ApprovalSettings?
    private(set) var activity: ApprovalActivity?
    /// The machine name of the home daemon.
    private(set) var home = "home"
    /// The home daemon can answer Keep going.
    private(set) var hasKeepGoing = false
    /// The text of the last change that did not save.
    private(set) var notice: String?
    private(set) var busy = false

    private let client: () -> DaemonClient?
    private let now: () -> Date
    private let calendar: Calendar
    private var triedAt: Date?
    private var tail: Task<Void, Never>?
    private var frozen = false

    init(client: @escaping () -> DaemonClient? = { (NSApp.delegate as? GHActionsBar)?.alertsHome() }, now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current) {
        self.client = client
        self.now = now
        self.calendar = calendar
    }

    var isDue: Bool { !frozen && !busy && triedAt.map { now().timeIntervalSince($0) >= Self.stale } ?? true }

    /// For `--uishots`: fixed data and no network call.
    func seed(_ state: State, settings: ApprovalSettings? = nil, activity: ApprovalActivity? = nil, home: String = "mini", keepGoing: Bool = true) {
        frozen = true
        self.state = state
        self.settings = settings
        self.activity = activity
        self.home = home
        hasKeepGoing = keepGoing
        notice = nil
        post()
    }

    func unfreeze() {
        frozen = false
        state = .loading
        settings = nil
        activity = nil
        triedAt = nil
        notice = nil
    }

    func load() async {
        guard !frozen, !busy else { return }
        busy = true
        triedAt = now()
        defer { busy = false; post() }
        guard let c = client() else {
            settings = nil
            activity = nil
            state = .noHome
            return
        }
        do {
            let me = try await c.whoami()
            home = me.machine.rawValue
            hasKeepGoing = me.has(DaemonInfo.keepGoing)
            guard me.has(DaemonInfo.approvals) else {
                settings = nil
                activity = nil
                state = .oldDaemon(home)
                return
            }
            async let s = c.approvalSettings()
            async let a = c.approvalActivity(since: calendar.startOfDay(for: now()), limit: Self.recentLimit)
            (settings, activity) = try await (s, a)
            state = .ready
        } catch ProviderError.notFound {
            settings = nil
            activity = nil
            state = .oldDaemon(home)
        } catch {
            state = .failed(Self.why(error, home: home))
        }
    }

    static let recentLimit = 5

    /// Saves one edit. A change that comes while another one runs waits for it.
    /// On a conflict, the edit applies again to the settings of the daemon, one time.
    func change(_ edit: @escaping (inout ApprovalSettings) -> Void) async {
        let before = tail
        let task = Task { @MainActor in
            await before?.value
            await self.save(edit)
        }
        tail = task
        await task.value
    }

    private func save(_ edit: (inout ApprovalSettings) -> Void) async {
        guard let c = client(), var s = settings else { return }
        edit(&s)
        do {
            settings = try await c.setApprovalSettings(s)
            notice = nil
        } catch let conflict as ApprovalConflict {
            guard var current = conflict.current else { return await failed("Changed on \(home). Look again.") }
            edit(&current)
            do {
                settings = try await c.setApprovalSettings(current)
                notice = nil
            } catch let again as ApprovalConflict {
                settings = again.current ?? settings
                await failed("Changed on \(home). Look again.")
            } catch {
                await failed(Self.why(error, home: home))
            }
        } catch {
            await failed(Self.why(error, home: home))
        }
        post()
    }

    /// Shows the text, then reads the daemon, so the page shows what the daemon has.
    private func failed(_ text: String) async {
        await load()
        notice = text
    }

    /// Saves the reply of Keep going. False: the text is empty or has a line break, and nothing was sent.
    @discardableResult
    func setReply(_ text: String) async -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isNewline), t.count <= 500 else {
            notice = "The reply needs one line of text, up to 500 characters."
            post()
            return false
        }
        await change { $0.keepGoing.reply = t }
        return true
    }

    /// Saves the message for a resume after a usage limit.
    @discardableResult
    func setLimitText(_ text: String) async -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isNewline), t.count <= 500 else {
            notice = "The message needs one line of text, up to 500 characters."
            post()
            return false
        }
        await change { $0.setAfterLimit { $0.text = t } }
        return true
    }

    /// "used 41 times today", "not used today" or "off".
    func usedText(_ r: ApprovalRule) -> String {
        guard settings?.isOn(r) == true else { return "off" }
        let n = activity?.counts[r.rawValue] ?? 0
        return n == 0 ? "not used today" : n == 1 ? "used 1 time today" : "used \(n) times today"
    }

    /// The rows of Recent, newest first.
    var recent: [RecentRow] { (activity?.recent ?? []).compactMap(Self.row).prefix(Self.recentLimit).map { $0 } }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: self) }

    private static func why(_ error: Error, home: String) -> String {
        switch error {
        case ProviderError.transport: return "The home daemon on \(home) does not answer."
        case let e as ProviderError: return e.message
        default: return error.localizedDescription
        }
    }

    // MARK: Recent

    /// nil: the event is not an approval or a Keep going row.
    static func row(_ e: Event) -> RecentRow? {
        let payload = e.payload ?? [:]
        func text(_ k: String) -> String? { if case .string(let s)? = payload[k] { return s } else { return nil } }
        func number(_ k: String) -> Int? { if case .int(let n)? = payload[k] { return n } else { return nil } }
        let who = e.item ?? e.repo.map { String($0.split(separator: "/").last ?? "") }.flatMap { $0.isEmpty ? nil : $0 }
        let at = clockFmt.string(from: e.at)
        let quoted = text("question").map { "\"\($0)\"" }
        switch e.kind.rawValue {
        case "approval.allowed":
            let rule = text("rule").flatMap(ApprovalRule.init(rawValue:)).map { "rule \"\($0.title)\"" }
            let why = [who, text("agentType") == nil ? nil : "helper agent", rule].compactMap { $0 }.joined(separator: " · ")
            return RecentRow(at: at, what: .allowed, text: text("input") ?? e.summary, why: why)
        case "approval.held":
            let why = [who, "on the Always ask me list"].compactMap { $0 }.joined(separator: " · ")
            return RecentRow(at: at, what: .askedYou, text: text("input") ?? e.summary, why: why)
        case "keepgoing.answered":
            let n = number("inRow"), limit = number("limit") ?? 0
            let row = n.map { limit > 0 ? "\($0) of \(limit) in a row" : "\($0) in a row" }
            let said = [quoted, text("reply")].compactMap { $0 }.joined(separator: " → ")
            return RecentRow(at: at, what: .answered, text: said.isEmpty ? e.summary : said,
                             why: [who, "Keep going", row].compactMap { $0 }.joined(separator: " · "))
        case "keepgoing.skipped":
            return RecentRow(at: at, what: .notAnswered, text: quoted ?? e.summary,
                             why: [who, skipText(text("reason"))].compactMap { $0 }.joined(separator: " · "))
        default:
            return nil
        }
    }

    private static func skipText(_ reason: String?) -> String {
        switch reason {
        case "notGoOn": return "not a go on question · waits for you"
        case "choice": return "a choice, not a go on question · waits for you"
        case "options": return "a question with options · waits for you"
        case "inquiry": return "a reply to your question · waits for you"
        case "notAnswerable": return "cannot send to this session · waits for you"
        case "held": return "you pressed Wait for me · waits for you"
        case "limit": return "Keep going is at its limit · waits for you"
        case "failed": return "the reply did not go through · waits for you"
        default: return "waits for you"
        }
    }
}

/// One line of the Recent section.
struct RecentRow: Equatable {
    enum What: Equatable {
        case allowed, askedYou, answered, notAnswered

        var word: String {
            switch self {
            case .allowed: return "ALLOWED"
            case .askedYou: return "ASKED YOU"
            case .answered: return "ANSWERED"
            case .notAnswered: return "NOT ANSWERED"
            }
        }

        /// A shape and a word go with the color.
        var tone: Tone {
            switch self {
            case .allowed: return Tone(symbol: "checkmark.circle.fill", color: Palette.ok, word: "Allowed")
            case .askedYou: return Tone(symbol: "hand.raised.fill", color: Palette.warn, word: "Asked you")
            case .answered: return Tone(symbol: "arrow.turn.down.right", color: Palette.acc, word: "Answered")
            case .notAnswered: return Tone(symbol: "minus.circle", color: Palette.mut, word: "Not answered")
            }
        }
    }

    var at: String
    var what: What
    var text: String
    var why: String
}

extension ApprovalRule {
    /// The tool pill of the rule row.
    var tool: String { self == .worktreeEdits ? "Edit · Write" : "Bash" }

    var place: String {
        switch self {
        case .worktreeBash, .worktreeEdits: return "Sessions in .wt/… folders, all projects"
        case .testsBuilds: return "All sessions · swift test, go test, npm test, ./build.sh"
        case .allBash: return "All sessions, all folders"
        }
    }
}

extension AskGroup {
    var examples: String {
        switch self {
        case .push: return "git push, gh release, a pushed tag, npm publish"
        case .deploy: return "npm run deploy, wrangler deploy, terraform apply"
        case .merge: return "oversire review merge, gh pr merge"
        case .deleteWork: return "rm outside the session folder, git reset --hard, git clean"
        case .system: return "sudo, brew install, launchctl"
        case .secrets: return ".env files, Keychain reads, bw-inject, infisical"
        }
    }
}

extension ApprovalSettings {
    mutating func set(_ r: ApprovalRule, _ on: Bool) {
        switch r {
        case .worktreeBash: rules.worktreeBash = on
        case .worktreeEdits: rules.worktreeEdits = on
        case .testsBuilds: rules.testsBuilds = on
        case .allBash: rules.allBash = on
        }
    }

    mutating func ask(_ g: AskGroup, _ on: Bool) {
        switch g {
        case .push: alwaysAsk.push = on
        case .deploy: alwaysAsk.deploy = on
        case .merge: alwaysAsk.merge = on
        case .deleteWork: alwaysAsk.deleteWork = on
        case .system: alwaysAsk.system = on
        case .secrets: alwaysAsk.secrets = on
        }
    }

    mutating func setAfterLimit(_ edit: (inout AfterLimit) -> Void) {
        var a = limitResume
        edit(&a)
        afterLimit = a
    }
}

@MainActor let APPROVALS = ApprovalsModel()

// MARK: Page

/// A rule of Auto-approve: the tool, the title, the place and the use today, then the switch.
final class ApprovalRuleRow: Row {
    init(_ rule: ApprovalRule, used: String, on: Bool, _ flip: @escaping (Bool) -> Void) {
        let sw = ClosureSwitch(on: on, label: rule.title, flip)
        let pill = Chiplet(rule.tool)
        pill.keyFocus = false
        let text = TwoLine(rule.title, "\(rule.place) · \(used)", titleSize: 13)
        super.init([pill, text, Spacer(), sw], height: 52, label: "\(rule.title), \(used)")
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// A small switch that calls a closure.
final class ClosureSwitch: NSSwitch {
    private let flip: (Bool) -> Void

    init(on: Bool, label: String, _ flip: @escaping (Bool) -> Void) {
        self.flip = flip
        super.init(frame: .zero)
        state = on ? .on : .off
        controlSize = .small
        setAccessibilityLabel(label)
        target = self
        action = #selector(changed)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed() { flip(state == .on) }
}

/// One line of Recent: the time, a word with a shape, the text and the reason.
final class RecentRowView: Row {
    private let command: NSTextField
    private let why: NSTextField

    init(_ r: RecentRow) {
        let when = NSTextField.text(r.at, size: 12, color: Palette.dim, mono: true)
        when.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let tone = r.what.tone
        let what = NSStackView(h: [Glyph(tone, size: 11), NSTextField.text(r.what.word, size: 11, weight: .bold, color: tone.color)], spacing: 4)
        what.widthAnchor.constraint(equalToConstant: 118).isActive = true
        command = NSTextField.text(r.text, size: 12.5, lines: 2, mono: true)
        why = NSTextField.text(r.why, size: 12, color: Palette.mut, lines: 2)
        let text = NSStackView(v: [command, why], spacing: 2)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        text.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        super.init([when, what, text], height: 52, label: "\(r.what.tone.word), \(r.at), \(r.text), \(r.why)")
        stack.alignment = .top
        text.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    // Wrap at the width that the text column really has.
    override func layout() {
        super.layout()
        let w = max(0, bounds.width - 2 * 14 - 44 - 118 - 2 * 10)
        if command.preferredMaxLayoutWidth != w {
            command.preferredMaxLayoutWidth = w
            why.preferredMaxLayoutWidth = w
            invalidateIntrinsicContentSize()
        }
    }
}

extension SettingsPage {
    func approvals(_ b: NSStackView) {
        let m = APPROVALS
        b.addArrangedSubview(AlertsWatch(ApprovalsModel.changed) { [weak self] in self?.reloadSoon() })
        if m.isDue { Task { await m.load() } }
        b.addFull(NSTextField.text("The home daemon keeps the rules, so they apply to the sessions on all your Macs.", size: 12, color: Palette.dim, lines: 2))
        switch m.state {
        case .loading:
            let spin = Spinner()
            spin.isHidden = false
            let card = ListCard()
            card.add(Row([spin, NSTextField.text("Reading the approval settings…", size: 12.5, color: Palette.dim), Spacer()], height: 44,
                         label: "Reading the approval settings"))
            b.addFull(card)
        case .noHome:
            b.addFull(Banner(.idle, title: "Approvals need the OverSire daemon.",
                             body: "The home daemon keeps the rules. It does not answer, or this Mac has no daemon.",
                             actions: [ActionButton("Machines ›") { [weak self] in self?.go(.settings(.machines)) }]))
        case .oldDaemon(let home):
            b.addFull(Banner(.warning, title: "Update the daemon on \(home) to use Approvals.",
                             body: "The home daemon does not know approvals yet. Update oversire on \(home), then open this page again."))
        case .failed(let text):
            b.addFull(Banner(.warning, title: "The approval settings did not load", body: text,
                             actions: [ActionButton("Try again") { Task { await APPROVALS.load() } }]))
        case .ready:
            guard let s = m.settings else { return }
            if let n = m.notice { b.addFull(Banner(.warning, title: "Not saved", body: n)) }
            autoApprove(b, s, m)
            alwaysAsk(b, s)
            keepGoing(b, s, m)
            afterLimit(b, s, m)
            recent(b, m)
        }
    }

    private func save(_ edit: @escaping (inout ApprovalSettings) -> Void) {
        Task { await APPROVALS.change(edit) }
    }

    private func autoApprove(_ b: NSStackView, _ s: ApprovalSettings, _ m: ApprovalsModel) {
        let master = SwitchRow("Approve tool calls by rule",
                               note: "When a request matches a rule, OverSire answers Yes at once. The prompt does not show and no alert goes out. Works for helper agents too.",
                               noteLines: 2, on: s.autoApprove, saves: false) { [weak self] on in self?.save { $0.autoApprove = on } }
        let rules = ApprovalRule.allCases.map { r in
            ApprovalRuleRow(r, used: m.usedText(r), on: s.isOn(r)) { [weak self] on in self?.save { $0.set(r, on) } } as NSView
        }
        rules.forEach { $0.alphaValue = s.autoApprove ? 1 : 0.5 }
        b.addFull(approvalSection(.approvals, title: "Auto-approve", tags: ["NEW"], [master] + rules))
    }

    private func alwaysAsk(_ b: NSStackView, _ s: ApprovalSettings) {
        let intro = Padded(NSTextField.text("A command in a group that is on always waits for you, also when a rule or Keep going matches. It gets a normal alert after the delay.",
                                            size: 12, color: Palette.mut, lines: 3), vertical: 10)
        let groups = AskGroup.allCases.map { g in
            SwitchRow(g.title, note: g.examples, noteLines: 2, on: s.asks(g), saves: false) { [weak self] on in self?.save { $0.ask(g, on) } } as NSView
        }
        b.addFull(approvalSection(.alwaysAsk, title: "Always ask me", [intro] + groups))
    }

    private func keepGoing(_ b: NSStackView, _ s: ApprovalSettings, _ m: ApprovalsModel) {
        guard m.hasKeepGoing else {
            b.addFull(approvalSection(.keepGoing, title: "Keep going", tags: ["NEW"], [
                Banner(.warning, title: "Update the daemon on \(m.home) to use Keep going.")]))
            return
        }
        let k = s.keepGoing
        let master = SwitchRow("Answer \"go on\" questions for me",
                               note: "Some turns end with a yes or no question, such as \"Shall I run the full tests now?\". If you do not answer in time, OverSire answers for you.",
                               noteLines: 2, on: k.on, saves: false) { [weak self] on in self?.save { $0.keepGoing.on = on } }

        let delays = [(0, "At once"), (120, "2 min"), (300, "5 min"), (600, "10 min")]
        let after = Segmented(delays.map(\.1), selected: delays.firstIndex { $0.0 == k.afterSec } ?? 1, label: "Answer after", saves: false) { [weak self] i in
            self?.save { $0.keepGoing.afterSec = delays[i].0 }
        }
        let limits = [(1, "1"), (3, "3"), (5, "5"), (0, "No limit")]
        let stop = Segmented(limits.map(\.1), selected: limits.firstIndex { $0.0 == k.limit } ?? 1, label: "Stop after", saves: false) { [weak self] i in
            self?.save { $0.keepGoing.limit = limits[i].0 }
        }
        let reply = TextInput(k.reply, placeholder: "Yes, continue.", label: "Reply text") { v in
            Task { await APPROVALS.setReply(v) }
        }
        reply.widthAnchor.constraint(equalToConstant: 240).isActive = true

        let info = Row([Glyph("info.circle", color: Palette.mut, size: 13),
                        NSTextField.text("Only a yes or no question about going on gets this answer. A question with options, a choice between two plans, or a request for facts still waits for you. OverSire uses fixed phrases such as \"Shall I\", \"Do you want me to\" and \"Should I go on\".",
                                         size: 11.5, color: Palette.mut, lines: 4)], height: 64, label: "How Keep going picks a question")
        info.stack.alignment = .top
        let rows: [NSView] = [
            FieldRow("Answer after", note: "You have this time to answer first.", after),
            FieldRow("Reply", note: "OverSire sends this text as your next message.", reply),
            FieldRow("Stop after", note: "Answers in a row for one session. Then the session waits for you, and the alert goes out.", stop),
            info,
        ]
        rows.forEach { $0.alphaValue = k.on ? 1 : 0.5 }
        b.addFull(approvalSection(.keepGoing, title: "Keep going", tags: ["NEW"], [master] + rows))
    }

    private func afterLimit(_ b: NSStackView, _ s: ApprovalSettings, _ m: ApprovalsModel) {
        let k = s.limitResume
        let master = SwitchRow("Resume after a usage limit",
                               note: "When a session stops at a usage limit of its provider, OverSire sends a message after the reset.",
                               noteLines: 2, on: k.on, saves: false) { [weak self] on in self?.save { $0.setAfterLimit { $0.on = on } } }
        let waits = [(30, "30 s"), (60, "1 min"), (300, "5 min")]
        let wait = Segmented(waits.map(\.1), selected: waits.firstIndex { $0.0 == k.waitSec } ?? 1, label: "Wait after the reset", saves: false) { [weak self] i in
            self?.save { $0.setAfterLimit { $0.waitSec = waits[i].0 } }
        }
        let caps = [(1, "1"), (3, "3"), (5, "5")]
        let stop = Segmented(caps.map(\.1), selected: caps.firstIndex { $0.0 == k.cap } ?? 1, label: "Stop after", saves: false) { [weak self] i in
            self?.save { $0.setAfterLimit { $0.cap = caps[i].0 } }
        }
        let message = TextInput(k.text, placeholder: "continue", label: "Message") { v in
            Task { await APPROVALS.setLimitText(v) }
        }
        message.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let rows: [NSView] = [
            FieldRow("Wait after the reset", note: "The time after the reset before OverSire sends the message.", wait),
            FieldRow("Message", note: "OverSire sends this text to the session.", message),
            FieldRow("Stop after", note: "Resumes in a row for one session. Then you resume it by hand.", stop),
        ]
        rows.forEach { $0.alphaValue = k.on ? 1 : 0.5 }
        b.addFull(approvalSection(.afterLimit, title: "Resume after a usage limit", [master] + rows))
    }

    private func recent(_ b: NSStackView, _ m: ApprovalsModel) {
        var rows: [NSView] = m.recent.map { RecentRowView($0) }
        if rows.isEmpty { rows = [EmptyNote("Nothing yet today.", symbol: "clock")] }
        rows.append(Row([NSTextField.text("Show all in the Activity log", size: 12, color: Palette.acc)], height: 34, label: "Show all in the Activity log") { [weak self] in
            self?.go(.activity)
        })
        b.addFull(approvalSection(nil, title: "Recent", rows))
    }

    /// A section with its own head: the title and a NEW tag.
    private func approvalSection(_ anchor: SettingsAnchor?, title: String, tags: [String] = [], _ rows: [NSView]) -> NSView {
        alertSection(anchor, title: title, tags: tags, rows)
    }
}
