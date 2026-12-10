import Cocoa
import OverSireCore

// ─── Epic › Changes ──────────────────────────────────────────────────────────
// The code of the members of an epic: one group for each item with its source line and its files.
// A merged review shows the merge. An open review shows the worktree. An item with no review shows only its pull request.

/// The model of the Changes tab of an epic. It holds no AppKit.
struct EpicChanges {
    enum Filter: String, CaseIterable {
        case all, merged, pending

        var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    }

    enum State: Hashable { case merged, pending, none }

    /// A pull request that the events of an item name.
    struct PRLink: Hashable {
        let number: Int
        let url: String?
        let merged: Bool
    }

    struct Entry: Hashable {
        let key: String
        let title: String
        /// The member key, for a sub-item with a review of its own.
        let parent: String?
        let review: ReviewSummary?
        let state: State
        /// The sub-item whose files show: its review is the folded review of another item.
        let part: String?
        /// The pull request from the events. Only an entry with no review has it.
        let pr: PRLink?

        init(key: String, title: String, parent: String? = nil, review: ReviewSummary?, part: String? = nil, pr: PRLink? = nil) {
            self.key = key
            self.title = title
            self.parent = parent
            self.review = review
            self.part = part
            self.pr = review == nil ? pr : nil
            state = review.map { $0.state == .merged ? .merged : .pending } ?? .none
        }
    }

    /// A member, then its sub-items. Entries with code come first, in member order. Entries with no review follow.
    /// A sub-item that the review of its parent holds in a group has no entry: its files are in the parent.
    static func entries(members: [(key: String, title: String)], subItems: (String) -> [(key: String, title: String)],
                        review: (String) -> ReviewSummary?, folded: (String) -> ReviewSummary?,
                        pr: (String) -> PRLink? = { _ in nil }) -> [Entry] {
        var withCode: [Entry] = [], without: [Entry] = []
        for m in members {
            let own = review(m.key)
            let held = own == nil ? folded(m.key) : nil
            var group = [Entry(key: m.key, title: m.title, review: own ?? held, part: held == nil ? nil : m.key, pr: pr(m.key))]
            for s in subItems(m.key) {
                if let r = review(s.key) {
                    group.append(Entry(key: s.key, title: s.title, parent: m.key, review: r))
                } else if let f = folded(s.key), f.key != own?.key {
                    group.append(Entry(key: s.key, title: s.title, parent: m.key, review: f, part: s.key))
                }
            }
            if group.contains(where: { $0.review != nil }) { withCode += group } else { without += group }
        }
        return withCode + without
    }

    static func filtered(_ e: [Entry], _ f: Filter) -> [Entry] {
        switch f {
        case .all: return e
        case .merged: return e.filter { $0.state == .merged }
        case .pending: return e.filter { $0.state == .pending }
        }
    }

    /// Each review counts once, also when two entries show its groups.
    private static func reviews(_ e: [Entry]) -> [ReviewSummary] {
        var seen = Set<String>()
        return e.compactMap(\.review).filter { seen.insert($0.id).inserted }
    }

    static func fileCount(_ e: [Entry]) -> Int { reviews(e).reduce(0) { $0 + $1.fileCount } }

    /// The line over the list: "5 items with code · ● 2 merged · ◐ 3 pending · 14 files · +612 −88".
    static func totals(_ e: [Entry]) -> String {
        let coded = e.filter { $0.review != nil }
        let all = reviews(e)
        let merged = coded.filter { $0.state == .merged }.count
        let added = all.reduce(0) { $0 + $1.added }, removed = all.reduce(0) { $0 + $1.removed }
        let n = fileCount(e)
        return "\(coded.count) item\(coded.count == 1 ? "" : "s") with code · ● \(merged) merged · ◐ \(coded.count - merged) pending · "
            + "\(n) file\(n == 1 ? "" : "s") · +\(added) −\(removed)"
    }

