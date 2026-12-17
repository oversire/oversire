import Cocoa
import OverSireCore

// The page of one Verify run: its facts, its failed tests and its live log.

/// Where the page gets a run and its log. `HomeVerifySource` is the real one.
protocol VerifyRunSource: Sendable {
    func run(_ id: String) async throws -> VerifyRun
    func log(_ id: String, after: Int, wait: TimeInterval) async throws -> VerifyLog
}

/// Reads from the home daemon.
struct HomeVerifySource: VerifyRunSource {
    let home: @Sendable () async -> DaemonClient?

    init(home: @escaping @Sendable () async -> DaemonClient? = { await VERIFY.client() }) { self.home = home }

    private func client() async throws -> DaemonClient {
        guard let c = await home() else { throw ProviderError.transport("The home daemon is not online.") }
        return c
    }

    func run(_ id: String) async throws -> VerifyRun { try await client().verifyRun(id) }

    func log(_ id: String, after: Int, wait: TimeInterval) async throws -> VerifyLog {
        try await client().verifyLog(id, after: after, wait: wait)
    }
}

/// The text of a log. It holds the whole raw text and the last lines to show.
struct VerifyLogBuffer: Equatable {
    static let shownLimit = 5000

    /// The raw log, for Copy log.
    private(set) var text = ""
    /// The cleaned whole lines. Only the last `shownLimit`.
    private(set) var lines: [String] = []
    private(set) var dropped = 0
    /// The byte offset of the next read.
    private(set) var next = 0
    private(set) var done = false
    private var partial = ""

    /// Adds a chunk. Gives the indexes of the new lines in `lines`. A chunk that ends before the offset changes nothing.
    @discardableResult
    mutating func absorb(_ l: VerifyLog) -> Range<Int> {
        guard l.next >= next else { return lines.count..<lines.count }
        next = l.next
        text += l.data
        var raw = (partial + l.data).components(separatedBy: "\n")
        partial = raw.removeLast()
        if l.done {
            done = true
            if !partial.isEmpty { raw.append(partial) }
            partial = ""
        }
        let fresh = CILog.clean(raw.joined(separator: "\n"))
        lines += fresh
        let over = lines.count - Self.shownLimit
        if over > 0 {
            lines.removeFirst(over)
            dropped += over
        }
        return (lines.count - min(fresh.count, lines.count))..<lines.count
    }

    /// The lines that show a failure: error lines, and lines that name a failed test.
    func errors(failed: [String]) -> Set<Int> {
        Set(lines.indices.filter { isError(lines[$0], failed: failed) })
    }

    func isError(_ line: String, failed: [String]) -> Bool {
        if CILog.isError(line) { return true }
        if line.hasPrefix("=== ") || line.contains("--- PASS") || line.contains("--- SKIP") { return false }
        return failed.contains { Self.names(line, $0) }
    }

    func firstLine(of test: String) -> Int? { lines.firstIndex { Self.names($0, test) } }

    /// True when the line has the test name as a whole word.
    static func names(_ line: String, _ test: String) -> Bool {
        guard !test.isEmpty else { return false }
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
        var from = line.startIndex
        while let r = line.range(of: test, range: from..<line.endIndex) {
            let before = r.lowerBound == line.startIndex ? nil : line[line.index(before: r.lowerBound)]
            let after = r.upperBound == line.endIndex ? nil : line[r.upperBound]
            if !(before.map(word) ?? false), !(after.map(word) ?? false) { return true }
            from = r.upperBound
        }
        return false
    }
}

/// Reads the log of a run and follows it while the run is live.
@MainActor
final class VerifyLogTail {
    private let run: String
    private let source: any VerifyRunSource
    private let wait: TimeInterval
    private let now: () -> Date
    private let pause: @Sendable (TimeInterval) async -> Void
    private var task: Task<Void, Never>?

    private(set) var buffer = VerifyLogBuffer()
    private(set) var state: ReadState = .idle
    /// The machine that holds the log, for the text of a missing log.
    var machine: String?
    /// Gets the indexes of the new lines in `buffer.lines`.
    var onChange: ((Range<Int>) -> Void)?
    /// The tail ended: the log is done, or the daemon has no log.
    var onEnd: (() -> Void)?

