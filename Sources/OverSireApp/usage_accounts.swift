import Foundation
import OverSireCore

// ─── Account labels for the usage views (OVERSIRE-897) ───────────────────────
// A defined account shows its label ("Claude · Max") in place of its id. The label comes from the accounts of home.

/// The accounts that the labels read. The closures run on the main thread.
struct AccountLabelSource {
    var defined: () -> [AgentAccountDef] = { [] }
    var observed: () -> [AgentAccount] = { [] }

    /// The label of a defined account. An observed id that home links to a defined account gives its label.
    /// Nil for any other id.
    func label(_ id: String) -> String? {
        let defs = defined()
        if let d = defs.first(where: { $0.id == id }) { return d.displayLabel }
        guard let link = observed().first(where: { $0.id.rawValue == id })?.defined else { return nil }
        return defs.first { $0.id == link }?.displayLabel
    }

    /// What the labels depend on. It changes when a label shows another text.
    var signature: [String] {
        defined().map { "\($0.id)=\($0.displayLabel)" }.sorted() + observed().compactMap { o in o.defined.map { "\(o.id.rawValue)>\($0)" } }.sorted()
    }

    /// The accounts of the Settings › Accounts tab (the home store), then the defined accounts of the last Limits read.
    @MainActor static func app(_ catalog: @escaping () -> [AgentAccountDef]) -> AccountLabelSource {
        AccountLabelSource(defined: {
            let stored = catalog()
            let ids = Set(stored.map(\.id))
            return stored + (LIMITS.page?.defined ?? []).map(\.def).filter { !ids.contains($0.id) }
        }, observed: { LIMITS.page?.accounts ?? [] })
    }
}

extension UsageLabels {
    /// The labels of an app that reads its accounts from `source`. The cost readers stay the defaults.
    static func live(_ source: AccountLabelSource) -> UsageLabels {
        var l = UsageLabels()
        l.accountLabel = { source.label($0) }
        return l
    }
}
