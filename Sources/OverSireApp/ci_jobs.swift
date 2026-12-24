import Foundation
import OverSireCore

/// Owns the `ciJobs` docs: the jobs, the failures and the log tails of each run attempt.
/// The daemon gives them. A file keeps them. `fetchNow` reads one attempt from the vendor.
@MainActor
final class CIJobsKeeper {
    static let maxLogLines = 40
    static let maxFailedJobs = 3
    static let maxAttemptsPerRepo = 50
    static let keep: TimeInterval = 7 * 24 * 3600
    static let parallel = 4
    /// The conclusions of a failed job.
    static let failedConclusions: Set<String> = ["failure", "timed_out", "startup_failure"]

    private struct Flight {
        var repo: String
        var run: Run
        var dirty = false
        var task: Task<Void, Never>?
    }

    private let reader: any CIDetailReading
    private let store: URL
    private let clock: () -> Date
    private let saveDelay: TimeInterval
    private var held: [String: CIJobsDoc] = [:]
    private var made: [String: MirrorDoc] = [:]
    private var flights: [String: Flight] = [:]
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var saving = false

    init(reader: any CIDetailReading, store: URL, clock: @escaping () -> Date = Date.init, saveDelay: TimeInterval = 2) {
        self.reader = reader
        self.store = store
        self.clock = clock
        self.saveDelay = saveDelay
        if let data = try? Data(contentsOf: store), let list = try? MirrorCodec.decoder().decode([CIJobsDoc].self, from: data) {
            for d in list { held[Self.id(d)] = d }
        }
    }

    // MARK: Reads

    func docs(_ repos: [String]?) -> [MirrorDoc] {
        let want = repos.map(Set.init)
        return held.sorted { $0.key < $1.key }.compactMap { id, doc in
            guard want?.contains(doc.repo) ?? true else { return nil }
            if let d = made[id] { return d }
            guard let d = MirrorDoc.make(.ciJobs, id: id, doc) else { return nil }
            made[id] = d
            return d
        }
    }

    /// `attempt` nil: the newest attempt of the run.
    func doc(repo: String, run: String, attempt: Int?) -> CIJobsDoc? {
        if let attempt { return held[MirrorCodec.ciJobsID(repo: repo, run: run, attempt: attempt)] }
        return held.values.filter { $0.repo == repo && $0.run == run }.max { $0.attempt < $1.attempt }
    }

    /// The doc that holds the job.
    func doc(repo: String, job: String) -> CIJobsDoc? {
        held.values.filter { $0.repo == repo && $0.jobs.contains { $0.id == job } }.max { $0.fetchedAt < $1.fetchedAt }
    }

    /// The last `lines` lines of a log, without time stamps and group markers.
    static func tail(_ log: String, lines: Int) -> [String] {
        Array(CILog.clean(log).suffix(max(0, lines)))
    }

    /// Takes the docs that the daemon read. It makes no vendor call.
    func received(_ docs: [CIJobsDoc]) {
        guard !docs.isEmpty else { return }
        for d in docs {
            let id = Self.id(d)
            held[id] = d
            made[id] = nil
        }
        changed()
    }

    // MARK: Fetching

    /// Fetches now, also when a doc exists. Waits for a fetch in flight.
    func fetchNow(repo: String, run: Run) async -> CIJobsDoc? {
        await schedule(repo, run).value
        return doc(repo: repo, run: run.id, attempt: run.attempt ?? 1)
    }

    @discardableResult
    private func schedule(_ repo: String, _ run: Run) -> Task<Void, Never> {
        let id = Self.id(repo, run)
        if var f = flights[id], let task = f.task {
            f.run = run
            f.dirty = true
            flights[id] = f
            return task
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.pump(id)
        }
        flights[id] = Flight(repo: repo, run: run, task: task)
        return task
    }

    /// One fetch at a time for each attempt. A change during a fetch makes one more pass.
    private func pump(_ id: String) async {
        while let f = flights[id] {
            flights[id]?.dirty = false
            await acquire()
            await fetch(f.repo, f.run)
            release()
            if flights[id]?.dirty != true { break }
        }
        flights[id] = nil
    }

