import Foundation
import OverSireCore

/// The text of the run page (OVERSIRE-1161), with no AppKit. Each part comes from the record of the run
/// (OVERSIRE-1149) and from the pace of the account of the run. The keys stay full: the page shows their number.
struct ConductRunView: Equatable {
    /// A notice over the body: a shape, a title, what it holds and when it ends. On pace: no strip.
    struct Strip: Hashable {
        let mark: String
        let title: String
        let body: String
        let next: String
    }

    /// A line of the scope tree. Depth 0 is a parent item. The tail says the state in words, so the mark is not the only signal.
    struct TreeRow: Hashable {
        let depth: Int
        let mark: String
        let key: String
        let title: String
        let tail: String
    }

    /// A ticket that holds a slot.
    struct WorkerRow: Hashable {
        let mark: String
        let ticket: String
        let step: String
        let account: String
        let tokens: String
        let time: String
        let state: String
    }

    /// A ready ticket, in plan order. `held` is why it does not start: `slots`, `pace` or `paused`. Nil: a free slot starts it.
    struct NextRow: Hashable {
        let rank: Int
        let key: String
        let title: String
        let repos: [String]
        let held: String?
    }

    /// The lines of the log on the page, the newest first.
    static let logRows = 8

    let head: String
    let strip: Strip?
    let tree: [TreeRow]
    /// "13 of 33 merged".
    let scopeLine: String
    let workers: [WorkerRow]
    /// One line for each free slot: "slot 4 · start held by the pace · next is 1098".
    let slotRows: [String]
    /// "3 running · max 4 · pace allows 2", "1 running · 2 parked · max 4".
    let slotsLine: String
    let next: [NextRow]
    /// "2 ready · 18 wait on a blocker. They join when their last blocker merges."
    let waitLine: String
    /// At the reserve: "20% of the 5 h window stays free for you and your other workflows."
    let reserveLine: String?
    let tokensLine: String
    /// Gates 1, 2 and 3, in order: "Worker · …", "Merge · …", "Finish · …".
    let gateLines: [String]
    /// Empty: nothing needs you.
    let needs: [String]
    let log: [String]
    let canPause: Bool
    let canResume: Bool
    let canStop: Bool

