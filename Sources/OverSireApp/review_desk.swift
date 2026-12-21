import Foundation
import OverSireAssistant
import OverSireCore

/// The tracker writes of a review. The daemon has no tracker token, so the app writes (OVERSIRE-372).
/// They run as catalog actions, so a client sends them to the source app.
protocol ReviewTracking: AnyObject {
    func act(_ id: String, _ values: [String: JSONValue]) async -> ActionResult
}

extension AppActionCatalog: ReviewTracking {
    func act(_ id: String, _ values: [String: JSONValue]) async -> ActionResult { await run(id, ActionArgs(.object(values))) }
}

/// The lines of a code comment: a click picks one line, a shift-click on the same side picks the lines between.
struct LinePick: Hashable {
    /// The sub-item that owns the file in a folded review. Nil: the key of the desk.
    let item: String?
    let repo: String
    let path: String
    let side: ReviewAnchor.Side
    let first: Int
    var last: Int

    init(item: String? = nil, repo: String, path: String, side: ReviewAnchor.Side, line: Int) {
        self.item = item
        self.repo = repo
        self.path = path
        self.side = side
        first = line
        last = line
    }

    /// The pick after a click on `line`. A shift-click on another file or side starts a new pick.
    func click(_ line: Int, side: ReviewAnchor.Side, shift: Bool) -> LinePick {
        guard shift, side == self.side else { return LinePick(item: item, repo: repo, path: path, side: side, line: line) }
        var p = self
        p.last = line
        return p
    }

    var from: Int { min(first, last) }
    var to: Int { max(first, last) }

    /// `from` only for a range. The anchor line is the last line.
    var anchor: ReviewAnchor { .code(repo: repo, path: path, line: to, from: from == to ? nil : from, side: side) }

    var label: String { from == to ? "line \(to)" : "lines \(from)–\(to)" }

    func contains(_ line: Int, side: ReviewAnchor.Side) -> Bool { side == self.side && (from...to).contains(line) }

    /// The side and the number of a diff line for a pick. A context line counts on the new side.
    static func place(_ l: DiffLine) -> (side: ReviewAnchor.Side, line: Int)? {
        switch l.kind {
        case .del: return l.old.map { (.old, $0) }
        case .add, .ctx: return l.new.map { (.new, $0) }
        }
    }
}

/// A folded submit that failed on some parts. The other parts got their round.
struct PartialSubmit: LocalizedError {
    var sent: [ReviewRound]
    var failed: [(key: String, error: Error)]

    var errorDescription: String? {
        let why = failed.map { "\($0.key) (\(($0.error as? ProviderError)?.message ?? $0.error.localizedDescription))" }
        let ok = sent.compactMap(\.item)
        return (ok.isEmpty ? "" : "Sent to \(ok.joined(separator: ", ")). ") + "Not sent to " + why.joined(separator: ", ") + "."
    }
}

/// One review that the person works on: its detail, the diffs, the pending batch and the place in the tab.
/// Each call goes to the daemon of the machine of the review. Use it on the main thread.
final class ReviewDesk {
    let machine: String
    let key: String
    let kind: ReviewKind
    var id: String { "\(machine)/\(kind.rawValue)/\(key)" }
    private let source: (any ReviewSource)?
    private let tracker: (any ReviewTracking)?
    private let bus: ChangeBus

    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let now: () -> Date

