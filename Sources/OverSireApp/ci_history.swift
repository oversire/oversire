import Foundation
import OverSireCore

/// Owns the `ciHistory` docs: the runs of the last 35 days with the jobs of all attempts (OVERSIRE-638).
/// It reads the last 30 days once for each repo, then the new runs each hour. The Verify detectors on the home daemon read the docs.
@MainActor
final class CIHistoryKeeper {
    struct Progress: Equatable {
        /// The first day of the backfill.
        var since: Date
        /// The time of the last read of the runs. nil before the first read ends.
        var through: Date?
        /// True when the runs are read and no completed run lacks its jobs.
        var done: Bool
    }

    /// The most pages of one read. GitHub gives at most 1000 runs for one `created` filter.
    static let maxPages = 10
    static let incrementEvery: TimeInterval = 3600
    /// The jobs of one `tick`, at most.
    static let jobsPerTick = 40
    static let maxJobFailures = 3
    /// The size of a doc is kept below the limit of the mirror with a margin.
    static let docBytes = 900_000

    private struct Held: Codable {
        var repo: String
        var since: Date
        var cursor: Date?
        var days: [String: [CIHistoryDoc.Entry]] = [:]
        /// run id → the attempt whose jobs are read.
        var fetched: [String: Int] = [:]
    }

    private let reader: any CIDetailReading
    private let quota: CIQuota
    private let store: URL
    private let clock: () -> Date
    private let touch: ([String]) -> Void
    private let keepDays: Int
    private let backfillDays: Int
    private let parallel: Int
    private var held: [String: Held] = [:]
    private var made: [String: MirrorDoc] = [:]
    private var tracked: [String] = []
    private var failures: [String: Int] = [:]
    private var busy = false
    private(set) var progress: [String: Progress] = [:]

    /// `store` is a folder. `touch` gets the repos of the changed docs.
    init(reader: any CIDetailReading, quota: CIQuota, store: URL, clock: @escaping () -> Date = Date.init,
         touch: @escaping ([String]) -> Void, keepDays: Int = 35, backfillDays: Int = 30, parallel: Int = 2) {
        self.reader = reader
        self.quota = quota
        self.store = store
        self.clock = clock
        self.touch = touch
        self.keepDays = keepDays
        self.backfillDays = backfillDays
        self.parallel = max(1, parallel)
    }

    /// True when no step runs.
    var idle: Bool { !busy }

    // MARK: Days

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    static func dayStart(_ d: Date) -> Date { utc.startOfDay(for: d) }

