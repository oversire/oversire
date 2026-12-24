import Foundation
import OverSireCore
import OverSireSync
import RuntimeDaemon

// ─── Composition root ────────────────────────────────────────────────────────

/// The descriptors of the vendors, the daemons of the group and the catalog of the home.
final class AppEnvironment: @unchecked Sendable {
    static let changed = Notification.Name("AppEnvironmentChanged")

    let registry = ProviderRegistry()
    private let lock = NSLock()
    private var catalog: ClientCatalog?

    init() {
        for d in ProviderDescriptor.all { registry.register(d) }
    }

    func descriptor(_ a: AccountID) -> ProviderDescriptor? { registry.descriptor(a.provider) }

    /// The display name of the tracker of the account, for UI text.
    func trackerName(_ a: AccountID) -> String { descriptor(a)?.displayName ?? a.provider.rawValue }

    /// The names of the trackers of the projects, for text that names no single one.
    func trackerNames() -> String {
        var names: [String] = []
        for p in mirrored?.projects ?? [] {
            let n = trackerName(p.summary.ref.account)
            if !names.contains(n) { names.append(n) }
        }
        return names.isEmpty ? "your tracker" : names.joined(separator: " or ")
    }

    /// The daemons of the group. Each machine is one runtime account (provider `daemon`, id the machine name).
    weak var machines: MachineHub?

    /// The runtime of the sessions machine. Work, Intake and cleanup use it.
    var runtime: (any AgentRuntime)? { machines?.sessions }

    /// The catalog of the home. The tracker, code host and CI layers answer from it.
    var mirrored: ClientCatalog? {
        get { lock.withLock { catalog } }
        set { lock.withLock { catalog = newValue } }
    }

    /// The capabilities of a layer, or of all layers. The runtime layer is the sessions machine.
    func capabilities(_ layer: Layer? = nil) -> Set<Capability> {
        let layers = layer.map { [$0] } ?? [.tracker, .codeHost, .ci]
        var caps = layers.reduce(into: Set<Capability>()) { $0.formUnion(mirrored?.capabilities[$1.rawValue] ?? []) }
        if layer == nil || layer == .runtime, let rt = runtime { caps.formUnion(rt.capabilities) }
        return caps
    }

    func has(_ c: Capability) -> Bool { capabilities().contains(c) }
}

let ENV = AppEnvironment()

extension AppEnvironment: TrackerDirectory {
    var trackerIds: [String] { mirrored?.trackers ?? [] }

    /// The app has no tracker adapter: the home daemon reads and writes.
    func tracker(_ id: String) -> (any Tracker)? { nil }

    /// The providers that push change hints to the home. The UI shows a feed state for their accounts.
    static let liveFeedProviders: Set<ProviderID> = [.bigtimer]

    func hasLiveFeed(_ a: AccountID) -> Bool { Self.liveFeedProviders.contains(a.provider) }

    func trackerError(_ id: String) -> String? { mirrored?.workspaces?.first { $0.id == id }?.error }
}

// ─── Runtime features ────────────────────────────────────────────────────────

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
