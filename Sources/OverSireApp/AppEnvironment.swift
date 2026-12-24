import Foundation
import OverSireCore
import OverSireSync
import GitHubKit
import TrackerPlane
import TrackerBigTimer
import CodeHostGitHub
import CIGitHubActions
import RuntimeDaemon

// ─── Composition root ────────────────────────────────────────────────────────
// Only this file names the concrete adapters. The rest of the app uses the protocols.

/// The registered providers, the accounts and one adapter for each account.
/// Adapters are made on first use, because a token read can ask for Keychain access.
final class AppEnvironment: @unchecked Sendable {
    static let changed = Notification.Name("AppEnvironmentChanged")

    let registry = ProviderRegistry()
    let secrets: KeychainSecrets
    private let lock = NSLock()
    private var configs: [AccountConfig] = []
    private var made: [AccountID: (config: AccountConfig, provider: any Provider)] = [:]
    private var failed: [AccountID: String] = [:]
    private var gates: [AccountID: RateGate] = [:]
    private weak var owner: AutomationOwner?
    private var catalog: ClientCatalog?

    init(secrets: KeychainSecrets = KeychainSecrets()) {
        self.secrets = secrets
        for d in [PlaneTracker.descriptor, BigTimerTracker.descriptor, GitHubCodeHost.descriptor, ActionsCI.descriptor] {
            registry.register(d)
        }
    }

    /// GitHub adapters get the gh environment and no redirects, as the gh CLI does.
    /// A Plane account sends through its rate gate.
    func io(_ p: ProviderID, account: AccountID? = nil, secrets other: (any SecretReader)? = nil) -> ProviderEnvironment {
        let gh = p == .github || p == .githubActions
        var http: any HTTPTransport = gh ? URLSessionTransport.noRedirects : URLSessionTransport()
        if p == .plane, let account { http = GatedTransport(http, gate: gate(account), log: AppLog(), host: account.id) }
        return ProviderEnvironment(http: http, streaming: p == .bigtimer ? URLSessionTransport.streams : nil,
                                   commands: ProcessRunner(environment: gh ? GitHubClient.environment : nil),
                                   secrets: other ?? secrets, log: AppLog(), meter: RATE_METER)
    }

    /// Plane calls a minute for each token. Both Macs share the token, and Plane allows 60.
    static let planeBudget = (lead: 40, other: 15)
    /// Slots of the Plane gate that only user calls use.
    static let planeReserved = 1

    /// The app that holds the automation lease. The Mac that leads gets the larger Plane budget.
    var automationOwner: AutomationOwner? {
        get { lock.withLock { owner } }
        set { lock.withLock { owner = newValue } }
    }

    /// The larger budget only when the app leads and reads itself.
    var planePerMinute: Int {
        let o = automationOwner
        return (o?.leads ?? true) && !(o?.daemonReads ?? false) ? Self.planeBudget.lead : Self.planeBudget.other
    }

    /// One gate for each account. It stays when the adapter is made again.
    private func gate(_ a: AccountID) -> RateGate {
        if let g = lock.withLock({ gates[a] }) { return g }
        // Make the gate outside the lock: its init reads the budget, and the budget takes the lock.
        let made = RateGate(perMinute: { [weak self] in
            self?.planePerMinute ?? Self.planeBudget.other
        }, reserved: Self.planeReserved)
        return lock.withLock {
            if let g = gates[a] { return g }
            gates[a] = made
            return made
        }
    }

    /// Runs after the Providers page removes an account, for example to delete its webhook.
    var onRemove: ((AccountID) -> Void)?

    /// Runs after `save` wrote a secret of the account, with the adapter dropped.
    var onSecretSaved: ((AccountID) -> Void)?

    // MARK: Accounts

    /// Keeps the adapters of accounts that did not change.
    func load(_ accounts: [AccountConfig]) {
        lock.withLock {
            configs = accounts
            let keep = Set(accounts)
            made = made.filter { keep.contains($0.value.config) }
            failed = [:]
        }
    }

