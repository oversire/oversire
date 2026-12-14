import Cocoa
import OverSireCore
import OverSireSync

// The vendor accounts of Settings › Accounts and sync (OVERSIRE-889): add, check, list and remove, with no UI.
// The page and the vendorAccount actions use one desk, so both write the same event rows.

/// The values of a new or changed account. `secrets` holds the values of the secret fields. They never go in a row.
struct VendorAccountDraft: Sendable {
    var provider: ProviderID
    var values: [String: String]
    var secrets: [String: String]
    /// The account must exist. With no `replacing`, it is the account with the new id.
    var replace: Bool = false
    /// The account that the edit form changes. Its id can change.
    var replacing: AccountID?
}

enum AccountDeskError: Error, Equatable {
    case client(home: String), unknownProvider(String, known: [String]), repoProvider(String), unknownField(String, known: [String]),
         missing([String]), badURL(String), exists(String), notFound(String), unknownAccount(String), ambiguous([String]),
         probe(ProviderError)

    var message: String {
        switch self {
        case .client(let home): return "This Mac is a client. Run it on the home Mac \(home)."
        case .unknownProvider(let name, let known):
            guard let last = known.last else { return "OverSire has no provider \(name)." }
            let list = known.count == 1 ? last : "\(known.dropLast().joined(separator: ", ")) or \(last)"
            return "OverSire has no provider \(name). Give \(list)."
        case .repoProvider(let name):
            return "\(name) accounts follow the repo picker. Add or remove them in Settings › Accounts and sync."
        case .unknownField(let key, let known):
            return "The provider has no field \(key)." + (known.isEmpty ? "" : " Give \(known.joined(separator: ", ")).")
        case .missing(let labels): return "Fill in " + labels.joined(separator: ", ") + "."
        case .badURL(let label): return "\(label) must start with https:// or http://"
        case .exists(let id):
            return "OverSire has the account \(id) already. To change it, run oversire vendor account add with --replace."
        case .notFound(let id): return "OverSire has no account \(id). Run oversire vendor account ls."
        case .unknownAccount(let name): return "OverSire has no account \(name). Run oversire vendor account ls."
        case .ambiguous(let names):
            let id = names.first.map { String($0.drop { $0 != ":" }.dropFirst()) } ?? ""
            return "\(id) is \(names.joined(separator: " or ")). Give <provider>:<id>."
        case .probe(let e): return e.message
        }
    }
}

final class AccountDesk: @unchecked Sendable {
    struct World: Sendable {
        /// True on a client Mac (ENV.mirrored).
        var isClient: @Sendable () -> Bool
        /// The name of the home Mac, for the refusal of a client.
        var home: @MainActor () -> String
        var accounts: @Sendable () -> [AccountConfig]
        var descriptors: @Sendable () -> [ProviderDescriptor]
        var descriptor: @Sendable (ProviderID) -> ProviderDescriptor?
        /// The Keychain.
        var secrets: @Sendable () -> any SecretReader
        /// A trial adapter: the descriptor, the trial account and the secret reader of the form.
        var make: @Sendable (ProviderDescriptor, AccountConfig, any SecretReader) throws -> any Provider
        /// The adapter of a saved account. Nil when it cannot be made.
        var provider: @Sendable (AccountID) -> (any Provider)?
        /// Why `provider` gives nil.
        var error: @Sendable (AccountID) -> String?
        var save: @MainActor (AccountConfig, [String: String], AccountID?) -> Void
        var remove: @MainActor (AccountID) -> Void
        var projects: @Sendable () async -> [(identifier: String, account: AccountID)]
        /// The state of the live feed. Nil when the account has none.
        var liveFeed: @MainActor (AccountID) -> LiveFeedState?
        /// Saves the config and posts `AppEnvironment.changed`.
        var changed: @MainActor () -> Void
        var events: @MainActor () -> EventDesk
    }

    private let world: World
    private let lock = NSLock()
    private var results: [AccountID: Result<String, ProviderError>] = [:]
    private var active: Set<AccountID> = []

    init(world: World) { self.world = world }

