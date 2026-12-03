import Foundation
import OverSireAI
import OverSireCore

/// The weekly AI job of the findings: it ranks the active findings, explains each, and writes the "What changed" note.
/// It runs on Monday after the digest hour, one time each ISO week, on the Mac that runs automations. The AI never changes a state.
@MainActor
final class FindingsAIJob {
    static let maxFindings = 40

    private struct State: Codable { var week: String? }

    let ai: () -> AIClient?
    let client: () async -> DaemonClient?
    let mayAct: () -> Bool
    let clock: () -> Date
    private let state: URL
    /// The features of the home daemon.
    var features: () -> Set<String> = { VERIFY.available }
    /// Runs after a write. The default reads the findings and the note again.
    var done: () -> Void = { Task { await VERIFY.refresh() } }
    private(set) var running = false

    init(ai: @escaping () -> AIClient? = { AI_CFG.enabled ? AIClient.current : nil }, client: @escaping () async -> DaemonClient? = { await VERIFY.client() },
         mayAct: @escaping () -> Bool, clock: @escaping () -> Date = Date.init,
         state: URL = URL(fileURLWithPath: (CONFIG_DIR as NSString).appendingPathComponent("findings-ai.json"))) {
        self.ai = ai
        self.client = client
        self.mayAct = mayAct
        self.clock = clock
        self.state = state
    }

    private var cached: String??
    /// The week of the last full result. The file keeps it over a restart.
    private var lastWeek: String? {
        get {
            if let c = cached { return c }
            let w = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: state)))?.week
            cached = .some(w)
            return w
        }
        set {
            cached = .some(newValue)
            try? JSONEncoder().encode(State(week: newValue)).write(to: state, options: .atomic)
        }
    }

    /// Monday after the digest hour, no result for this week, this Mac may act, and the home has the AI routes.
    func due(now: Date) -> Bool {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = .current
        guard !running, mayAct(), features().contains(DaemonInfo.verifyFindingsAI), cal.component(.weekday, from: now) == 2,
              cal.component(.hour, from: now) >= AI_CFG.digestHour else { return false }
        return lastWeek != VerifyFindingsAI.week(of: now)
    }

    /// For "Rank again" and the tests.
    @discardableResult
    func runNow() async -> Result<Int, AIError> { await run() }

    /// One rank task and one note task, then one write. A failed task keeps the old result of the week.
    @discardableResult
    func run() async -> Result<Int, AIError> {
        guard !running else { return .failure(.unavailable("The job runs now.")) }
        guard let ai = ai() else { return .failure(.notConfigured) }
        guard let c = await client() else { return .failure(.unavailable("The home daemon is not online.")) }
        running = true
        defer { running = false }
        let now = clock(), week = VerifyFindingsAI.week(of: now)
        let page: VerifyFindingsPage
        do { page = try await c.findings(states: [.new, .open, .inProgress], org: nil) } catch { return .failure(.network(DaemonClient.reason(error))) }
        let findings = Array(page.findings.sorted { ($0.minutes30d ?? 0, $1.id) > ($1.minutes30d ?? 0, $0.id) }.prefix(Self.maxFindings))
        let stats = try? await c.ciStats(days: 7, org: nil)
        let facts = stats.map { Self.facts($0.current) } ?? []
        let before = stats.map { Self.facts($0.previous) } ?? []

        var ranked: [RankedFinding] = []
        var failure: AIError?
        if !findings.isEmpty {
            let r = await ask(ai, .findingRank, VerifyPrompts.rankInput(findings: findings.map(Self.text), facts: facts), id: "findings-rank:\(week)")
            switch r {
            case .success(let t):
                if let list = VerifyPrompts.parseRank(t, ids: Set(findings.map(\.id))) { ranked = list } else { failure = .badReply(String(t.prefix(80))) }
            case .failure(let e): failure = e
            }
        }
        var note: VerifyFindingsAI.Note?
        if !facts.isEmpty {
            let input = VerifyPrompts.noteInput(current: facts, previous: before, findings: findings.prefix(5).map { "\($0.title) (\($0.repo))" })
            switch await ask(ai, .ciNote, input, id: "ci-note:\(week)") {
            case .success(let t):
                if let text = VerifyPrompts.parseNote(t) {
                    note = .init(text: text, period: VerifyNotePeriod(since: stats?.since ?? now.addingTimeInterval(-7 * 86_400), until: stats?.until ?? now))
                } else { failure = failure ?? .badReply(String(t.prefix(80))) }
            case .failure(let e): failure = failure ?? e
            }
        }
        guard !ranked.isEmpty || note != nil else { return .failure(failure ?? .badReply("No findings and no CI stats.")) }
        let model = ai.cfg.engine == .localCLI ? [ai.cfg.cliHarness, ai.cfg.cliModel].filter { !$0.isEmpty }.joined(separator: " · ") : ai.cfg.apiKey.model
        let out = VerifyFindingsAI(week: week, at: now, model: model.isEmpty ? nil : model,
                                   findings: ranked.map { VerifyFindingAI(id: $0.id, rank: $0.rank, why: $0.why, fix: $0.fix, fixShape: $0.fixShape,
                                                                         diff: $0.diff, steps: $0.steps.isEmpty ? nil : $0.steps) },
                                   note: note)
        do {
            let n = try await c.putFindingsAI(out)
            if failure == nil { lastWeek = week }
            done()
            return .success(n)
        } catch {
            return .failure(.network(DaemonClient.reason(error)))
        }
    }

    private func ask(_ ai: AIClient, _ kind: AITaskKind, _ input: AIInput, id: String) async -> Result<String, AIError> {
        await withCheckedContinuation { c in ai.run(kind, input, id: id) { c.resume(returning: $0) } }
    }

    /// The text of one finding for the rank task. Summaries only.
    static func text(_ f: VerifyFinding) -> String {
        var s = "\(f.id) · \(f.repo) · \(f.detector) · \(f.severity.rawValue) · \(FindingText.cost(f) ?? "cost unknown")\n\(f.title)"
        if let w = f.subject ?? f.workflow { s += "\nFile: \(w)" }
        if let r = f.rule { s += "\nRule: \(r)" }
        s += "\nEvidence: " + FindingText.evidence(f).joined(separator: "; ")
        return s
    }

    static func facts(_ t: CITotals) -> [String] {
        var out = ["CI runs: \(t.runs)", "CI minutes: \(InsightsFormat.int(t.minutes))", "Pass rate: \(Int((t.passRate * 100).rounded()))%",
                   "Median run: \(InsightsFormat.one(t.medianMinutes)) min, p90: \(InsightsFormat.one(t.p90Minutes)) min", "Reruns: \(t.reruns)"]
        if t.hung > 0 { out.append("Hung runs: \(t.hung)" + (t.hungMinutes.map { ", \(InsightsFormat.int($0)) min" } ?? "")) }
        return out
    }
}
