import Cocoa
import OverSireCore
import OverSireAI

// ─── Groom ───────────────────────────────────────────────────────────────────
// One read-only session for each project (start key `groom:<PROJECT>`) reads the open items, checks the code, asks the
// user what the code cannot tell, and ends with an `oversire-result` block of proposals. The daemon starts the session,
// follows it and saves the review record (`groom.start`). The app shows the record. Nothing goes to the tracker before
// Apply: the daemon writes the lines (`groom.apply`) and undoes them (`groom.undo`).

final class GroomAgent {
    static let changed = Notification.Name("GroomAgentChanged")
    /// Enhance sessions at the same time after "Apply, then Enhance".
    static let enhanceSlots = 2

    /// The choices of the start sheet.
    struct Options: Equatable {
        var scope: GroomScope = .all
        var stale = true
        var staleDays = 14
        var label: String?                // a label name: only the backlog items with it
    }

    /// What a run reads, before the start.
    struct Plan: Equatable {
        var intake: [IntakeItem]
        var backlog: [Item]
        var skipped: [String]             // keys with a live session, in a lane, or in a started state
        var stale: Int                    // items older than the stale days
        var count: Int { intake.count + backlog.count }
        var tooMany: Bool { count > GroomInput.limit }
        /// About 4 to 8 seconds for each item.
        var minutes: ClosedRange<Int> {
            let lo = max(1, count * 4 / 60)
            return lo...max(lo + 2, count * 8 / 60)
        }
    }

    /// The clock and the session of a run that works.
    struct Run: Equatable {
        var session: SessionRef?
        var open: Int                      // the items of the input
        var earlier: TimeInterval = 0      // the work time of the turns before this one
        var since: Date
        var waited: TimeInterval = 0
        var askedAt: Date?

        func worked(_ now: Date) -> TimeInterval { earlier + now.timeIntervalSince(since) - waited - (askedAt.map { now.timeIntervalSince($0) } ?? 0) }
    }

    /// The result to review.
    struct Review: Codable, Equatable {
        var result: GroomResult
        var keys: [String]
        var intake: [String: IntakeItem]
        var open: Int
        var scope: GroomScope
        var skipped: [String]
        var rounds: Int
        var worked: TimeInterval
        var at: Date

        var input: Set<String> { Set(keys) }
        /// The lines that Apply can write. Vague lines write nothing.
        var changes: [GroomResult.Proposal] { result.proposals.filter { $0.kind != .vague && $0.isApplicable(in: input) } }
        var vague: [GroomResult.Proposal] { result.proposals.filter { $0.kind == .vague && $0.isApplicable(in: input) } }
    }

    /// The review record that the daemon writes (`GroomReview` in groom.json). The other Macs of the user see it too.
    struct Record: Decodable {
        var state: String?                 // running, failed; nil: the review waits
        var error: String?
        var reply: String?
        var open: Int
        var worked: TimeInterval
        var at: Date
        var review: Review?                // nil: no result

