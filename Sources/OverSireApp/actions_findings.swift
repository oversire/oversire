import Foundation
import OverSireCore

// The CI waste finding actions. The reads and the ignore go to the home daemon. The daemon starts the fix.
struct FindingActions {
    var client: @Sendable () async -> DaemonClient? = { await VERIFY.client() }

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
                   input: ActionSpec.args(["id": Self.id, "project": ("string", "The project identifier."), "mode": ("string", "session or item.")], required: ["id"]))
    }

    private var ignore: ActionSpec {
        ActionSpec(id: "finding.ignore", title: "Ignore CI finding", help: "Ignores a finding. `days` 30 ignores it for 30 days. No `days` ignores it always.", kind: .change,
                   input: ActionSpec.args(["id": Self.id, "reason": ("string", "Why the finding is not waste."), "days": ("integer", "30, or none for always.")],
                                          required: ["id", "reason"])) { a in
            guard let reason = a.string("reason")?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { return .notAllowed("Give the reason.") }
            let days = a.int("days")
            if let days, days != 30 { return .notAllowed("`days` must be 30, or none for always.") }
            guard let id = a.string("id"), !id.isEmpty else { return .notAllowed("Give the finding id.") }
            guard let c = await client() else { return .failed("The home daemon is not online.") }
            let until = days.map { Date().addingTimeInterval(Double($0) * 86_400) }
            do {
                // A change by an agent says so in the event row.
                let f = try await c.setFindingState(id, VerifyFindingPatch(state: .ignored, reason: reason, until: until),
                                                    by: a.caller.actor.type == .agent ? .agent : .human)
                await MainActor.run { VERIFY.apply(f) }
                return .ok(summary: days.map { "\(f.id) ignored for \($0) days" } ?? "\(f.id) ignored")
            } catch {
                return .failed(DaemonClient.reason(error))
            }
        }
    }
}
