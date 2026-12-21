import Foundation
import OverSireCore

/// A one-click fix of a problem of a runbook (OVERSIRE-1080).
enum RunbookFix: Hashable {
    /// The step runs `agent`.
    case useAgent(step: String, agent: String)
    /// Make the strong agent: the model and the effort on the CLI.
    case makeAgent(name: String, cli: String, model: String, effort: String)

    /// "Use claude-sonnet", "Make claude-max (opus · max)".
    var label: String {
        switch self {
        case .useAgent(_, let agent): return "Use \(agent)"
        case .makeAgent(let name, _, let model, let effort): return "Make \(name) (\(model) · \(effort))"
        }
    }

    /// The agent of the strong name.
    static var strong: RunbookFix { .makeAgent(name: Runbook.strongAgent, cli: "claude", model: "opus", effort: "max") }
}

/// The problems of a runbook and the fix of each one. `orcaAgents` is the list of `orca agent installed` on the sessions
/// machine (OVERSIRE-1074): a step whose CLI is not in the list gets a warning.
struct RunbookCheck {
    let runtime: RuntimeConfig
    /// Nil: no Orca warning.
    var orcaAgents: Set<String>? = nil
    var machine: String? = nil

    /// An agent is near another one at this edit distance, at most.
    static let maxDistance = 2

    func problems(_ b: Runbook) -> [RunbookProblem] {
        var out = b.validate(agents: runtime.runbookAgents, fallback: runtime.agent)
        guard let orca = orcaAgents else { return out }
        for s in b.steps {
            guard let cli = runtime.profile(runtime.runbookAgent(s.agent).name).cli, !orca.contains(cli) else { continue }
            let label = s.name.isEmpty ? s.id : s.name
            out.append(RunbookProblem(step: s.id, "\(label): Orca\(machine.map { " on \($0)" } ?? "") does not list \(cli) (orca agent installed).",
                                      level: .warning, agent: s.agent))
        }
        return out
    }

    /// The fixes of a warning about an agent: the near agent, the strong agent, or the default agent. An error and an
    /// Orca warning have no fix.
    func fixes(_ p: RunbookProblem) -> [RunbookFix] {
        guard p.level == .warning, let step = p.step, let agent = p.agent, let fallback = p.fallback else { return [] }
        if let near = Self.near(agent, in: runtime.runbookAgents.sorted()) { return [.useAgent(step: step, agent: near)] }
        if agent == Runbook.strongAgent { return [.strong, .useAgent(step: step, agent: fallback)] }
        return [.useAgent(step: step, agent: fallback)]
    }

    /// The agent with the smallest edit distance to `name`, at most `maxDistance`. Nil for a tie.
    static func near(_ name: String, in agents: [String]) -> String? {
        let n = name.lowercased()
        var best: (agent: String, distance: Int)?
        var tied = false
        for a in agents {
            let d = Self.distance(n, a.lowercased())
            guard d <= maxDistance else { continue }
            if let b = best {
                if d < b.distance { best = (a, d); tied = false } else if d == b.distance { tied = true }
            } else {
                best = (a, d)
            }
        }
        return tied ? nil : best?.agent
    }

    /// The Levenshtein distance: the least number of inserts, deletes and changes.
    private static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        guard !x.isEmpty, !y.isEmpty else { return x.count + y.count }
        var prev = Array(0...y.count), cur = [Int](repeating: 0, count: y.count + 1)
        for (i, u) in x.enumerated() {
            cur[0] = i + 1
            for (j, v) in y.enumerated() {
                cur[j + 1] = min(prev[j + 1] + 1, cur[j] + 1, prev[j] + (u == v ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return prev[y.count]
    }
}