    /// - Parameters:
    ///   - pace: the accounts of `GET /v1/pace` that pacing holds. The state of the account of the run holds the starts of the run.
    ///   - calendar: its zone sets each clock of the texts.
    ///   - parentTitle: the title of the parent item of a key. The record keeps the key only.
    init(run: ConductRun, pace: [PaceState], now: Date, calendar: Calendar = .current, parentTitle: (String) -> String? = { _ in nil }) {
        let tickets = run.tickets ?? []
        func short(_ key: String) -> String { Self.short(key, project: run.scope.project) }
        let clock = Self.clock("HH:mm", calendar), dayClock = Self.clock("EEE HH:mm", calendar)
        let account = Self.accountOf(run)
        func state(_ id: String) -> PaceState? { pace.first { $0.account.rawValue == id } ?? pace.first { $0.defined == id } }
        let st = state(account)
        let held = st?.state.holdsStarts == true
        let parks = st?.state == .atReserve
        let byKey = Dictionary(tickets.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        func done(_ key: String) -> Bool { byKey[key].map { $0.state == .merged || $0.state == .skipped } ?? false }
        func ready(_ w: ConductWorker) -> Bool { (w.external ?? []).isEmpty && (w.blockers ?? []).allSatisfy(done) }
        func look(_ w: ConductWorker) -> (mark: String, tail: String) {
            switch w.state {
            case .merged: return ("✓", "· merged")
            case .skipped: return ("✓", "· skipped")
            case .starting: return ("●", "· starting")
            case .working: return parks ? ("◐", "· parks next") : ("●", "· worker")
            case .parked: return ("‖", "· parked")
            case .blocked: return ("▲", "· blocked" + (w.note.map { ": " + $0 } ?? ""))
            case .reported: return ("○", "· reported, waits for the merge")
            case .open:
                let waits = ((w.blockers ?? []).filter { !done($0) } + (w.external ?? []).map { $0 + " outside the run" }).map(short)
                return ("○", waits.isEmpty ? "· ready" : "· waits " + waits.joined(separator: ", "))
            default: return ("○", "· " + w.state.rawValue)
            }
        }

        // The tree: the tickets under their parent, in the order of the plan.
        var groups: [(parent: String, kids: [ConductWorker])] = []
        for w in tickets {
            if let i = groups.firstIndex(where: { $0.parent == (w.parent ?? "") }) { groups[i].kids.append(w) } else { groups.append((w.parent ?? "", [w])) }
        }
        var tree: [TreeRow] = []
        for g in groups {
            let merged = g.kids.filter { $0.state == .merged }.count, skipped = g.kids.filter { $0.state == .skipped }.count
            let working = g.kids.filter { $0.state == .starting || $0.state == .working }.count, parked = g.kids.filter { $0.state == .parked }.count
            // A parent with no title in the tracker shows its key only.
            if !g.parent.isEmpty {
                var tail = "\(merged) of \(g.kids.count) merged"
                for (n, word) in [(skipped, "skipped"), (working, "working"), (parked, "parked")] where n > 0 { tail += " · \(n) \(word)" }
                tree.append(TreeRow(depth: 0, mark: merged + skipped == g.kids.count ? "✓" : working + parked > 0 ? "●" : "○",
                                    key: g.parent, title: parentTitle(g.parent) ?? "", tail: tail))
            }
            for w in g.kids {
                let l = look(w)
                tree.append(TreeRow(depth: g.parent.isEmpty ? 0 : 1, mark: l.mark, key: w.key, title: w.title, tail: l.tail))
            }
        }

        let workers = tickets.filter { $0.state.holdsSlot }.map { w -> WorkerRow in
            let id = w.account ?? account
            return WorkerRow(mark: look(w).mark, ticket: w.key, step: Self.step(w), account: Self.shortAccount(id, state: state(id)),
                             tokens: w.tokens.map { UsageFormat.tokens($0.input + $0.output) } ?? "—",
                             time: w.started.map { AgentSession.minutes(now.timeIntervalSince($0)) } ?? "—",
                             state: w.state == .working ? (parks ? "parks next" : "working") : w.state.rawValue)
        }
        let running = tickets.filter { $0.state == .starting || $0.state == .working }.count
        let parked = tickets.filter { $0.state == .parked }.count
        var slots = ["\(running) running"]
        if parked > 0 { slots.append("\(parked) parked") }
        slots.append("max \(run.slots)")
        // Ahead, the workers that run go on: the pace allows as many as run.
        if st?.state == .ahead { slots.append("pace allows \(workers.count)") }

        // Up next: the ready tickets in plan order. As in `conduct next`, a pause holds first, then the pace, then the slots.
        let next = tickets.filter { $0.state == .open && ready($0) }
        let starts = run.state == .running && !held ? max(0, run.slots - workers.count) : 0
        // `held` is `slots`, `pace`, or the state of a run that is not running (`paused`, `waiting`, …).
        let nextRows = next.enumerated().map { i, w in
            NextRow(rank: i + 1, key: w.key, title: w.title, repos: w.repos ?? run.repos ?? [],
                    held: run.state != .running ? run.state.rawValue : i < starts ? nil : held ? "pace" : "slots")
        }
        var slotRows: [String] = []
        for s in stride(from: workers.count + 1, through: run.slots, by: 1) {
            let first = s == workers.count + 1 ? next.first.map { " · next is \(short($0.key))" } ?? "" : ""
            let line: String
            if run.state != .running { line = "free · no start while the run is \(run.state.rawValue)" }
            else if st?.state == .ahead { line = next.isEmpty ? "free" : "start held by the pace" }
            else if st?.state == .atReserve { line = "free · no start until the reset" }
            else if held { line = "free · no start until a good read of the pace" }
            else { line = "free" }
            slotRows.append("slot \(s) · \(line)\(first)")
        }
        let waits = tickets.filter { $0.state == .open && !ready($0) }.count
        let waitLine = "\(next.count) ready · \(waits) \(waits == 1 ? "waits" : "wait") on a blocker. They join when their last blocker merges."
        let worst = st?.worstWindow
        let reserveLine = parks ? "\(st?.reserve.fiveHour ?? worst?.reserve ?? 0)% of the \(worst?.title.lowercased() ?? "5 h") window stays free for you and your other workflows." : nil

        let inOut = run.tokens.map { $0.input + $0.output } ?? 0
        let workerTokens = tickets.reduce(0) { $0 + ($1.tokens.map { $0.input + $0.output } ?? 0) }
        let count = tickets.filter { ($0.tokens?.input ?? 0) + ($0.tokens?.output ?? 0) > 0 }.count
        let names = Set(tickets.compactMap(\.account) + (account.isEmpty ? [] : [account])).map { Self.accountName($0, state: state($0)) }.sorted()
        var tokensLine = "No tokens yet."
        if inOut > 0 {
            var parts = ["\(UsageFormat.tokens(inOut)) in + out, no cache reads", "\(UsageFormat.share(max(0, inOut - workerTokens), of: inOut)) conductor",
                         "\(UsageFormat.share(workerTokens, of: inOut)) \(count) worker\(count == 1 ? "" : "s")"]
            if names.count == 1 { parts.append("all on " + names[0]) } else if !names.isEmpty { parts.append("on " + names.joined(separator: ", ")) }
            tokensLine = parts.joined(separator: " · ")
        }

        let tests = tickets.compactMap { $0.report?.tests }.flatMap { $0 }
        var gateLines = ["Worker · localized tests · \(tests.reduce(0) { $0 + $1.passed }) passed, \(tests.reduce(0) { $0 + $1.failed }) failed"]
        if let m = tickets.compactMap({ w in w.merge.map { (key: w.key, merge: $0) } }).filter({ $0.merge.gate != nil }).max(by: { $0.merge.at < $1.merge.at }),
           let g = m.merge.gate {
            gateLines.append("Merge · gate 2 \(g.state) after \(short(m.key)) · \(Self.tests(g)) tests")
        } else {
            gateLines.append("Merge · " + Self.mergeMode(run.gates.merge))
        }
        let left = tickets.filter { !done($0.key) }.count
        let extra = run.gates.extra?.count ?? 0
        let checks = "full suites" + (extra > 0 ? " and \(extra) extra check\(extra == 1 ? "" : "s")" : "")
        if let g = run.finish?.gate {
            gateLines.append("Finish · gate 3 \(g.state) · \(Self.tests(g)) tests")
        } else {
            gateLines.append("Finish · \(checks), then \(run.gates.finish == .stop ? "a stop for you" : "a local merge to main") · waits for \(left) of \(tickets.count)")
        }

        var needs: [String] = []
        if run.state == .waiting { needs.append("The run waits for you. " + (run.reason ?? "")) }
        if run.state == .paused, let why = run.reason, !why.isEmpty { needs.append("The run is paused. " + why) }
        for w in tickets where w.state == .blocked { needs.append("\(w.key) is blocked" + (w.note.map { ": " + $0 } ?? "")) }
        let log = (run.log ?? []).suffix(Self.logRows).reversed().map { clock.string(from: $0.at) + " " + $0.text }

        var strip: Strip?
        func at(_ d: Date?) -> String {
            guard let d else { return "" }
            // A time less than a day away is a clock. A time further away names its day.
            return d.timeIntervalSince(now) < 86_400 ? clock.string(from: d) : AutopilotSwitch.timeText(d, now: now, calendar: calendar)
        }
        let name = st.map { Self.accountName(account, state: $0) } ?? account
        if let st, held {
            switch st.state {
            case .ahead:
                strip = Strip(mark: st.state.mark, title: "Ahead of pace",
                              body: "\(name) is at \(Self.pct(st.used))% of its \(worst?.title.lowercased() ?? "5 h") window at \(clock.string(from: now)). The pace line is at \(Self.pct(st.line))%. "
                                  + "No new worker starts. Running work goes on.",
                              next: "Back on pace about \(at(st.until)) · reset \(at(worst?.resetsAt))")
            case .atReserve:
                let reset = st.until ?? worst?.resetsAt
                strip = Strip(mark: st.state.mark, title: "At your reserve",
                              body: "\(name) is at \(Self.pct(st.used))% at \(clock.string(from: now)). That is your reserve. Workers park at their next safe point. They use no tokens while parked.",
                              next: "Wake at the reset, \(at(reset))" + (reset.map { " · " + Self.until($0, now: now) } ?? ""))
            case .failed:
                strip = Strip(mark: st.state.mark, title: "Pace not read", body: "OverSire cannot read the limits of \(name). New automatic starts wait for a good read.", next: "")
            default: break
            }
        } else if run.state != .running {
            let reason = run.reason ?? ""
            switch run.state {
            case .paused: strip = Strip(mark: "‖", title: "Paused", body: "No new worker starts. The workers that run go on. " + reason, next: "Resume run lets the starts go again.")
            case .waiting: strip = Strip(mark: "▲", title: "Needs you", body: reason, next: "")
            case .finishing: strip = Strip(mark: "●", title: "Finishing", body: "Gate 3 runs: \(checks).", next: "")
            case .done: strip = Strip(mark: "✓", title: "Done", body: run.finish?.note ?? reason, next: "")
            default: strip = Strip(mark: "■", title: "Stopped", body: reason, next: "")
            }
        }

        self.head = "\(run.scope.title) · run started \(dayClock.string(from: run.started)) · conductor "
            + [run.conductor.harness, run.conductor.model].compactMap { $0 }.joined(separator: " ") + " on \(run.machine.rawValue)"
        self.strip = strip
        self.tree = tree
        scopeLine = "\(tickets.filter { $0.state == .merged }.count) of \(tickets.count) merged"
        self.workers = workers
        self.slotRows = slotRows
        slotsLine = slots.joined(separator: " · ")
        self.next = nextRows
        self.waitLine = waitLine
        self.reserveLine = reserveLine
        self.tokensLine = tokensLine
        self.gateLines = gateLines
        self.needs = needs
        self.log = log
        canPause = run.state == .running
        canResume = run.state == .paused
        canStop = run.state.isOpen
    }

    // MARK: Parts

    /// The number of a key of the project: "1068" for "OVERSIRE-1068". A key of another form stays.
    static func short(_ key: String, project: String) -> String {
        let prefix = project.uppercased() + "-"
        return key.uppercased().hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : key
    }

    /// The account that the pace of a start of the run uses, as `accountOf` in the CLI: the agent's for session workers.
    static func accountOf(_ run: ConductRun) -> String {
        run.workers == .session ? (run.agentAccount ?? "") : (run.conductor.account ?? "")
    }

    /// The name of an account: its plan, else its harness, else its id.
    private static func accountName(_ id: String, state: PaceState?) -> String {
        state?.plan ?? state?.harness ?? id
    }

    /// "GLM …2ad8": the first word of the plan, then the end of the id. With no pace row, the name after the colon of the id.
    private static func shortAccount(_ id: String, state: PaceState?) -> String {
        guard let state else { return id.split(separator: ":").last.map(String.init) ?? id }
        let word = state.plan.flatMap { $0.split(separator: " ").first }.map(String.init) ?? state.harness
        return word + " …" + state.account.rawValue.suffix(4)
    }

    /// The step of a worker. Its note names the step where it stopped; else the step of its state.
    private static func step(_ w: ConductWorker) -> String {
        if let note = w.note {
            if note.localizedCaseInsensitiveContains("test") { return "tests" }
            if note.localizedCaseInsensitiveContains("shot") { return "shots" }
        }
        return w.state == .starting ? "start" : "implement"
    }

    private static func tests(_ g: ConductGate) -> Int { (g.runs ?? []).reduce(0) { $0 + $1.passed + $1.failed } }

    private static func mergeMode(_ m: ConductMergeGate) -> String {
        switch m {
        case .touched: return "gate 2 runs the suites that a merge touches"
        case .each: return "gate 2 runs each suite after a merge"
        case .off: return "gate 2 is off"
        default: return "gate 2 is \(m.rawValue)"
        }
    }

    /// 75 or 18.6.
    private static func pct(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    /// "in 63 min", "in 3 h 13 min", "now". Under two hours: minutes only.
    private static func until(_ d: Date, now: Date) -> String {
        let m = Int((d.timeIntervalSince(now) / 60).rounded())
        guard m >= 120 else { return m < 1 ? "now" : "in \(m) min" }
        return m % 60 == 0 ? "in \(m / 60) h" : "in \(m / 60) h \(m % 60) min"
    }

    /// A clock in the zone of the calendar. The POSIX locale keeps the English day name.
    private static func clock(_ format: String, _ calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
}
