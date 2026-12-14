import Foundation
import OverSireCore
import OverSireAssistant

// The agent limits actions (OVERSIRE-844). Each one calls the home daemon through LimitsBook.
// The CLI has its own commands: `oversire agent account limits`, `limits ack`, `limits levels`.
struct LimitActions {
    let link: ActionLink
    var limits: @MainActor @Sendable () -> LimitsBook = { LIMITS }

    var specs: [ActionSpec] { [show, ack, setLevels] }

    private var show: ActionSpec {
        let limits = limits
        return ActionSpec(id: "limits.show", title: "Agent limits",
                          help: "Reads the agent accounts of the group from the home daemon: the plan limit windows, the levels and the acknowledges.",
                          kind: .read, input: ActionSpec.args(["refresh": ("boolean", "Ask home to read the limits again.")])) { a in
            let refresh = a.bool("refresh") ?? false
            return await MainActor.run { () -> LimitsBook in limits() }.show(refresh: refresh)
        }
    }

    private var ack: ActionSpec {
        let limits = limits
        return ActionSpec(id: "limits.ack", title: "Acknowledge agent limits",
                          help: "Acknowledges the open level of an account. No account acknowledges all accounts. `undo` takes the acknowledge of an account back.",
                          kind: .change, input: ActionSpec.args([
                              "account": ("string", "The account id. None: all accounts."),
                              "undo": ("boolean", "Take the acknowledge back."),
                          ])) { a in
            let account = a.string("account").flatMap { $0.isEmpty ? nil : AgentAccountID(rawValue: $0) }
            let undo = a.bool("undo") ?? false
            if undo, account == nil { return .notAllowed("Give the account to undo.") }
            return await MainActor.run { () -> LimitsBook in limits() }.ack(account, undo: undo)
        }
    }

    private var setLevels: ActionSpec {
        let limits = limits
        return ActionSpec(id: "limits.setLevels", title: "Set the limit levels",
                          help: "Sets the Warn and High steps in percent on the home daemon. All Macs of the group use them.",
                          kind: .settings, input: ActionSpec.args([
                              "warnAt": ("integer", "The Warn step in percent, for example 70."),
                              "highAt": ("integer", "The High step in percent, for example 90."),
                          ], required: ["warnAt", "highAt"])) { a in
            guard let warn = a.int("warnAt"), let high = a.int("highAt") else { return .notAllowed("Give warnAt and highAt.") }
            guard warn < high else { return .notAllowed("Warn must be below High.") }
            let book = await MainActor.run { limits() }
            if let e = await book.setLevels(warnAt: warn, highAt: high) { return .failed(e) }
            return .ok(summary: "Warn at \(warn)%, High at \(high)%.")
        }
    }
}

extension LimitsBook {
    fileprivate func show(refresh: Bool) async -> ActionResult {
        if refresh || page == nil { await self.refresh(force: refresh) }
        guard let page else { return .failed(status.text ?? "The home daemon sent no agent accounts.") }
        var o = JSONValue(encoding: page)?.object ?? [:]
        if let w = board.worstOpen { o["worstOpen"] = .string(w.rawValue) }
        if let t = status.text { o["error"] = .string(t) }
        let alerting = board.cards.filter { $0.level.alerts }.count
        let open = board.cards.filter { $0.openLevel != nil }.count
        let n = page.accounts.count
        let summary = "\(n) \(n == 1 ? "account" : "accounts"). \(alerting) \(alerting == 1 ? "is" : "are") at Warn or higher, "
            + "\(open) \(open == 1 ? "is" : "are") not acknowledged."
        return .ok(summary: summary, data: .object(o))
    }

    fileprivate func ack(_ account: AgentAccountID?, undo: Bool) async -> ActionResult {
        if page == nil { await refresh() }
        if let account, !board.cards.contains(where: { $0.id == account }) {
            return .notAllowed(status.text ?? "No agent account \(account.rawValue).")
        }
        let error: String?
        switch (account, undo) {
        case (let id?, true): error = await self.undo(id)
        case (let id?, false): error = await acknowledge(id)
        case (nil, _): error = await acknowledgeAll()
        }
        if let error { return .failed(error) }
        if let account { return .ok(summary: undo ? "Removed the acknowledge of \(account.rawValue)." : "\(account.rawValue) acknowledged.") }
        return .ok(summary: "All accounts acknowledged.")
    }
}