    init(run: String, source: any VerifyRunSource, wait: TimeInterval = 25, now: @escaping () -> Date = Date.init,
         pause: @escaping @Sendable (TimeInterval) async -> Void = VerifyLogTail.realPause) {
        self.run = run
        self.source = source
        self.wait = wait
        self.now = now
        self.pause = pause
    }

    nonisolated static func realPause(_ secs: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, secs) * 1_000_000_000))
    }

    /// Does nothing while a tail runs or after the log is done.
    func start() {
        guard task == nil, !buffer.done else { return }
        task = Task { [weak self] in await self?.loop() }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Waits for the loop. For tests.
    func settled() async { await task?.value }

    private func loop() async {
        var failures = 0
        while !Task.isCancelled {
            do {
                let l = try await source.log(run, after: buffer.next, wait: wait)
                if Task.isCancelled { return }
                failures = 0
                let range = buffer.absorb(l)
                state = .fresh(now())
                onChange?(range)
                if l.done { return finish() }
                // A stale running record answers at once with no data. The pause stops a tight loop.
                if l.data.isEmpty { await pause(2) }
            } catch {
                if Task.isCancelled { return }
                if case ProviderError.notFound = error {
                    let on = machine.map { "on \($0)" } ?? "on another machine"
                    state = .failed("The log is \(on), and it does not answer. Or the daemon no longer keeps it.")
                    return finish()
                }
                state = .failed((error as? ProviderError)?.message ?? error.localizedDescription)
                onChange?(buffer.lines.count..<buffer.lines.count)
                await pause([2, 5, 10][min(failures, 2)])
                failures += 1
            }
        }
    }

    private func finish() {
        task = nil
        onEnd?()
    }
}

/// The texts of the facts row and the details card.
enum VerifyRunFacts {
    static func stamp(_ d: Date, zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "MMM d, HH:mm:ss"
        return f.string(from: d)
    }

    static func facts(_ r: VerifyRun, now: Date, zone: TimeZone = .current) -> [(label: String, value: String)] {
        var out: [(String, String)] = []
        if let s = r.startedAt {
            out.append(("Started", stamp(s, zone: zone)))
            if let ms = r.durationMs {
                out.append(("Ran", fmtDuration(Double(ms) / 1000)))
            } else if r.state == .running {
                out.append(("Ran", fmtDuration(now.timeIntervalSince(s)) + " so far"))
            }
            out.append(("Waited", fmtDuration(s.timeIntervalSince(r.queuedAt))))
        } else if r.state == .queued {
            out.append(("Waited", fmtDuration(now.timeIntervalSince(r.queuedAt)) + " so far"))
        }
        if let e = r.exit { out.append(("Exit", "\(e)")) }
        out.append(("On", r.machine))
        if let h = r.head {
            out.append(("Head", String(h.prefix(7)) + (r.clean.map { $0 ? " clean" : " dirty" } ?? "")))
        }
        for t in r.toolchains ?? [] { out.append((t.name, t.version)) }
        return out
    }

    static func details(_ r: VerifyRun, zone: TimeZone = .current) -> [(label: String, value: String)] {
        var out: [(String, String)] = [("Asked by", [r.requester, r.session].compactMap { $0 }.joined(separator: " · "))]
        if let i = r.item { out.append(("Item", i)) }
        if let d = r.dir { out.append(("Folder", d)) }
        out.append(("Queued", stamp(r.queuedAt, zone: zone)))
        if let e = r.endedAt { out.append(("Ended", stamp(e, zone: zone))) }
        if r.isStalled, let st = r.stall { out.append(("Stalled", "since " + stamp(st.since, zone: zone))) }
        if let a = r.answers { out.append(("Answers", "ran \(a.ran) · shared \(a.shared) · cached \(a.cached)")) }
        if let why = r.reason, !why.isEmpty { out.append(("Reason", why)) }
        return out
    }
}

/// The command line that runs a check again from a shell.
enum VerifyAgain {
    private static let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-")