    private(set) var summary: ReviewSummary
    /// The fold of the read. The book sets it from the project settings.
    var reviewFold = ReviewFold.off
    /// The read of the review. A failed read keeps the old detail, and tries again by itself.
    private(set) lazy var review = PartReader<ReviewDetail>(
        fetch: { [weak self, source, key, kind] in
            let desk = self
            let (fold, files, shown) = await MainActor.run { (desk?.reviewFold ?? .off, desk?.prFiles, desk?.summary) }
            if let files, let shown, ReviewDesk.isMergedPR(shown) {
                let (detail, diffs) = try await ReviewDesk.mergedPR(shown, source: source, files: files, fold: fold)
                await MainActor.run { desk?.prDiffs = diffs }
                return detail
            }
            guard let source else { throw ProviderError.transport("No daemon has this review.") }
            return try await source.review(key, kind: kind, fold: kind == .code ? fold : .off)
        },
        onRead: { [unowned self] d in
            // A Viewed mark keeps the diffs. A new commit drops them.
            let known = d.files.map(\.change)
            if known != knownChanges { diffReads = [:] }
            knownChanges = known
            summary = d.summary
            if file == nil || !d.files.contains(where: { $0.id == file }) { file = d.files.first?.id }
        },
        now: now, schedule: schedule, changed: { [weak self] in self?.changed() })
    var detail: ReviewDetail? { review.value }
    private var knownChanges: [String] = []
    /// The files of a merged pull request, from the code host. Set by the book. Nil: the daemon gives the files.
    var prFiles: ((ReviewPR) async throws -> [ChangeFile])?
    /// ReviewFile.id → diff, read from the patches of the code host.
    private var prDiffs: [String: FileDiff] = [:]
    private var diffReads: [String: PartReader<FileDiff>] = [:]   // ReviewFile.id → read
    /// ReviewFile.id → diff.
    var diffs: [String: FileDiff] { diffReads.compactMapValues(\.value) }
    var loading: Bool { if case .busy = review.state { return true }; return false }
    /// The text of the last failed write. A failed read shows in its own part.
    private(set) var error: String?
    /// The agent for a new session when the daemon knows no agent of the key.
    var agent: (String) -> AgentLaunchSpec? = { _ in nil }

    // The place in the tab. It stays across builds of the page.
    var file: String? { didSet { if file != oldValue { change = nil } } }
    /// The current change of the file, for ⌥↑ / ⌥↓ (OVERSIRE-442).
    var change: Int?
    /// Where the next file lands when its diff loads.
    var landing: DiffLanding?
    var split = false
    /// The diff shows in the large view (OVERSIRE-440).
    var maximized = false
    /// Full file: the diff hides no line (OVERSIRE-441).
    var wholeFile = false
    /// ReviewFile.id → the new-side numbers of the lines that the fold buttons opened.
    var opened: [String: IndexSet] = [:]
    var pick: LinePick?
    var block: String?
    var draft = ""
    var editing: String?
    var unfolded: Set<String> = []
    var view = FileView.saved { didSet { FileView.saved = view } }
    /// Long diff lines wrap. Off by default: the diff scrolls horizontally (OVERSIRE-392). One choice for all reviews, kept across launches.
    var wrap: Bool {
        get { Self.wraps }
        set {
            Self.wraps = newValue
            if !UIShots.shooting { UserDefaults.standard.set(newValue, forKey: "review.wrap") }
        }
    }
    /// The diff scrolls horizontally: a unified diff with no wrap.
    var scrolls: Bool { !wrap && !split }
    static var wraps = !UIShots.shooting && UserDefaults.standard.bool(forKey: "review.wrap")
    /// The large view shows the file panel at its left. One choice for all reviews, kept across launches. On by default.
    var maxFiles: Bool {
        get { Self.maxFilesOn }
        set {
            Self.maxFilesOn = newValue
            if !UIShots.shooting { UserDefaults.standard.set(newValue, forKey: "review.maxFiles") }
        }
    }
    static var maxFilesOn: Bool = UIShots.shooting || (UserDefaults.standard.object(forKey: "review.maxFiles") as? Bool ?? true)
    var filter = FileFilter()
    /// A folded review groups its files by sub-item or by repo.
    var grouping = FileGrouping.item
    var collapsed: Set<String> = []
    /// The comment to scroll to after the next build of the diff.
    var reveal: String?
    /// The review runs on this Mac, so its files are on this disk.
    var local = false
    /// The Arbor address of the machine of the review. Nil: Arbor does not run there, or the read did not answer yet.
    var arbor: ArborBase?
    /// Why the Arbor controls are off. Nil when `arbor` is set, or before the first read.
    var arborRefusal: String?
    /// The daemon that gives the Arbor address of its machine. The book sets it from the source of the review.
    var arborHost: (any ArborHosting)?