    var accounts: [AccountConfig] { lock.withLock { configs } }

    func accounts(_ layer: Layer) -> [AccountConfig] {
        accounts.filter { registry.descriptor($0.account.provider)?.layer == layer }
    }

    func descriptor(_ a: AccountID) -> ProviderDescriptor? { registry.descriptor(a.provider) }

    /// The display name of the tracker of the account, for UI text.
    func trackerName(_ a: AccountID) -> String { descriptor(a)?.displayName ?? a.provider.rawValue }

    /// The names of the connected trackers, for text that names no single one.
    func trackerNames() -> String {
        var names: [String] = []
        for a in accounts(.tracker) {
            let n = trackerName(a.account)
            if !names.contains(n) { names.append(n) }
        }
        return names.isEmpty ? "your tracker" : names.joined(separator: " or ")
    }

    /// The daemons of the group. Each machine is one runtime account (provider `daemon`, id the machine name).
    weak var machines: MachineHub?

    /// nil when the account is unknown or its adapter cannot be made. `error(_:)` then tells why.
    func provider(_ id: AccountID) -> (any Provider)? {
        if id.provider == .daemon { return machines?.runtime(id.id) }
        guard let c = accounts.first(where: { $0.account == id }) else { return nil }
        return provider(c)
    }

    private func provider(_ c: AccountConfig) -> (any Provider)? {
        if let p = lock.withLock({ made[c.account].flatMap { $0.config == c ? $0.provider : nil } }) { return p }
        do {
            let p = try registry.make(c, environment: io(c.account.provider, account: c.account))
            lock.withLock {
                made[c.account] = (c, p)
                failed[c.account] = nil
            }
            return p
        } catch {
            let text = (error as? ProviderError)?.message ?? error.localizedDescription
            lock.withLock { failed[c.account] = text }
            return nil
        }
    }

    func error(_ id: AccountID) -> String? { lock.withLock { failed[id] } }

    /// The next `provider(_:)` call makes a new adapter. A new token then also clears the 401 latch.
    func dropAdapter(_ a: AccountID) {
        lock.withLock {
            made[a] = nil
            failed[a] = nil
        }
    }

    // MARK: Layers

    func trackers() -> [any Tracker] { accounts(.tracker).compactMap { provider($0) as? any Tracker } }

    /// The tracker account with this id, for example a Plane workspace slug.
    func tracker(_ id: String) -> (any Tracker)? {
        accounts(.tracker).first { $0.account.id == id }.flatMap { provider($0) as? any Tracker }
    }

    func codeHost(owner: String) -> (any CodeHost)? { adapter(.codeHost, owner: owner) }

    func ci(owner: String) -> (any CIProvider)? { adapter(.ci, owner: owner) }

    /// The runtime of the sessions machine. Work, Intake and cleanup use it.
    var runtime: (any AgentRuntime)? { machines?.sessions }

    /// The account of the owner. An owner with no account (an org in the repo picker) gets
    /// an adapter of the first provider of the layer.
    private func adapter<P>(_ layer: Layer, owner: String) -> P? {
        if let c = accounts(layer).first(where: { $0.account.id.caseInsensitiveCompare(owner) == .orderedSame }) {
            return provider(c) as? P
        }
        guard let d = registry.descriptors(layer).first else { return nil }
        return provider(AccountConfig(account: AccountID(provider: d.id, id: owner), values: ["owner": owner])) as? P
    }

    /// The catalog of the home, on a client. It has no accounts, so the layers answer from the catalog.
    var mirrored: ClientCatalog? {
        get { lock.withLock { catalog } }
        set { lock.withLock { catalog = newValue } }
    }

    /// The union of the capabilities of the accounts of a layer, or of all accounts.
    /// The runtime layer is the sessions machine.
    func capabilities(_ layer: Layer? = nil) -> Set<Capability> {
        var caps: Set<Capability>
        if let m = mirrored {
            let layers = layer.map { [$0] } ?? [.tracker, .codeHost, .ci]
            caps = layers.reduce(into: Set<Capability>()) { $0.formUnion(m.capabilities[$1.rawValue] ?? []) }
        } else {
            caps = (layer.map(accounts) ?? accounts).compactMap(provider).reduce(into: Set<Capability>()) { $0.formUnion($1.capabilities) }
        }
        if layer == nil || layer == .runtime, let rt = runtime { caps.formUnion(rt.capabilities) }
        return caps
    }