    /// The same rule as `shellcmd.Quote` in the cli.
    static func quote(_ s: String) -> String {
        if !s.isEmpty, s.unicodeScalars.allSatisfy(safe.contains) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// `command` is already quoted by the daemon. Nil without a command.
    static func commandLine(_ r: VerifyRun) -> String? {
        guard let c = r.command, !c.isEmpty else { return nil }
        let cd = r.dir.map { "cd \(quote($0)) && " } ?? ""
        return cd + "oversire verify --fresh" + (r.full ? " --full" : "") + " -- " + c
    }
}

// A state pill with a shape and a word.
private final class VerifyPill: Box {
    init(_ look: VerifyLook.Look) {
        super.init(fill: look.color.withAlphaComponent(0.16), border: nil, radius: 9)
        let label = VerifyLook.label(look, size: 12, weight: .semibold)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(look.word)
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class VerifyRunPage: Page {
    static var source: any VerifyRunSource = HomeVerifySource()
    static var pause: @Sendable (TimeInterval) async -> Void = VerifyLogTail.realPause
    static var now: () -> Date = Date.init

    private var runId: String { if case .verifyRun(let id) = route { return id }; return "" }
    /// The run from the daemon, for a run that the data does not hold.
    private var fetched: VerifyRun?
    private var fetchNote: String?
    private var fetchTask: Task<Void, Never>?
    private var current: VerifyRun? { data.insights.runs.first { $0.id == runId } ?? fetched }

    let term = TermView(lines: [], height: 460)
    private let trimNote = NSTextField.text("", size: 11.5, color: Palette.dim)
    private(set) lazy var tail: VerifyLogTail = {
        let t = VerifyLogTail(run: runId, source: Self.source, now: Self.now, pause: Self.pause)
        t.onChange = { [weak self] range in self?.logChanged(range) }
        t.onEnd = { [weak self] in self?.logEnded() }
        return t
    }()

    private(set) var errorsOnly = false
    /// The buffer line of each line of the terminal, or nil when the terminal shows all lines.
    private var shown: [Int]?
    private var renderedDropped = 0
    private var rendered = false
    private var builtCoarse = ""

    override var watches: DataDomains { [.verify] }

    /// The parts of the log state that need a new build. A new chunk does not.
    private var coarse: String {
        let failure: String
        if case .failed(let m) = tail.state { failure = m } else { failure = "" }
        return "\(failure)|\(tail.buffer.lines.isEmpty)|\(tail.buffer.done)"
    }

    override func fingerprint() -> Int? {
        PageRow.hash([current, errorsOnly, fetchNote, coarse, fetchTask != nil])
    }

    override var titleBar: (title: String, subtitle: String)? {
        current.map { ($0.command ?? $0.tool, "Runs › \($0.repo)") }
    }

    override var parts: [PagePart] {
        [PagePart(id: "log", title: "Log", state: tail.state, retry: nil, refresh: { [weak self] in self?.tail.start() }, auto: false)]
    }

    // MARK: Life

    override func viewDidAppear() {
        super.viewDidAppear()
        begin()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        tail.stop()
    }

    override func attach() {
        super.attach()
        if isViewLoaded { begin() }
    }

    override func detach() {
        super.detach()
        tail.stop()
    }

    private func begin() {
        if current == nil { fetch() } else { tail.start() }
    }

    /// Reads the run from the daemon. The log starts after the read.
    private func fetch() {
        guard fetchTask == nil else { return }
        let (id, source) = (runId, Self.source)
        fetchTask = Task { @MainActor [weak self] in
            var run: VerifyRun?, note: String?
            do { run = try await source.run(id) } catch ProviderError.notFound {
                note = "OverSire does not know this Verify run."
            } catch {
                note = (error as? ProviderError)?.message ?? error.localizedDescription
            }
            guard let self else { return }
            self.fetchTask = nil
            self.fetched = run ?? self.fetched
            self.fetchNote = note
            if run != nil { self.tail.start() }
            self.reload()
        }
    }

    /// Waits for the fetch and the tail. For tests.
    func settled() async {
        await fetchTask?.value
        await tail.settled()
    }

    private func logEnded() {
        // A fetched run does not update from the data. Read it again for its end state.
        if fetched != nil, data.insights.runs.first(where: { $0.id == runId }) == nil, fetched?.state.isDone == false { fetch() }
        reload()
    }

    // MARK: The log

    private func logChanged(_ range: Range<Int>) {
        let b = tail.buffer
        guard coarse == builtCoarse else { return reload() }
        updateTrim()
        guard rendered, !errorsOnly, b.dropped == renderedDropped else { return renderAll() }
        guard !range.isEmpty else { return }
        let failed = current?.failedTests ?? []
        let errs = Set(range.filter { b.isError(b.lines[$0], failed: failed) }.map { $0 - range.lowerBound })
        term.append(Array(b.lines[range]), errors: errs)
    }

    private func placeholder(_ r: VerifyRun) -> String {
        if r.state == .queued { return "Waits for a slot on \(r.machine)." }
        if case .failed(let m) = tail.state { return m }
        if r.state.isDone, tail.buffer.done { return "No output kept for this run." }
        return r.state.isDone ? "Loading the log…" : "Waiting for output…"
    }

    private func renderAll() {
        guard let r = current else { return }
        let b = tail.buffer
        let errs = b.errors(failed: r.failedTests ?? [])
        let follow = !r.state.isDone || !rendered
        if b.lines.isEmpty {
            shown = nil
            term.set([placeholder(r)], follow: false)
        } else if errorsOnly {
            let idx = errs.sorted()
            shown = idx
            term.set(idx.isEmpty ? ["No error lines."] : idx.map { b.lines[$0] }, errors: Set(idx.indices), follow: follow)
        } else {
            shown = nil
            term.set(b.lines, errors: errs, follow: follow)
        }
        rendered = !b.lines.isEmpty
        renderedDropped = b.dropped
        term.alphaValue = tail.state.didFail && !b.lines.isEmpty ? 0.6 : 1
        updateTrim()
    }

    private func updateTrim() {
        let b = tail.buffer
        trimNote.isHidden = b.dropped == 0
        trimNote.stringValue = "Showing the last \(InsightsFormat.int(b.lines.count)) of \(InsightsFormat.int(b.lines.count + b.dropped)) lines"
    }

    /// Shows a line of the log. The errors-only view gives way when it does not hold the line.
    private func reveal(bufferLine line: Int) {
        if errorsOnly {
            if let k = shown?.firstIndex(of: line) { return term.reveal(line: k) }
            errorsOnly = false
            reload()
        }
        term.reveal(line: line)
    }

    // MARK: Build

    override func build(_ col: NSStackView) {
        let go: (Route) -> Void = { [weak self] in self?.go($0) }
        guard let r = current else {
            col.addFull(PageHeader("Verify run"))
            if let fetchNote {
                col.addFull(EmptyNote(fetchNote, symbol: "exclamationmark.triangle"))
            } else {
                let c = ListCard()
                c.add(LoadingNote("Loading the run"))
                col.addFull(c)
            }
            return
        }
        tail.machine = r.machine
        let what = r.command ?? r.tool
        col.addFull(TrailView.run(repo: r.repo, title: what, go: go))
        col.addFull(header(r, what: what))
        if let s = VerifyLook.stall(r) { col.addFull(Banner(.warning, title: s.title, body: s.body)) }
        col.addFull(Wrap(VerifyRunFacts.facts(r, now: Self.now()).map { label, value in
            let bad = label == "Exit" && value != "0"
            return Chiplet("\(label) \(value)", color: bad ? Palette.bad : Palette.mut, mono: label == "Head")
        }))

        let b = tail.buffer
        let errs = b.errors(failed: r.failedTests ?? [])
        var left: [NSView] = []
        if let failed = r.failedTests, !failed.isEmpty { left.append(failedCard(failed, buffer: b)) }
        left.append(detailsCard(r))
        // The filler takes any extra height, so the cards keep their size.
        let filler = NSView()
        filler.translatesAutoresizingMaskIntoConstraints = false
        filler.setContentHuggingPriority(.init(1), for: .vertical)
        left.forEach { $0.setContentHuggingPriority(.init(900), for: .vertical) }
        let leftColumn = NSStackView(v: left + [filler], spacing: 14)
        left.forEach { $0.widthAnchor.constraint(equalTo: leftColumn.widthAnchor).isActive = true }

        let jump = ActionButton("Jump to first failure", symbol: "arrow.down.to.line") { [weak self] in
            guard let first = errs.min() else { return }
            self?.reveal(bufferLine: first)
        }
        jump.isEnabled = !errs.isEmpty
        let output = Card(title: "Output", trailing: [
            ReadAccessory(PagePart(id: "log", title: "Log", state: tail.state, retry: nil, refresh: { [weak self] in self?.tail.start() }, auto: false), compact: true),
            ToggleChip("Errors only", on: errorsOnly) { [weak self] in
                guard let self else { return }
                self.errorsOnly.toggle()
                self.reload()
            },
            jump,
        ])
        output.add(term)
        output.add(trimNote)

        let two = NSStackView(h: [leftColumn, output], spacing: 14, align: .top)
        col.addFull(two)
        leftColumn.widthAnchor.constraint(equalToConstant: 330).isActive = true
        output.widthAnchor.constraint(equalTo: two.widthAnchor, constant: -344).isActive = true
        builtCoarse = coarse
        renderAll()
    }

    private func header(_ r: VerifyRun, what: String) -> NSView {
        let command = NSTextField.text(what, size: 15, weight: .medium, mono: true)
        command.toolTip = what
        let copyLog = ActionButton("Copy log", symbol: "doc.on.doc") { [weak self] in self?.copyLog() }
        copyLog.isEnabled = !tail.buffer.text.isEmpty
        let copyCommand = ActionButton("Copy command", symbol: "terminal") { [weak self] in self?.copyCommand() }
        let line = NSStackView(h: [VerifyPill(VerifyLook.run(r)), command, Spacer(), copyLog, copyCommand], spacing: 10)
        let (org, name) = RunsPage.split(r.repo)
        let caption = [org.isEmpty ? name : "\(org) / \(name)", r.path.map { "in \($0)" }, r.full ? "full suite" : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let text = NSTextField.text(caption, size: 12, color: Palette.dim)
        text.toolTip = r.dir
        let column = NSStackView(v: [line, text], spacing: 4)
        line.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return column
    }

    private func failedCard(_ failed: [String], buffer b: VerifyLogBuffer) -> NSView {
        let c = Card(title: "Failed tests · \(failed.count)")
        for t in failed {
            let line = b.firstLine(of: t)
            let name = NSTextField.text(t, size: 12, mono: true)
            name.toolTip = line == nil ? "\(t)\nNot in the shown log." : t
            let row = Row([Glyph("xmark.circle", color: Palette.bad, size: 11), name], height: 28, label: "Failed test \(t)") { [weak self] in
                guard let line else { return }
                self?.reveal(bufferLine: line)
            }
            c.add(row)
        }
        return c
    }

    private func detailsCard(_ r: VerifyRun) -> NSView {
        let c = Card(title: "Details")
        for (label, value) in VerifyRunFacts.details(r) {
            let name = NSTextField.text(label, size: 12, color: Palette.dim)
            name.widthAnchor.constraint(equalToConstant: 70).isActive = true
            let v: NSView
            if label == "Item", let key = r.item {
                v = Chiplet(key, color: Palette.fg, mono: true) { [weak self] in self?.go(.item(key, .overview)) }
            } else {
                let t = NSTextField.text(value, size: 12, lines: 2)
                t.toolTip = value
                v = t
            }
            let row = NSStackView(h: [name, v], spacing: 8, align: v is Chiplet ? .centerY : .firstBaseline)
            if v is NSTextField { v.setContentHuggingPriority(.init(1), for: .horizontal) }
            c.add(row)
        }
        return c
    }

    // MARK: Actions

    func copyLog() { RowActions.copy(tail.buffer.text) }

    func copyCommand() {
        guard let r = current else { return }
        RowActions.copy(VerifyAgain.commandLine(r) ?? r.tool)
    }
}