    init(summary: ReviewSummary, source: (any ReviewSource)?, tracker: (any ReviewTracking)?, bus: ChangeBus = .shared,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = ChangeBus.mainAfter, now: @escaping () -> Date = Date.init) {
        machine = summary.machine
        key = summary.key
        kind = summary.kind
        self.summary = summary
        self.source = source
        self.tracker = tracker
        self.bus = bus
        self.schedule = schedule
        self.now = now
    }

    /// For tests and `--uishots`: a desk with its data and no daemon.
    convenience init(detail: ReviewDetail, diffs: [FileDiff] = [], tracker: (any ReviewTracking)? = nil, bus: ChangeBus = .shared) {
        self.init(summary: detail.summary, source: nil, tracker: tracker, bus: bus)
        review.seed(Read(value: detail, at: now()))
        knownChanges = detail.files.map(\.change)
        for d in diffs {
            guard let f = detail.files.first(where: { $0.repo == d.repo && $0.path == d.path }) else { continue }
            diffRead(f).seed(Read(value: d, at: now()))
        }
        file = detail.files.first?.id
    }

    // MARK: Merged pull request

    /// A merged review in pull request mode. Its group is gone, so GitHub gives the files.
    static func isMergedPR(_ s: ReviewSummary) -> Bool { s.mode == .pr && s.state == .merged }

    /// Why a diff has no hidden lines: GitHub gives only the patch, and an older daemon gives `-U3` hunks.
    var partialHint: String { partialHint(for: "show these lines") }

    func partialHint(for what: String) -> String {
        ReviewDesk.isMergedPR(summary) ? "GitHub gives only the changed lines." : "Update oversire on \(summary.machine) to \(what)."
    }

    /// The files and the diffs of one pull request. The repo is the folder of the group, else the name of the repo.
    static func prFiles(_ pr: ReviewPR, _ files: [ChangeFile]) -> [(ReviewFile, FileDiff)] {
        let repo = pr.folder ?? String(pr.repo.split(separator: "/").last ?? Substring(pr.repo))
        return files.map { f in
            let file = ReviewFile(repo: repo, path: f.path, oldPath: f.oldPath, status: f.status, added: f.added, removed: f.removed, binary: f.binary)
            let diff = FileDiff.parse(patch: f.patch, repo: repo, path: f.path, oldPath: f.oldPath, status: f.status, binary: f.binary)
            return (file, diff)
        }
    }

    /// The detail of a merged pull request review. The comments and the rounds come from the daemon, when it has them.
    private static func mergedPR(_ s: ReviewSummary, source: (any ReviewSource)?, files read: (ReviewPR) async throws -> [ChangeFile],
                                 fold: ReviewFold) async throws -> (ReviewDetail, [String: FileDiff]) {
        let old = try? await source?.review(s.key, kind: .code, fold: fold)
        var files: [ReviewFile] = []
        var diffs: [String: FileDiff] = [:]
        for pr in s.prs ?? [] {
            for (file, diff) in prFiles(pr, try await read(pr)) {
                files.append(file)
                diffs[file.id] = diff
            }
        }
        return (ReviewDetail(summary: s, files: files, comments: old?.comments ?? [], rounds: old?.rounds ?? []), diffs)
    }

    // MARK: What the tab shows

    var files: [ReviewFile] { detail?.files ?? [] }
    var comments: [ReviewComment] { detail?.comments ?? [] }
    var rounds: [ReviewRound] { detail?.rounds ?? [] }
    var pending: [ReviewComment] { detail?.pending ?? [] }
    /// The round that a submit makes.
    var nextRound: Int { summary.round + 1 }

    /// A merged review is closed: no comment, no Viewed mark and no submit.
    var readOnly: Bool { summary.state == .merged }

