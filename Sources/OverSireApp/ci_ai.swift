import Foundation
import OverSireCore
import OverSireAI

// A short cause of a failed run, from the log and the changed files.
struct RunExplanation: Codable, Equatable {
    var cause: String
    var fix: String
    var confidence: String
    var at = Date()
}

// The digest of one morning: facts, and an AI summary when AI is on.
struct Digest: Codable, Equatable {
    var day: String
    var facts: [String]
    var summary: String?
}

// AI help for CI: the causes and the morning digest that the home daemon writes, and the flaky workflows.
final class CIAssist {
    static let changed = Notification.Name("CIAssistChanged")
    static let flakyDays: TimeInterval = 14

    private struct State: Codable {
        var explanations: [String: RunExplanation] = [:]
        var flaky: [String: Date] = [:]      // "repo|workflow" → last flaky run
        var retried: [String] = []           // run URLs that OverSire re-ran once
        var digest: Digest?
    }

    private var state = State()
    private(set) var busy: Set<String> = []
    private(set) var errors: [String: String] = [:]
    private var flights: [String: Task<Result<RunExplanation, AIError>, Never>] = [:]
    private var seen: [String: (attempt: Int, failed: Bool)] = [:]   // run URL → last state
    private let path: String
    private let ai: () -> AIClient?
    private let client: () async -> DaemonClient?
    /// False when another app owns the automations (AutomationOwner).
    var mayAct: () -> Bool = { true }
    /// The explanations and the digest that the Macs of the user share.
    var outputs: AIOutputBook? { didSet { attach() } }
    private var outputsObserver: NSObjectProtocol?

    init(path: String, ai: @escaping () -> AIClient? = { AIClient.current }, client: @escaping () async -> DaemonClient? = { await VERIFY.client() }) {
        self.path = path
        self.ai = ai
        self.client = client
        if let s = State.read(atPath: path) { state = s }
    }

    var digest: Digest? { state.digest }

    static func runKey(_ r: Run) -> String { "\(r.url)#\(r.attempt ?? 1)" }
    static func workflowKey(repo: String, _ r: Run) -> String { "\(repo)|\(r.workflowName ?? r.name)" }

    func explanation(_ r: Run) -> RunExplanation? { state.explanations[CIAssist.runKey(r)] }
    func retried(_ r: Run) -> Bool { state.retried.contains(r.url) }

    // MARK: Flaky

    // Runs of one workflow and commit that failed first and passed later. Pure, for the selftest.
    static func flakyRuns(_ runs: [Run]) -> Set<String> {
        var out = Set<String>()
        let groups = Dictionary(grouping: runs.filter { $0.status == "completed" }) { "\($0.workflowName ?? $0.name)|\($0.headSha)" }
        for g in groups.values {
            let sorted = g.sorted { $0.createdAt < $1.createdAt }
            guard let firstFail = sorted.firstIndex(where: \.isFailure) else { continue }
            for r in sorted[(firstFail + 1)...] where r.conclusion == "success" { out.insert(r.id) }
        }
        return out
    }

    // A re-run attempt that passed after a failed attempt.
    static func passedOnRetry(old: (attempt: Int, failed: Bool)?, new r: Run) -> Bool {
        guard let old, old.failed, r.conclusion == "success" else { return false }
        return (r.attempt ?? 1) > old.attempt
    }

    func isFlaky(repo: String, _ r: Run) -> Bool {
        guard let at = state.flaky[CIAssist.workflowKey(repo: repo, r)] else { return false }
        return -at.timeIntervalSinceNow < CIAssist.flakyDays * 86_400
    }

    // Learn from each poll. Returns true when something changed.
    @discardableResult
    func observe(_ grouped: [(String, [Run])]) -> Bool {
        guard AI_CFG.flaky else { return false }
        var changed = false
        for (repo, runs) in grouped {
            let marked = CIAssist.flakyRuns(runs)
            for r in runs {
                let retry = CIAssist.passedOnRetry(old: seen[r.url], new: r)
                if marked.contains(r.id) || retry {
                    let k = CIAssist.workflowKey(repo: repo, r)
                    let at = r.lastActivity
                    if (state.flaky[k] ?? .distantPast) < at { state.flaky[k] = at; changed = true }
                }
                if r.status == "completed" { seen[r.url] = (r.attempt ?? 1, r.isFailure) }
            }
        }
        if changed { save() }
        return changed
    }

