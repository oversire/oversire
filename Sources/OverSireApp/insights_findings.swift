import Cocoa
import OverSireCore

// The Findings tab: the filter chips, the list, and the detail of the focus finding.
enum InsightsFindings {
    /// The states of the Open chip: all findings that are not fixed or ignored.
    static let active: Set<VerifyFindingState> = [.new, .open, .inProgress]

    /// The findings of the filter. With AI ranks: by rank, then by cost. Else the highest severity and the most minutes first.
    /// Nil: the Open chip.
    static func shown(_ findings: [VerifyFinding], filter: VerifyFindingState?) -> [VerifyFinding] {
        let sev: [VerifySeverity: Int] = [.high: 0, .medium: 1, .low: 2]
        let list = findings.filter { f in filter.map { f.state == $0 } ?? active.contains(f.state) }
        let ranked = list.contains { $0.rank != nil }
        return list.sorted { a, b in
            if ranked, a.rank != b.rank { return (a.rank ?? .max) < (b.rank ?? .max) }
            let (ra, rb) = (sev[a.severity] ?? 3, sev[b.severity] ?? 3)
            if !ranked, ra != rb { return ra < rb }
            return (a.minutes30d ?? 0, b.id) > (b.minutes30d ?? 0, a.id)
        }
    }

    /// "trebi-ai / trebi-ui · 2,552 min".
    static func subtitle(_ f: VerifyFinding) -> String {
        let (org, name) = RunsPage.split(f.repo)
        let repo = org.isEmpty ? name : "\(org) / \(name)"
        if let m = f.minutes30d, m > 0 { return "\(repo) · \(InsightsFormat.int(m)) min" }
        return f.evidence.note.map { "\(repo) · \($0)" } ?? repo
    }

    static func rows(findings: [VerifyFinding], counts: [VerifyFindingState: Int], filter: VerifyFindingState?, focus: String?, cursor: String?,
                     actions: @escaping (VerifyFinding) -> NSView? = { _ in nil }, actionsPrint: Int = 0,
                     go: @escaping (Route) -> Void, pick: @escaping (VerifyFindingState?) -> Void) -> [PageRow] {
        let list = shown(findings, filter: filter)
        let open = active.reduce(0) { $0 + (counts[$1] ?? 0) }
        let chipCounts = VerifyFindingState.allCases.map { counts[$0] ?? 0 }
        var rows = [PageRow("chips", filter?.rawValue, open, chipCounts) { chips(counts: counts, open: open, filter: filter, pick: pick) }]
        let lines = list.map { f in
            PageRow(f.id, f, f.id == focus || f.id == cursor, focus != nil) {
                line(f, selected: f.id == focus || f.id == cursor, compact: focus != nil) { go(.insights(.findings, focus: f.id)) }
            }
        }
        let empty = PageRow("empty", filter?.rawValue) {
            EmptyNote(filter == nil ? "No open findings. The detectors look at the CI runs each hour." : "No findings in this state.", symbol: "checkmark.circle")
        }
        let shown = lines.isEmpty ? [empty] : lines
        if let focus, let f = findings.first(where: { $0.id == focus }) {
            // The list at the left and the detail at the right, as in the approved preview.
            rows.append(PageRow("split", shown.map(\.id), shown.map(\.hash), f, actionsPrint) {
                let card = ListCard()
                card.apply(shown)
                let d = detail(f, actions: actions(f))
                let split = NSStackView(h: [card, d], spacing: 14, align: .top)
                NSLayoutConstraint.activate([
                    card.widthAnchor.constraint(equalTo: d.widthAnchor, multiplier: 5.0 / 6.0),
                    d.trailingAnchor.constraint(equalTo: split.trailingAnchor),
                ])
                return split
            })
            return rows
        }
        rows.append(PageRow.list("list", rows: shown) { ListCard() })
        if let focus {
            rows.append(PageRow("missing", focus) { EmptyNote("The home daemon has no finding \(focus).", symbol: "questionmark.circle") })
        }
        return rows
    }