    /// The review shows the groups of sub-items (OVERSIRE-591).
    var folded: Bool { summary.folded }

    /// The key whose session gets the comments of the file: its sub-item, else the key of the desk.
    func owner(_ f: ReviewFile) -> String { f.item ?? key }

    /// The parts of a folded review, in order. Empty for a plain review.
    var parts: [ReviewPart] { summary.parts ?? [] }

    /// The file id of a code comment. In a folded review the files carry the key of the comment.
    func fileID(_ c: ReviewComment) -> String? {
        guard case .code(let repo, let path, _, _, _) = c.anchor else { return nil }
        return (folded ? c.key + "/" : "") + repo + "/" + path
    }

    /// Only a pending comment changes. A submitted comment belongs to its round.
    static func canEdit(_ c: ReviewComment) -> Bool { c.state == .pending }

    /// The comments of one file, in line order.
    func comments(in f: ReviewFile) -> [ReviewComment] {
        comments.filter {
            guard case .code(let repo, let path, _, _, _) = $0.anchor, repo == f.repo, path == f.path else { return false }
            return f.item == nil || $0.key == f.item
        }.sorted { Self.line($0) < Self.line($1) }
    }

    func comments(block: String) -> [ReviewComment] { comments.filter { $0.anchor == .plan(block: block) } }

    static func line(_ c: ReviewComment) -> Int {
        if case .code(_, _, let line, _, _) = c.anchor { return line }
        return 0
    }

    /// The pending comments of each file id, for the file list.
    var pendingByFile: [String: Int] {
        var out: [String: Int] = [:]
        for c in pending { if let id = fileID(c) { out[id, default: 0] += 1 } }
        return out
    }

    /// ReviewFile.id → answered comments.
    var answeredByFile: [String: Int] {
        var out: [String: Int] = [:]
        for c in comments where c.state == .answered { if let id = fileID(c) { out[id, default: 0] += 1 } }
        return out
    }

    var tree: FileTree {
        var repos: [String] = []
        for r in summary.repos where !repos.contains(r.name) { repos.append(r.name) }
        return FileTree(files: files, repos: repos, filter: filter, collapsed: collapsed, pending: pendingByFile,
                        items: parts.map(\.key), grouping: grouping)
    }

    // MARK: Calls

    /// Reads the review. `force: false` reads only when `Read.wants` says so.
    func load(force: Bool = true) async {
        await review.load(force: force)
        await loadArbor()
    }

    /// Reads the Arbor address of the machine of the review. The runtime caches the whoami for 60 s.
    func loadArbor() async {
        guard let host = arborHost else { return }
        let (base, refusal) = await host.arbor()
        arbor = base
        arborRefusal = refusal
        changed()
    }

    /// The read of the diff of a file. A failed read keeps the old diff.
    func diffRead(_ f: ReviewFile) -> PartReader<FileDiff> {
        if let r = diffReads[f.id] { return r }
        let r = PartReader<FileDiff>(
            fetch: { [weak self, source, owner = owner(f)] in
                let desk = self
                if await MainActor.run(body: { desk.map { $0.prFiles != nil && ReviewDesk.isMergedPR($0.summary) } ?? false }) {
                    guard let d = await MainActor.run(body: { desk?.prDiffs[f.id] }) else { throw ProviderError.notFound }
                    return d
                }
                guard let source else { throw ProviderError.transport("No daemon has this review.") }
                return try await source.diff(owner, repo: f.repo, path: f.path, full: true)
            },
            now: now, schedule: schedule, changed: { [weak self] in self?.changed() })
        diffReads[f.id] = r
        return r
    }

    func shownDiff(_ f: ReviewFile) -> FileDiff? { diffReads[f.id]?.value }

    /// The diff of the file. A read keeps it until the review changes.
    func diff(_ f: ReviewFile, force: Bool = false) async { await diffRead(f).load(force: force) }