    /// "Merged · PR #1398 · 3 commits · Dec 10 10:12" or "Pending · PR #1412 open · agent/sling-687 · mini".
    static func sourceLine(_ s: ReviewSummary, zone: TimeZone = .current) -> String {
        let merged = s.state == .merged
        let prs = s.prs ?? []
        let numbers = prs.map { "#\($0.number)" }.joined(separator: ", ")
        let commits = merged ? s.commitCount : s.repos.reduce(0) { $0 + $1.ahead }
        let branch = s.repos.first?.branch ?? s.landed?.first?.branch ?? prs.first?.branch
        var out = [merged ? "Merged" : "Pending"]
        if !prs.isEmpty {
            out.append((prs.count == 1 ? "PR " : "PRs ") + numbers + (merged ? "" : " open"))
        } else if !merged {
            out.append("no PR")
        }
        if commits > 0 {
            out.append("\(commits) commit\(commits == 1 ? "" : "s")")
        } else if !merged, prs.isEmpty, s.repos.contains(where: \.dirty) {
            out.append("uncommitted")
        }
        if merged, let at = s.mergedAt { out.append(date(at, zone)) }
        if !merged || prs.isEmpty, let branch { out.append(branch) }
        if !merged || prs.isEmpty, !s.machine.isEmpty { out.append(s.machine) }
        return out.joined(separator: " · ")
    }

    /// "Dec 10 10:12".
    static func date(_ d: Date, _ zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "MMM d HH:mm"
        return f.string(from: d)
    }

    /// The pull request of each item, by upper case key, from the pr.* rows. A merged row wins over an open row, a later row over an earlier row.
    static func prLinks(_ rows: [Event]) -> [String: PRLink] {
        var best: [String: (link: PRLink, at: Date)] = [:]
        for e in rows where e.kind == .prOpened || e.kind == .prMerged {
            guard let item = e.item?.uppercased(), let link = link(e) else { continue }
            if let old = best[item], old.link.merged == link.merged ? old.at > e.at : old.link.merged { continue }
            best[item] = (link, e.at)
        }
        return best.mapValues(\.link)
    }

    private static func link(_ e: Event) -> PRLink? {
        var number: Int?, url: String?
        if case .object(let p)? = e.payload.map(JSONValue.object) {
            if case .int(let n)? = p["number"] { number = n }
            if case .string(let u)? = p["url"], !u.isEmpty { url = u }
        }
        if number == nil, let hash = e.summary.firstIndex(of: "#") {
            number = Int(e.summary[e.summary.index(after: hash)...].prefix { $0.isNumber })
        }
        return number.map { PRLink(number: $0, url: url, merged: e.kind == .prMerged) }
    }
}

/// One group of the list: an entry, its files and the reason that it has no files.
struct EpicChangesGroup {
    let entry: EpicChanges.Entry
    let files: [ReviewFile]
    /// The text instead of the files: "On mini · offline", or loading.
    let note: String?
    /// The review id of the desk, for the pick.
    let desk: ReviewDesk?
}

/// The left pane of the epic Changes tab. Each group has the state, the key, the title, the source line and its file rows.
final class EpicChangesList: NSView {
    /// A click on a file row.
    var pick: (ReviewDesk, ReviewFile) -> Void = { _, _ in }
    var go: (Route) -> Void = { _ in }
    private let stack = NSStackView(v: [], spacing: 2)

    override var isFlipped: Bool { true }

