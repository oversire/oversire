import Cocoa
import OverSireCore

// ─── Item › Changes of a merged review ───────────────────────────────────────
// A local merge keeps its range: the repo path on the machine of the daemon and `from..to`.
// The card shows that link, whether the commits are on origin, and the buttons to use it.
// A glyph and a word say each state, so color is never the only signal.
// A merged pull request has its own card: the link is the PR on GitHub, and GitHub gives the files.

extension ReviewChangesTab {
    /// `mba:/Users/ada/app @ 829100e..dadb83a`. An estimate adds " · estimate". With no range, only the place.
    static func localLink(_ l: LandedRepo, machine: String) -> String {
        let place = "\(machine):\(l.path)"
        guard let range = l.range else { return place }
        return "\(place) @ \(range)" + (l.isEstimate ? " · estimate" : "")
    }

    /// The command that prints the merged diff. Nil with no `from`.
    static func gitDiffCommand(_ l: LandedRepo) -> String? {
        guard let from = l.from, !from.isEmpty else { return nil }
        return "git -C \(shellQuoted(l.path)) diff \(from)..\(l.to)"
    }

    /// The GitHub compare page of the range. Nil when the commits are not on origin, or the origin is not on GitHub.
    static func compareURL(_ l: LandedRepo) -> URL? {
        guard l.pushed, let web = l.web, let from = l.from, !from.isEmpty else { return nil }
        return URL(string: "\(web)/compare/\(from)...\(l.to)")
    }

    private static func shellQuoted(_ s: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+@:~")
        if !s.isEmpty, s.unicodeScalars.allSatisfy(safe.contains) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// "Dec 4, 2026".
    static func landedDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, yyyy"
        return f.string(from: d)
    }

    /// The glyph and the word of the push state.
    static func pushMark(_ l: LandedRepo) -> ReviewMark {
        l.pushed ? ReviewMark("●", Palette.ok, "Also on origin/\(l.base)") : ReviewMark("○", Palette.mut, "Only local: not pushed")
    }

    /// The text of the range line when the range is not known.
    static func unknownRange(_ l: LandedRepo) -> String {
        "Range not known: " + (l.reason ?? "the commits of this merge were not recorded")
    }