    /// True when the read of the review or of a diff failed.
    var readFailed: Bool { review.state.didFail || diffReads.values.contains { $0.state.didFail } }

    /// Reads again, with force, each read that failed.
    func retryReads() async {
        if review.state.didFail { await review.load(force: true) }
        for r in Array(diffReads.values) where r.state.didFail { await r.load(force: true) }
    }

    /// The parts of the tab for the toolbar menu: the review, and the diff of the shown file.
    func parts(file: ReviewFile?) -> [PagePart] {
        var out = [review.part(id: "review", title: (kind == .plan ? "Plan review of " : "Review of ") + key)]
        if kind == .code, let f = file { out.append(diffRead(f).part(id: "diff", title: "Diff of \(f.path)")) }
        return out
    }

    /// The files in the order of the file panel.
    var steps: DiffSteps { DiffSteps(files: tree.steps(view).map(\.id)) }

    /// ⌥↓ (k = 1) or ⌥↑ (k = −1). A step to another file opens it, waits for its diff and lands on its first or last change.
    @MainActor
    func step(_ k: Int) async -> DiffStep {
        guard let id = file, let f = files.first(where: { $0.id == id }) else { return .end(k > 0 ? .last : .first) }
        let s = steps.step(file: id, change: change, count: fold(f)?.changes.count ?? 0, by: k)
        switch s {
        case .change(let i): change = i
        case .file(let next, let at):
            file = next
            landing = at
            pick = nil
            if let n = files.first(where: { $0.id == next }) {
                await diff(n)
                land(n)
            }
        case .end: break
        }
        return s
    }

    /// Sets the change from `landing` when the diff of the file is there.
    func land(_ f: ReviewFile) {
        guard let at = landing, f.id == file, let n = fold(f)?.changes.count else { return }
        change = n == 0 ? nil : at == .first ? 0 : n - 1
        landing = nil
    }

    /// The fold of the diff of a file, with the opened lines and Full file.
    func fold(_ f: ReviewFile) -> DiffFold? {
        shownDiff(f).map { DiffFold($0, opened: opened[f.id] ?? [], wholeFile: wholeFile) }
    }

    /// Opens lines of a gap. It gives the new-side number of the line that keeps its place on the screen.
    func expand(_ f: ReviewFile, _ g: DiffGap, _ way: DiffWay) -> Int? {
        guard var fold = fold(f), let anchor = fold.expand(g, way) else { return nil }
        opened[f.id] = fold.opened
        return anchor
    }