    func has(_ c: Capability) -> Bool { capabilities().contains(c) }

    /// New code host and CI adapters that poll these repos, one for each owner and layer.
    /// The repo list is the resolved one, so the repos of an org pick poll too.
    func pollers(repos: [String]) -> [any Provider] {
        let owners = repos.reduce(into: [String: [String]]()) { $0[repoOwner($1), default: []].append($1) }
        return [Layer.codeHost, .ci].flatMap { layer in
            owners.sorted { $0.key < $1.key }.compactMap { owner, list -> (any Provider)? in
                let known = accounts(layer).first { $0.account.id.caseInsensitiveCompare(owner) == .orderedSame }
                guard var c = known ?? registry.descriptors(layer).first.map({
                    AccountConfig(account: AccountID(provider: $0.id, id: owner), values: ["owner": owner])
                }) else { return nil }
                c.values["repos"] = list.joined(separator: ",")
                return try? registry.make(c, environment: io(c.account.provider))
            }
        }
    }

    /// The key formats of the trackers, without repeats. With no tracker, the common PROJECT-12 form.
    var keyFormats: [KeyFormat] {
        var out: [KeyFormat] = []
        for f in trackers().map(\.keyFormat) where !out.contains(f) { out.append(f) }
        return out.isEmpty ? [.projectDash] : out
    }
}

let ENV = AppEnvironment()

extension AppEnvironment: TrackerDirectory {
    var trackerIds: [String] { accounts(.tracker).map(\.account.id) }

    /// The providers whose adapter pushes change hints (`LiveFeeding`). The UI shows a feed state for their accounts.
    static let liveFeedProviders: Set<ProviderID> = [.bigtimer]

    func hasLiveFeed(_ a: AccountID) -> Bool { Self.liveFeedProviders.contains(a.provider) }
    func trackerError(_ id: String) -> String? {
        accounts(.tracker).first { $0.account.id == id }.flatMap { error($0.account) }
    }
}

extension AppEnvironment: RepoAccounts {}

// ─── Optional features of the adapters ───────────────────────────────────────

extension PlaneTracker: MemberListing, SelfAssigning, StatusTimeline, IntakeKeying, IntakeStatusListing, IntakeListing, LabelIdReading, ItemReading {}

extension BigTimerTracker: MemberListing, SelfAssigning, ItemReading, OwnerEmail {}

extension PlaneTracker: OwnerEmail {
    func ownerEmail() async -> String? {
        guard let me = try? await me() else { return nil }
        return await memberDetails().first { $0.id == me.id }?.email
    }
}

extension PlaneTracker: IntakePage {
    func intakeURL(_ p: ProjectRef) -> String { "\(workspace.webURL)/\(workspace.slug)/projects/\(p.id)/intake" }
}

extension PlaneTracker: HTMLBodies {
    func html(fromMarkdown md: String) -> String { PlaneMarkup.html(fromMarkdown: md) }
}

extension MachineRuntime: SessionStreaming {}

extension MachineRuntime: AgentTerminal {
    func openTerminal(path: String, title: String, launch a: AgentLaunch, prompt: String) async throws -> SessionRef {
        var r = LaunchRequest(repo: path, agent: AgentName(rawValue: a.cli), prompt: prompt, title: title, inPlace: true)
        r.apply(a)
        let l = try await launch(r)
        return SessionRef(workspace: WorkspaceRef(account: account, id: l.card), id: l.handle)
    }

    func show(_ s: SessionRef) async throws { try await (self as? any Revealing)?.reveal(s) }
}

extension GitHubCodeHost: RepoAddressing {}
extension ActionsCI: RepoAddressing, KnownJobFailures, RawLogReading {}