    /// The mono box that holds the local link. Select the text to copy a part of it.
    static func linkBox(_ text: String, label: String = "Local link") -> NSView {
        let t = NSTextField.text(text, size: 11.5, mono: true)
        t.isSelectable = true
        t.lineBreakMode = .byTruncatingMiddle
        t.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        t.toolTip = text
        let box = Box(fill: Palette.raise, border: Palette.line, radius: 5)
        box.addSubview(t)
        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8), t.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            t.topAnchor.constraint(equalTo: box.topAnchor, constant: 3), t.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -3),
        ])
        box.setAccessibilityElement(true)
        box.setAccessibilityRole(.staticText)
        box.setAccessibilityLabel(label + ", " + text)
        return box
    }

    /// Copy link, Copy git diff, Open in Terminal, GitHub and Arbor for one repo.
    /// Open in Terminal is on only when the review runs on this Mac and the folder is there.
    static func landedButtons(_ l: LandedRepo, machine: String, here: Bool, arbor: ArborBase? = nil, refusal: String? = nil) -> [NSView] {
        let link = localLink(l, machine: machine)
        var out: [NSView] = []
        let copy = ActionButton("Copy link", symbol: "link", style: .plain) { RowActions.copy(link) }
        copy.setAccessibilityLabel("Copy the local link of \(l.name)")
        out.append(copy)
        let command = gitDiffCommand(l)
        let diff = ActionButton("Copy git diff", symbol: "doc.on.doc", style: .plain) { command.map(RowActions.copy) }
        diff.isEnabled = command != nil
        diff.toolTip = command ?? "The range is not known."
        diff.setAccessibilityLabel("Copy the git diff command of \(l.name)")
        out.append(diff)
        let there = here && FileManager.default.fileExists(atPath: l.path)
        let term = ActionButton("Open in Terminal", symbol: "terminal", style: .plain) { openInTerminal(l.path) }
        term.isEnabled = there
        term.toolTip = !here ? "The folder is on \(machine)" : there ? l.path : "The folder is not there"
        term.setAccessibilityLabel("Open \(l.path) in Terminal")
        out.append(term)
        if let url = compareURL(l) {
            let gh = ActionButton("GitHub ↗", style: .plain) { NSWorkspace.shared.open(url) }
            gh.toolTip = url.absoluteString
            gh.setAccessibilityLabel("Open the GitHub compare page of \(l.name)")
            out.append(gh)
        }
        if let arbor, let url = ArborLinks.landed(l, base: arbor) {
            let b = ActionButton("Arbor ↗", style: .plain) { NSWorkspace.shared.open(url) }
            b.toolTip = url.absoluteString
            b.setAccessibilityLabel("Open the merged changes of \(l.name) in Arbor on \(machine)")
            out.append(b)
        } else if let refusal {
            let b = ActionButton("Arbor ↗", style: .plain)
            b.isEnabled = false
            b.toolTip = refusal
            b.setAccessibilityLabel("Open the merged changes of \(l.name) in Arbor on \(machine)")
            out.append(b)
        }
        return out
    }

    /// One line of a landed repo in a card of many repos. A click shows only its files; a second click shows all.
    private func landedRow(_ l: LandedRepo, desk: ReviewDesk) -> NSView {
        let s = desk.summary
        let branch = l.branch.map { "\($0) → \(l.base)" } ?? "→ \(l.base)"
        let push = Self.pushMark(l)
        let range = l.range.map { $0 + (l.isEstimate ? " · estimate" : "") } ?? "range not known"
        let parts: [NSView] = [
            NSTextField.text(l.name, size: 12.5, weight: .semibold, mono: true),
            NSTextField.text(branch, size: 12, color: Palette.mut, mono: true),
            NSTextField.text("·  \(l.commits) commit\(l.commits == 1 ? "" : "s")", size: 12, color: Palette.mut),
            NSTextField.text(range, size: 11.5, color: Palette.dim, mono: true),
            Spacer(), push.view(size: 11.5), NSTextField.text(push.word, size: 12, color: push.color),
        ]
        let on = desk.filter.repo == l.name
        let label = "\(l.name), \(branch), \(l.commits) commits, \(range), \(push.word)"
        let row = Row(parts, height: 28, inset: 8, label: label + (on ? ", files shown" : ", show its files")) { [weak self] in
            desk.filter.repo = on ? nil : l.name
            self?.reload()
        }
        row.stack.spacing = 8
        row.toolTip = Self.localLink(l, machine: s.machine)
        row.menuItems = {
            var items = [ClosureItem("Copy Local Link") { RowActions.copy(Self.localLink(l, machine: s.machine)) }]
            if let c = Self.gitDiffCommand(l) { items.append(ClosureItem("Copy Git Diff") { RowActions.copy(c) }) }
            if desk.local, FileManager.default.fileExists(atPath: l.path) {
                items.append(ClosureItem("Open in Terminal") { Self.openInTerminal(l.path) })
            }
            if let url = Self.compareURL(l) { items.append(ClosureItem("Open on GitHub") { NSWorkspace.shared.open(url) }) }
            if desk.arbor != nil || desk.arborRefusal != nil {
                let arbor = ClosureItem("Open in Arbor") {
                    if let base = desk.arbor, let url = ArborLinks.landed(l, base: base) { NSWorkspace.shared.open(url) }
                }
                arbor.image = NSImage(systemSymbolName: "safari", accessibilityDescription: nil)
                if let refusal = desk.arborRefusal {
                    arbor.isEnabled = false
                    arbor.toolTip = refusal
                } else if let base = desk.arbor, let url = ArborLinks.landed(l, base: base) {
                    arbor.toolTip = url.absoluteString
                } else {
                    arbor.isEnabled = false
                    arbor.toolTip = "The merged range is not known."
                }
                items.append(arbor)
            }
            return items
        }
        row.restBorder = on ? Palette.acc : nil
        row.selected = on
        return row
    }

    /// The buttons of a card of many repos with no repo picked: each copies one line for each repo.
    static func landedAllButtons(_ landed: [LandedRepo], machine: String) -> [NSView] {
        let links = landed.map { localLink($0, machine: machine) }.joined(separator: "\n")
        let copy = ActionButton("Copy links", symbol: "link", style: .plain) { RowActions.copy(links) }
        copy.setAccessibilityLabel("Copy the local links of \(landed.count) repos")
        let commands = landed.compactMap(gitDiffCommand)
        let diff = ActionButton("Copy git diff", symbol: "doc.on.doc", style: .plain) { RowActions.copy(commands.joined(separator: "\n")) }
        diff.isEnabled = !commands.isEmpty
        diff.toolTip = "One command for each repo. Pick a repo to open it in Terminal."
        diff.setAccessibilityLabel("Copy the git diff commands of \(landed.count) repos")
        return [copy, diff]
    }

    static func openInTerminal(_ path: String) {
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    /// The card of a merged local review. One repo shows its link, its push state and its buttons.
    /// Many repos share one card: one line for each repo, as in an open review, so the file tree keeps its height.
    func landedCard(_ desk: ReviewDesk) -> NSView {
        let s = desk.summary
        let landed = s.landed ?? []
        let card = Card(padding: 12, spacing: 8)
        let when = s.mergedAt.map { " · " + Self.landedDate($0) } ?? ""
        let chipText = "Merged locally\(when) · \(s.machine)"
        let chip = { () -> NSView in
            let c = Chiplet(chipText, icon: ReviewMark("✓", Palette.ok, "Merged").view(size: 11), color: Palette.ok)
            c.setAccessibilityLabel("Merged locally\(when), on \(s.machine)")
            return c
        }
        if landed.count > 1 {
            let commits = landed.reduce(0) { $0 + $1.commits }
            card.add(NSStackView(h: [NSTextField.text("\(landed.count) repos · \(commits) commit\(commits == 1 ? "" : "s")", size: 12, color: Palette.mut),
                                     Spacer(), chip()], spacing: 8))
            for l in landed { card.add(landedRow(l, desk: desk)) }
        }
        for l in landed where landed.count == 1 {
            let branch = l.branch.map { "\($0) → \(l.base)" } ?? "→ \(l.base)"
            let head = NSStackView(h: [
                NSTextField.text(l.name, size: 12.5, weight: .semibold, mono: true),
                NSTextField.text(branch, size: 12, color: Palette.mut, mono: true),
                NSTextField.text("·  \(l.commits) commit\(l.commits == 1 ? "" : "s")", size: 12, color: Palette.mut),
                Spacer(), chip(),
            ], spacing: 8)
            head.setAccessibilityElement(true)
            head.setAccessibilityLabel("\(l.name), \(branch), \(l.commits) commits, merged locally\(when), on \(s.machine)")
            card.add(head)
            let push = Self.pushMark(l)
            var line: [NSView] = [NSTextField.text("Local link", size: 12, color: Palette.dim), Self.linkBox(Self.localLink(l, machine: s.machine))]
            if l.range == nil { line.append(NSTextField.text(Self.unknownRange(l), size: 12, color: Palette.mut)) }
            let state = NSStackView(h: [push.view(size: 11.5), NSTextField.text(push.word, size: 12, color: push.color)], spacing: 4)
            state.setAccessibilityElement(true)
            state.setAccessibilityLabel(push.word)
            line += [Spacer(), state]
            card.add(NSStackView(h: line, spacing: 8))
        }
        if landed.isEmpty {
            card.add(NSStackView(h: [ReviewMark("✓", Palette.ok, "Merged").view(size: 12), NSTextField.text("Merged\(when) · \(s.machine). The daemon has no range for this merge.", size: 12, color: Palette.mut)], spacing: 6))
        }
        if desk.review.state.didFail {
            let m = s.machine
            let warn = ReviewMark("▲", Palette.warn, "Daemon does not answer")
            let text = "The diff is on \(m). The daemon on \(m) does not answer."
            let note = NSStackView(h: [warn.view(size: 11.5), NSTextField.text(text, size: 12, color: Palette.fg)], spacing: 4)
            note.setAccessibilityElement(true)
            note.setAccessibilityLabel(text)
            card.add(note)
        }
        var foot: [NSView] = []
        if let note = s.note {
            let n = NSTextField.text("Agent: " + note, size: 12, color: Palette.mut, lines: 2)
            n.isSelectable = true
            foot.append(n)
        }
        foot.append(Spacer())
        if landed.count == 1, let l = landed.first {
            foot += Self.landedButtons(l, machine: s.machine, here: desk.local, arbor: desk.arbor, refusal: desk.arborRefusal)
        } else if let l = landed.first(where: { $0.name == desk.filter.repo }) {
            foot += Self.landedButtons(l, machine: s.machine, here: desk.local, arbor: desk.arbor, refusal: desk.arborRefusal)
        } else if landed.count > 1 {
            foot += Self.landedAllButtons(landed, machine: s.machine)
        }
        foot.append(ReadAccessory(desk.review.part(id: "review", title: "Review of \(s.key)")))
        card.add(NSStackView(h: foot, spacing: 8))
        return card
    }

    /// "Dec 4, 2026" of the merge, or "" when the date is not known.
    static func prChipText(_ pr: ReviewPR, mergedAt: Date?) -> String {
        "Merged on GitHub · PR #\(pr.number)" + (mergedAt.map { " · " + landedDate($0) } ?? "")
    }

    /// The primary button to the PR, and Copy link.
    static func prButtons(_ pr: ReviewPR) -> [NSView] {
        let open = ActionButton("Pull request #\(pr.number) ↗", style: .primary) { URL(string: pr.url).map { NSWorkspace.shared.open($0) } }
        open.toolTip = pr.url
        open.setAccessibilityLabel("Open pull request \(pr.number) on GitHub")
        let copy = ActionButton("Copy link", symbol: "link", style: .plain) { RowActions.copy(pr.url) }
        copy.setAccessibilityLabel("Copy the link of pull request \(pr.number)")
        return [open, copy]
    }

    /// The card of a merged pull request review: for each PR, its chip, its link and its buttons. No Merge button.
    func prMergedCard(_ desk: ReviewDesk) -> NSView {
        let s = desk.summary
        let prs = s.prs ?? []
        let card = Card(padding: 12, spacing: 8)
        for pr in prs {
            let text = Self.prChipText(pr, mergedAt: s.mergedAt)
            let chip = Chiplet(text, icon: ReviewMark("✓", Palette.ok, "Merged").view(size: 11), color: Palette.ok)
            chip.setAccessibilityLabel(text)
            let head = NSStackView(h: [
                NSTextField.text(pr.repo, size: 12.5, weight: .semibold, mono: true),
                NSTextField.text("\(pr.branch) → \(pr.base)", size: 12, color: Palette.mut, mono: true),
                Spacer(), chip,
            ], spacing: 8)
            head.setAccessibilityElement(true)
            head.setAccessibilityLabel("\(pr.repo), \(pr.branch) into \(pr.base), \(text)")
            card.add(head)
            card.add(NSStackView(h: [NSTextField.text("Pull request", size: 12, color: Palette.dim), Self.linkBox(pr.url, label: "Pull request link")], spacing: 8))
            if prs.count > 1 { card.add(NSStackView(h: Self.prButtons(pr) + [Spacer()], spacing: 8)) }
        }
        if prs.isEmpty {
            card.add(NSStackView(h: [ReviewMark("✓", Palette.ok, "Merged").view(size: 12), NSTextField.text("Merged on GitHub. The review has no pull request link.", size: 12, color: Palette.mut)], spacing: 6))
        }
        if desk.review.state.didFail {
            let warn = ReviewMark("▲", Palette.warn, "GitHub does not answer")
            let text = "The files did not load from GitHub."
            let note = NSStackView(h: [warn.view(size: 11.5), NSTextField.text(text, size: 12, color: Palette.fg)], spacing: 4)
            note.setAccessibilityElement(true)
            note.setAccessibilityLabel(text)
            card.add(note)
        }
        var foot: [NSView] = []
        if let note = s.note {
            let n = NSTextField.text("Agent: " + note, size: 12, color: Palette.mut, lines: 2)
            n.isSelectable = true
            foot.append(n)
        }
        foot.append(Spacer())
        if prs.count == 1, let pr = prs.first { foot += Self.prButtons(pr) }
        foot.append(ReadAccessory(desk.review.part(id: "review", title: "Review of \(s.key)")))
        card.add(NSStackView(h: foot, spacing: 8))
        return card
    }
}
