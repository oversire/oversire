import Foundation
import OverSireCore

/// What the Insights tabs, the sidebar badge, the Runs page and the menu icon read. `VerifyBook` gives it; uishots and tests give a fake.
protocol InsightsData: AnyObject {
    var findings: [VerifyFinding] { get }
    var counts: [VerifyFindingState: Int] { get }
    /// Findings in state New: the badge.
    var newCount: Int { get }
    /// The open Verify runs and the last 20 that ended, newest first.
    var runs: [VerifyRun] { get }
    /// The runs that wait for a slot longer than 2 minutes.
    var longWaits: Int { get }
    /// The features of the home daemon.
    var available: Set<String> { get }
    func stats(days: Int, org: String?) async -> (ci: CIStats?, load: VerifyStats?, error: String?)
    /// The user opened the finding. A new finding goes to Open one time.
    func open(_ id: String)
    /// The "What changed" note of the weekly AI job.
    var note: VerifyNote? { get }
    /// True on the Mac that runs automations: it may run the weekly AI job now.
    var mayRank: Bool { get }
    func rankAgain()
}

extension InsightsData {
    var newCount: Int { counts[.new] ?? 0 }
    var note: VerifyNote? { nil }
    var mayRank: Bool { false }
    func rankAgain() {}

    /// The running runs with a stall mark.
    var stalled: Int { runs.filter(\.isStalled).count }

    /// The runs that wait longer than `limit` at `now`.
    func waits(now: Date, limit: TimeInterval = VerifyBook.longWait) -> Int {
        runs.filter { $0.state == .queued && now.timeIntervalSince($0.queuedAt) > limit }.count
    }
}

/// The findings, the Verify runs and the stats of the home daemon. Frames change it at once; a read on start and each 60 s
/// catches what a frame missed. The stats load on demand, with a cache of 60 s for each period and organization.
/// Use it on the main thread.
final class VerifyBook: InsightsData {
    static let changed = Notification.Name("VerifyBook.changed")
    static let longWait: TimeInterval = 120
    static let statsTTL: TimeInterval = 60
    static let keepDone = 20

    /// The client of the home daemon. main sets it.
    var client: () async -> DaemonClient?
    private let clock: () -> Date
    private let bus: ChangeBus
    private var timer: Timer?
    private var opened: Set<String> = []
    private var cache: [String: (at: Date, ci: CIStats?, load: VerifyStats?, error: String?)] = [:]

    private(set) var findings: [VerifyFinding] = []
    private(set) var runs: [VerifyRun] = [] {
        didSet { noticeStalls() }
    }
    private(set) var available: Set<String> = []
    private(set) var note: VerifyNote?
    /// The weekly AI job. main sets it.
    var rank: FindingsAIJob?
    /// Posts a notice for each stall. main sets it.
    var notices: NoticeCenter?
    /// The `stall.since` of each run with a notice. A new `since` is a new stall.
    private var noticed: [String: Date] = [:]

    init(client: @escaping () async -> DaemonClient? = { nil }, clock: @escaping () -> Date = Date.init, bus: ChangeBus = .shared) {
        self.client = client
        self.clock = clock
        self.bus = bus
    }

