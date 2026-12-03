import Cocoa
import OverSireCore
import OverSireAI

// Project settings › Tests: the test map of each repo and the Verify settings of the project (OVERSIRE-636).

extension ProjectSettingsPage {
    func tests(_ body: NSStackView, _ p: ProjectSummary) {
        let key = p.identifier.uppercased()
        let book = data.testMaps
        let entries = PROJECTS_CFG.local(key).github
        book.load(entries, force: false)
        let repos = TestMapBook.repos(of: PROJECTS_CFG.local(key), known: book.known)
        if testsView?.project != key {
            testsView = TestMapsView(book: book, project: key, repos: repos) { [weak self] in self?.reload() }
        }
        guard let v = testsView else { return }
        v.repos = repos
        v.places = data.agentPlaces.machines.map(\.name)
        v.openLinks = { [weak self] in self?.go(.projectSettings(key, .links)) }
        v.build(body)
    }
}

/// The changes from one list of suites to another, as `+` and `−` lines.
struct TestMapDiff: Equatable {
    struct Line: Equatable {
        var sign: String
        var text: String
    }

    var lines: [Line] = []
    var rulesAdded = 0, rulesRemoved = 0, unitsAdded = 0, unitsRemoved = 0, unitsChanged = 0

    init(from old: [TestMapSuite], to new: [TestMapSuite]) {
        let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newByID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in (old.map(\.id) + new.map(\.id)).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } } {
            let a = oldByID[id], b = newByID[id]
            let ua = Dictionary((a?.units ?? []).map { ($0.name, $0) }, uniquingKeysWith: { x, _ in x })
            let ub = Dictionary((b?.units ?? []).map { ($0.name, $0) }, uniquingKeysWith: { x, _ in x })
            for u in b?.units ?? [] {
                if let was = ua[u.name] {
                    if was != u {
                        unitsChanged += 1
                        lines.append(Line(sign: "−", text: Self.unit(was)))
                        lines.append(Line(sign: "+", text: Self.unit(u)))
                    }
                } else {
                    unitsAdded += 1
                    lines.append(Line(sign: "+", text: Self.unit(u)))
                }
            }
            for u in a?.units ?? [] where ub[u.name] == nil {
                unitsRemoved += 1
                lines.append(Line(sign: "−", text: Self.unit(u)))
            }
            let ra = Self.rules(a), rb = Self.rules(b)
            for r in rb where !ra.contains(r) {
                rulesAdded += 1
                lines.append(Line(sign: "+", text: r))
            }
            for r in ra where !rb.contains(r) {
                rulesRemoved += 1
                lines.append(Line(sign: "−", text: r))
            }
        }
    }

    /// "+3 rules, 1 unit changed".
    var summary: String {
        var parts: [String] = []
        func n(_ c: Int, _ w: String) -> String { "\(c) \(w)\(c == 1 ? "" : "s")" }
        if rulesAdded > 0 { parts.append("+" + n(rulesAdded, "rule")) }
        if rulesRemoved > 0 { parts.append("−" + n(rulesRemoved, "rule")) }
        if unitsAdded > 0 { parts.append("+" + n(unitsAdded, "unit")) }
        if unitsRemoved > 0 { parts.append("−" + n(unitsRemoved, "unit")) }
        if unitsChanged > 0 { parts.append(n(unitsChanged, "unit") + " changed") }
        return parts.isEmpty ? "no changes" : parts.joined(separator: ", ")
    }

    private static func unit(_ u: TestMapUnit) -> String {
        "unit \(u.name): " + u.globs.joined(separator: ", ") + (u.args.map { " · " + $0.joined(separator: " ") } ?? "")
    }

    private static func rules(_ s: TestMapSuite?) -> [String] {
        (s?.rules ?? []).map { "rule \($0.glob) → " + TestMapsView.target($0) }
    }
}

/// The parts of the Tests section. It keeps the edit state between the builds of the page.
final class TestMapsView {
    /// The feature of the CI attestation (T5). Until the home has it, the T5 controls stay off.
    static let attestFeature = "verify-attest"

    let book: TestMapBook
    let project: String
    var repos: [String]
    var places: [String] = []
    var openLinks: () -> Void = {}
    private let reload: () -> Void