    static func live() -> AccountDesk {
        AccountDesk(world: World(
            isClient: { ENV.mirrored != nil },
            home: { (NSApp.delegate as? AppData)?.clientName ?? "home" },
            accounts: { ENV.accounts },
            descriptors: { Layer.allCases.flatMap { ENV.registry.descriptors($0) } },
            descriptor: { ENV.registry.descriptor($0) },
            secrets: { ENV.secrets },
            make: { d, c, secrets in try d.make(c, ENV.io(d.id, secrets: secrets)) },
            provider: { ENV.provider($0) },
            error: { ENV.error($0) },
            save: { ENV.save($0, secrets: $1, replacing: $2) },
            remove: { ENV.remove($0) },
            projects: {
                await MainActor.run {
                    ((NSApp.delegate as? AppData)?.projectStore.snapshots.values ?? [:].values).map { ($0.summary.identifier, $0.summary.ref.account) }
                }
            },
            liveFeed: { a in ENV.hasLiveFeed(a) ? (NSApp.delegate as? AppData)?.relay.feedState(a) : nil },
            changed: {
                saveConfig()
                NotificationCenter.default.post(name: AppEnvironment.changed, object: nil)
            },
            events: { EVENTS }))
    }

    // MARK: Probe results

    /// The last check of each account: the name of the user, or the error.
    var probes: [AccountID: Result<String, ProviderError>] { lock.withLock { results } }

    /// The accounts that a check runs for now.
    var probing: Set<AccountID> { lock.withLock { active } }

    /// For shots and tests.
    func seed(_ id: AccountID, _ r: Result<String, ProviderError>) { lock.withLock { results[id] = r } }

    /// Shows the account as checking before `check` runs, so a page does not start a second check.
    func markChecking(_ id: AccountID) { lock.withLock { _ = active.insert(id) } }

    private func finish(_ id: AccountID, _ r: Result<String, ProviderError>?) {
        lock.withLock {
            active.remove(id)
            results[id] = r
        }
    }

    // MARK: Match

    /// `<provider>:<id>` or `<id>`, with no case. An id can hold a colon (a Big Timer server with a port).
    static func matches(_ name: String, _ c: AccountConfig) -> Bool {
        let id = c.account.id.lowercased(), provider = c.account.provider.rawValue.lowercased(), n = name.lowercased()
        return n == id || n == "\(provider):\(id)"
    }

    static func match(_ name: String, in all: [AccountConfig]) -> Result<AccountConfig, AccountDeskError> {
        let found = all.filter { matches(name, $0) }
        switch found.count {
        case 0: return .failure(.unknownAccount(name))
        case 1: return .success(found[0])
        default: return .failure(.ambiguous(found.map { Self.name($0.account) }))
        }
    }

    static func name(_ a: AccountID) -> String { "\(a.provider.rawValue):\(a.id)" }

    // MARK: Rows

    /// One row for each account, with the last check. It does not check.
    func rows() async -> [VendorAccountRow] {
        let accounts = world.accounts().filter { $0.account.provider != .daemon }
        let projects = await world.projects()
        var out: [VendorAccountRow] = []
        for c in accounts { out.append(await row(c, projects: projects)) }
        return out
    }

    private func row(_ c: AccountConfig, projects: [(identifier: String, account: AccountID)]) async -> VendorAccountRow {
        let d = world.descriptor(c.account.provider)
        let secretKeys = Set((d?.fields ?? []).filter { $0.kind == .secret }.map(\.key))
        let hasCLI = d?.auth.contains { if case .cli = $0 { return true }; return false } ?? false
        var secret = "set"
        if !secretKeys.isEmpty {
            let stored = c.secretKeys.contains { world.secrets().secret($0)?.isEmpty == false }
            secret = stored ? "set" : hasCLI ? "gh" : "missing"
        } else if hasCLI {
            secret = "gh"
        }
        var state = "notChecked", user: String?, error: String?
        switch (probes[c.account], probing.contains(c.account)) {
        case (_, true): state = "checking"
        case (.success(let n)?, _): (state, user) = ("ok", n)
        case (.failure(let e)?, _): (state, error) = ("failed", e.message)
        case (nil, _):
            if let e = world.error(c.account) { (state, error) = ("failed", e) }
        }
        let feed = await MainActor.run { world.liveFeed(c.account) }
        return VendorAccountRow(
            id: Self.name(c.account), provider: c.account.provider.rawValue, displayName: d?.displayName ?? c.account.provider.rawValue,
            layer: d?.layer.rawValue ?? "", values: c.values.filter { !secretKeys.contains($0.key) }, auth: (d?.auth ?? []).map(Self.word),
            secret: secret, state: state, user: user, error: error,
            projects: projects.filter { $0.account == c.account }.map(\.identifier).sorted(), live: feed.map(Self.word))
    }

