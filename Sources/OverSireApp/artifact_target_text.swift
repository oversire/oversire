import Foundation
import OverSireCore

// ┊ OVERSIRE-699 The words of an artifact target, from the defined accounts of Claude ┊
// The one place that turns a raw target into the words of the popup, the row and the `project.artifacts` answer.

enum ArtifactTargetText {
    /// The title of a target. nil and `mac` are this Mac, `trebi` is Trebi, `claude:<name>` is a defined account
    /// of Claude, and any other target is its raw text.
    static func title(_ target: String?, accounts: [AgentAccountDef]) -> String {
        switch target {
        case nil, "mac": return "This Mac"
        case "trebi": return "Trebi"
        case .some(let raw) where raw.hasPrefix("claude:"):
            guard let account = accounts.first(where: { $0.id == raw }) else {
                return "Claude · \(cap(String(raw.dropFirst("claude:".count)))) (no account)"
            }
            if let label = account.label, !label.isEmpty { return "Claude · \(label)" }
            return account.displayLabel
        case .some(let raw): return raw
        }
    }

    /// The title of the target of a project. The default target is this Mac.
    static func defaultTitle(_ target: String?, accounts: [AgentAccountDef]) -> String {
        target == nil ? "This Mac (default)" : title(target, accounts: accounts)
    }

    private static func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
}