    /// The repo of the open editor.
    private(set) var editing: String?
    private var draft: [TestMapSuite] = []
    private var draftBase = 0
    /// True: the editor changes the AI proposal, and Save approves it.
    private var draftProposal = false
    private var reviewing: Set<String> = []
    private var expanded: Set<String> = []
    private var notes: [String: (Tone, String, Bool)] = [:]
    private var busy: [String: String] = [:]
    private var historyAsked: Set<String> = []

    var isEditing: Bool { editing != nil }

    init(book: TestMapBook, project: String, repos: [String], reload: @escaping () -> Void) {
        self.book = book
        self.project = project
        self.repos = repos
        self.reload = reload
    }

    func dropDraft() {
        editing = nil
        draft = []
    }

    func build(_ body: NSStackView) {
        switch book.state {
        case .unknown:
            body.addFull(Banner(.queued, title: "Reading the test maps from the home daemon…"))
            return
        case .none:
            body.addFull(Banner(.idle, title: "Test maps live on the home daemon.", body: "Install the daemon in Settings › Machines."))
            return
        case .offline:
            body.addFull(Banner(.warning, title: "The home daemon does not answer.", body: "The test maps show when it is online again.",
                                actions: [ActionButton("Try again") { [weak self] in self?.book.load(self?.repos ?? [], force: true) }]))
            return
        case .old(let home):
            body.addFull(Banner(.idle, title: "Update OverSire on \(home) to use test maps."))
            return
        case .ready(let home):
            if repos.isEmpty {
                body.addFull(Banner(.idle, title: "This project has no GitHub repo.", body: "Add a repo or an organization in Links. Then its test map shows here.",
                                    actions: [ActionButton("Open Links") { [weak self] in self?.openLinks() }]))
                return
            }
            for r in repos { body.addFull(repoCard(r, home: home)) }
            body.addFull(verifyCard(home: home))
        }
    }

    // MARK: The card of a repo

    private func shared(_ home: String) -> Chiplet {
        Chiplet("Shared in the group · \(home)", symbol: "externaldrive.connected.to.line.below", color: Palette.acc)
    }

    private func repoCard(_ repo: String, home: String) -> Card {
        let c = Card(title: repo, trailing: [shared(home)])
        let v = book.view(repo)
        if let (tone, text, reload) = notes[repo] {
            let again = ActionButton("Reload") { [weak self] in
                self?.notes[repo] = nil
                self?.dropDraft()
                self?.book.load([repo], force: true)
                self?.reload()
            }
            c.add(Banner(tone, title: text, actions: reload ? [again] : [ActionButton("Dismiss") { [weak self] in self?.notes[repo] = nil; self?.reload() }]))
        }
        guard let v else {
            c.add(NSTextField.text("No test map yet. A change in this repo runs all tests.", size: 12, color: Palette.dim, lines: 2))
            c.add(NSStackView(h: [Spacer(), aiButton(repo, mode: .draft), refreshButton(repo)], spacing: 6))
            return c
        }
        if editing == repo {
            c.add(editor(repo))
            return c
        }
        if let p = v.map.pending { c.add(proposal(repo, v.map, p)) }
        if reviewing.contains(repo), let p = v.map.pending { c.add(review(TestMapDiff(from: v.map.suites, to: p.suites))) }

        let history = ActionButton("History", symbol: "clock.arrow.circlepath") { [weak self] in
            Disclosure.expand("tests-history-\(repo)")
            self?.reload()
        }
        let edit = ActionButton("Edit", symbol: "pencil") { [weak self] in self?.startEdit(repo, v.map.suites, base: v.map.revision, proposal: false) }
        c.add(NSStackView(h: suiteChips(v) + [Spacer(), edit, history, aiButton(repo, mode: .check), refreshButton(repo)], spacing: 6))
        c.add(table(repo, v))
        c.add(historyPart(repo, v.map))
        return c
    }

    private func aiButton(_ repo: String, mode: TestMapPrompts.Mode) -> ActionButton {
        let title = busy[repo] ?? (mode == .draft ? "Draft with AI" : "Ask AI to check")
        let b = ActionButton(title, symbol: "sparkles") { [weak self] in self?.askAI(repo, mode: mode) }
        b.isEnabled = busy[repo] == nil
        return b
    }

    private func refreshButton(_ repo: String) -> ActionButton {
        let b = ActionButton("Refresh", symbol: "arrow.clockwise") { [weak self] in self?.refresh(repo) }
        b.toolTip = "Read the build graph again from the checkout on this Mac."
        b.isEnabled = busy[repo] == nil
        return b
    }

