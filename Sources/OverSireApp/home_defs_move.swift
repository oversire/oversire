import Foundation
import OverSireCore

// The agents and the accounts left the store of the app (OVERSIRE-937). Before, a Mac paired with the cloud kept them in
// the cloud store, and home had another copy. One time for each store identity, the records of the store go to home
// when home has no record of the id, or when the store copy is newer and differs. Deletes do not move.
enum HomeDefsMove {
    struct Outcome: Equatable {
        var agents: [String] = []
        var accounts: [String] = []
        /// The id and the text of home for a record that home refused.
        var refused: [String: String] = [:]
        /// Home did not answer: the move runs again later.
        var open = false
    }

    /// The records to send: accounts first, as an agent needs its account on home.
    static func plan(agents: [AgentDef], accounts: [AgentAccountDef], homeAgents: [AgentDef], homeAccounts: [AgentAccountDef])
        -> (agents: [AgentDef], accounts: [AgentAccountDef]) {
        let ha = Dictionary(homeAgents.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let hc = Dictionary(homeAccounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let a = agents.filter { d in ha[d.name].map { d.updatedAt > $0.updatedAt && !d.sameDefinition(as: $0) } ?? true }
        let c = accounts.filter { d in hc[d.id].map { d.updatedAt > $0.updatedAt && !d.sameDefinition(as: $0) } ?? true }
        // The env for all agents goes last.
        return (a.sorted { ($0.name == AgentDef.allAgents ? 1 : 0, $0.name) < ($1.name == AgentDef.allAgents ? 1 : 0, $1.name) },
                c.sorted { $0.id < $1.id })
    }
}

extension AgentCatalog {
    /// Sends the store records to home, one time for `identity`. nil: done already, or home is not ready (no good read,
    /// or no feature agent-defs). Each put keeps the store stamp, so the stale check of home lets a newer record pass.
    @discardableResult
    @MainActor func moveStore(agents: [AgentDef], accounts list: [AgentAccountDef], identity: String) async -> HomeDefsMove.Outcome? {
        guard !config().homeDefsMoved.contains(identity), homeDefs() == .yes, status == .ok, let client = try? homeClient() else { return nil }
        let plan = HomeDefsMove.plan(agents: agents, accounts: list, homeAgents: Array(sharedDefs) + (allEnvRecord.map { [$0] } ?? []),
                                     homeAccounts: accounts.accounts)
        var out = HomeDefsMove.Outcome()
        func failed(_ id: String, _ e: Error) {
            if case ProviderError.vendor(let code, let text) = e, code.hasPrefix("4") {
                out.refused[id] = text
            } else {
                out.open = true
            }
        }
        for a in plan.accounts {
            do { _ = try await client.putAgentAccount(a); out.accounts.append(a.id) } catch { failed(a.id, error) }
        }
        for d in plan.agents {
            do { _ = try await client.putAgent(d); out.agents.append(d.name) } catch { failed(d.name, error) }
        }
        if !out.open {
            var cfg = config()
            cfg.homeDefsMoved.append(identity)
            setConfig(cfg)
        }
        if !plan.agents.isEmpty || !plan.accounts.isEmpty { await load() }
        return out
    }
}
