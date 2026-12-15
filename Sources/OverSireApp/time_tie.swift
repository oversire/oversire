import Cocoa
import OverSireCore

// ─── Time › Tie to item (OVERSIRE-931) ───────────────────────────────────────
// The Not tied row of a Time tab offers "Tie to item…". The sheet lists the agents of the view with no item. The tie of each agent
// covers its first to its last span in the view, not the whole session. The home daemon keeps the tie and ties the time again.

enum TimeTie {
    struct Agent: Hashable {
        let session: String
        /// "main" or the subagent id.
        let agent: String
        let title: String
        let first: Date
        let last: Date
        let activeMs: Int
    }

    /// The agents of the page with most of their time not tied, the largest time first.
    static func agents(_ p: AgentTimePage) -> [Agent] {
        let names = TimeFigures.titles(p)
        return p.agents.filter { ($0.item ?? "").isEmpty && $0.time.active > 0 }.enumerated()
            .map { i, a in
                (i, Agent(session: a.session, agent: a.subagent ?? AgentTimeQuery.main, title: names[TimeFigures.laneID(a.session, a.subagent)] ?? "Agent",
                          first: a.first, last: a.last, activeMs: a.time.active))
            }
            .sorted { $0.1.activeMs != $1.1.activeMs ? $0.1.activeMs > $1.1.activeMs : $0.0 < $1.0 }.map(\.1)
    }

    /// The epic itself first, then the members. A key shows once.
    static func choices(epicKey: String?, members: [(key: String, title: String)]) -> [(key: String, title: String)] {
        var seen = Set<String>()
        var out: [(key: String, title: String)] = []
        for c in (epicKey.map { [(key: $0, title: EpicTime.epicTitle)] } ?? []) + members where !c.key.isEmpty && seen.insert(c.key.uppercased()).inserted {
            out.append((c.key.uppercased(), c.title))
        }
        return out
    }

    static func requests(_ agents: [Agent], item: String) -> [AgentSpanTieRequest] {
        agents.map { AgentSpanTieRequest(item: item.uppercased(), session: $0.session, agent: $0.agent, since: $0.first, until: $0.last) }
    }

    /// The key at the start of a choice or of a typed text: "OVERSIRE-12  Title" gives "OVERSIRE-12".
    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map { String($0).uppercased() } ?? ""
    }

    /// The text of a failed tie.
    static func why(_ e: Error) -> String {
        if case ProviderError.notFound = e { return "The home daemon does not tie agent time yet. Update oversire on home." }
        return DaemonClient.reason(e)
    }
}

/// Ties the checked agents to one item. Return ties, Escape cancels.
final class TimeTieSheet: NSViewController {
    static let title = "Tie agent time to an item"

    let agents: [TimeTie.Agent]
    let choices: [(key: String, title: String)]
    let item = NSComboBox()
    private(set) var boxes: [NSButton] = []
    private(set) var tieButton: ActionButton!
    private let tie: ([AgentSpanTieRequest]) async throws -> [AgentSpanTieResult]
    private let done: ([AgentSpanTieResult]) -> Void
    private let status = NSTextField.text("", size: 12, color: Palette.dim)
    private let errorText = NSTextField.text("", size: 12, weight: .medium, color: Palette.bad, lines: 3)
    private lazy var errorRow = NSStackView(h: [Glyph(.bad, size: 12), errorText], spacing: 6, align: .top)
    private var busy = false

