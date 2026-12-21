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

    /// The parts for Arbor links: each open review once with part nil, else each held part once. Merged reviews do not count.
    static func arborParts(_ e: [Entry]) -> [ArborLinks.EpicPart] {
        var whole = Set<String>()
        for x in e {
            guard let s = x.review, s.kind == .code, state(x) != .merged else { continue }
            if x.part == nil { whole.insert(s.id) }
        }
        var seenWhole = Set<String>(), seenPart = Set<String>()
        var out: [ArborLinks.EpicPart] = []
        for x in e {
            guard let s = x.review, s.kind == .code, state(x) != .merged else { continue }
            if whole.contains(s.id) {
                if x.part != nil { continue }
                if seenWhole.insert(s.id).inserted { out.append(ArborLinks.EpicPart(summary: s, part: nil)) }
            } else if let p = x.part, seenPart.insert(s.id + "\u{0}" + p).inserted {
                out.append(ArborLinks.EpicPart(summary: s, part: p))
            }
        }
        return out
    }

    static func fileCount(_ e: [Entry]) -> Int { reviews(e).reduce(0) { $0 + $1.fileCount } }

    /// The line over the list: "5 items with code · ✓ 2 merged · ◐ 3 pending · ☑ 1 approved · 14 files · +612 −88".
    static func totals(_ e: [Entry], approved: Int? = nil) -> String {
        let coded = e.filter { $0.review != nil }
        let all = reviews(e)
        let merged = coded.filter { $0.state == .merged }.count
        let added = all.reduce(0) { $0 + $1.added }, removed = all.reduce(0) { $0 + $1.removed }
        let n = fileCount(e)
        return "\(coded.count) item\(coded.count == 1 ? "" : "s") with code · ✓ \(merged) merged · ◐ \(coded.count - merged) pending"
            + (approved.map { " · ☑ \($0) approved" } ?? "") + " · \(n) file\(n == 1 ? "" : "s") · +\(added) −\(removed)"
    }

    /// "Merged · PR #1398 · 3 commits · Dec 10 10:12" or "Pending · PR #1412 open · agent/sling-687 · mini".
    /// `withState: false` leaves out the first word. A ticket row shows the work status in its own word.
    static func sourceLine(_ s: ReviewSummary, zone: TimeZone = .current, withState: Bool = true) -> String {
        let merged = s.state == .merged
        let prs = s.prs ?? []
        let numbers = prs.map { "#\($0.number)" }.joined(separator: ", ")
        let commits = merged ? s.commitCount : s.repos.reduce(0) { $0 + $1.ahead }
        let branch = s.repos.first?.branch ?? s.landed?.first?.branch ?? prs.first?.branch
        var out = withState ? [merged ? "Merged" : "Pending"] : []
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

// ─── The ticket tree ─────────────────────────────────────────────────────────
// Ticket, then part (folded parent only), then repo (2 or more only), then folders, then files.
// The work status and the approval come from the review summary only. The app keeps no approval state.

extension EpicChanges {
    enum ApprovalState: Hashable { case none, approved, changedSince }

    enum ApproveGate: Hashable { case hidden, open, blocked(String) }

    /// The review state of the entry: its part, else the whole review. Nil with no review.
    static func state(_ e: Entry) -> ReviewState? {
        guard let s = e.review else { return nil }
        return e.part.flatMap { s.part($0)?.state } ?? s.state
    }

    /// The approval of the entry. A folded parent shows the stale approval of a part,
    /// else an approval when each part that has repos has one.
    static func approvalInfo(_ e: Entry) -> ReviewApproval? {
        guard let s = e.review, state(e) != .merged else { return nil }
        if let part = e.part { return s.approval(of: part) }
        guard s.folded else { return s.approval }
        let parts = (s.parts ?? []).filter { p in p.state != .merged && s.repos.contains { $0.item == p.key } }
        guard !parts.isEmpty else { return nil }
        let given = parts.compactMap(\.approval)
        if let stale = given.first(where: \.stale) { return stale }
        return given.count == parts.count ? given.max { $0.at < $1.at } : nil
    }

    static func approval(_ e: Entry) -> ApprovalState {
        guard let a = approvalInfo(e) else { return .none }
        return a.stale ? .changedSince : .approved
    }

    static func mark(_ e: Entry) -> ReviewMark? {
        state(e).map { ReviewMark.ticket($0, approval: approvalInfo(e)) }
    }

    /// The pending comments of the entry.
    static func pending(_ e: Entry) -> Int {
        guard let s = e.review else { return 0 }
        return e.part.flatMap { s.part($0)?.pending } ?? s.pending
    }

    private static func working(_ key: String) -> String { "The agent works on \(key). Approve when it is done." }
    private static func conflict(_ key: String) -> String { "\(key) has a merge conflict. Fix it first." }
    private static func comments(_ key: String, _ n: Int) -> String {
        "\(key) has \(n) pending comment\(n == 1 ? "" : "s"). Submit \(n == 1 ? "it" : "them") on its Changes tab."
    }

    /// Whether the approve button is there, and why it is off. The first match wins.
    static func gate(_ e: Entry) -> ApproveGate {
        guard let s = e.review, let st = state(e), st != .merged else { return .hidden }
        if approval(e) == .approved { return .open }
        if e.part == nil, s.folded {
            let parts = (s.parts ?? []).filter { $0.state != .merged }
            guard parts.contains(where: { $0.state == .ready }) else {
                if parts.contains(where: { $0.state == .conflict }) { return .blocked(conflict(e.key)) }
                return parts.isEmpty ? .hidden : .blocked(working(e.key))
            }
            let n = parts.reduce(0) { $0 + $1.pending }
            return n > 0 ? .blocked(comments(e.key, n)) : .open
        }
        switch st {
        case .waiting: return .blocked(working(e.key))
        case .conflict: return .blocked(conflict(e.key))
        default: break
        }
        let n = pending(e)
        return n > 0 ? .blocked(comments(e.key, n)) : .open
    }

    /// The entries of the filter. A fresh approval hides while the switch is off. A stale approval always shows.
    static func shown(_ e: [Entry], _ f: Filter, showApproved: Bool) -> [Entry] {
        filtered(e, f).filter { showApproved || approval($0) != .approved }
    }

    /// The files of the entry. A part counts only its own repos.
    static func counts(_ e: Entry) -> (files: Int, added: Int, removed: Int) {
        guard let s = e.review else { return (0, 0, 0) }
        guard let part = e.part else { return (s.fileCount, s.added, s.removed) }
        let repos = s.repos.filter { $0.item == part }
        return (repos.reduce(0) { $0 + $1.files }, repos.reduce(0) { $0 + $1.added }, repos.reduce(0) { $0 + $1.removed })
    }

    /// The ticket that shows its files at first: the pick, else the first that waits for an approve, else the first with a review.
    static func initialOpen(_ shown: [Entry], pick: String?) -> Set<String> {
        if let pick, shown.contains(where: { $0.key == pick && $0.review != nil }) { return [pick] }
        if let e = shown.first(where: { state($0) == .ready && approval($0) != .approved }) { return [e.key] }
        return shown.first { $0.review != nil }.map { [$0.key] } ?? []
    }

    /// The next ticket after `key` that waits for an approve. It wraps.
    static func nextTicket(after key: String, in shown: [Entry]) -> Entry? {
        let at = shown.firstIndex { $0.key == key }
        let order = at.map { Array(shown[($0 + 1)...]) + Array(shown[..<$0]) } ?? shown
        return order.first { $0.key != key && gate($0) == .open && approval($0) != .approved }
    }

    /// A row of the tree. A tree row has its depth for the whole tree.
    enum TreeRow: Hashable {
        case ticket(Entry, open: Bool, busy: Bool)
        case note(ticket: String, text: String, loading: Bool)
        case tree(ticket: String, desk: String, FileTree.Row)
    }

    /// The rows of the tree. An open ticket follows with its files, or with a note.
    static func rows(_ groups: [EpicChangesGroup], open: Set<String>, view: FileView, busy: Set<String> = []) -> [TreeRow] {
        var out: [TreeRow] = []
        for g in groups {
            let e = g.entry
            let isOpen = e.review != nil && open.contains(e.key)
            out.append(.ticket(e, open: isOpen, busy: busy.contains(e.key)))
            guard isOpen else { continue }
            guard let tree = g.tree, let desk = g.desk else {
                if let note = g.note { out.append(.note(ticket: e.key, text: note, loading: g.loading)) }
                continue
            }
            var rows = tree.rows(view)
            // A part ticket is one part. Its part row goes, and its children move up one level.
            let single = e.part != nil
            if single, let first = rows.first, first.kind == .part || first.kind == .head { rows.removeFirst() }
            let lift = single && view == .tree ? 0 : 1
            if rows.isEmpty {
                out.append(.note(ticket: e.key, text: g.files.isEmpty ? "No changed files." : "No files match.", loading: false))
                continue
            }
            for var r in rows {
                r.depth += lift
                out.append(.tree(ticket: e.key, desk: desk.id, r))
            }
        }
        return out
    }

    /// The files in the order of the tree, over the open tickets. A closed folder does not hide its files.
    static func steps(_ groups: [EpicChangesGroup], open: Set<String>, view: FileView) -> [(desk: String, file: String)] {
        groups.flatMap { g -> [(desk: String, file: String)] in
            guard open.contains(g.entry.key), let desk = g.desk, let tree = g.tree else { return [] }
            return tree.steps(view).map { (desk: desk.id, file: $0.id) }
        }
    }
}

/// One ticket of the tree: an entry, its files and the reason that it has no files.
struct EpicChangesGroup {
    let entry: EpicChanges.Entry
    let files: [ReviewFile]
    /// The text instead of the files: "On mini · offline", or loading.
    let note: String?
    /// The review desk, for the pick.
    let desk: ReviewDesk?
    /// The desk has its detail.
    var loaded = true
    /// The read of the detail runs now.
    var loading = false
    /// The rows of the ticket. Nil when the ticket is closed or not loaded.
    var tree: FileTree?
}

// ─── Views ───────────────────────────────────────────────────────────────────

/// The row of a ticket in the tree. Line 1: the key and the title. Line 2: the work status, the source and the size.
/// The icon button at the end approves, or takes the approval back.
final class EpicTicketRow: TreeRow {
    let approveButton: IconButton?

    init(_ e: EpicChanges.Entry, mark: ReviewMark?, gate: EpicChanges.ApproveGate, approval: EpicChanges.ApprovalState, info: ReviewApproval?,
         open: Bool, busy: Bool, showApproved: Bool, zone: TimeZone = .current,
         toggle: @escaping () -> Void, approve: @escaping () -> Void, unapprove: @escaping () -> Void, go: @escaping (Route) -> Void) {
        let canOpen = e.review != nil
        var head: [NSView] = [canOpen ? Glyph(open ? "chevron.down" : "chevron.right", color: Palette.dim, size: 9) : Spacer(9)]
        let key = NSTextField.text(e.key, size: 12, weight: .bold, color: Palette.acc, mono: true)
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        let title = NSTextField.text((e.parent == nil ? "" : "↳ ") + e.title, size: 12.5, weight: .medium, color: approval == .approved ? Palette.mut : Palette.fg)
        title.lineBreakMode = .byTruncatingTail
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        title.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        head += [key, title]

        var line: [NSView] = []
        if let mark {
            let word = NSTextField.text("\(mark.glyph) \(mark.word)", size: 11.5, weight: .semibold, color: mark.color)
            word.setAccessibilityLabel(mark.word)
            word.setContentCompressionResistancePriority(.required, for: .horizontal)
            line.append(word)
        } else {
            line.append(NSTextField.text("○ No changes", size: 11.5, weight: .semibold, color: Palette.dim))
        }
        if approval == .changedSince {
            let by = info?.staleBy == .worked ? "The agent worked since approval ·" : "New commits since approval ·"
            let stale = NSTextField.text(by, size: 11.5, color: Palette.warn)
            stale.setContentCompressionResistancePriority(.init(500), for: .horizontal)
            line.append(stale)
        }
        var label = "\(e.key), \(e.title)"
        if let s = e.review {
            let source = NSTextField.text(EpicChanges.sourceLine(s, zone: zone, withState: false), size: 11.5, color: Palette.mut)
            source.lineBreakMode = .byTruncatingTail
            source.setContentHuggingPriority(.init(1), for: .horizontal)
            source.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            let c = EpicChanges.counts(e)
            let add = NSTextField.text("+\(c.added)", size: 11, color: Palette.ok, mono: true)
            let del = NSTextField.text("−\(c.removed)", size: 11, color: Palette.bad, mono: true)
            [add, del].forEach { $0.setContentCompressionResistancePriority(.required, for: .horizontal) }
            line += [source, add, del]
            label += ", \(mark?.word ?? ""), \(c.files) files, \(open ? "open" : "closed")"
        } else {
            line.append(NSTextField.text("No recorded changes", size: 11.5, color: Palette.mut))
            if let pr = e.pr {
                let b = ActionButton("PR #\(pr.number)" + (pr.merged ? " merged" : ""), style: .link) {
                    pr.url.flatMap(URL.init(string:)).map { NSWorkspace.shared.open($0) }
                }
                b.isEnabled = pr.url != nil
                line += [NSTextField.text("·", size: 11.5, color: Palette.dim), b]
            }
            line.append(Spacer())
            label += ", no changes"
        }
        let top = NSStackView(h: head, spacing: 6)
        let bottom = NSStackView(h: line, spacing: 6)
        bottom.edgeInsets = NSEdgeInsets(top: 0, left: 15, bottom: 0, right: 0)
        let column = NSStackView(v: [top, bottom], spacing: 2)
        top.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        bottom.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        column.setContentHuggingPriority(.init(1), for: .horizontal)
        column.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        var views: [NSView] = [column]
        var button: IconButton?
        if busy {
            views.append(Spinner())
        } else if approval == .approved {
            let b = IconButton("checkmark.circle.fill", label: "\(e.key) is approved. Undo the approval.", tip: "Approved. Click to undo.", unapprove)
            b.show("checkmark.circle.fill", Palette.ok)
            button = b
        } else if case .open = gate {
            let b = IconButton("checkmark.circle", label: "Approve \(e.key)",
                               tip: "Approve \(e.key). It sends no prompt to the agent." + (showApproved ? "" : " The ticket hides."), approve)
            b.show("checkmark.circle", Palette.ok)
            button = b
        } else if case .blocked(let why) = gate {
            let b = IconButton("checkmark.circle", label: why, tip: why)
            b.show("checkmark.circle", Palette.dim)
            b.isEnabled = false
            button = b
        }
        button.map { views.append($0) }
        approveButton = button
        super.init(views, height: 46, inset: 6, label: label, onClick: canOpen ? toggle : nil)
        stack.spacing = 6
        if canOpen {
            fold = (open, toggle)
            setAccessibilityExpanded(open)
        }
        if approval == .approved { alphaValue = 0.75 }
        copyID = e.key
        menuItems = { [ClosureItem("Open \(e.key)") { go(.item(e.key, .overview)) }, ClosureItem("Copy Key") { RowActions.copy(e.key) }] }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The left side of the epic Changes tab: the header with the file switches, and the ticket tree.
/// It is the epic counterpart of `FilePanel`. Main thread only.
final class EpicChangesPanel: NSObject {
    var toggle: (String) -> Void = { _ in }
    var approve: (EpicChanges.Entry) -> Void = { _ in }
    var unapprove: (EpicChanges.Entry) -> Void = { _ in }
    /// A click on a file row.
    var open: (ReviewDesk, ReviewFile) -> Void = { _, _ in }
    var go: (Route) -> Void = { _ in }
    var flip: (FileGroup) -> Void = { _ in }
    var setView: (FileView) -> Void = { _ in }
    var showApproved: () -> Void = {}
    /// A folder opened or closed: build the page again.
    var changed: () -> Void = {}
    var zone = TimeZone.current

    let head = NSStackView(v: [], spacing: 8)
    /// The header and the rows. It moves between the page side and the large view, so the scroll position stays.
    let card = ScrollCard(keep: "epic.files", framed: false)
    private let count = NSTextField.text("", size: 12, color: Palette.dim)
    private lazy var view = Segmented(["", ""], selected: 0, label: "File view") { [weak self] i in self?.setView(i == 0 ? .tree : .list) }
    private var chips: [FileGroup: SwitchChip] = [:]

    override init() {
        super.init()
        for (i, (symbol, name)) in [("list.bullet.indent", "Tree view"), ("list.bullet", "List view")].enumerated() {
            view.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: name), forSegment: i)
            view.setToolTip(name, forSegment: i)
            view.setWidth(28, forSegment: i)
        }
        let top = NSStackView(h: [NSTextField.text("Files", size: 12.5, weight: .semibold), count, Spacer(), view], spacing: 6)
        let row = NSStackView(h: [], spacing: 4)
        row.distribution = .fillEqually
        for (g, color) in [(FileGroup.new, Palette.ok), (.changed, Palette.warn), (.deleted, Palette.bad)] {
            let c = SwitchChip(g.letter, g.word, color: color) { [weak self] in self?.flip(g) }
            chips[g] = c
            row.addArrangedSubview(c)
        }
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.group)
        row.setAccessibilityLabel("Show files")
        head.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        [top, row].forEach { head.addFull($0) }
    }

    /// `counts` are the files of the loaded tickets. `shown` and `total` are for the line of the header.
    func refresh(rows: [EpicChanges.TreeRow], groups: [EpicChangesGroup], pick: (desk: String, file: String)?, view: FileView, hidden: Set<FileGroup>,
                 counts: [FileGroup: Int], shown: Int, total: Int, allApproved: Bool, showingApproved: Bool) {
        count.stringValue = "\(shown) shown · \(total) file\(total == 1 ? "" : "s")"
        self.view.selectedSegment = view == .tree ? 0 : 1
        for (g, c) in chips { c.set(on: !hidden.contains(g), count: counts[g] ?? 0) }
        let desks = Dictionary(groups.compactMap { g in g.desk.map { ($0.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let list = NSStackView(v: [], spacing: 1)
        list.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 8, right: 6)
        if allApproved {
            let show = ActionButton("Show approved", style: .link) { [weak self] in self?.showApproved() }
            let note = NSStackView(v: [NSTextField.text("✓", size: 20, color: Palette.ok), NSTextField.text("All tickets in this view are approved.", size: 12.5, color: Palette.dim), show],
                                   spacing: 6, align: .centerX)
            note.edgeInsets = NSEdgeInsets(top: 28, left: 8, bottom: 12, right: 8)
            list.addFull(note)
        } else if rows.isEmpty {
            list.addFull(NSTextField.text("No items match.", size: 12.5, color: Palette.dim))
        }
        for (n, r) in rows.enumerated() {
            let v: NSView
            switch r {
            case .ticket(let e, let open, let busy):
                v = ticket(e, open: open, busy: busy, showApproved: showingApproved)
                if n > 0 { list.setCustomSpacing(5, after: list.arrangedSubviews.last ?? v) }
            case .note(_, let text, let loading):
                var views: [NSView] = []
                if loading { views.append(Spinner()) }
                views.append(NSTextField.text(text, size: 12, color: Palette.dim))
                let s = NSStackView(h: views, spacing: 8)
                s.edgeInsets = NSEdgeInsets(top: 4, left: 34, bottom: 4, right: 6)
                v = s
            case .tree(_, let deskID, let row):
                guard let desk = desks[deskID] else { continue }
                v = tree(row, desk: desk, view: view, pick: pick)
            }
            list.addFull(v)
        }
        card.set(header: head, body: list, place: "epic.files")
    }

    private func ticket(_ e: EpicChanges.Entry, open: Bool, busy: Bool, showApproved: Bool) -> NSView {
        EpicTicketRow(e, mark: EpicChanges.mark(e), gate: EpicChanges.gate(e), approval: EpicChanges.approval(e), info: EpicChanges.approvalInfo(e),
                      open: open, busy: busy, showApproved: showApproved, zone: zone,
                      toggle: { [weak self] in self?.toggle(e.key) }, approve: { [weak self] in self?.approve(e) },
                      unapprove: { [weak self] in self?.unapprove(e) }, go: { [weak self] in self?.go($0) })
    }

    private func tree(_ r: FileTree.Row, desk: ReviewDesk, view: FileView, pick: (desk: String, file: String)?) -> NSView {
        switch r.kind {
        case .head:
            let t = NSTextField.text(r.name, size: 11.5, weight: .semibold, color: Palette.mut, mono: true)
            let s = NSStackView(h: [t, Spacer()])
            s.edgeInsets = NSEdgeInsets(top: 6, left: 6 + CGFloat(r.depth) * 14, bottom: 2, right: 6)
            return s
        case .part, .repo, .folder:
            return FilePanel.folderRow(r, desk: desk) { [weak self, weak desk] in
                guard let desk else { return }
                if desk.collapsed.contains(r.id) { desk.collapsed.remove(r.id) } else { desk.collapsed.insert(r.id) }
                self?.changed()
            }
        case .file:
            let selected = pick?.desk == desk.id && pick?.file == r.file?.id
            return FilePanel.fileRow(r, desk: desk, view: view, answered: desk.answeredByFile[r.id] ?? 0, selected: selected) { [weak self, weak desk] f in
                guard let desk else { return }
                self?.open(desk, f)
            }
        }
    }
}