    private func acquire() async {
        if active < Self.parallel { active += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { active -= 1 } else { waiting.removeFirst().resume() }
    }

    private func fetch(_ repo: String, _ run: Run) async {
        guard let jobs = await reader.jobs(repo, runId: run.id) else { return }
        let completed = run.status == "completed"
        var failures: [CIFailureView] = []
        let failedJob = jobs.contains { $0.conclusion.map(Self.failedConclusions.contains) ?? false }
        if completed ? run.isFailure : failedJob {
            failures = await failureViews(repo, run, jobs, reuse: held[Self.id(repo, run)]?.failures ?? [])
        }
        let doc = CIJobsDoc(repo: repo, run: run.id, attempt: run.attempt ?? 1, status: run.status, conclusion: run.conclusion,
                            workflow: run.workflowName, headSha: run.headSha, headBranch: run.headBranch, event: run.event, url: run.url,
                            jobs: jobs, failures: failures, final: completed, fetchedAt: clock())
        let id = Self.id(doc)
        held[id] = doc
        made[id] = nil
        changed()
    }

    /// A job that has a view with a log tail in `reuse` keeps it. Its log does not change.
    private func failureViews(_ repo: String, _ run: Run, _ jobs: [Job], reuse: [CIFailureView]) async -> [CIFailureView] {
        let failed = Array(jobs.filter { $0.conclusion.map(Self.failedConclusions.contains) ?? false }.prefix(Self.maxFailedJobs))
        guard !failed.isEmpty else { return [] }
        let kept = { (job: Job) in reuse.first { $0.jobId == job.id && $0.logTail != nil } }
        let reasons = failed.contains { kept($0) == nil } ? await reader.failures(repo, runId: run.id, jobs: jobs) : []
        var out: [CIFailureView] = []
        for job in failed {
            if let view = kept(job) { out.append(view); continue }
            let why = reasons.first { $0.job == job.name }
            let step = why?.step ?? job.steps?.first { $0.conclusion == "failure" }?.name
            let tail = await reader.rawLog(repo, jobId: job.id).map { Self.tail($0, lines: Self.maxLogLines) }
            out.append(CIFailureView(job: job.name, jobId: job.id, step: step, messages: why?.messages ?? [], logTail: tail, url: job.url))
        }
        return out
    }

    // MARK: Keeping

    /// Drops the attempts older than 7 days, and the oldest over 50 for each repo.
    func prune(now: Date) {
        var gone: [String] = []
        for (id, d) in held where now.timeIntervalSince(d.fetchedAt) > Self.keep { gone.append(id) }
        for id in gone { held[id] = nil }
        for ids in Dictionary(grouping: held.keys, by: { held[$0]!.repo }).values where ids.count > Self.maxAttemptsPerRepo {
            let old = ids.sorted { held[$0]!.fetchedAt > held[$1]!.fetchedAt }.dropFirst(Self.maxAttemptsPerRepo)
            gone += old
            old.forEach { held[$0] = nil }
        }
        guard !gone.isEmpty else { return }
        for id in gone { made[id] = nil }
        changed()
    }

    private func changed() {
        guard !saving else { return }
        saving = true
        Task { @MainActor [weak self] in
            if let delay = self?.saveDelay, delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            self?.flush()
        }
    }

    /// Writes the docs to the file at once.
    func flush() {
        saving = false
        guard let data = try? MirrorCodec.encoder().encode(held.sorted { $0.key < $1.key }.map(\.value)) else { return }
        try? FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: store, options: .atomic)
    }

    private static func id(_ repo: String, _ run: Run) -> String { MirrorCodec.ciJobsID(repo: repo, run: run.id, attempt: run.attempt ?? 1) }
    private static func id(_ d: CIJobsDoc) -> String { MirrorCodec.ciJobsID(repo: d.repo, run: d.run, attempt: d.attempt) }
}