    init(agents: [TimeTie.Agent], choices: [(key: String, title: String)],
         tie: @escaping ([AgentSpanTieRequest]) async throws -> [AgentSpanTieResult], done: @escaping ([AgentSpanTieResult]) -> Void) {
        self.agents = agents
        self.choices = choices
        self.tie = tie
        self.done = done
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let head = NSTextField.text(Self.title, size: 15, weight: .semibold)
        let sub = NSTextField.text("The time of each checked agent in this view goes to the item. The tie stays when the daemon ties the time again.",
                                   size: 12.5, color: Palette.mut, lines: 3)

        item.completes = true
        item.numberOfVisibleItems = 12
        item.placeholderString = "Select or type an item key"
        item.addItems(withObjectValues: choices.map { "\($0.key)  \($0.title)" })
        if !choices.isEmpty { item.selectItem(at: 0) }
        item.setAccessibilityLabel("Item")
        item.target = self
        item.action = #selector(changed)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSControl.textDidChangeNotification, object: item)

        boxes = agents.map { a in
            let when = Self.span(a.first, a.last)
            let b = NSButton(checkboxWithTitle: "\(a.title) · \(TimeFigures.duration(a.activeMs)) · \(when) · session \(a.session.prefix(8))",
                             target: self, action: #selector(changed))
            b.state = .on
            b.lineBreakMode = .byTruncatingTail
            b.setAccessibilityLabel("\(a.title), \(TimeFigures.words(a.activeMs)), \(when), session \(a.session.prefix(8))")
            return b
        }
        let list = NSStackView(v: boxes, spacing: 6)
        let agentsView: NSView
        if boxes.count > 8 {
            let scroll = NSScrollView()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.documentView = list
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            list.translatesAutoresizingMaskIntoConstraints = false
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: 8 * 24).isActive = true
            agentsView = scroll
        } else {
            agentsView = list
        }

        errorRow.isHidden = true
        let cancel = ActionButton("Cancel", key: "\u{1b}") { [weak self] in self?.close() }
        tieButton = ActionButton("Tie", style: .primary, key: "\r") { [weak self] in self?.confirm() }
        let foot = NSStackView(h: [status, Spacer(), cancel, tieButton], spacing: 8)

        let stack = NSStackView(v: [], spacing: 14)
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)
        for v in [NSStackView(v: [head, sub], spacing: 4), Self.field("Item", item), Self.field("Agents with no item", agentsView), errorRow, foot] as [NSView] {
            stack.addFull(v)
        }
        stack.widthAnchor.constraint(equalToConstant: 560).isActive = true
        view = stack
        update()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.autorecalculatesKeyViewLoop = true
        view.window?.makeFirstResponder(item)
    }

    /// A label over a control.
    private static func field(_ label: String, _ v: NSView) -> NSView {
        let s = NSStackView(v: [], spacing: 5)
        s.addArrangedSubview(NSTextField.text(label, size: 12.5, weight: .semibold))
        s.addFull(v)
        return s
    }

    /// "Dec 13 15:04 → 17:04". The end has its day when it is on another day.
    static func span(_ a: Date, _ b: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d HH:mm"
        let t = DateFormatter()
        t.locale = f.locale
        t.dateFormat = "HH:mm"
        return "\(f.string(from: a)) → \((Calendar.current.isDate(a, inSameDayAs: b) ? t : f).string(from: b))"
    }

    var key: String { TimeTie.key(item.stringValue) }
    var checked: [TimeTie.Agent] { zip(agents, boxes).filter { $0.1.state == .on }.map(\.0) }

    @objc private func changed() {
        showError(nil)
        update()
    }

    private func update() {
        tieButton?.isEnabled = !busy && !key.isEmpty && !checked.isEmpty
    }

    /// Shows the text of the daemon over the buttons. Nil hides it.
    func showError(_ text: String?) {
        errorText.stringValue = text ?? ""
        errorRow.isHidden = text == nil
    }

    func confirm() {
        let k = key, list = checked
        guard !k.isEmpty, !list.isEmpty, !busy else { return }
        busy = true
        update()
        showError(nil)
        status.stringValue = "Tying \(list.count) agent\(list.count == 1 ? "" : "s")…"
        let requests = TimeTie.requests(list, item: k)
        Task { @MainActor in
            do {
                let r = try await tie(requests)
                close()
                done(r)
            } catch {
                busy = false
                status.stringValue = ""
                showError(TimeTie.why(error))
                update()
            }
        }
    }

    private func close() {
        if let p = presentingViewController { p.dismiss(self) } else { view.window?.close() }
    }
}

/// Shows the tie sheet over a Time tab. `done` runs after a tie that worked.
@MainActor
func presentTimeTie(from host: NSViewController, page p: AgentTimePage, epicKey: String?, members: [(key: String, title: String)],
                    tie: @escaping ([AgentSpanTieRequest]) async throws -> [AgentSpanTieResult] = { try await TIME.tie($0) },
                    done: @escaping () -> Void) {
    let agents = TimeTie.agents(p)
    guard !agents.isEmpty else { return }
    let sheet = TimeTieSheet(agents: agents, choices: TimeTie.choices(epicKey: epicKey, members: members), tie: tie) { r in
        UILog.write("Tie", "\(r.count) agent\(r.count == 1 ? "" : "s") to \(r.first?.item ?? "")")
        done()
    }
    host.presentAsSheet(sheet)
}