    static func dayKey(_ d: Date) -> String {
        let c = utc.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private static func addDays(_ d: Date, _ n: Int) -> Date { utc.date(byAdding: .day, value: n, to: d)! }

    private static func date(ofDay key: String) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return utc.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    // MARK: Watching

    /// Starts the backfill of a repo that has no cursor. The other repos read new runs when the last read is an hour old.
    func observe(repos: [String]) {
        for repo in repos where held[repo] == nil {
            held[repo] = load(repo) ?? Held(repo: repo, since: Self.dayStart(clock().addingTimeInterval(-Double(backfillDays) * 86400)))
            refreshProgress(repo)
        }
        tracked = repos
    }

    /// One step of work. The caller calls it after each poll. It stops when the quota is low.
    func tick() {
        guard !busy, !quota.degraded else { return }
        busy = true
        Task { @MainActor [weak self] in
            await self?.step()
            self?.busy = false
        }
    }

    private func due(_ repo: String) -> Bool {
        guard let h = held[repo] else { return false }
        guard let cursor = h.cursor else { return true }
        return clock().timeIntervalSince(cursor) >= Self.incrementEvery
    }

    private func step() async {
        var changed: Set<String> = []
        for repo in tracked.filter(due).prefix(parallel) where !quota.degraded {
            if await read(repo) { changed.insert(repo) }
        }
        changed.formUnion(await readJobs())
        prune()
        for repo in changed {
            save(repo)
            refreshProgress(repo)
        }
        Set(tracked).union(changed).forEach(refreshProgress)
        guard !changed.isEmpty else { return }
        for repo in changed { made = made.filter { !$0.key.hasPrefix(repo + "/") } }
        touch(changed.sorted())
    }

    // MARK: Reading

    /// Reads the runs since the cursor minus one day, or since the start of the backfill. Gives true when the doc set changed.
    private func read(_ repo: String) async -> Bool {
        guard var h = held[repo] else { return false }
        let now = clock()
        let from = h.cursor.map { Self.dayStart($0.addingTimeInterval(-86400)) } ?? h.since
        guard let runs = await readRuns(repo, from: from, to: nil) else { return false }
        for run in runs {
            guard let at = parseISO(run.createdAt) else { continue }
            let day = Self.dayKey(at)
            var entries = h.days[day] ?? []
            if let i = entries.firstIndex(where: { $0.run.id == run.id }) {
                if entries[i].run != run { entries[i].run = run }
            } else {
                entries.append(CIHistoryDoc.Entry(run: run, jobs: []))
            }
            h.days[day] = entries
        }
        h.cursor = now
        held[repo] = h
        return true
    }

    /// All pages of one window. GitHub gives at most 1000 runs for one filter. A window that fills all pages splits in two.
    private func readRuns(_ repo: String, from: Date, to: Date?) async -> [Run]? {
        var out: [Run] = []
        for page in 1...Self.maxPages {
            guard let r = await reader.history(repo, since: from, until: to, page: page) else { return nil }
            out += r.runs
            if !r.more { return out }
        }
        let last = to ?? Self.dayStart(clock())
        let days = Int((last.timeIntervalSince(from) / 86400).rounded())
        guard days >= 1 else { return out }
        let mid = Self.addDays(from, (days + 1) / 2)
        guard let a = await readRuns(repo, from: from, to: Self.addDays(mid, -1)), let b = await readRuns(repo, from: mid, to: to) else { return nil }
        return a + b
    }

    /// Reads the jobs of the completed runs that lack them, the newest runs first. Gives the repos that changed.
    private func readJobs() async -> Set<String> {
        var todo: [(repo: String, run: Run)] = []
        for repo in tracked {
            guard let h = held[repo] else { continue }
            for day in h.days.keys.sorted(by: >) {
                for e in h.days[day] ?? [] where needsJobs(e.run, h) { todo.append((repo, e.run)) }
            }
        }
        var changed: Set<String> = []
        var rest = todo.prefix(Self.jobsPerTick)[...]
        while !rest.isEmpty, !quota.degraded {
            let chunk = Array(rest.prefix(parallel))
            rest = rest.dropFirst(chunk.count)
            let reader = self.reader
            let got = await withTaskGroup(of: (String, Run, [Job]?).self) { group in
                for (repo, run) in chunk { group.addTask { (repo, run, await reader.allJobs(repo, runId: run.id)) } }
                var all: [(String, Run, [Job]?)] = []
                for await r in group { all.append(r) }
                return all
            }
            for (repo, run, jobs) in got {
                if apply(jobs, to: run, in: repo) { changed.insert(repo) }
            }
        }
        return changed
    }

    private func needsJobs(_ run: Run, _ h: Held) -> Bool {
        run.status == "completed" && h.fetched[run.id] != (run.attempt ?? 1)
    }

    private func apply(_ jobs: [Job]?, to run: Run, in repo: String) -> Bool {
        guard var h = held[repo], let at = parseISO(run.createdAt) else { return false }
        let key = "\(repo)/\(run.id)"
        guard let jobs else {
            // A run that never answers stays without jobs after some tries.
            failures[key, default: 0] += 1
            guard failures[key]! >= Self.maxJobFailures else { return false }
            h.fetched[run.id] = run.attempt ?? 1
            held[repo] = h
            return true
        }
        let day = Self.dayKey(at)
        guard let i = h.days[day]?.firstIndex(where: { $0.run.id == run.id }) else { return false }
        h.days[day]![i].jobs = jobs
        h.fetched[run.id] = run.attempt ?? 1
        held[repo] = h
        return true
    }

    // MARK: Docs

    /// The docs for the publisher, the last `keepDays` days only. nil: all repos. A large day drops the steps of its passed jobs,
    /// then splits into parts, so that each doc stays below the limit of the mirror.
    func docs(_ repos: [String]? = nil) -> [MirrorDoc] {
        let want = repos.map(Set.init)
        let now = clock()
        var out: [MirrorDoc] = []
        for (repo, h) in held.sorted(by: { $0.key < $1.key }) where want?.contains(repo) ?? true {
            for day in Self.days(from: max(h.since, Self.dayStart(now.addingTimeInterval(-Double(keepDays) * 86400))), through: now) {
                let entries = (h.days[day] ?? []).sorted { ($0.run.createdAt, $0.run.id) < ($1.run.createdAt, $1.run.id) }
                for (part, doc) in parts(repo: repo, day: day, entries: entries, now: now).enumerated() {
                    let id = MirrorCodec.ciHistoryID(repo: repo, day: day, part: part)
                    if let d = made[id] { out.append(d); continue }
                    guard let d = MirrorDoc.make(.ciHistory, id: id, doc) else { continue }
                    made[id] = d
                    out.append(d)
                }
            }
        }
        return out
    }

    /// The days from the first day of the window to the day of `now`, also the days with no run.
    private static func days(from: Date, through: Date) -> [String] {
        var out: [String] = []
        var d = dayStart(from)
        while d <= through {
            out.append(dayKey(d))
            d = addDays(d, 1)
        }
        return out
    }

    private func parts(repo: String, day: String, entries: [CIHistoryDoc.Entry], now: Date) -> [CIHistoryDoc] {
        let end = Self.date(ofDay: day).map { Self.addDays($0, 1) } ?? now
        let final = now.timeIntervalSince(end) > 86400 && entries.allSatisfy { $0.run.status == "completed" }
        func doc(_ e: [CIHistoryDoc.Entry]) -> CIHistoryDoc { CIHistoryDoc(repo: repo, day: day, final: final, runs: e) }
        var whole = doc(entries)
        if Self.size(whole) <= Self.docBytes { return [whole] }
        whole.runs = entries.map { e in
            var e = e
            e.jobs = e.jobs.map { j in
                var j = j
                if j.conclusion == "success" { j = Job(id: j.id, name: j.name, status: j.status, conclusion: j.conclusion, url: j.url,
                                                        startedAt: j.startedAt, completedAt: j.completedAt, runnerName: j.runnerName, steps: nil,
                                                        attempt: j.attempt, createdAt: j.createdAt, labels: j.labels) }
                return j
            }
            return e
        }
        if Self.size(whole) <= Self.docBytes { return [whole] }
        var out: [CIHistoryDoc] = []
        var part: [CIHistoryDoc.Entry] = []
        var bytes = 0
        for e in whole.runs {
            let n = Self.size(e)
            if !part.isEmpty, bytes + n > Self.docBytes {
                out.append(doc(part))
                part = []
                bytes = 0
            }
            part.append(e)
            bytes += n
        }
        if !part.isEmpty { out.append(doc(part)) }
        return out
    }

    private static func size<T: Encodable>(_ v: T) -> Int { (try? MirrorCodec.encoder().encode(v).count) ?? 0 }

    // MARK: Keeping

    /// Drops the days that are older than `keepDays`. The next send removes their docs.
    private func prune() {
        let limit = Self.dayKey(clock().addingTimeInterval(-Double(keepDays) * 86400))
        for (repo, var h) in held {
            let old = h.days.keys.filter { $0 < limit }
            guard !old.isEmpty else { continue }
            let runs = Set(old.flatMap { h.days[$0] ?? [] }.map(\.run.id))
            old.forEach { h.days[$0] = nil }
            runs.forEach { h.fetched[$0] = nil }
            held[repo] = h
            save(repo)
        }
    }

    private func refreshProgress(_ repo: String) {
        guard let h = held[repo] else { return }
        let waiting = h.days.values.joined().contains { needsJobs($0.run, h) }
        progress[repo] = Progress(since: h.since, through: h.cursor, done: h.cursor != nil && !waiting)
    }

    private func file(_ repo: String) -> URL {
        store.appendingPathComponent(repo.replacingOccurrences(of: "/", with: "__") + ".json")
    }

    private func load(_ repo: String) -> Held? {
        guard let data = try? Data(contentsOf: file(repo)) else { return nil }
        return try? MirrorCodec.decoder().decode(Held.self, from: data)
    }

    private func save(_ repo: String) {
        guard let h = held[repo], let data = try? MirrorCodec.encoder().encode(h) else { return }
        try? FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try? data.write(to: file(repo), options: .atomic)
    }
}
