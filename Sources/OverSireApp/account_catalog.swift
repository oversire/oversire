import Foundation
import OverSireCore

// The defined accounts of the home daemon (OVERSIRE-887, OVERSIRE-937). An agent points to one account of its harness.
// AgentCatalog reads them with the agents, owns the home client and the cache, and this class borrows them.

/// Main thread only.
final class AccountCatalog {
    private unowned let owner: AgentCatalog
    private var records: [String: AgentAccountDef] = [:]

    init(owner: AgentCatalog) { self.owner = owner }

    /// The owner sets the records after each read of home.
    func set(_ list: [AgentAccountDef]) {
        records = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
    }

    var accounts: [AgentAccountDef] { records.values.sorted { $0.id < $1.id } }

    /// The defined accounts of Claude, sorted by id. The artifact target titles read them (OVERSIRE-699).
    var claudeDefined: [AgentAccountDef] { accounts.filter { $0.harness == "claude" } }

    func account(_ id: String) -> AgentAccountDef? { records[id] }

    /// The shared agents that use the account.
    func agents(of id: String) -> [String] { owner.shared.filter { $0.def.account == id }.map(\.name) }

    /// Saves the account on home. The home must have the feature agent-defs. A save with no change writes nothing.
    /// The Z.ai and OpenRouter providers fill the base URL, as home does. Home writes the event.
    @MainActor func save(_ a: AgentAccountDef, by: EventActor = .user) async throws {
        var a = a
        if a.baseUrl == nil, a.provider == .zai || a.provider == .openrouter { a.baseUrl = AgentProvider.presets[a.provider]?.baseUrl }
        let problems = a.problems()
        guard problems.isEmpty else { throw CatalogError.account(problems) }
        try owner.homeDefs().check()
        let old = records[a.id]
        if let old, old.sameDefinition(as: a) { return }
        a.updatedAt = old.map { AgentCatalog.stamp($0.updatedAt) } ?? owner.now()
        a.updatedBy = nil
        do {
            let v = try await owner.homeClient().putAgentAccount(a, agent: by.agentName)
            records[v.def.id] = v.def
        } catch {
            throw await owner.failure(error, what: "The account \(a.id)")
        }
        owner.saved()
    }

    /// Removes the account on home. An agent that uses it blocks the remove. Home drops its secrets.
    @MainActor func remove(_ id: String, by: EventActor = .user) async throws {
        guard records[id] != nil else { throw CatalogError.missingAccount(id) }
        let using = agents(of: id)
        guard using.isEmpty else { throw CatalogError.accountInUse(id: id, agents: using) }
        do {
            try await owner.homeClient().removeAgentAccount(id, agent: by.agentName)
        } catch {
            throw await owner.failure(error, what: "The account \(id)")
        }
        records[id] = nil
        owner.saved()
    }
}