    static func kindName(_ k: TestMapKind) -> String {
        switch k {
        case .swiftpm: return "SwiftPM"
        case .go: return "Go"
        case .xcode: return "Xcode"
        case .node: return "Node"
        case .cargo: return "Cargo"
        case .ai: return "AI map"
        case .manual: return "Manual map"
        }
    }

    static func unitNoun(_ k: TestMapKind, _ n: Int) -> String {
        let w: String
        switch k {
        case .swiftpm: w = "test target"
        case .go: w = "package"
        case .xcode: w = "test plan"
        case .node: w = "workspace"
        case .cargo: w = "crate"
        case .ai, .manual: w = "unit"
        }
        return "\(n) \(w)\(n == 1 ? "" : "s")"
    }

    static func target(_ r: TestMapRule) -> String {
        switch r.target {
        case .all: return "All tests"
        case .none: return "No tests"
        case .units: return (r.units ?? []).joined(separator: ", ")
        }
    }

    private func unitCount(_ s: TestMapSuite, _ v: TestMapView) -> Int {
        v.graphs?.first { $0.suite == s.id }?.units.count ?? s.units?.count ?? 0
    }

    // One chip for each suite, and one for its state: a shape, a word and a color.
    private func suiteChips(_ v: TestMapView) -> [NSView] {
        var out: [NSView] = []
        let off = v.map.state == .off
        for s in v.map.suites {
            out.append(Chiplet("\(Self.kindName(s.kind)) · \(Self.unitNoun(s.kind, unitCount(s, v)))", symbol: "testtube.2", color: Palette.fg))
            out.append(off ? Chiplet("Off", symbol: "triangle.fill", color: Palette.warn) : Chiplet("Active", symbol: "circle.fill", color: Palette.ok))
        }
        for s in v.map.pending?.suites ?? [] where !v.map.suites.contains(where: { $0.id == s.id }) {
            out.append(Chiplet("\(Self.kindName(s.kind)) · \(Self.unitNoun(s.kind, s.units?.count ?? 0))", symbol: "testtube.2", color: Palette.fg))
            out.append(Chiplet("AI draft waits", symbol: "circle", color: Palette.acc))
        }
        return out
    }

    // MARK: Map table

    static func sourceWord(_ s: TestMapSource?) -> String {
        switch s {
        case .default?: return "Default"
        case .user?: return "You"
        case .ai?: return "AI"
        case nil: return "Adapter"
        }
    }

    private func source(_ s: TestMapSource?) -> Chiplet {
        let w = Self.sourceWord(s)
        switch s {
        case .default?: return Chiplet(w, symbol: "gearshape", color: Palette.dim)
        case .user?: return Chiplet(w, symbol: "person", color: Palette.mut)
        case .ai?: return Chiplet(w, symbol: "sparkles", color: Palette.acc)
        case nil: return Chiplet(w, symbol: "hammer", color: Palette.mut)
        }
    }

    /// `fill`: the cell takes the free width and gives it up first.
    private func cell(_ text: String, width: CGFloat? = nil, mono: Bool = false, color: NSColor = Palette.fg, weight: NSFont.Weight = .regular,
                      fill: Bool = false) -> NSTextField {
        let t = NSTextField.text(text, size: 12, weight: weight, color: color, mono: mono)
        t.lineBreakMode = .byTruncatingMiddle
        if let width { t.widthAnchor.constraint(equalToConstant: width).isActive = true }
        if fill {
            t.lineBreakMode = .byTruncatingTail
            t.setContentHuggingPriority(.init(1), for: .horizontal)
            t.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        }
        return t
    }