extension PlaneTracker: AssetLinking {
    func assetIds(in markdown: String) -> Set<String> {
        let ns = markdown as NSString
        return Set(PlaneMarkup.assetRE.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 2)) })
    }
}

// ─── Account owners ──────────────────────────────────────────────────────────
// The Providers page owns the tracker and runtime accounts. GitHub and GitHub Actions follow
// the repo picker, so their accounts come from the picked repos and orgs.

extension AppEnvironment {
    static let repoProviders: Set<ProviderID> = [.github, .githubActions]

    /// The secret key of a field. Plane keeps its old key names.
    static func secretKey(_ a: AccountID, field: String) -> String {
        a.provider == .plane ? "PLANE_TOKEN_\(a.id)" : "\(a.provider.rawValue.uppercased())_\(field.uppercased())_\(a.id)"
    }

    /// The accounts of the config. A config with no list gets the list from the old fields.
    static func accounts(from c: AppConfig) -> [AccountConfig] {
        let own = (c.accounts ?? LegacyMigration.accounts(from: c)).filter { !repoProviders.contains($0.account.provider) }
        return own + repoAccounts(repos: c.repos.filter(isValidRepo), orgs: c.orgs ?? [])
    }

    /// One GitHub and one GitHub Actions account for each owner of a picked repo or org.
    static func repoAccounts(repos: [String], orgs: [String]) -> [AccountConfig] {
        var owners: [String] = []
        var byOwner: [String: [String]] = [:]
        for r in repos {
            let o = String(r.split(separator: "/")[0])
            if byOwner[o] == nil { owners.append(o) }
            byOwner[o, default: []].append(r)
        }
        for o in orgs where byOwner[o] == nil {
            owners.append(o)
            byOwner[o] = []
        }
        return [ProviderID.github, .githubActions].flatMap { p in
            owners.map { o in
                let id = AccountID(provider: p, id: o)
                return AccountConfig(account: id, values: ["owner": o, "repos": byOwner[o]!.joined(separator: ",")],
                                     secretKeys: [secretKey(id, field: "token")])
            }
        }
    }

    /// Writes the old fields from the accounts, so older code and older app versions see the same state.
    static func applyLegacyFields(_ accounts: [AccountConfig], to p: inout ProjectsConfig) {
        p.workspaces = accounts.filter { $0.account.provider == .plane }.map { a in
            PlaneWorkspace(slug: a.values["workspace"] ?? a.account.id,
                           host: a.values["host"].flatMap { $0.isEmpty ? nil : $0 } ?? PlaneWorkspace.cloudHost)
        }
    }

