import Foundation
import OverSireCore

// The agents of the user (OVERSIRE-399): the shared agents of the home store, for all Macs of the group,
// and the agents of this Mac only, in config.json. A local agent hides a shared agent of the same name on this Mac.

/// One row of Settings › Agents.
struct CatalogAgent: Equatable {
    enum Scope: String { case shared, local }

    var scope: Scope
    var def: AgentDef
    /// A shared agent that a local agent of the same name hides on this Mac.
    var shadowed = false

    var name: String { def.name }
}

/// What the app knows about the home daemon for the fields that an old home refuses (OVERSIRE-887).
enum HomeDefs: Equatable {
    case yes
    /// The home machine has no feature agent-defs.
    case old(String)
    /// The app did not read the features of the home yet.
    case unknown

    func check() throws {
        switch self {
        case .yes: return
        case .old(let m): throw CatalogError.oldHome(m)
        case .unknown: throw CatalogError.homeUnknown
        }
    }
}

enum CatalogError: LocalizedError, Equatable {
    case env([EnvProblem])
    case exists(String)
    case missing(String)
    case flags([String])
    case mode(String)
    case noAccount(String)
    case accountHarness(account: String, harness: String)
    case accountKey(key: String, account: String)
    case oldHome(String)
    case homeUnknown
    case localFields
    case account([AgentAccountProblem])
    case accountInUse(id: String, agents: [String])
    case missingAccount(String)

    var errorDescription: String? {
        switch self {
        case .env(let p): return p.map(\.description).joined(separator: " ")
        case .exists(let n): return "An agent with the name \(n) is in this list. Use another name."
        case .missing(let n): return "No agent \(n)."
        case .flags(let p): return p.joined(separator: " ")
        case .mode(let m): return "Unknown mode \(m). Use \(AgentMode.all.map(\.rawValue).joined(separator: ", "))."
        case .noAccount(let id): return "No account \(id). Add the account first."
        case .accountHarness(let a, let h): return "The account \(a) is not for \(h)."
        case .accountKey(let k, let a): return "The account \(a) sets \(k) already. Remove the env row of the agent."
        case .oldHome(let m): return "Update the daemon on \(m)."
        case .homeUnknown: return "OverSire cannot read the daemon on the home Mac. Try again when it is online."
        case .localFields: return "An agent of this Mac only has no account, mode or flags. Make the agent shared."
        case .account(let p): return p.map(\.description).joined(separator: " ")
        case .accountInUse(let id, let agents): return "\(id) is in use by \(agents.joined(separator: ", ")). Change these agents first."
        case .missingAccount(let id): return "No account \(id)."
        }
    }
}

extension AgentDef {
    /// The names of the fields that differ from `old`. No `old`: the fields that have a value.
    func changedFields(from old: AgentDef?) -> [String] {
        let o = old ?? AgentDef(name: name)
        var out: [String] = []
        if cli != o.cli { out.append("cli") }
        if command != o.command { out.append("command") }
        if account != o.account { out.append("account") }
        if model != o.model { out.append("model") }
        if effort != o.effort { out.append("effort") }
        if mode != o.mode { out.append("mode") }
        if flags != o.flags { out.append("flags") }
        if runsOn != o.runsOn { out.append("runsOn") }
        if env != o.env { out.append("env") }
        return out
    }
}

/// Main thread only.
final class AgentCatalog {
    static let changed = Notification.Name("AgentCatalogChanged")

    private let writes: StoreWrites
    private var records: [String: AgentDef] = [:]
    private var observer: NSObjectProtocol?

