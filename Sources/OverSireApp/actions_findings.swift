import Foundation
import OverSireCore
import OverSireAssistant

// The CI waste findings for the assistant. The reads go to the home daemon. The writes go through FindingFixer.
struct FindingActions {
    let link: ActionLink
    let client: @Sendable () async -> DaemonClient?
    /// The fixer of one call. Nil when the app closes.
    let fixer: @MainActor @Sendable () -> FindingFixer?

    init(link: ActionLink, client: @escaping @Sendable () async -> DaemonClient? = { await VERIFY.client() },
         fixer: (@MainActor @Sendable () -> FindingFixer?)? = nil) {
        self.link = link
        self.client = client
        self.fixer = fixer ?? { link.data.map { FindingFixer(data: $0) } }
    }

    static let ids = ["finding.list", "finding.get", "finding.fix", "finding.ignore"]
    private static let id = ("string", "The finding id.")

    var specs: [ActionSpec] { [list, get, fix, ignore] }

    private func data<T: Encodable>(_ summary: String, _ value: T) -> ActionResult {
        guard let body = try? MirrorCodec.body(value) else { return .failed("The answer cannot be encoded.") }
        return .ok(summary: summary, data: body)
    }

    private struct Row: Encodable {
        let id, title, repo, severity, state: String
        let cost: String?
        let rank: Int?
    }

    private var list: ActionSpec {
        ActionSpec(id: "finding.list", title: "List CI findings", help: "Lists the CI waste findings. Default states: new, open and inProgress.", kind: .read,
                   input: ActionSpec.args(["state": ("string", "new, open, inProgress, fixed or ignored. Commas give more than one."), "repo": CIActions.repo])) { a in
            var states: [VerifyFindingState] = []
            for s in a.list("state") {
                guard let st = VerifyFindingState(rawValue: s) else { return .notAllowed("The state \(s) is not known. Use new, open, inProgress, fixed or ignored.") }
                states.append(st)
            }
            guard let c = await client() else { return .failed("The home daemon is not online.") }
            do {
                let page = try await c.findings(states: states.isEmpty ? [.new, .open, .inProgress] : states, org: nil)
                let repo = a.string("repo")
                let rows = page.findings.filter { repo == nil || $0.repo == repo }.map {
                    Row(id: $0.id, title: $0.title, repo: $0.repo, severity: $0.severity.rawValue, state: $0.state.rawValue, cost: FindingText.cost($0), rank: $0.rank)
                }
                return data("\(rows.count) findings", rows)
            } catch {
                return .failed(DaemonClient.reason(error))
            }
        }
    }

    private enum Loaded {
        case finding(VerifyFinding)
        case refused(ActionResult)
    }

    private func load(_ a: ActionArgs) async -> Loaded {
        guard let id = a.string("id"), !id.isEmpty else { return .refused(.notAllowed("Give the finding id.")) }
        guard let c = await client() else { return .refused(.failed("The home daemon is not online.")) }
        do { return .finding(try await c.finding(id)) } catch { return .refused(.failed(DaemonClient.reason(error))) }
    }

    private var get: ActionSpec {
        ActionSpec(id: "finding.get", title: "Read CI finding", help: "Reads one finding with its evidence and the AI explanation.", kind: .read,
                   input: ActionSpec.args(["id": Self.id], required: ["id"])) { a in
            switch await load(a) {
            case .refused(let r): return r
            case .finding(let f): return data(f.title, f)
            }
        }
    }

    private var fix: ActionSpec {
        ActionSpec(id: "finding.fix", title: "Fix CI finding",
                   help: "Makes an item for the finding. `mode` session (default) also starts the Fix runbook on it. `project` is needed when no project links the repo.",
                   kind: .outward,
                   input: ActionSpec.args(["id": Self.id, "project": ("string", "The project identifier."), "mode": ("string", "session or item.")], required: ["id"])) { a in
            let mode = a.string("mode") ?? "session"
            guard ["session", "item"].contains(mode) else { return .notAllowed("The mode must be session or item.") }
            let f: VerifyFinding
            switch await load(a) {
            case .refused(let r): return r
            case .finding(let v): f = v
            }
            return await Self.fix(f, project: a.string("project"), session: mode == "session", caller: a.caller, fixer: fixer)
        }
    }

    @MainActor
    private static func fix(_ f: VerifyFinding, project: String?, session: Bool, caller: ActionCaller, fixer: () -> FindingFixer?) async -> ActionResult {
        guard let x = fixer() else { return .failed("The app is closing.") }
        x.by = .agent
        x.actor = caller.actor
        do {
            if session {
                let run = try await x.fixInSession(f, project: project)
                return .ok(summary: "\(run.item.key) · \(run.runbook.name) runbook started")
            }
            let item = try await x.makeItem(f, project: project)
            return .ok(summary: "\(item.key) made")
        } catch let e as FindingFixError {
            return .notAllowed(e.localizedDescription)
        } catch {
            return .failed(RunbookActions.why(error))
        }
    }

    private var ignore: ActionSpec {
        ActionSpec(id: "finding.ignore", title: "Ignore CI finding", help: "Ignores a finding. `days` 30 ignores it for 30 days. No `days` ignores it always.", kind: .change,
                   input: ActionSpec.args(["id": Self.id, "reason": ("string", "Why the finding is not waste."), "days": ("integer", "30, or none for always.")],
                                          required: ["id", "reason"])) { a in
            guard let reason = a.string("reason")?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { return .notAllowed("Give the reason.") }
            let days = a.int("days")
            if let days, days != 30 { return .notAllowed("`days` must be 30, or none for always.") }
            let f: VerifyFinding
            switch await load(a) {
            case .refused(let r): return r
            case .finding(let v): f = v
            }
            return await Self.ignore(f, reason: reason, days: days, caller: a.caller, fixer: fixer)
        }
    }

    @MainActor
    private static func ignore(_ f: VerifyFinding, reason: String, days: Int?, caller: ActionCaller, fixer: () -> FindingFixer?) async -> ActionResult {
        guard let x = fixer() else { return .failed("The app is closing.") }
        x.by = .agent
        x.actor = caller.actor
        do {
            try await x.ignore(f, reason: reason, days: days)
            return .ok(summary: days.map { "\(f.id) ignored for \($0) days" } ?? "\(f.id) ignored")
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