    private static func chips(counts: [VerifyFindingState: Int], open: Int, filter: VerifyFindingState?, pick: @escaping (VerifyFindingState?) -> Void) -> NSView {
        let states: [(VerifyFindingState?, String)] = [(nil, "Open"), (.new, "New"), (.inProgress, "In progress"), (.fixed, "Fixed"), (.ignored, "Ignored")]
        let chips: [NSView] = states.map { s, title in
            let n = s.map { counts[$0] ?? 0 } ?? open
            return ToggleChip("\(title) · \(n)", on: filter == s) { pick(s) }
        }
        return NSStackView(h: chips + [Spacer(), NSTextField.text("↑ ↓ move · Return opens · Esc goes back", size: 11.5, color: Palette.dim)], spacing: 6)
    }

    /// Compact: only the shape of the severity, for the narrow list beside the detail. VoiceOver still reads the word.
    private static func line(_ f: VerifyFinding, selected: Bool, compact: Bool, open: @escaping () -> Void) -> NSView {
        let sev = VerifyLook.severity(f.severity), st = VerifyLook.state(f)
        let shape = compact ? NSTextField.text(sev.shape, size: 13, weight: .semibold, color: sev.color) : VerifyLook.label(sev)
        shape.widthAnchor.constraint(equalToConstant: compact ? 16 : 86).isActive = true
        let row = Row([shape, TwoLine(f.title, subtitle(f)), Spacer(), VerifyLook.label(st, size: 12, weight: .semibold)], height: 48,
                      label: "\(sev.word) severity: \(f.title), \(subtitle(f)), \(st.word)", onClick: open)
        row.selected = selected
        row.copyID = f.id
        return row
    }

    static let actionsID = "finding.actions"

    static func detail(_ f: VerifyFinding, actions: NSView? = nil) -> NSView {
        let sev = VerifyLook.severity(f.severity), st = VerifyLook.state(f)
        let title = NSTextField.text(f.title, size: 15, weight: .semibold, lines: 2)
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        let head = NSStackView(h: [VerifyLook.label(sev, size: 14, weight: .semibold), title, Spacer(), VerifyLook.label(st, size: 12, weight: .semibold)],
                               spacing: 10)
        let c = Card(spacing: 12)
        c.add(head)
        let (org, name) = RunsPage.split(f.repo)
        var where_ = org.isEmpty ? name : "\(org) / \(name)"
        if let w = f.subject ?? f.workflow { where_ += " · " + w }
        var facts = [("Repository", where_), ("Detector", f.rule ?? VerifyLook.detector(f.detector))]
        var cost: [String] = []
        if let m = f.minutes30d { cost.append("\(InsightsFormat.int(m)) min in 30 days") }
        if let m = f.evidence.minutes, m != f.minutes30d { cost.append("\(InsightsFormat.int(m)) min in the evidence") }
        if !cost.isEmpty { facts.append(("Cost", cost.joined(separator: " · "))) }
        facts.append(("Since", InsightsFormat.day(f.openedAt) + (f.lastSeen.map { " · last seen " + InsightsFormat.day($0) } ?? "")))
        c.add(FactList(facts, nameWidth: 120))
        let runs = f.evidence.runs ?? []
        var proof: [NSView] = runs.prefix(8).map { r in
            var text = r.number.map { "run #\($0)" } ?? "run"
            if let m = r.minutes { text += " · \(InsightsFormat.int(m)) min" }
            if let at = r.at { text += " · " + InsightsFormat.day(at) }
            let chip = Chiplet(text, symbol: "arrow.up.right.square", color: Palette.acc) { URL(string: r.url).map { _ = NSWorkspace.shared.open($0) } }
            chip.setAccessibilityLabel("Open \(text) in GitHub")
            return chip
        }
        if let note = f.evidence.note { proof.append(NSTextField.text(note, size: 12.5, color: Palette.mut, lines: 0)) }
        if proof.isEmpty { proof.append(NSTextField.text("\(f.evidence.count) match\(f.evidence.count == 1 ? "" : "es")", size: 12.5)) }
        let evidence = NSTextField.text("Evidence", size: 12.5, color: Palette.mut)
        evidence.widthAnchor.constraint(equalToConstant: 120).isActive = true
        let wrap = Wrap(proof)
        let line = NSStackView(h: [evidence, wrap], spacing: 10, align: .top)
        wrap.setContentHuggingPriority(.init(1), for: .horizontal)
        c.add(line)
        if let reason = f.reason, f.state == .ignored { c.add(FactList([("Reason", reason)], nameWidth: 120)) }
        ai(f).forEach(c.add)
        let row = actions ?? {
            let empty = NSStackView(h: [], spacing: 8)
            empty.identifier = NSUserInterfaceItemIdentifier(actionsID)
            empty.setAccessibilityIdentifier(actionsID)
            return empty
        }()
        c.add(row)
        c.add(NSTextField.text("Esc goes back to the list.", size: 11.5, color: Palette.dim))
        c.setAccessibilityElement(true)
        c.setAccessibilityRole(.group)
        c.setAccessibilityLabel("\(sev.word) severity finding: \(f.title)")
        return c
    }