    var config: () -> RuntimeConfig = { PROJECTS_CFG.runtime }
    var setConfig: (RuntimeConfig) -> Void = { PROJECTS_CFG.runtime = $0; saveConfig() }
    /// The machine name for "edited on".
    var machine: () -> String = { ProcessInfo.processInfo.hostName.components(separatedBy: ".").first ?? "Mac" }
    var now: () -> Date = Date.init
    var record: (_ kind: Event.Kind, _ summary: String, _ payload: [String: JSONValue], _ by: EventActor) -> Void = { kind, s, p, by in
        let who = p["agent"]?.string ?? p["account"]?.string ?? "-"
        EVENTS.action(kind, item: nil, verb: "\(kind.rawValue):\(who)", s, payload: p, actorType: by.type, actor: by.name, via: by.via)
    }
    /// Whether the home daemon takes the new fields and the collection agent-accounts. The app sets it from the home features.
    var homeDefs: () -> HomeDefs = { .unknown }
    /// Reads the home features again. An action calls it when `homeDefs` is unknown.
    var refreshHome: () async -> Void = {}

    /// The defined accounts of the home store.
    private(set) lazy var accounts = AccountCatalog(owner: self, writes: writes)

    init(writes: StoreWrites) {
        self.writes = writes
        reload()
        observer = NotificationCenter.default.addObserver(forName: StoreWrites.remoteChanged, object: writes, queue: .main) { [weak self] n in
            guard let self, n.userInfo?["collection"] as? String == AgentDef.collection else { return }
            self.reload()
            self.post()
        }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    func reload() {
        records = Dictionary(writes.load(AgentDef.self).map { ($0.name, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
        publish()
    }

    // MARK: Lists

    /// The shared agents, by name.
    var shared: [CatalogAgent] {
        let cfg = config()
        return records.values.filter { $0.name != AgentDef.allAgents }.sorted { $0.name < $1.name }
            .map { CatalogAgent(scope: .shared, def: $0, shadowed: cfg.isLocal($0.name)) }
    }

    /// The agents of this Mac only, by name. A built-in CLI with no change is not in the list.
    var local: [CatalogAgent] {
        let cfg = config()
        return localNames(cfg).compactMap { cfg.localDef($0) }.map { CatalogAgent(scope: .local, def: $0) }
    }

    var agents: [CatalogAgent] { shared + local }

    /// The shared records, with no env record.
    var sharedDefs: [AgentDef] { records.values.filter { $0.name != AgentDef.allAgents } }

    func sharedDef(_ name: String) -> AgentDef? { records[name] }

    /// The env for all agents: the shared record `*`.
    var allEnv: [EnvVar] { records[AgentDef.allAgents]?.env ?? [] }

    var allEnvRecord: AgentDef? { records[AgentDef.allAgents] }

    func agent(_ name: String, scope: CatalogAgent.Scope) -> AgentDef? {
        scope == .shared ? records[name] : config().localDef(name)
    }

    /// The banner offers Share all while the user has local agents and did not close it.
    var needsShareOffer: Bool { !offerNames.isEmpty }

    /// The local agents that the banner offers to share.
    var offerNames: [String] { config().shareOfferClosed ? [] : local.filter { !isPlainBuiltIn($0.def) }.map(\.name) }

    func closeShareOffer() {
        var cfg = config()
        cfg.shareOfferClosed = true
        setConfig(cfg)
        post()
    }

    // MARK: Changes

    /// Saves the agent in the list. The env, the flags and the account must have no errors.
    /// The account, the mode and the flags need a home with the feature agent-defs.
    /// A shared save with no change writes nothing. `action` replaces created or saved in the event.
    func save(_ d: AgentDef, scope: CatalogAgent.Scope, by: EventActor = .user, action: String? = nil) throws {
        var d = d
        if d.flags?.isEmpty == true { d.flags = nil }
        let errors = AgentEnv.errors(d.env)
        guard errors.isEmpty else { throw CatalogError.env(errors) }
        let old = agent(d.name, scope: scope)
        try checkFields(d, old: old, scope: scope)
        switch scope {
        case .shared:
            if let old, old.sameDefinition(as: d) { return }
            put(d)
        case .local:
            var cfg = config()
            cfg.setLocal(d)
            setConfig(cfg)
        }
        let verb = action ?? (old == nil && d.name != AgentDef.allAgents ? "created" : "saved")
        changed(d.name, scope, verb, fields: d.changedFields(from: old), account: d.account, by: by)
    }

    /// Saves the env for all agents.
    func saveAllEnv(_ env: [EnvVar]) throws {
        try save(AgentDef(name: AgentDef.allAgents, env: env), scope: .shared)
    }

    func remove(_ name: String, scope: CatalogAgent.Scope, by: EventActor = .user) {
        switch scope {
        case .shared:
            guard records.removeValue(forKey: name) != nil else { return }
            writes.delete(AgentDef.self, id: name)
            publish()
        case .local:
            var cfg = config()
            guard cfg.isLocal(name) else { return }
            cfg.remove(name)
            setConfig(cfg)
        }
        let label = name == AgentDef.allAgents ? "The env for all agents" : "Agent \(name)"
        record(.agentRemoved, "\(label) removed (\(scope.rawValue))", ["agent": .string(name), "scope": .string(scope.rawValue)], by)
        post()
    }

    /// Moves a local agent to the shared list. A secret value stays under the scope of this Mac:
    /// the result names the keys that need a value again.
    @discardableResult
    func share(_ name: String) throws -> [String] {
        var cfg = config()
        guard let d = cfg.localDef(name) else { throw CatalogError.missing(name) }
        let errors = AgentEnv.errors(d.env)
        guard errors.isEmpty else { throw CatalogError.env(errors) }
        put(d)
        cfg.remove(name)
        setConfig(cfg)
        changed(name, .shared, "moved")
        return d.env.filter(\.secret).map(\.key)
    }

    /// Shares the agents. The result names the secret keys of each agent that need a value again.
    func share(_ names: [String]) throws -> [String: [String]] {
        var out: [String: [String]] = [:]
        for n in names {
            let keys = try share(n)
            if !keys.isEmpty { out[n] = keys }
        }
        closeShareOffer()
        return out
    }

    /// Moves a shared agent to this Mac only. The other Macs lose it. Secret keys need a value again.
    @discardableResult
    func keepLocal(_ name: String) throws -> [String] {
        guard let d = records[name] else { throw CatalogError.missing(name) }
        var cfg = config()
        cfg.setLocal(d)
        setConfig(cfg)
        records[name] = nil
        writes.delete(AgentDef.self, id: name)
        publish()
        changed(name, .local, "moved")
        return d.env.filter(\.secret).map(\.key)
    }

    /// A copy in the same list. Secret rows come with no value.
    func duplicate(_ name: String, scope: CatalogAgent.Scope, as new: String) throws {
        guard var d = agent(name, scope: scope) else { throw CatalogError.missing(name) }
        guard agent(new, scope: scope) == nil else { throw CatalogError.exists(new) }
        d.name = new
        try save(d, scope: scope)
    }

    // MARK: Private

    private func put(_ d: AgentDef) {
        var r = d
        r.updatedAt = now()
        r.updatedBy = machine()
        records[r.name] = r
        writes.put(r)
        publish()
    }

    private func localNames(_ cfg: RuntimeConfig) -> [String] {
        Set(cfg.commands.keys).union(cfg.profiles.keys).union(cfg.env.keys).union(cfg.runsOn.keys)
            .subtracting([RuntimeConfig.intakeKey]).sorted()
    }

    /// A built-in CLI at its defaults. The share offer skips it.
    private func isPlainBuiltIn(_ d: AgentDef) -> Bool {
        RuntimeConfig.baseCLI(d.name) == d.name && d.cli == d.name && d.command == nil && d.model == nil && d.effort == nil
            && d.runsOn == nil && d.env.isEmpty
    }

    private func changed(_ name: String, _ scope: CatalogAgent.Scope, _ action: String, fields: [String]? = nil, account: String? = nil,
                         by: EventActor = .user) {
        let label = name == AgentDef.allAgents ? "The env for all agents" : "Agent \(name)"
        var p: [String: JSONValue] = ["agent": .string(name), "scope": .string(scope.rawValue), "action": .string(action)]
        if let fields, !fields.isEmpty { p["fields"] = .array(fields.map(JSONValue.string)) }
        if let account { p["account"] = .string(account) }
        record(.agentChanged, "\(label) \(action) (\(scope.rawValue))", p, by)
        post()
    }

    private func checkFields(_ d: AgentDef, old: AgentDef?, scope: CatalogAgent.Scope) throws {
        let problems = AgentCommand.flagProblems(d.flags ?? [])
        guard problems.isEmpty else { throw CatalogError.flags(problems) }
        if let m = d.mode, !AgentMode.all.contains(m) { throw CatalogError.mode(m.rawValue) }
        if let id = d.account {
            guard let a = accounts.account(id) else { throw CatalogError.noAccount(id) }
            let harness = d.cli ?? d.name
            guard a.harness == harness else { throw CatalogError.accountHarness(account: id, harness: harness) }
            let taken = Set(a.envPreview().map(\.key))
            if let row = d.env.first(where: { taken.contains($0.key) }) { throw CatalogError.accountKey(key: row.key, account: id) }
        }
        guard d.account != nil || d.mode != nil || d.flags != nil else { return }
        if scope == .local { throw CatalogError.localFields }
        if d.account != old?.account || d.mode != old?.mode || d.flags != old?.flags { try homeDefs().check() }
    }

    /// RuntimeConfig reads the shared agents for each start.
    private func publish() { RuntimeConfig.shared = SharedAgents(Array(records.values)) }

    func post() { NotificationCenter.default.post(name: Self.changed, object: self) }
}

/// The secret env values on the home daemon. The app sets, replaces and removes them. It never reads a value back.
final class AgentSecrets {
    enum Failure: LocalizedError {
        case noHome
        case homeOffline(String)

        var errorDescription: String? {
            switch self {
            case .noHome: return "Secrets live on the home daemon. Install the daemon and make a group in Settings › Machines."
            case .homeOffline(let m): return "The home daemon on \(m) does not answer. Try again when \(m) is online."
            }
        }
    }

    /// The home daemon: the home of the group, else the daemon of this Mac when it has no group.
    var home: () -> Result<(machine: String, client: DaemonClient), Failure>
    /// The secret scope of an agent of this Mac only.
    let device: String

    init(device: String = AppEnvironment.appDevice, home: @escaping () -> Result<(machine: String, client: DaemonClient), Failure>) {
        self.device = device
        self.home = home
    }

    func scope(_ s: CatalogAgent.Scope) -> String { s == .shared ? AgentSecretRef.shared : device }

    func set(_ agent: String, scope: CatalogAgent.Scope, key: String, value: String) async throws {
        try await home().get().client.setAgentSecret(scope: self.scope(scope), agent: agent, key: key, value: value)
    }

    func remove(_ agent: String, scope: CatalogAgent.Scope, key: String) async throws {
        try await home().get().client.removeAgentSecret(scope: self.scope(scope), agent: agent, key: key)
    }

    static let accountScope = "account"

    /// The secret of a defined account. The scope is `account` and the agent is the account id.
    func set(account: String, key: String, value: String) async throws {
        try await home().get().client.setAgentSecret(scope: Self.accountScope, agent: account, key: key, value: value)
    }

    func remove(account: String, key: String) async throws {
        try await home().get().client.removeAgentSecret(scope: Self.accountScope, agent: account, key: key)
    }

    /// The keys of one account on home. A key has no value here.
    func keys(of account: String) async throws -> [AgentSecretKey] {
        try await list().keys.filter { $0.scope == Self.accountScope && $0.agent == account }
    }

    /// Removes the secrets of an account that left the list.
    func drop(account: String) async throws {
        for k in try await keys(of: account) { try await remove(account: account, key: k.key) }
    }

    /// The keys on home, with the machine name. A key has no value here.
    func list() async throws -> (machine: String, keys: [AgentSecretKey]) {
        let h = try home().get()
        return (h.machine, try await h.client.agentSecrets().secrets)
    }
}