    private func table(_ repo: String, _ v: TestMapView) -> ListCard {
        let list = ListCard()
        let all = expanded.contains(repo)
        for s in v.map.suites {
            let units: [(name: String, reads: [String], deps: Int?, args: [String], src: TestMapSource?)]
            if let g = v.graphs?.first(where: { $0.suite == s.id }) {
                units = g.units.map { u in (u.label ?? u.name, u.reads.map { $0.deep == true ? $0.path + "/**" : $0.path }, u.deps?.count, u.args ?? [], nil) }
            } else {
                units = (s.units ?? []).map { ($0.name, $0.globs, nil, $0.args ?? [], s.kind == .manual ? .user : .ai) }
            }
            let cap = all || units.count <= 15 ? units.count : 12
            for u in units.prefix(cap) {
                let more = u.reads.count > 1 ? "+\(u.reads.count - 1)" : ""
                let deps = u.deps.map { "\($0) dep\($0 == 1 ? "" : "s")" } ?? ""
                let args = u.args.joined(separator: " ")
                let label = "Unit \(u.name). Reads \(u.reads.joined(separator: ", ")). \(deps). \(args.isEmpty ? "" : "Args \(args).") Source \(Self.sourceWord(u.src))."
                list.add(Row([Glyph("shippingbox", size: 11), cell(u.name, width: 180, weight: .medium), cell(u.reads.first ?? "", mono: true, color: Palette.mut, fill: true),
                              cell(more, width: 28, color: Palette.dim),
                              cell(deps, width: 56, color: Palette.dim), cell(args, width: 190, mono: true, color: Palette.dim), source(u.src)],
                             height: 32, label: label) {})
            }
            if units.count > cap {
                list.add(Row([Glyph("chevron.down", color: Palette.acc, size: 10),
                              NSTextField.text("Show all \(units.count) units", size: 12, color: Palette.acc), Spacer()], height: 30,
                             label: "Show all \(units.count) units") { [weak self] in
                    self?.expanded.insert(repo)
                    self?.reload()
                })
            }
            for r in s.rules ?? [] {
                let to = Self.target(r)
                let note = r.note.map { " · \($0)" } ?? ""
                list.add(Row([Glyph("arrow.turn.down.right", size: 11), cell(r.glob, width: 230, mono: true), cell("→ " + to + note, color: Palette.mut),
                              Spacer(), source(r.source)], height: 32, label: "Rule \(r.glob): \(to).\(note)") {})
            }
        }
        if let u = v.unmapped, u.files > 0 {
            let dirs = u.dirs.prefix(3).map { $0.dir + "/" }.joined(separator: ", ") + (u.dirs.count > 3 ? " +\(u.dirs.count - 3)" : "")
            let text = "Unmapped: \(u.files) file\(u.files == 1 ? "" : "s") in \(dirs)"
            let none = ActionButton("Mark as no tests…") { [weak self] in self?.markUnmapped(repo, v, target: .none) }
            let assign = ActionButton("Assign to units…") { [weak self] in self?.markUnmapped(repo, v, target: .units) }
            list.add(Row([Glyph("questionmark.folder", color: Palette.warn, size: 12), cell(text, color: Palette.fg, weight: .medium),
                          cell("· A change there runs all tests", color: Palette.dim, fill: true), none, assign],
                         height: 38, label: text + ". A change there runs all tests.") {})
        }
        let month = Date().addingTimeInterval(-30 * 86_400)
        let suspects = (v.suspects ?? []).filter { $0.at > month }
        if !suspects.isEmpty {
            let text = "\(suspects.count) map error\(suspects.count == 1 ? "" : "s") in 30 days"
            let units = Set(suspects.map(\.unit)).sorted().prefix(3).joined(separator: ", ")
            list.add(Row([Glyph("exclamationmark.triangle.fill", color: Palette.warn, size: 12), cell(text, weight: .medium),
                          cell("· \(units) failed while the map said that no change reached them", color: Palette.dim, fill: true),
                          NSTextField.text("Ask AI to check", size: 12, color: Palette.acc)],
                         height: 34, label: "Warning: \(text). Ask AI to check the map.") { [weak self] in self?.askAI(repo, mode: .check) })
        }
        if v.map.suites.isEmpty {
            list.add(Row([NSTextField.text("The map has no suites. A change runs all tests.", size: 12, color: Palette.dim), Spacer()], height: 34,
                         label: "The map has no suites"))
        }
        return list
    }

    // MARK: Proposal

    private func proposal(_ repo: String, _ map: TestMap, _ p: TestMapProposal) -> Banner {
        let diff = TestMapDiff(from: map.suites, to: p.suites)
        let what = p.mode == .draft ? "AI draft waits" : "AI check waits"
        let open = reviewing.contains(repo)
        let review = ActionButton(open ? "Hide" : "Review") { [weak self] in
            if open { self?.reviewing.remove(repo) } else { self?.reviewing.insert(repo) }
            self?.reload()
        }
        let approve = ActionButton("Approve", style: .primary) { [weak self] in self?.decide(repo, map, approve: true) }
        let edit = ActionButton("Edit") { [weak self] in self?.startEdit(repo, p.suites, base: map.revision, proposal: true) }
        let reject = ActionButton("Reject", style: .danger) { [weak self] in self?.decide(repo, map, approve: false) }
        let by = [p.engine, relativeTime(p.at)].compactMap { $0 }.joined(separator: " · ")
        let notes = (p.notes ?? []).prefix(3).joined(separator: " ")
        let body = [diff.summary + ".", notes].filter { !$0.isEmpty }.joined(separator: " ")
        return Banner(.question, title: what, body: "\(body)\n\(by)", actions: [review, approve, edit, reject])
    }