    private static func word(_ a: AuthKind) -> String {
        switch a {
        case .token: return "token"
        case .cli(let n): return "cli:\(n)"
        case .localApp: return "localApp"
        case .cloudApp: return "cloudApp"
        }
    }

    private static func word(_ s: LiveFeedState) -> String {
        switch s {
        case .off: return "off"
        case .connecting: return "connecting"
        case .live: return "live"
        case .retrying: return "retrying"
        case .stopped: return "stopped"
        }
    }

    // MARK: Check

    /// Calls `probe()` of the account and keeps the result. It writes no row.
    func check(_ name: String) async -> Result<VendorAccountRow, AccountDeskError> {
        let c: AccountConfig
        switch Self.match(name, in: world.accounts().filter { $0.account.provider != .daemon }) {
        case .failure(let e): return .failure(e)
        case .success(let found): c = found
        }
        let id = c.account
        guard let p = world.provider(id) else {
            let e = ProviderError.vendor(code: "unavailable", message: world.error(id) ?? "OverSire cannot make the adapter of \(Self.name(id)).")
            finish(id, .failure(e))
            return .failure(.probe(e))
        }
        markChecking(id)
        let r: Result<String, ProviderError>
        do { r = .success(try await p.probe().person.name) } catch {
            r = .failure(error as? ProviderError ?? .transport(error.localizedDescription))
        }
        finish(id, r)
        if case .failure(let e) = r { return .failure(.probe(e)) }
        return .success(await row(c, projects: await world.projects()))
    }

    // MARK: Add

    /// The key of the secret field of a provider, for example `token`. Nil when the provider is unknown.
    func secretField(_ provider: ProviderID) -> String? {
        world.descriptor(provider)?.fields.first { $0.kind == .secret }?.key
    }

    /// The checks of the form, a trial adapter and `probe()`. A failed check saves nothing. It writes one row.
    @MainActor
    func add(_ d: VendorAccountDraft, actor: EventActor) async -> Result<VendorAccountRow, AccountDeskError> {
        if world.isClient() { return .failure(.client(home: world.home())) }
        guard let desc = world.descriptor(d.provider) else {
            return .failure(.unknownProvider(d.provider.rawValue, known: trackerNames()))
        }
        if AppEnvironment.repoProviders.contains(desc.id) { return .failure(.repoProvider(desc.displayName)) }
        guard desc.layer == .tracker else { return .failure(.unknownProvider(d.provider.rawValue, known: trackerNames())) }

        let secretFields = desc.fields.filter { $0.kind == .secret }.map(\.key)
        let plain = desc.fields.filter { $0.kind != .secret }
        if let bad = d.values.keys.sorted().first(where: { k in !plain.contains { $0.key == k } }) {
            return .failure(.unknownField(bad, known: plain.map(\.key)))
        }
        var values = d.values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let typed = d.secrets.filter { secretFields.contains($0.key) && !$0.value.isEmpty }
        var missing = plain.filter { $0.required && (values[$0.key] ?? "").isEmpty }.map(\.label)
        if !d.replace && d.replacing == nil {
            missing += desc.fields.filter { $0.required && $0.kind == .secret && typed[$0.key] == nil }.map(\.label)
        }
        if !missing.isEmpty { return .failure(.missing(missing)) }
        for f in plain where f.kind == .url {
            guard let v = values[f.key], !v.isEmpty else { continue }
            guard v.hasPrefix("https://") || v.hasPrefix("http://") else { return .failure(.badURL(f.label)) }
            if v.hasSuffix("/") { values[f.key] = String(v.dropLast()) }
        }
        values = values.filter { !$0.value.isEmpty }

        let old = d.replacing.flatMap { id in world.accounts().first { $0.account == id } }
        var stored: [String: String] = [:]
        for k in secretFields { stored[k] = old.map { AppEnvironment.secretKey($0.account, field: k) } }
        let trial = AccountConfig(account: AccountID(provider: desc.id, id: desc.fields.lazy.compactMap { values[$0.key] }.first { !$0.isEmpty } ?? "new"),
                                  values: values, secretKeys: secretFields.map { "FORM_" + $0 })
        let secrets = world.secrets()
        let form = FormSecrets(typed: typed, stored: stored, base: secrets)
        let p: any Provider
        do { p = try world.make(desc, trial, form) } catch {
            return .failure(.probe(error as? ProviderError ?? .transport(error.localizedDescription)))
        }
        let id = p.account
        let existing = world.accounts().first { $0.account == id }
        if let editing = d.replacing {
            if id != editing, existing != nil { return .failure(.exists(Self.name(id))) }
        } else if d.replace {
            if existing == nil { return .failure(.notFound(Self.name(id))) }
        } else if existing != nil {
            return .failure(.exists(Self.name(id)))
        }

        let who: String
        do { who = try await p.probe().person.name } catch {
            return .failure(.probe(error as? ProviderError ?? .transport(error.localizedDescription)))
        }

        // An empty secret keeps the stored one, also when the id changes.
        let before = old ?? existing
        var effective = typed
        for k in secretFields where effective[k] == nil {
            if let b = before, let v = secrets.secret(AppEnvironment.secretKey(b.account, field: k)), !v.isEmpty { effective[k] = v }
        }
        let saved = AccountConfig(account: id, values: values)
        world.save(saved, effective, d.replacing)
        world.changed()
        seed(id, .success(who))
        record(created: before == nil, id: id, provider: desc.id, values: values, before: before, secret: !typed.isEmpty, actor: actor)
        let c = world.accounts().first { $0.account == id } ?? saved
        return .success(await row(c, projects: await world.projects()))
    }