    /// `item` is the sub-item that owns the file. Its session gets the comment.
    func add(_ anchor: ReviewAnchor, text: String, item: String? = nil) async -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let source else { return false }
        let owner = item ?? key
        return await run {
            _ = try await source.addComment(owner, CommentDraft(kind: self.kind, anchor: anchor, text: t))
            await MainActor.run { self.pick = nil; self.block = nil; self.draft = "" }
        }
    }

    func edit(_ c: ReviewComment, text: String) async -> Bool {
        guard Self.canEdit(c), let source else { return false }
        return await run {
            try await source.editComment(c.key, id: c.id, CommentEdit(text: text))
            await MainActor.run { self.editing = nil }
        }
    }

    func delete(_ c: ReviewComment) async -> Bool {
        guard Self.canEdit(c), let source else { return false }
        return await run { try await source.deleteComment(c.key, id: c.id, kind: self.kind) }
    }

    /// Deletes all pending comments.
    func discardAll() async -> Bool {
        guard let source else { return false }
        let list = pending
        return await run { for c in list { try await source.deleteComment(c.key, id: c.id, kind: self.kind) } }
    }

    /// The path of the file on the disk of the machine of the review.
    func absolutePath(_ f: ReviewFile) -> String {
        (ArborLinks.worktree(of: f, in: summary) as NSString).appendingPathComponent(f.path)
    }

    /// The line of a file for an Arbor link: the picked line of the file, else the first changed line of the shown diff.
    func arborLine(_ f: ReviewFile) -> (line: Int, side: ReviewAnchor.Side)? {
        if let pick, pick.repo == f.repo, pick.path == f.path, pick.item == f.item {
            return (pick.to, pick.side)
        }
        guard let diff = diffs[f.id] else { return nil }
        for hunk in diff.hunks {
            for l in hunk.lines {
                switch l.kind {
                case .del:
                    if let line = l.old { return (line, .old) }
                case .add:
                    if let line = l.new { return (line, .new) }
                case .ctx:
                    continue
                }
            }
        }
        return nil
    }

    /// The next file after id that is not viewed, in the order of the file panel. It wraps.
    func nextUnviewed(after id: String) -> ReviewFile? {
        let order = tree.steps(view)
        guard let i = order.firstIndex(where: { $0.id == id }) else { return order.first { !$0.viewed && $0.id != id } }
        return (order[(i + 1)...] + order[..<i]).first { !$0.viewed }
    }

    var allViewed: Bool { !files.isEmpty && files.allSatisfy(\.viewed) }

    func setViewed(_ f: ReviewFile, _ on: Bool) async -> Bool {
        guard let source else { return false }
        return await run { try await source.markViewed(self.owner(f), ViewedMark(repo: f.repo, path: f.path, viewed: on)) }
    }

    /// The parts that a submit goes to. A folded review sends one round to each part with pending comments.
    /// An approve, or a submit with only a summary, also goes to each ready part.
    func submitKeys(_ verdict: ReviewVerdict) -> [String] {
        guard folded else { return [key] }
        let withComments = Set(pending.map(\.key))
        let ready = Set(parts.filter { $0.state == .ready }.map(\.key))
        let keys = verdict == .approve || withComments.isEmpty ? withComments.union(ready) : withComments
        return parts.map(\.key).filter(keys.contains)
    }

    /// All pending comments become one round. The app writes the tracker parts: the round comment, and Todo for an approved plan.
    /// A folded review sends one round to each part (OVERSIRE-592). A failed part does not stop the others: the error is `PartialSubmit`.
    /// `only` sends to these keys and not to the keys of `submitKeys`.
    func submit(_ verdict: ReviewVerdict, summary text: String?, post: Bool, keys only: [String]? = nil) async throws -> [ReviewRound] {
        guard let source else { throw ProviderError.transport("No daemon has this review.") }
        await clearError()
        let batch = pending
        let note = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = note?.isEmpty == false ? note : nil
        let keys = only ?? submitKeys(verdict)
        var sent: [ReviewRound] = []
        var failed: [(key: String, error: Error)] = []
        for k in keys {
            do {
                // A given launch wins over the agent of the last session, so send one only when the daemon knows none.
                let known = (folded ? parts.first { $0.key == k }?.session : self.summary.session)?.harness != nil
                let launch = verdict == .requestChanges && !known ? agent(k) : nil
                var round = try await source.submit(k, SubmitReview(kind: kind, verdict: verdict, summary: summary, postToTracker: post, launch: launch))
                if folded, round.item == nil { round.item = k }
                let mine = folded ? batch.filter { $0.key == k } : batch
                await MainActor.run { [round] in
                    let note = post ? self.trackerNote(round, mine) : nil
                    self.write(item: k, comment: note, status: verdict == .approve && self.kind == .plan ? "todo" : nil, subItems: true)
                }
                sent.append(round)
            } catch {
                guard folded else {
                    await fail(error)
                    throw error
                }
                failed.append((k, error))
            }
        }
        await load()
        guard failed.isEmpty else {
            let e = PartialSubmit(sent: sent, failed: failed)
            await fail(e)
            throw e
        }
        return sent
    }

    /// Withdraws the approval of each key. All keys run, then the first error throws.
    func unapprove(_ keys: [String]) async throws {
        guard let source else { throw ProviderError.transport("No daemon has this review.") }
        var first: Error?
        for k in keys {
            do { try await source.unapprove(k) } catch { first = first ?? error }
        }
        await load(force: true)
        if let first { throw first }
    }

    /// Merges each repo locally. `items` merges these parts of a folded review as all or none (OVERSIRE-592).
    /// Each merged sub-item goes to Done. `setDone` sets the key and its sub-items to Done, with a merge comment;
    /// for a folded review only when all parts are merged.
    func merge(items: [String]? = nil, removeGroup: Bool, setDone: Bool) async throws -> MergeResult {
        guard let source else { throw ProviderError.transport("No daemon has this review.") }
        guard summary.mode != .pr else { throw ProviderError.vendor(code: "409", message: Self.prModeText) }
        await clearError()
        do {
            let r = try await source.merge(key, MergeRequest(removeGroup: removeGroup, items: items))
            // An old daemon does not know items: it merges the key only, and its repos have no item.
            if items != nil, !r.repos.isEmpty, r.repos.allSatisfy({ $0.item == nil }) { throw Self.oldDaemon(machine) }
            await MainActor.run {
                if r.merged { self.writeMerge(r, items: items, setDone: setDone) }
                self.changed()
            }
            await load()
            return r
        } catch {
            var e = error
            if items != nil, case .vendor(let code, let m)? = error as? ProviderError, code == "400", m.contains("items") { e = Self.oldDaemon(machine) }
            await fail(e)
            throw e
        }
    }

    static let prModeText = "This review is a pull request. Merge it on GitHub or with ship."

    static func oldDaemon(_ machine: String) -> ProviderError {
        .vendor(code: "400", message: "Update oversire on \(machine) to merge sub-items.")
    }

    private func writeMerge(_ r: MergeResult, items: [String]?, setDone: Bool) {
        guard let items else {
            if setDone { write(item: key, comment: mergeNote(r), status: "done", subItems: true) }
            return
        }
        for k in items where k != key { write(item: k, comment: mergeNote(r, item: k), status: "done", subItems: false) }
        let all = parts.allSatisfy { items.contains($0.key) || $0.mergedAt != nil }
        if items.contains(key) || (setDone && all) {
            write(item: key, comment: items.contains(key) ? mergeNote(r, item: key) : nil, status: setDone && all ? "done" : nil, subItems: true)
        }
    }

    private var writes: [Task<Void, Never>] = []

    /// The note and the status of the item go to the tracker one after the other. A slow source app does not hold the review.
    private func write(item key: String, comment: String?, status: String?, subItems: Bool) {
        guard let tracker, comment != nil || status != nil else { return }
        // In order: the sub-items go to Done before the parent.
        let prev = writes.last
        writes.append(Task {
            await prev?.value
            if let comment { _ = await tracker.act("item.comment", ["key": .string(key), "body": .string(comment)]) }
            if let status {
                _ = await tracker.act("item.setStatus", ["key": .string(key), "status": .string(status), "force": .bool(true), "subItems": .bool(subItems)])
            }
        })
    }

    /// Waits for the tracker writes that began. For tests.
    func settledWrites() async {
        for t in writes { await t.value }
        writes = []
    }

    /// The agent rebases the group and fixes the conflict. `item`: the part with the conflict in a folded review.
    func fix(item: String? = nil) async throws -> ReviewRound {
        guard let source else { throw ProviderError.transport("No daemon has this review.") }
        await clearError()
        do {
            let r = try await source.fix(item ?? key)
            await load()
            return r
        } catch {
            await fail(error)
            throw error
        }
    }

    private func run(_ op: @escaping () async throws -> Void) async -> Bool {
        await clearError()
        do {
            try await op()
            await load()
            return true
        } catch {
            await fail(error)
            return false
        }
    }

    private func fail(_ e: Error) async {
        await MainActor.run {
            error = (e as? ProviderError)?.message ?? e.localizedDescription
            changed()
        }
    }

    private func clearError() async {
        await MainActor.run { error = nil }
    }

    private func changed() {
        bus.post(DataChange(.reviews, items: [key], origin: .event))
    }

    // MARK: Texts

    /// One tracker comment for a round.
    func trackerNote(_ r: ReviewRound, _ batch: [ReviewComment]) -> String {
        let what = kind == .plan ? "Plan review" : "Code review"
        let verdict = r.verdict == .approve ? "Approve" : "Request changes"
        var lines = ["**\(what) round \(r.n) · \(verdict)**"]
        if let s = r.summary { lines += ["", s] }
        if !batch.isEmpty {
            lines.append("")
            for c in batch { lines.append("- `\(Self.place(c, plan: detail?.plan))`: \(c.text.replacingOccurrences(of: "\n", with: " "))") }
        }
        lines += ["", "_OverSire review, sent by the daemon on \(machine)._"]
        return lines.joined(separator: "\n")
    }

    /// The merge comment on the item. `item`: only the repos of this part.
    func mergeNote(_ r: MergeResult, item: String? = nil) -> String {
        let repos = r.repos.filter { ($0.result == .merged || $0.result == .rebased) && (item == nil || $0.item == item) }.map { m -> String in
            let base = summary.repos.first { $0.name == m.name && (item == nil || $0.item == item) }?.base ?? "base"
            return "- `\(m.name)` into `\(base)`" + (m.head.map { " at `\($0)`" } ?? "") + (m.result == .rebased ? ", after a rebase" : "")
        }
        return (["**Merged locally** on \(machine). Not pushed."] + repos).joined(separator: "\n")
    }

    /// "sling-cli/a.go:12-14", or the plan block heading.
    static func place(_ c: ReviewComment, plan: PlanDoc?) -> String {
        if case .plan(let b) = c.anchor { return "Plan section \"" + (plan?.blocks.first { $0.id == b }?.heading ?? c.excerpt ?? b) + "\"" }
        return c.anchor.label
    }

    /// The prompt that the agent gets for the batch, as the daemon writes it. A preview only.
    /// `part`: the prompt of one part of a folded review.
    func prompt(summary text: String?, part: String? = nil) -> String {
        let p = part.flatMap { k in parts.first { $0.key == k } }
        let key = p?.key ?? self.key, nextRound = p.map { $0.round + 1 } ?? self.nextRound
        let place = kind == .plan ? summary.root : p?.group ?? summary.group ?? summary.root
        var out: String
        if kind == .plan {
            out = "Plan review round \(nextRound) of \(key). Work in \(place).\n"
                + "For each comment: change the plan and the sub-items, then answer it with\n"
                + "  oversire review reply <id> \"<what you did>\"\n"
                + "When all are done, hand off the new plan with\n"
                + "  oversire review ready --kind plan --note \"<one line>\"\n"
                + "Do not write code.\n"
        } else {
            out = "Code review round \(nextRound) of \(key). Work in \(place).\n"
                + "For each comment: fix it, commit, then answer it with\n"
                + "  oversire review reply <id> \"<what you did>\"\n"
                + "When all are done, run the tests and\n"
                + "  oversire review ready --note \"<one line>\"\n"
                + "Do not merge.\n"
        }
        if let s = text?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { out += "\nSummary: \(s)\n" }
        for c in pending where p == nil || c.key == p?.key {
            out += "\n[\(c.id)] \(Self.place(c, plan: detail?.plan))\n"
            if let ex = c.excerpt, kind == .code {
                let first = c.anchor.lines.lowerBound
                for (i, l) in ex.components(separatedBy: "\n").enumerated() { out += "    \(first + i) | \(l)\n" }
            }
            out += "  \(c.text)\n"
        }
        return out
    }
}

extension ReviewFile {
    fileprivate var change: String { "\(id) \(added) \(removed)" }
}

extension ReviewAnchor {
    /// The lines of a code anchor. A plan block has none.
    var lines: ClosedRange<Int> {
        if case .code(_, _, let line, let from, _) = self { return (from ?? line)...line }
        return 0...0
    }
}