    /// Adds or changes an account. `secrets` holds the values of the secret fields.
    /// A repo account changes the repo picker. Call `saveConfig()` after.
    func save(_ c: AccountConfig, secrets values: [String: String], replacing old: AccountID? = nil) {
        var c = c
        let d = registry.descriptor(c.account.provider)
        c.secretKeys = []
        var wrote = false
        for f in d?.fields ?? [] where f.kind == .secret {
            let key = Self.secretKey(c.account, field: f.key)
            c.secretKeys.append(key)
            if let v = values[f.key] {
                if v.isEmpty { secrets.delete(key) } else { secrets.set(key, v) }
                wrote = true
            }
        }
        if wrote {
            dropAdapter(c.account)
            onSecretSaved?(c.account)
        }
        if let old, old != c.account { remove(old) }
        if Self.repoProviders.contains(c.account.provider) {
            let owner = c.account.id
            let repos = (c.values["repos"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter(isValidRepo)
            PICKED_REPOS.removeAll { repoOwner($0).caseInsensitiveCompare(owner) == .orderedSame }
            PICKED_ORGS.removeAll { $0.caseInsensitiveCompare(owner) == .orderedSame }
            if repos.isEmpty { PICKED_ORGS.append(owner) } else { PICKED_REPOS += repos }
        } else {
            ACCOUNTS.removeAll { $0.account == c.account }
            ACCOUNTS.append(c)
        }
    }

    /// Removes the account, its secrets and, for a repo account, the repos of the owner.
    func remove(_ id: AccountID) {
        onRemove?(id)
        if Self.repoProviders.contains(id.provider) {
            PICKED_REPOS.removeAll { repoOwner($0).caseInsensitiveCompare(id.id) == .orderedSame }
            PICKED_ORGS.removeAll { $0.caseInsensitiveCompare(id.id) == .orderedSame }
            return
        }
        for k in ACCOUNTS.first(where: { $0.account == id })?.secretKeys ?? [] { secrets.delete(k) }
        ACCOUNTS.removeAll { $0.account == id }
        if descriptor(id)?.layer == .tracker {
            PROJECTS_CFG.allOf.removeAll { $0 == id.id }
            PROJECTS_CFG.picked.removeAll { $0.hasPrefix(id.id + "/") }
        }
    }
}

// ─── OverSire state ──────────────────────────────────────────────────────────

/// The cloud account of a paired Mac.
struct CloudLink: Equatable {
    let base: URL
    let token: String
    let device: String
}

/// The copy of the store that this app syncs with. Contract: the table of OVERSIRE-1256.
enum StoreHome: Equatable {
    /// The cloud hub of a paired Mac, while the home daemon does not sync with it.
    case cloud(CloudLink)
    /// The home member of the group: its daemon, or loopback when this Mac is home.
    case member(MachineLink, device: String)
    /// No home is live. The outbox keeps the ops.
    case local(device: String)

    /// The sync identity. One SyncedStore (outbox and clocks) serves all replicas of one identity.
    var identity: String {
        switch self {
        case .cloud(let c): return c.device
        case .member(_, let device), .local(let device): return device
        }
    }

    func replica(http: any HTTPTransport, group: String?) -> StoreReplica? {
        switch self {
        case .cloud(let c): return StoreReplica(id: SyncedStore.cloudReplica, replication: CloudReplication(base: c.base, token: c.token, http: http))
        case .member(let l, _):
            return StoreReplica(id: "member:\(group ?? "")/\(l.machine)", replication: CloudReplication(base: l.base, token: l.token, http: http))
        case .local: return nil
        }
    }
}

/// `features`: those of the home daemon, nil when not read. `links` holds only the live links. A daemon with the feature
/// actions syncs with the cloud itself, so a paired Mac keeps its own cloud sync only with an older daemon.
func storeHome(group: Group?, cloud: CloudLink?, links: [MachineLink], features: [String]?, device: String) -> StoreHome {
    // A group with a cloud has its store in the hub: its daemons refuse the ops.
    guard let group, group.cloud == nil else { return cloud.map { .cloud($0) } ?? .local(device: device) }
    guard let features, let home = links.first(where: { $0.machine == group.home.rawValue }) else { return .local(device: device) }
    if let cloud, !features.contains(DaemonInfo.actions) { return .cloud(cloud) }
    return .member(home, device: device)
}

extension AppEnvironment {
    /// The device id of this app in the hlc of a group with no cloud. It stays the same after a restart.
    static let appDevice: String = {
        let url = URL(fileURLWithPath: CONFIG_DIR).appendingPathComponent("sync/app/device")
        if let id = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty { return id }
        let id = "app-" + String(format: "%08x", UInt32.random(in: .min ... .max))
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? id.write(to: url, atomically: true, encoding: .utf8)
        return id
    }()

    /// A SyncedStore over the same files. The sync state of each identity has its own folder in `sync`.
    func store(local: LocalStore, sync: URL, identity: String, replica: StoreReplica?,
               rehome: @escaping @Sendable (StoreNotHome) async -> StoreReplica?) -> SyncedStore {
        let dir = sync.appendingPathComponent(identity == Self.appDevice ? "app" : identity)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return SyncedStore(local: local, replica: replica, device: identity, dir: dir,
                           cursors: CursorStore(url: dir.appendingPathComponent("cursor.json")), version: version, rehome: rehome)
    }
}