    init(_ groups: [EpicChangesGroup], picked: (desk: String, file: String)?, zone: TimeZone = .current,
         pick: @escaping (ReviewDesk, ReviewFile) -> Void, go: @escaping (Route) -> Void) {
        self.pick = pick
        self.go = go
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 8, right: 6)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if groups.isEmpty { stack.addFull(NSTextField.text("No items match.", size: 12.5, color: Palette.dim)) }
        for (i, g) in groups.enumerated() {
            if i > 0 {
                let rule = Box(fill: Palette.line, border: nil, radius: 0)
                rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addFull(rule)
                stack.setCustomSpacing(6, after: rule)
            }
            stack.addFull(head(g, zone))
            let source = sourceLine(g, zone)
            stack.addFull(source)
            for f in g.files { stack.addFull(fileRow(g, f, picked: picked?.desk == g.desk?.id && picked?.file == f.id)) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    static func dot(_ s: EpicChanges.State) -> (glyph: String, word: String, color: NSColor) {
        switch s {
        case .merged: return ("●", "Merged", Palette.ok)
        case .pending: return ("◐", "Pending", Palette.warn)
        case .none: return ("○", "No changes", Palette.dim)
        }
    }

    private func head(_ g: EpicChangesGroup, _ zone: TimeZone) -> NSView {
        let e = g.entry
        let d = Self.dot(e.state)
        let glyph = NSTextField.text(d.glyph, size: 13, weight: .bold, color: d.color)
        glyph.setAccessibilityLabel(d.word)
        glyph.setContentCompressionResistancePriority(.required, for: .horizontal)
        let key = ActionButton(e.key, style: .link) { [weak self] in self?.go(.item(e.key, .overview)) }
        key.setAccessibilityLabel("Open \(e.key)")
        let title = NSTextField.text((e.parent == nil ? "" : "↳ ") + e.title, size: 13, weight: .medium)
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(h: [glyph, key, title], spacing: 8)
        row.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 0, right: 8)
        return row
    }

    private func sourceLine(_ g: EpicChangesGroup, _ zone: TimeZone) -> NSView {
        let e = g.entry
        var views: [NSView] = []
        if let s = e.review {
            views.append(NSTextField.text(EpicChanges.sourceLine(s, zone: zone), size: 11.5, color: Palette.mut))
        } else {
            views.append(NSTextField.text("No recorded changes", size: 11.5, color: Palette.mut))
            if let pr = e.pr {
                let b = ActionButton("PR #\(pr.number)" + (pr.merged ? " merged" : ""), style: .link) {
                    pr.url.flatMap(URL.init(string:)).map { NSWorkspace.shared.open($0) }
                }
                b.isEnabled = pr.url != nil
                views += [NSTextField.text("·", size: 11.5, color: Palette.dim), b]
            }
        }
        views.append(Spacer())
        let row = NSStackView(h: views, spacing: 5)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 28, bottom: 4, right: 8)
        if let note = g.note, g.files.isEmpty {
            let n = NSTextField.text(note, size: 11.5, color: Palette.dim)
            let col = NSStackView(v: [row, n], spacing: 2)
            n.leadingAnchor.constraint(equalTo: col.leadingAnchor, constant: 28).isActive = true
            row.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
            return col
        }
        return row
    }

    private func fileRow(_ g: EpicChangesGroup, _ f: ReviewFile, picked: Bool) -> NSView {
        let multi = Set(g.entry.review?.repos.map(\.name) ?? []).count > 1
        let path = multi ? f.repo + "/" + f.path : f.path
        let name = NSTextField.text(path, size: 12, mono: true)
        name.lineBreakMode = .byTruncatingHead
        name.setContentHuggingPriority(.init(1), for: .horizontal)
        let add = NSTextField.text("+\(f.added)", size: 12, color: Palette.ok, mono: true)
        let del = NSTextField.text("−\(f.removed)", size: 12, color: Palette.bad, mono: true)
        for t in [add, del] {
            t.alignment = .right
            t.setContentCompressionResistancePriority(.required, for: .horizontal)
            t.widthAnchor.constraint(equalToConstant: 44).isActive = true
        }
        let lead = NSView()
        lead.translatesAutoresizingMaskIntoConstraints = false
        lead.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let row = Row([lead, name, add, del], height: 26, inset: 6, label: "\(path), \(f.added) added, \(f.removed) removed\(picked ? ", shown" : "")") { [weak self] in
            if let desk = g.desk { self?.pick(desk, f) }
        }
        row.stack.spacing = 6
        row.selected = picked
        row.menuItems = { [ClosureItem("Copy Path") { RowActions.copy(f.path) }] }
        return row
    }
}