        private enum CodingKeys: String, CodingKey { case state, error, reply, open, worked, at }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = try c.decodeIfPresent(String.self, forKey: .state)
            error = try c.decodeIfPresent(String.self, forKey: .error)
            reply = try c.decodeIfPresent(String.self, forKey: .reply)
            open = try c.decode(Int.self, forKey: .open)
            worked = try c.decode(TimeInterval.self, forKey: .worked)
            at = try c.decode(Date.self, forKey: .at)
            review = try? Review(from: decoder)
        }
    }

    enum State: Equatable {
        case starting(String)             // the step: "Reading 142 items…"
        case grooming(Run)
        case asking(Run, n: Int)
        case ready(Review, Run?)
        case applying(Review, done: Int, of: Int)
        case applied(Review, GroomOutcome)
        case failed(String, kept: String?)

        var run: Run? {
            switch self {
            case .grooming(let r), .asking(let r, _): return r
            case .ready(_, let r): return r
            default: return nil
            }
        }

        var review: Review? {
            switch self {
            case .ready(let r, _), .applying(let r, _, _), .applied(let r, _): return r
            default: return nil
            }
        }
    }

    private(set) var states: [String: State] = [:]          // project key → state
    private(set) var selected: [String: Set<String>] = [:]  // project key → the checked proposal ids
    /// The identifiers of the projects with a Groom that Undo can put back. `--uishots` sets it.
    var undoable: Set<String> = []
    private var undoRead = false, readingUndo = false
    /// The vague items that wait for an Enhance slot.
    private(set) var handoff: [String: [EnhanceTarget]] = [:]
    private var records: [String: Record] = [:]             // project key → the record of the daemon
    /// The time of a record that this app replaced or removed. The mirror can give it one more time.
    private var stale: [String: Date] = [:]
    private var found: [String: (pane: String, session: SessionRef)] = [:]  // project key → the live session
    private var finding: Set<String> = []                   // panes
    private var tracked: [String: SessionRef] = [:]         // project key → the session whose questions show on the panel
    private var observers: [NSObjectProtocol] = []
    private let store: ProjectStore
    private let questions: QuestionHub
    private let agents: AgentIndex
    private let queue: WorkQueue
    private let enhance: EnhanceAgent
    private let actions: AppActionCatalog
    var host: () -> (any EnhanceHost)? = { ENV.runtime as? any EnhanceHost }
    var now: () -> Date = { Date() }
    /// For `--uishots`: a state for a project that has none.
    var sample: ((String) -> State?)?
    var outputs: AIOutputBook? { didSet { attach() } }
    private var outputsObserver: NSObjectProtocol?

    init(store: ProjectStore, questions: QuestionHub, agents: AgentIndex, queue: WorkQueue, enhance: EnhanceAgent, actions: AppActionCatalog) {
        self.store = store
        self.questions = questions
        self.agents = agents
        self.queue = queue
        self.enhance = enhance
        self.actions = actions
        let nc = NotificationCenter.default
        observers = [nc.addObserver(forName: AgentIndex.changed, object: agents, queue: nil) { [weak self] _ in self?.sync() },
                     nc.addObserver(forName: QuestionHub.changed, object: questions, queue: nil) { [weak self] _ in self?.sync() },
                     nc.addObserver(forName: EnhanceAgent.changed, object: enhance, queue: nil) { [weak self] _ in self?.pump() }]
        readUndoable()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        outputsObserver.map(NotificationCenter.default.removeObserver)
    }

    private func attach() {
        outputsObserver.map(NotificationCenter.default.removeObserver)
        guard let outputs else { return }
        outputsObserver = NotificationCenter.default.addObserver(forName: AIOutputBook.changed, object: outputs, queue: .main) { [weak self] _ in self?.absorb() }
        absorb()
    }

    private func absorb() {
        guard let outputs else { return }
        let saved = Dictionary(outputs.all(.groomReview, as: Record.self).map { ($0.subject, $0.value) }, uniquingKeysWith: { a, _ in a })
            .filter { $0.value.at != stale[$0.key] }
        // Another app applied or discarded the review.
        for pk in records.keys where saved[pk] == nil {
            if case .applying = states[pk] { continue }
            drop(pk)
            undoRead = false
        }
        for (pk, r) in saved where records[pk]?.at != r.at { selected[pk] = nil }
        records = saved
        for pk in records.keys { show(pk) }
        sync()
    }

    /// The Groom buttons show. With an old daemon they show too, and a start tells the user to update it.
    var available: Bool { AI_CFG.intakeAgent && host()?.capabilities.contains(.sessionHistory) == true }
    var ready: Bool { available && host()?.capabilities.contains(.sessionKey) == true }

    func state(_ projectKey: String) -> State? { states[projectKey] ?? sample?(projectKey) }

    // MARK: Plan

    /// The items of the scope. Closed items do not count. An item with a live session, in a lane or in a started state is skipped.
    func plan(_ projectKey: String, _ o: Options) -> Plan? {
        guard let snap = store.snapshots[projectKey] else { return nil }
        let id = snap.summary.identifier
        var skipped: [String] = []
        let intake = (snap.intake ?? []).filter { i in
            guard let n = store.intakeKeys[i.workItemId] else { return true }
            let key = "\(id)-\(n)"
            if busy(key) { skipped.append(key); return false }
            return true
        }
        var backlog: [Item] = []
        if o.scope == .all {
            let waiting = Set((snap.intake ?? []).map(\.workItemId))
            for item in snap.items where !waiting.contains(item.id) {
                guard let c = snap.option(item.statusOptionId)?.category, c != .done else { continue }
                guard o.label == nil || item.labels.contains(where: { $0.caseInsensitiveCompare(o.label!) == .orderedSame }) else { continue }
                if c != .todo || busy(item.key) { skipped.append(item.key); continue }
                backlog.append(item)
            }
        }
        let old = now().addingTimeInterval(-TimeInterval(o.staleDays) * 86400)
        let stale = o.stale ? intake.filter { $0.createdAt < old }.count + backlog.filter { $0.updatedAt < old }.count : 0
        return Plan(intake: intake, backlog: backlog, skipped: skipped.sorted(), stale: stale)
    }

    private func busy(_ key: String) -> Bool { agents.agent(key) != nil || queue.contains(key) }

    /// The machine of the sessions: "mbp".
    var place: String {
        guard let rt = host() else { return "no machine" }
        return rt is any Revealing ? "this Mac" : rt.account.id
    }

    // MARK: Start

    func start(projectKey pk: String, options o: Options) {
        guard let rt = host() else { set(pk, .failed("Install the OverSire daemon in Settings › Machines.", kept: nil)); return }
        guard ready else { set(pk, .failed("Update the daemon on \(rt.account.id) to use Groom.", kept: nil)); return }
        guard let snap = store.snapshots[pk], let plan = plan(pk, o) else { return }
        var args: [String: JSONValue] = ["project": .string(snap.summary.identifier), "intakeOnly": .bool(o.scope == .intake),
                                         "staleDays": .int(o.stale ? o.staleDays : 0)]
        if let label = o.label { args["label"] = .string(label) }
        run("groom.start", args, on: pk, step: "Reading \(plan.count) items…")
    }

    /// "Ask again": a new turn in the same session. The agent checks its lines and sends a new block.
    func askAgain(_ pk: String) {
        guard case .ready = states[pk], let snap = store.snapshots[pk] else { return }
        run("groom.askAgain", ["project": .string(snap.summary.identifier)], on: pk, step: "The agent checks its lines again…")
    }

    // The daemon does the call. Its new record then moves the state.
    private func run(_ action: String, _ args: [String: JSONValue], on pk: String, step: String) {
        stale[pk] = records.removeValue(forKey: pk)?.at
        found[pk] = nil
        track(pk, nil)
        selected[pk] = nil
        set(pk, .starting(step))
        Task {
            let r = await actions.daemon(action, args)
            await MainActor.run {
                switch r {
                case .ok: self.agents.poll()
                case .failed(let m), .notAllowed(let m):
                    // The daemon kept the old record.
                    self.stale[pk] = nil
                    self.set(pk, .failed(m, kept: nil))
                }
            }
        }
    }

    // MARK: Record

    // The record gives the state. The live session gives the question and the clock.
    private func show(_ pk: String) {
        guard let r = records[pk] else { return }
        if case .applying = states[pk] { return }
        let session = found[pk]?.session
        switch r.state {
        case "running":
            track(pk, session)
            var run = states[pk]?.run.flatMap { $0.since == r.at ? $0 : nil } ?? Run(open: r.open, earlier: r.worked, since: r.at)
            run.session = session
            let n = session.map { questions.count(session: $0) } ?? 0
            if n > 0 || live(pk)?.needsInput == true {
                run.askedAt = run.askedAt ?? now()
                set(pk, .asking(run, n: max(n, 1)))
            } else {
                if let at = run.askedAt { run.waited += now().timeIntervalSince(at); run.askedAt = nil }
                set(pk, .grooming(run))
            }
        case "failed":
            track(pk, nil)
            set(pk, .failed(r.error ?? "The run failed.", kept: r.reply))
        default:
            track(pk, nil)
            guard let review = r.review else { return }
            if selected[pk] == nil { preselect(pk, review) }
            set(pk, .ready(review, session.map { Run(session: $0, open: r.open, earlier: r.worked, since: r.at) }))
        }
    }

    /// Finds the session of each record, and moves the runs that work.
    func sync() {
        readUndoable()
        for pk in records.keys {
            attach(pk)
            switch states[pk] {
            case .failed, .applied: continue
            default: show(pk)
            }
        }
    }

    private func live(_ pk: String) -> AgentSession? {
        guard let id = store.snapshots[pk]?.summary.identifier else { return nil }
        let key = StartKey.groom(id)
        return agents.cards.lazy.flatMap(\.agents).first { $0.key == key && $0.phase != .failed }
    }

    // The daemon starts the session. The app finds it by its key, and its questions then show as cards.
    private func attach(_ pk: String) {
        guard let a = live(pk) else { found[pk] = nil; return }
        guard let pane = a.paneKey, let card = a.card, found[pk]?.pane != pane, let rt = host(), finding.insert(pane).inserted else { return }
        found[pk] = nil
        Task {
            let t = try? await rt.sessions(WorkspaceRef(account: rt.account, id: card)).first { $0.paneKey == pane }?.ref
            await MainActor.run {
                self.finding.remove(pane)
                guard let t else { return }
                self.found[pk] = (pane, t)
                self.sync()
            }
        }
    }

    private func track(_ pk: String, _ session: SessionRef?) {
        let old = tracked[pk]
        guard old != session else { return }
        tracked[pk] = session
        if let old { questions.untrack(intake: old) }
        guard let session, let snap = store.snapshots[pk] else { return }
        let id = snap.summary.identifier
        let url = URL(string: snap.summary.url) ?? URL(fileURLWithPath: "/")
        questions.track(intake: session, item: ItemRef(project: snap.summary.ref, id: StartKey.groom(id), key: id, url: url))
    }

    // Removes the record, so that the daemon saves no result for it.
    private func forget(_ pk: String) {
        stale[pk] = records.removeValue(forKey: pk)?.at ?? states[pk]?.review?.at
        found[pk] = nil
        outputs?.remove(.groomReview, pk)
    }

    // MARK: Review

    /// For `--uishots`: the sure lines of a sample review start checked.
    func preselect(_ pk: String, _ review: Review) { selected[pk] = Set(review.changes.filter { $0.confidence == .sure }.map(\.id)) }

    func isChecked(_ pk: String, _ p: GroomResult.Proposal) -> Bool { selected[pk]?.contains(p.id) == true }

    func toggle(_ pk: String, _ p: GroomResult.Proposal) {
        guard state(pk)?.review?.changes.contains(where: { $0.id == p.id }) == true else { return }
        if selected[pk, default: []].remove(p.id) == nil { selected[pk, default: []].insert(p.id) }
        NotificationCenter.default.post(name: GroomAgent.changed, object: self)
    }

    /// Writes the checked lines. With `enhance`, the vague items then wait for an Enhance slot.
    /// `only` writes again the failed lines of the last Apply ("Try again").
    /// The daemon of the home writes them (`groom.apply`).
    func apply(_ pk: String, enhance withEnhance: Bool = false, only: Set<String>? = nil) {
        let review: Review
        var before = GroomOutcome()
        switch states[pk] {
        case .ready(let r, _): review = r
        case .applied(let r, let o) where only != nil: review = r; before = o
        default: return
        }
        guard let snap = store.snapshots[pk] else {
            set(pk, .failed("The project is not loaded.", kept: nil))
            return
        }
        let ids = only ?? selected[pk] ?? []
        let lines = review.changes.filter { ids.contains($0.id) }
        let vague = withEnhance ? review.vague : []
        guard let sent = try? JSONValue.encoded(lines + vague), let intake = try? MirrorCodec.body(review.intake) else {
            set(pk, .failed("OverSire cannot send the lines.", kept: nil))
            return
        }
        let session = only == nil ? states[pk]?.run?.session ?? found[pk]?.session : nil
        set(pk, .applying(review, done: 0, of: lines.count))
        var args: [String: JSONValue] = ["project": .string(pk), "lines": sent, "intake": intake, "begin": .bool(only == nil)]
        args["review"] = (try? MirrorCodec.body(review))?["at"]
        Task { [before, args] in
            let r = await self.actions.daemon("groom.apply", args)
            await MainActor.run {
                guard case .ok(_, let data?) = r, let raw = data["outcome"], let out = try? MirrorCodec.value(GroomOutcome.self, from: raw) else {
                    // The review stays in the book: a later change of the book shows it again.
                    var why = ""
                    if case .failed(let m) = r { why = m } else if case .notAllowed(let m) = r { why = m }
                    self.set(pk, .failed(why.isEmpty ? "The home gave no result." : why, kept: nil))
                    return
                }
                if let session { self.stop(session) }
                if only == nil { self.forget(pk) }
                var total = before
                total.written += out.written
                for id in out.written { total.failed[id] = nil }
                total.failed.merge(out.failed) { _, b in b }
                total.vague += out.vague.filter { !total.vague.contains($0) }
                if data["undoable"]?.bool == true { self.undoable.insert(snap.summary.identifier) }
                self.set(pk, .applied(review, total))
                if withEnhance { self.queueEnhance(pk, keys: out.vague, merged: Set(lines.flatMap(\.merged).map { $0.uppercased() })) }
            }
        }
    }

    // A vague item that a line merged away gets no Enhance.
    private func queueEnhance(_ pk: String, keys: [String], merged: Set<String>) {
        let found = keys.filter { !merged.contains($0) }.compactMap { enhance.find($0)?.target }
        handoff[pk, default: []] += found.filter { t in !(handoff[pk] ?? []).contains(t) }
        pump()
    }

    // Starts the next Enhance runs while a slot is free.
    private func pump() {
        let busy = enhance.states.values.filter { s in
            switch s {
            case .starting, .enhancing, .asking: return true
            default: return false
            }
        }.count
        var room = Self.enhanceSlots - busy
        for pk in handoff.keys.sorted() where room > 0 {
            while room > 0, var list = handoff[pk], !list.isEmpty {
                let t = list.removeFirst()
                handoff[pk] = list.isEmpty ? nil : list
                guard enhance.state(t) == nil else { continue }
                enhance.start(projectKey: pk, target: t)
                room -= 1
            }
        }
    }

    private struct Last: Decodable {
        var project: String
        var at: String?           // nil: a review waits, and there is no Groom to undo
        var changed: [String]
    }

    /// The Grooms that Undo can put back (`groom.last`): all of them, or that of one project with its changed items.
    /// Nil: the daemon did not answer.
    private func last(_ project: String?) async -> [Last]? {
        switch await actions.daemon("groom.last", project.map { ["project": .string($0)] } ?? [:]) {
        case .ok(_, let data?): return (try? MirrorCodec.value([Last].self, from: data)) ?? []
        case .notAllowed(let m) where m != AppActionCatalog.noDaemon: return []
        default: return nil
        }
    }

    func canUndo(_ pk: String) -> Bool { store.snapshots[pk].map { undoable.contains($0.summary.identifier) } ?? false }

    /// One read that the daemon answers is enough: Apply and Undo of this app keep `undoable` current.
    private func readUndoable() {
        guard !undoRead, !readingUndo else { return }
        readingUndo = true
        Task {
            let list = await last(nil)
            await MainActor.run {
                self.readingUndo = false
                guard let list else { return }
                self.undoRead = true
                self.undoable = Set(list.filter { $0.at != nil }.map(\.project))
                NotificationCenter.default.post(name: GroomAgent.changed, object: self)
            }
        }
    }

    /// The items that changed after the last Groom. Undo leaves them as they are.
    func undoCheck(_ pk: String, done: @escaping ([String]) -> Void) {
        guard let project = store.snapshots[pk]?.summary.identifier else { done([]); return }
        Task {
            let changed = await last(project)?.first?.changed ?? []
            await MainActor.run { done(changed) }
        }
    }

    func undo(_ pk: String, done: @escaping (GroomJournal.UndoOutcome) -> Void) {
        Task {
            let r = await actions.daemon("groom.undo", ["project": .string(pk)])
            await MainActor.run {
                var out = GroomJournal.UndoOutcome()
                switch r {
                case .ok(_, let data?): out = (try? MirrorCodec.value(GroomJournal.UndoOutcome.self, from: data)) ?? out
                case .failed(let m), .notAllowed(let m): out.failed[pk] = m
                default: break
                }
                if out.failed[pk] == nil {
                    if let id = self.store.snapshots[pk]?.summary.identifier { self.undoable.remove(id) }
                    if self.states[pk]?.isApplied == true { self.drop(pk) }
                }
                done(out)
            }
        }
    }

    // MARK: Session

    var canReveal: Bool { host() is any Revealing }

    func reveal(_ pk: String) {
        guard let s = state(pk)?.run?.session ?? found[pk]?.session, let rt = host() else { return }
        Task {
            guard let r = rt as? any Revealing, case .failure(let e) = await Result(awaiting: { try await r.reveal(s) }) else { return }
            await MainActor.run { AlertConfirm.tell("Orca cannot show the session", info: e.message, in: NSApp.keyWindow) }
        }
    }

    /// Stops the session and removes the record.
    func discard(_ pk: String) {
        let session = states[pk]?.run?.session ?? found[pk]?.session
        forget(pk)
        if let session { stop(session) }
        drop(pk)
    }

    func dismiss(_ pk: String) {
        if records[pk]?.state == "failed" { forget(pk) }
        drop(pk)
        // A review that the error of a call hid comes back.
        absorb()
    }

    private func drop(_ pk: String) {
        track(pk, nil)
        states[pk] = nil
        selected[pk] = nil
        NotificationCenter.default.post(name: GroomAgent.changed, object: self)
    }

    private func stop(_ session: SessionRef) {
        questions.untrack(intake: session)
        guard let rt = host() else { return }
        Task { _ = try? await rt.close(session) }
    }

    private func set(_ pk: String, _ s: State) {
        guard states[pk] != s else { return }
        states[pk] = s
        NotificationCenter.default.post(name: GroomAgent.changed, object: self)
    }

    // MARK: Words

    func pill(_ pk: String) -> (tone: Tone, text: String)? {
        state(pk).flatMap { Self.pill($0, now: now(), on: canReveal ? nil : host()?.account.id) }
    }

    /// "Grooming on mbp · 6m", "2 questions", "Groomed · 34 changes", "Written 32 of 33", "Groom failed".
    static func pill(_ s: State, now: Date = Date(), on machine: String? = nil) -> (tone: Tone, text: String)? {
        let word = "Grooming" + (machine.map { " on " + $0 } ?? "")
        switch s {
        case .starting: return (.groom, word)
        case .grooming(let r): return (.groom, word + " · \(max(1, Int(r.worked(now) / 60)))m")
        case .asking(_, let n): return (.question, "\(n) question\(n == 1 ? "" : "s")")
        case .ready(let r, _): return (.groom, "Groomed · \(r.changes.count) change\(r.changes.count == 1 ? "" : "s")")
        case .applying(_, let n, let of): return (.groom, "Writing \(n) of \(of)")
        case .applied(_, let o):
            let all = o.written.count + o.failed.count
            return (o.failed.isEmpty ? .ok : .warning, "Written \(o.written.count) of \(all)")
        case .failed: return (.bad, "Groom failed")
        }
    }
}

extension GroomAgent.State {
    var isLive: Bool {
        switch self {
        case .starting, .grooming, .asking: return true
        default: return false
        }
    }
    var isApplied: Bool { if case .applied = self { return true } else { return false } }
}