    private func review(_ d: TestMapDiff) -> ListCard {
        let list = ListCard()
        for l in d.lines {
            let add = l.sign == "+"
            let sign = NSTextField.text(l.sign, size: 13, weight: .bold, color: add ? Palette.ok : Palette.bad, mono: true)
            sign.widthAnchor.constraint(equalToConstant: 14).isActive = true
            list.add(Row([sign, cell(l.text, mono: true), Spacer()], height: 28, label: (add ? "Added: " : "Removed: ") + l.text) {})
        }
        if d.lines.isEmpty { list.add(Row([NSTextField.text("The proposal changes nothing.", size: 12, color: Palette.dim), Spacer()], height: 30)) }
        return list
    }

    // MARK: History

    private func historyPart(_ repo: String, _ map: TestMap) -> Disclosure {
        let d = Disclosure("History", id: "tests-history-\(repo)")
        if !historyAsked.contains(repo) {
            historyAsked.insert(repo)
            book.loadHistory(repo) { _ in }
        }
        guard let revs = book.history[repo] else {
            d.add(Row([NSTextField.text("Reading the history…", size: 12, color: Palette.dim), Spacer()], height: 32))
            return d
        }
        let undo = ActionButton("Undo last change", symbol: "arrow.uturn.backward") { [weak self] in
            self?.restore(repo, revision: map.revision - 1, base: map.revision)
        }
        undo.isEnabled = map.revision > 1
        d.add(NSStackView(h: [NSTextField.text("Each change keeps the map before it. A restore makes a new revision.", size: 11.5, color: Palette.dim), Spacer(), undo],
                          spacing: 6))
        for r in revs {
            let current = r.revision == map.revision
            let what = r.summary ?? r.action.rawValue.capitalized
            let tail: NSView = current ? Chiplet("Current", symbol: "checkmark", color: Palette.ok)
                : ActionButton("Restore") { [weak self] in self?.restore(repo, revision: r.revision, base: map.revision) }
            let text = "r\(r.revision) · \(relativeTime(r.at)) · \(r.actor) · \(what)"
            d.add(Row([cell("r\(r.revision)", width: 34, mono: true, color: Palette.dim), cell(relativeTime(r.at), width: 80, color: Palette.dim),
                       cell(r.actor, width: 90), cell(what, color: Palette.mut), Spacer(), tail], height: 34, label: text) {})
        }
        if revs.isEmpty { d.add(Row([NSTextField.text("No history yet.", size: 12, color: Palette.dim), Spacer()], height: 32)) }
        return d
    }

    // MARK: Editor

    private func startEdit(_ repo: String, _ suites: [TestMapSuite], base: Int, proposal: Bool) {
        editing = repo
        draft = suites
        draftBase = base
        draftProposal = proposal
        notes[repo] = nil
        reload()
    }

    private func markUnmapped(_ repo: String, _ v: TestMapView, target: TestMapTarget) {
        var suites = v.map.suites
        if suites.isEmpty { suites = [TestMapSuite(id: "manual:.", kind: .manual, root: ".")] }
        let globs = (v.unmapped?.dirs ?? []).map { $0.dir + "/**" }
        suites[0].rules = (suites[0].rules ?? []) + globs.map { TestMapRule(glob: $0, target: target, units: target == .units ? [] : nil, source: .user) }
        startEdit(repo, suites, base: v.map.revision, proposal: false)
    }

    private static let targets: [(TestMapTarget, String)] = [(.all, "All tests"), (.none, "No tests"), (.units, "Units")]