    var counts: [VerifyFindingState: Int] { findings.reduce(into: [:]) { $0[$1.state, default: 0] += 1 } }
    var longWaits: Int { waits(now: clock()) }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in Task { await self?.refresh() } }
        Task { await refresh() }
    }

    /// Reads the features, the findings and the runs of the home.
    func refresh() async {
        guard let c = await client(), let info = try? await c.whoami() else { return }
        let features = Set(info.features ?? [])
        let page = features.contains(DaemonInfo.verifyFindings) ? try? await c.findings(states: [], org: nil) : nil
        let list = features.contains(DaemonInfo.verify) ? try? await c.verifyRuns(open: false) : nil
        let note = features.contains(DaemonInfo.verifyFindingsAI) ? try? await c.verifyNote() : nil
        await MainActor.run {
            available = features
            if let page { findings = page.findings }
            if let note { self.note = note }
            if let list { runs = Self.trim(list) }
            post()
        }
    }

    /// A finding from a frame or from a state change.
    func apply(_ f: VerifyFinding) {
        if let i = findings.firstIndex(where: { $0.id == f.id }) {
            guard findings[i] != f else { return }
            findings[i] = f
        } else {
            findings.append(f)
        }
        post()
    }

    /// A run from a frame. A newer copy of the run wins.
    func apply(_ r: VerifyRun) {
        var list = runs
        if let i = list.firstIndex(where: { $0.id == r.id }) {
            guard list[i] != r else { return }
            list[i] = r
        } else {
            list.append(r)
        }
        runs = Self.trim(list)
        post()
    }

    /// The open runs and the last `keepDone` that ended, newest first.
    static func trim(_ list: [VerifyRun]) -> [VerifyRun] {
        let sorted = list.sorted { $0.queuedAt > $1.queuedAt }
        return sorted.filter { !$0.state.isDone } + sorted.filter(\.state.isDone).prefix(keepDone)
    }

    func stats(days: Int, org: String?) async -> (ci: CIStats?, load: VerifyStats?, error: String?) {
        let key = "\(days)|\(org ?? "")"
        let now = clock()
        if let hit = await MainActor.run(body: { cache[key] }), now.timeIntervalSince(hit.at) < Self.statsTTL {
            return (hit.ci, hit.load, hit.error)
        }
        guard let c = await client() else { return (nil, nil, "The home daemon is not online.") }
        guard await MainActor.run(body: { available.contains(DaemonInfo.ciStats) }) else {
            return (nil, nil, "The home daemon has no CI stats. Update oversire on the home Mac.")
        }
        var failure: String?
        var ci: CIStats?
        do { ci = try await c.ciStats(days: days, org: org) } catch { failure = DaemonClient.reason(error) }
        let load = try? await c.verifyStats(days: days, org: org)
        let result = (at: now, ci: ci, load: load, error: failure)
        await MainActor.run { cache[key] = result }
        return (ci, load, failure)
    }

    var mayRank: Bool { MainActor.assumeIsolated { rank?.mayAct() ?? false } && available.contains(DaemonInfo.verifyFindingsAI) }

    func rankAgain() {
        guard let rank else { return }
        Task { @MainActor in await rank.runNow() }
    }

    func open(_ id: String) { Task { await openNow(id) } }

    /// Moves a new finding to Open. A second call for the same id does nothing.
    func openNow(_ id: String) async {
        let go = await MainActor.run { () -> Bool in
            guard findings.first(where: { $0.id == id })?.state == .new, !opened.contains(id) else { return false }
            opened.insert(id)
            return true
        }
        guard go, let c = await client() else { return }
        do {
            let f = try await c.setFindingState(id, VerifyFindingPatch(state: .open))
            await MainActor.run { apply(f) }
        } catch {
            log.info("Verify: cannot open the finding \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// For tests and `--uishots`.
    func set(findings: [VerifyFinding], runs: [VerifyRun], available: Set<String>, note: VerifyNote? = nil) {
        self.note = note ?? self.note
        self.findings = findings
        self.runs = Self.trim(runs)
        self.available = available
        post()
    }

    /// One notice for each stall. The notice goes away when the mark clears or the run ends.
    private func noticeStalls() {
        guard let notices else { return }
        let now = Dictionary(runs.compactMap { r in r.isStalled ? r.stall.map { (r.id, $0.since) } : nil }, uniquingKeysWith: { a, _ in a })
        let gone = noticed.keys.filter { now[$0] == nil }.sorted()
        if !gone.isEmpty { notices.withdraw(gone.map { Notice.verifyStallPrefix + $0 }) }
        for r in runs where now[r.id] != nil && noticed[r.id] != now[r.id] { notices.post(.verifyStalled(r)) }
        noticed = now
    }

    private func post() {
        bus.post(DataChange(.verify, origin: .event))
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

let VERIFY = VerifyBook()