    private func trackerNames() -> [String] {
        world.descriptors().filter { $0.layer == .tracker && !AppEnvironment.repoProviders.contains($0.id) }.map(\.id.rawValue)
    }

    @MainActor
    private func record(created: Bool, id: AccountID, provider: ProviderID, values: [String: String], before: AccountConfig?, secret: Bool, actor: EventActor) {
        let name = Self.name(id)
        let fields = values.filter { before?.values[$0.key] != $0.value }.keys.sorted()
        var p: [String: JSONValue] = ["scope": .string("vendor"), "account": .string(name), "provider": .string(provider.rawValue),
                                      "action": .string(created ? "created" : "saved"), "secret": .bool(secret)]
        if !fields.isEmpty { p["fields"] = .array(fields.map(JSONValue.string)) }
        world.events().action(.accountChanged, item: nil, verb: "account", "Vendor account \(name) \(created ? "created" : "saved")",
                              payload: p, actorType: actor.type, actor: actor.name, via: actor.via)
    }

    // MARK: Remove

    /// Deletes the account and its secrets, and writes one row. It gives the row of the account before the remove.
    @MainActor
    func remove(_ name: String, actor: EventActor) async -> Result<VendorAccountRow, AccountDeskError> {
        if world.isClient() { return .failure(.client(home: world.home())) }
        let c: AccountConfig
        switch Self.match(name, in: world.accounts().filter { $0.account.provider != .daemon }) {
        case .failure(let e): return .failure(e)
        case .success(let found): c = found
        }
        if AppEnvironment.repoProviders.contains(c.account.provider) {
            return .failure(.repoProvider(world.descriptor(c.account.provider)?.displayName ?? c.account.provider.rawValue))
        }
        let gone = await row(c, projects: await world.projects())
        world.remove(c.account)
        finish(c.account, nil)
        world.changed()
        let account = Self.name(c.account)
        world.events().action(.accountRemoved, item: nil, verb: "account-rm", "Vendor account \(account) removed",
                              payload: ["scope": .string("vendor"), "account": .string(account), "provider": .string(c.account.provider.rawValue)],
                              actorType: actor.type, actor: actor.name, via: actor.via)
        return .success(gone)
    }
}

let ACCOUNT_DESK = AccountDesk.live()