    private func editor(_ repo: String) -> NSView {
        let box = MapEditor()
        box.onSave = { [weak self] in self?.saveDraft(repo) }
        box.onCancel = { [weak self] in self?.cancelEdit() }
        let head = draftProposal ? "Edit the AI proposal. Save approves it." : "Edit the map. Graph suites take rules only."
        box.addFull(NSTextField.text(head, size: 12, color: Palette.dim))
        for (i, s) in draft.enumerated() {
            box.addFull(NSTextField.text("\(Self.kindName(s.kind)) · \(s.root)", size: 12.5, weight: .semibold))
            if s.kind == .ai || s.kind == .manual {
                for (j, u) in (s.units ?? []).enumerated() { box.addFull(unitEditor(box, i, j, u)) }
                box.addFull(NSStackView(h: [ActionButton("Add unit", symbol: "plus") { [weak self] in
                    self?.draft[i].units = (self?.draft[i].units ?? []) + [TestMapUnit(name: "", globs: [])]
                    self?.reload()
                }, Spacer()], spacing: 6))
            }
            for (j, r) in (s.rules ?? []).enumerated() { box.addFull(ruleEditor(box, i, j, r)) }
            box.addFull(NSStackView(h: [ActionButton("Add rule", symbol: "plus") { [weak self] in
                self?.draft[i].rules = (self?.draft[i].rules ?? []) + [TestMapRule(glob: "", target: .none, source: .user)]
                self?.reload()
            }, Spacer()], spacing: 6))
        }
        let cancel = ActionButton("Cancel") { [weak self] in self?.cancelEdit() }
        let save = ActionButton(draftProposal ? "Save and approve" : "Save", style: .primary) { [weak self] in self?.saveDraft(repo) }
        box.addFull(NSStackView(h: [NSTextField.text("⌘S saves. Esc cancels.", size: 11, color: Palette.dim), Spacer(), cancel, save], spacing: 6))
        return box
    }

    private func ruleEditor(_ box: MapEditor, _ i: Int, _ j: Int, _ r: TestMapRule) -> NSView {
        let glob = box.field(r.glob, placeholder: "Sources/Shared/**", label: "Glob of rule \(j + 1)") { [weak self] in self?.draft[i].rules?[j].glob = $0 }
        glob.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let pick = PopUp(Self.targets.map(\.1), selected: Self.targets.firstIndex { $0.0 == r.target } ?? 0, label: "Target of rule \(j + 1)") { [weak self] k in
            self?.draft[i].rules?[j].target = Self.targets[k].0
            self?.reload()
        }
        var row: [NSView] = [Glyph("arrow.turn.down.right", size: 11), glob, pick]
        if r.target == .units {
            row.append(box.field((r.units ?? []).joined(separator: ", "), placeholder: "Unit names, with commas", label: "Units of rule \(j + 1)") { [weak self] in
                self?.draft[i].rules?[j].units = Self.list($0, by: ",")
            })
        } else {
            row.append(Spacer())
        }
        row.append(ActionButton("Remove", style: .ghost) { [weak self] in
            self?.draft[i].rules?.remove(at: j)
            self?.reload()
        })
        return NSStackView(h: row, spacing: 6)
    }

    private func unitEditor(_ box: MapEditor, _ i: Int, _ j: Int, _ u: TestMapUnit) -> NSView {
        let name = box.field(u.name, placeholder: "Name", label: "Name of unit \(j + 1)") { [weak self] in self?.draft[i].units?[j].name = $0 }
        name.widthAnchor.constraint(equalToConstant: 130).isActive = true
        let globs = box.field(u.globs.joined(separator: ", "), placeholder: "Globs, with commas", label: "Globs of unit \(j + 1)") { [weak self] in
            self?.draft[i].units?[j].globs = Self.list($0, by: ",")
        }
        let args = box.field((u.args ?? []).joined(separator: " "), placeholder: "Args", label: "Args of unit \(j + 1)") { [weak self] in
            let a = Self.list($0, by: " ")
            self?.draft[i].units?[j].args = a.isEmpty ? nil : a
        }
        args.widthAnchor.constraint(equalToConstant: 140).isActive = true
        let remove = ActionButton("Remove", style: .ghost) { [weak self] in
            self?.draft[i].units?.remove(at: j)
            self?.reload()
        }
        return NSStackView(h: [Glyph("shippingbox", size: 11), name, globs, args, remove], spacing: 6)
    }