    /// "Why, from the AI", the proposed diff and the steps.
    static func ai(_ f: VerifyFinding) -> [NSView] {
        var out: [NSView] = []
        if let why = f.why {
            let t = NSTextField.text("", size: 12.5, lines: 0)
            let a = NSMutableAttributedString(string: "Why, from the AI: ", attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                                                                                    .foregroundColor: Palette.fg])
            a.append(NSAttributedString(string: why, attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: Palette.fg]))
            t.attributedStringValue = a
            t.setAccessibilityLabel("Why, from the AI: \(why)")
            t.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            out.append(t)
        }
        if let d = f.diff, !d.isEmpty { out.append(diffBlock(d)) }
        if let steps = f.steps, !steps.isEmpty {
            let lines = steps.enumerated().map { i, s in
                let l = NSTextField.text("\(i + 1). \(s)", size: 12, lines: 0)
                l.setContentCompressionResistancePriority(.init(1), for: .horizontal)
                return l as NSView
            }
            let list = NSStackView(v: lines, spacing: 3)
            list.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
            list.setAccessibilityElement(true)
            list.setAccessibilityRole(.list)
            list.setAccessibilityLabel("Steps")
            out.append(list)
        }
        return out
    }

    /// The diff in mono text: + lines in the ok color with the + mark, - lines in the bad color, the file names dim (also a first line with no mark).
    static func diffBlock(_ d: String) -> NSView {
        let text = NSMutableAttributedString()
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        for (i, line) in d.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let color: NSColor
            let header = i == 0 && !line.isEmpty && !" +-".contains(line.first!)
            if header || line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@") { color = Palette.mut }
            else if line.hasPrefix("+") { color = Palette.ok }
            else if line.hasPrefix("-") { color = Palette.bad }
            else { color = Palette.fg }
            text.append(NSAttributedString(string: (i > 0 ? "\n" : "") + line, attributes: [.font: font, .foregroundColor: color]))
        }
        let label = NSTextField.text("", size: 11.5, lines: 0)
        label.attributedStringValue = text
        label.isSelectable = true
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let box = Box(fill: Palette.raise, border: Palette.line, radius: 6)
        box.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10), label.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 8), label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
        ])
        let title = NSTextField.text("Proposed change, not checked", size: 11.5, color: Palette.mut)
        let col = NSStackView(v: [title, box], spacing: 4)
        box.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        col.setAccessibilityElement(true)
        col.setAccessibilityRole(.group)
        col.setAccessibilityLabel("Proposed change, not checked: \(d)")
        return col
    }
}
