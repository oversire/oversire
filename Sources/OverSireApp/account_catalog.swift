import Foundation
import OverSireCore

// The defined accounts of the home store (OVERSIRE-887). An agent points to one account of its harness.
// AgentCatalog owns the writes, the events and the home check, and this class borrows them.

/// Main thread only.
final class AccountCatalog {
    private unowned let owner: AgentCatalog
    private let writes: StoreWrites
    private var records: [String: AgentAccountDef] = [:]
    private var observer: NSObjectProtocol?

    init(owner: AgentCatalog, writes: StoreWrites) {
        self.owner = owner
        self.writes = writes
        reload()
        observer = NotificationCenter.default.addObserver(forName: StoreWrites.remoteChanged, object: writes, queue: .main) { [weak self] n in
            guard let self, n.userInfo?["collection"] as? String == AgentAccountDef.collection else { return }
            self.reload()
            NotificationCenter.default.post(name: AgentCatalog.changed, object: self.owner)
        }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    func reload() {
        records = Dictionary(writes.load(AgentAccountDef.self).map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
    }

    var accounts: [AgentAccountDef] { records.values.sorted { $0.id < $1.id } }

    func account(_ id: String) -> AgentAccountDef? { records[id] }

    /// The shared agents that use the account.
    func agents(of id: String) -> [String] { owner.shared.filter { $0.def.account == id }.map(\.name) }

    /// Saves the account. The home must have the feature agent-defs. A save with no change writes nothing.
    /// The Z.ai and OpenRouter providers fill the base URL, as home does.
    func save(_ a: AgentAccountDef, by: EventActor = .user) throws {
        var a = a
        if a.baseUrl == nil, a.provider == .zai || a.provider == .openrouter { a.baseUrl = AgentProvider.presets[a.provider]?.baseUrl }
        let problems = a.problems()
        guard problems.isEmpty else { throw CatalogError.account(problems) }
        try owner.homeDefs().check()
        let old = records[a.id]
        if let old, old.sameDefinition(as: a) { return }
        a.updatedAt = owner.now()
        a.updatedBy = owner.machine()
        records[a.id] = a
        writes.put(a)
        var p: [String: JSONValue] = ["account": .string(a.id), "harness": .string(a.harness), "provider": .string(a.provider.rawValue),
                                      "action": .string(old == nil ? "created" : "saved")]
        let fields = Self.changedFields(a, from: old)
        if !fields.isEmpty { p["fields"] = .array(fields.map(JSONValue.string)) }
        let list = fields.isEmpty ? "" : " (\(fields.joined(separator: ", ")))"
        owner.record(.accountChanged, "Account \(a.id) \(old == nil ? "created" : "saved")\(list)", p, by)
        NotificationCenter.default.post(name: AgentCatalog.changed, object: owner)
    }

    /// Removes the account. An agent that uses it blocks the remove. Then drop the secrets with `AgentSecrets.drop`.
    func remove(_ id: String, by: EventActor = .user) throws {
        guard records[id] != nil else { throw CatalogError.missingAccount(id) }
        let using = agents(of: id)
        guard using.isEmpty else { throw CatalogError.accountInUse(id: id, agents: using) }
        records[id] = nil
        writes.delete(AgentAccountDef.self, id: id)
        owner.record(.accountRemoved, "Account \(id) removed", ["account": .string(id)], by)
        NotificationCenter.default.post(name: AgentCatalog.changed, object: owner)
    }

    /// The names of the fields that differ from `old`. No `old`: the fields that have a value.
    static func changedFields(_ a: AgentAccountDef, from old: AgentAccountDef?) -> [String] {
        var out: [String] = []
        if a.label != old?.label { out.append("label") }
        if old.map({ a.provider != $0.provider }) ?? true { out.append("provider") }
        if old.map({ a.login != $0.login }) ?? true { out.append("login") }
        if a.secretKey != old?.secretKey { out.append("secretKey") }
        if a.baseUrl != old?.baseUrl { out.append("baseUrl") }
        if a.region != old?.region { out.append("region") }
        if a.models != old?.models { out.append("models") }
        if a.env != (old?.env ?? []) { out.append("env") }
        if a.machines != old?.machines { out.append("machines") }
        return out
    }
}