    private static func list(_ s: String, by sep: Character) -> [String] {
        s.split(separator: sep).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func cancelEdit() {
        guard let repo = editing else { return }
        dropDraft()
        notes[repo] = nil
        reload()
    }

    /// The first problem of the draft, in words. nil: the draft can go to home.
    static func problem(_ suites: [TestMapSuite]) -> String? {
        for s in suites {
            for u in s.units ?? [] {
                if u.name.isEmpty { return "Each unit needs a name." }
                if u.globs.isEmpty { return "The unit \(u.name) needs at least one glob." }
            }
            for r in s.rules ?? [] {
                if r.glob.isEmpty { return "Each rule needs a glob." }
                if r.target == .units, (r.units ?? []).isEmpty { return "The rule \(r.glob) needs at least one unit." }
            }
        }
        return nil
    }

    private func saveDraft(_ repo: String) {
        // A field that still has the focus gives its text first.
        NSApp.keyWindow?.makeFirstResponder(nil)
        if let p = Self.problem(draft) {
            notes[repo] = (.warning, p, false)
            reload()
            return
        }
        let suites = draft
        let done: (Result<TestMap, TestMapBook.Failure>) -> Void = { [weak self] r in self?.finish(repo, r, ok: nil) }
        if draftProposal {
            book.decide(repo, base: draftBase, approve: true, suites: suites, project: project, done: done)
        } else {
            let state = book.view(repo)?.map.state ?? .active
            book.save(repo, base: draftBase, state: state, suites: suites, project: project, done: done)
        }
    }

    private func finish<T>(_ repo: String, _ r: Result<T, TestMapBook.Failure>, ok: String?) {
        busy[repo] = nil
        switch r {
        case .success:
            if editing == repo { dropDraft() }
            notes[repo] = ok.map { (.ok, $0, false) }
        case .failure(.stale(let m)):
            notes[repo] = (.warning, "The map changed on \(m). Reload to see it.", true)
        case .failure(let f):
            notes[repo] = (.bad, f.localizedDescription, false)
        }
        reload()
    }

    // MARK: Actions

    private func decide(_ repo: String, _ map: TestMap, approve: Bool) {
        reviewing.remove(repo)
        book.decide(repo, base: map.revision, approve: approve, project: project) { [weak self] r in
            self?.finish(repo, r, ok: approve ? "The map now has the AI changes." : nil)
        }
    }

    private func restore(_ repo: String, revision: Int, base: Int) {
        guard revision >= 1 else { return }
        book.restore(repo, revision: revision, base: base, project: project) { [weak self] r in
            self?.finish(repo, r, ok: "The map is at the state of revision \(revision) again.")
        }
    }

    private func refresh(_ repo: String) {
        busy[repo] = "Reading…"
        reload()
        book.refresh(repo) { [weak self] r in self?.finish(repo, r, ok: nil) }
    }

    private func askAI(_ repo: String, mode: TestMapPrompts.Mode) {
        busy[repo] = "Asking AI…"
        reload()
        book.askAI(repo, mode: mode, project: project) { [weak self] r in self?.finish(repo, r, ok: nil) }
    }

    // MARK: Verify card

    private func verifyCard(home: String) -> Card {
        let c = Card(title: "Verify", trailing: [shared(home)])
        let first = repos.compactMap { book.settings[$0] }.first
        c.add(NSTextField.text("These settings apply to all repos of \(project): \(repos.joined(separator: ", ")).", size: 12, color: Palette.dim, lines: 2))

        let names = ["Any machine with a free slot"] + places
        let at = first?.runOn.flatMap { places.firstIndex(of: $0).map { $0 + 1 } } ?? 0
        c.add(field("Where to run", PopUp(names, selected: at, label: "Where to run") { [weak self] i in
            self?.setAll { $0.runOn = i == 0 ? nil : names[i] }
        }, help: "Full suites go to this machine. Affected tests run where the agent works."))

        let attest = book.homeFeatures.contains(Self.attestFeature)
        let modes: [(VerifyPushCheck, String)] = [(.warn, "Warn"), (.block, "Block"), (.off, "Off")]
        let push = Segmented(modes.map(\.1), selected: modes.firstIndex { $0.0 == (first?.pushCheck ?? .warn) } ?? 0, label: "Before push", enabled: attest) { [weak self] i in
            self?.setAll { $0.pushCheck = modes[i].0 }
        }
        c.add(field("Before push", push, help: "A push of a tree with no full local pass warns, stops, or goes on."))

        var boxes: [NSView] = []
        for repo in repos {
            let s = book.settings[repo]
            var names = (book.workflows[repo] ?? []).map(\.name)
            for j in s?.jobs ?? [] where !names.contains(j.workflow ?? j.job) { names.append(j.workflow ?? j.job) }
            for w in names {
                let on = s?.jobs.contains { ($0.workflow ?? $0.job) == w } ?? false
                let b = CheckBox("\(repo) · \(w)", on: on, label: "\(w) of \(repo): a local pass covers it") { [weak self] on in
                    self?.setOne(repo) { st in
                        st.jobs.removeAll { ($0.workflow ?? $0.job) == w }
                        if on { st.jobs.append(VerifyJobCover(workflow: w, job: "*", commands: [])) }
                    }
                }
                b.isEnabled = attest
                boxes.append(b)
            }
        }
        if boxes.isEmpty { boxes.append(NSTextField.text("No CI workflows known yet.", size: 12, color: Palette.dim)) }
        c.add(field("CI jobs that a local pass covers", NSStackView(v: boxes, spacing: 4)))
        if !attest {
            c.add(NSStackView(h: [Glyph("clock", color: Palette.dim, size: 11),
                                  NSTextField.text("Comes with CI attestation. Before push and the CI jobs turn on when \(home) has it.", size: 11.5, color: Palette.dim)],
                              spacing: 6))
        }
        return c
    }

    private func field(_ name: String, _ control: NSView, help: String? = nil) -> NSView {
        let n = NSTextField.text(name, size: 12, color: Palette.dim, lines: 2)
        n.widthAnchor.constraint(equalToConstant: 150).isActive = true
        var right: [NSView] = [control]
        if let help { right.append(NSTextField.text(help, size: 11.5, color: Palette.dim, lines: 2)) }
        let r = NSStackView(v: right, spacing: 4)
        r.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(h: [n, r], spacing: 12, align: .top)
        row.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        return row
    }

    private func current(_ repo: String) -> VerifyRepoSettings { book.settings[repo] ?? VerifyRepoSettings(repo: repo, pushCheck: .warn, jobs: []) }

    private func setAll(_ change: (inout VerifyRepoSettings) -> Void) {
        let list = repos.map { r -> VerifyRepoSettings in
            var s = current(r)
            change(&s)
            return s
        }
        book.setSettings(list, project: project) { [weak self] r in self?.settingsDone(r) }
    }

    private func setOne(_ repo: String, _ change: (inout VerifyRepoSettings) -> Void) {
        var s = current(repo)
        change(&s)
        book.setSettings([s], project: project) { [weak self] r in self?.settingsDone(r) }
    }

    private func settingsDone(_ r: Result<[VerifyRepoSettings], TestMapBook.Failure>) {
        if case .failure(let f) = r, let repo = repos.first { notes[repo] = (.bad, "The Verify settings did not save. \(f.localizedDescription)", false) }
        reload()
    }
}

/// The map editor. Command-S saves and Esc cancels, from each field and pop-up in it.
final class MapEditor: NSStackView {
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Test map editor")
    }
    required init(coder: NSCoder) { fatalError() }