    // A new failure of a flaky workflow gets one re-run before the alert. True: re-run it now, do not alert.
    func shouldRetry(repo: String, _ r: Run, watched: Bool) -> Bool {
        guard AI_CFG.flaky, mayAct(), r.isFailure, !watched, (r.attempt ?? 1) == 1,
              isFlaky(repo: repo, r), !state.retried.contains(r.url) else { return false }
        state.retried = Array((state.retried + [r.url]).suffix(200))
        save()
        return true
    }

    // MARK: Explain

    // An AI engine is set. A request from the user needs only this.
    var hasEngine: Bool { ai() != nil }
    // The run page explains a failure without a request.
    var canExplain: Bool { AI_CFG.ciExplain && hasEngine }

    // A cached cause is kept for each run and attempt. `force` asks the daemon to ask the engine again.
    func explain(repo: String, run r: Run, job: Job, force: Bool = false) {
        guard force || state.explanations[CIAssist.runKey(r)] == nil, hasEngine, !busy.contains(CIAssist.runKey(r)) else { return }
        Task { @MainActor in _ = await explainNow(repo: repo, run: r, job: job, force: force) }
    }

    /// Gives the cached cause, or asks the home daemon for it. One call for each run attempt at a time.
    @MainActor
    func explainNow(repo: String, run r: Run, job: Job, force: Bool) async -> Result<RunExplanation, AIError> {
        let k = CIAssist.runKey(r)
        if !force, let e = state.explanations[k] { return .success(e) }
        if let flight = flights[k] { return await flight.value }
        busy.insert(k)
        errors[k] = nil
        publish()
        let flight = Task { @MainActor in await self.ask(repo: repo, run: r, job: job, force: force) }
        flights[k] = flight
        let result = await flight.value
        flights[k] = nil
        return result
    }

    @MainActor
    private func ask(repo: String, run r: Run, job: Job, force: Bool) async -> Result<RunExplanation, AIError> {
        let k = CIAssist.runKey(r)
        var result: Result<RunExplanation, AIError> = .failure(.unavailable("The home daemon is not online."))
        if let c = await client() {
            do {
                let e = try await c.explainRun(r.id, CIExplainRequest(repo: repo, attempt: r.attempt, job: job.id.isEmpty ? nil : job.id, force: force ? true : nil))
                result = .success(RunExplanation(cause: e.cause, fix: e.fix, confidence: e.confidence, at: e.at))
            } catch {
                result = .failure(.unavailable(DaemonClient.reason(error)))
            }
        }
        busy.remove(k)
        switch result {
        case .success(let e):
            state.explanations[k] = e
            trim()
            save()
        case .failure(let e):
            errors[k] = e.message
            publish()
        }
        return result
    }

    private func trim() {
        guard state.explanations.count > 100 else { return }
        for (k, _) in state.explanations.sorted(by: { $0.value.at < $1.value.at }).prefix(state.explanations.count - 100) {
            state.explanations[k] = nil
        }
    }

    // MARK: Digest

    static func day(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    // MARK: Shared results

    private func attach() {
        outputsObserver.map(NotificationCenter.default.removeObserver)
        guard let outputs else { return }
        outputsObserver = NotificationCenter.default.addObserver(forName: AIOutputBook.changed, object: outputs, queue: .main) { [weak self] _ in self?.absorb() }
        absorb()
    }

    // A newer shared explanation replaces the local one. The digest of a newer day replaces the local one; a dismiss stays on this Mac.
    private func absorb() {
        guard let outputs else { return }
        var changed = false
        for r in outputs.all(.ciExplanation, as: RunExplanation.self) where (state.explanations[r.subject]?.at ?? .distantPast) < r.value.at {
            state.explanations[r.subject] = r.value
            changed = true
        }
        if let d = outputs.all(.ciDigest, as: Digest.self).first?.value {
            let mine = state.digest
            if mine.map({ $0.day < d.day }) ?? true || mine?.day == d.day && mine?.summary == nil && mine?.facts.isEmpty == false && d.summary != nil {
                state.digest = d
                changed = true
            }
        }
        if changed {
            trim()
            save()
        }
    }

    func dismissDigest() {
        state.digest = Digest(day: CIAssist.day(), facts: [], summary: nil)
        save()
    }

    private func save() {
        state.write(atPath: path)
        publish()
    }

    private func publish() { NotificationCenter.default.post(name: CIAssist.changed, object: self) }
}