    func field(_ value: String, placeholder: String, label: String, change: @escaping (String) -> Void) -> NSTextField {
        let f = Field(value, placeholder: placeholder, label: label)
        f.onChange = change
        f.onSave = { [weak self] in self?.onSave?() }
        f.onCancel = { [weak self] in self?.onCancel?() }
        return f
    }

    private var holdsFocus: Bool {
        guard let r = window?.firstResponder as? NSView else { return false }
        let v = (r as? NSTextView).flatMap { $0.delegate as? NSView } ?? r
        return v.isDescendant(of: self)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if holdsFocus, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "s" {
            onSave?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    private final class Field: NSTextField, NSTextFieldDelegate {
        var onChange: ((String) -> Void)?
        var onSave: (() -> Void)?
        var onCancel: (() -> Void)?

        init(_ value: String, placeholder: String, label: String) {
            super.init(frame: .zero)
            stringValue = value
            placeholderString = placeholder
            font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            translatesAutoresizingMaskIntoConstraints = false
            setAccessibilityLabel(label)
            delegate = self
            setContentHuggingPriority(.init(1), for: .horizontal)
        }
        required init?(coder: NSCoder) { fatalError() }

        func controlTextDidChange(_ obj: Notification) { onChange?(stringValue) }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            guard sel == #selector(NSResponder.cancelOperation(_:)) else { return false }
            onCancel?()
            return true
        }
    }
}
