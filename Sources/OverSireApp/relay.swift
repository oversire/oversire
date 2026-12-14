import Cocoa
import OverSireCore
import OverSireSync
import Security

// ─── Cloud configuration ─────────────────────────────────────────────────────
// Optional push path: GitHub and Plane webhooks → OverSire cloud (oversire/cloud) → this Mac.

struct RelayConfig: Codable {
    var enabled = false
    var workerURL = ""
    var deviceID = ""            // from /v1/whoami; the cloud owns the device tokens
    var reconcileInterval: TimeInterval?
    var hookRoute: String?       // from /v1/whoami; nil on a single-tenant relay

    var hookURLs: HookURLs { HookURLs(worker: workerURL, route: hookRoute) }
}

/// The webhook URLs of this cloud. An account has a hook route. The old single-tenant relay has none.
struct HookURLs: Equatable {
    let worker: String
    let route: String?

    var github: String { route.map { "\(worker)/hooks/github/\($0)" } ?? oldGitHub }
    var oldGitHub: String { "\(worker)/webhook" }
    func plane(_ slug: String) -> String { route.map { "\(worker)/hooks/plane/\($0).\(slug)" } ?? oldPlane(slug) }
    func oldPlane(_ slug: String) -> String { "\(worker)/plane/\(slug)" }
}

var RELAY = RelayConfig()
// v3 is a Cat Eye relay that a migrated user deployed. It has no /v1/whoami.
let CLOUD_MIN_VERSION = 3
let CLOUD_APPS: Set<String> = ["oversire-cloud", "cat-eye-relay"]
let RELAY_EVENTS = ["workflow_run", "workflow_job", "pull_request", "pull_request_review"]
let FREE_ROWS_PER_DAY = 100_000

private let secretPattern = try! NSRegularExpression(pattern: "\\b[0-9a-fA-F]{64}\\b")

// Hides device tokens and the webhook secret (32 random bytes as hex) in log text.
func maskSecrets(_ s: String) -> String {
    secretPattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "••••")
}

// Free plan: 100k rows written per day. Projects today's count to a full UTC day.
struct WriteQuota {
    let rowsToday: Int
    let now: Date

    var projected: Int {
        let secs = now.timeIntervalSince1970.truncatingRemainder(dividingBy: 86400)
        let frac = max(secs / 86400, 1.0 / 24)   // no wild projections in the first hour
        return Int(Double(rowsToday) / frac)
    }
    var fraction: Double { Double(projected) / Double(FREE_ROWS_PER_DAY) }
    var warn: Bool { fraction >= 0.7 }
}

// ─── Keychain ────────────────────────────────────────────────────────────────

final class SecretStore {
    static let deviceToken = "DEVICE_TOKEN"
    static let webhookSecret = "WEBHOOK_SECRET"
    let service: String

    init(service: String = "com.oversire.app.cloud") { self.service = service }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    func set(_ key: String, _ value: String) {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(key)
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    func delete(_ key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }

    func keys() -> [String] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecReturnAttributes as String: true,
                                kSecMatchLimit as String: kSecMatchLimitAll]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

// ─── Relay HTTP API ──────────────────────────────────────────────────────────

struct RelayDevice: Decodable {
    let id: String
    let name: String?
    let lastSeen: Double?
    let lag: Int
    let repos: [String]
    let orgs: [String]
    let connected: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, lastSeen, lag, repos, orgs, connected
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        lastSeen = try c.decodeIfPresent(Double.self, forKey: .lastSeen)
        lag = try c.decode(Int.self, forKey: .lag)
        repos = try c.decodeIfPresent([String].self, forKey: .repos) ?? []
        orgs = try c.decodeIfPresent([String].self, forKey: .orgs) ?? []
        connected = try c.decode(Bool.self, forKey: .connected)
    }
}

struct RelayHook: Decodable {
    let repo: String
    let hookId: Int?
    let lastDelivery: Double?
}

struct RelayPlaneHook: Decodable {
    let workspace: String
    let hookId: String?
    let lastDelivery: Double?
}

// Relay v2 had GitHub org hooks for GitHub Projects.
struct RelayOldOrgHook: Decodable {
    let org: String
    let hookId: Int?
}

struct RelayHealth: Decodable {
    let version: String?
    let retentionHours: Int
    let head: Int
    let events: Int
    let oldestAt: Double?
    let lastWebhookAt: Double?
    let rowsWrittenToday: Int
    let devices: [RelayDevice]
    let hooks: [RelayHook]
    let planeHooks: [RelayPlaneHook]
    let projectEventsToday: Int
    let oldOrgHooks: [RelayOldOrgHook]

    private enum CodingKeys: String, CodingKey {
        case version, retentionHours, head, events, oldestAt, lastWebhookAt, rowsWrittenToday
        case devices, hooks, planeHooks, projectEventsToday, orgHooks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        retentionHours = try c.decode(Int.self, forKey: .retentionHours)
        head = try c.decode(Int.self, forKey: .head)
        events = try c.decode(Int.self, forKey: .events)
        oldestAt = try c.decodeIfPresent(Double.self, forKey: .oldestAt)
        lastWebhookAt = try c.decodeIfPresent(Double.self, forKey: .lastWebhookAt)
        rowsWrittenToday = try c.decode(Int.self, forKey: .rowsWrittenToday)
        devices = try c.decode([RelayDevice].self, forKey: .devices)
        hooks = try c.decode([RelayHook].self, forKey: .hooks)
        planeHooks = try c.decodeIfPresent([RelayPlaneHook].self, forKey: .planeHooks) ?? []
        oldOrgHooks = try c.decodeIfPresent([RelayOldOrgHook].self, forKey: .orgHooks) ?? []
        projectEventsToday = try c.decodeIfPresent(Int.self, forKey: .projectEventsToday) ?? 0
    }
}

enum RelayFailure: Error, CustomStringConvertible, Equatable {
    /// refused: a 400, 402, 403, 409 or 422 with the text of the cloud.
    case notConfigured, unauthorized, http(Int), refused(Int, String), network(String), decode

    var description: String {
        switch self {
        case .notConfigured: return "Cloud is not set up"
        case .unauthorized: return "The cloud rejected the token"
        case .http(let c): return "Cloud answered HTTP \(c)"
        case .refused(_, let text): return text
        case .network(let m): return m
        case .decode: return "Unexpected cloud response"
        }
    }
}

/// Sends the answers of the question board through the hub. 409: no open question with the id. 410: the prompt expired.
struct RelayAnswers: RunnerAnswerSending {
    let api: @Sendable () -> RelayAPI

    func send(session: String, answer: RunnerAnswer) async throws -> AnswerResult {
        let api = api()
        return try Self.map(await Task.detached { api.answer(session: session, question: answer) }.value)
    }

    func send(session: String, permission: PermissionAnswer) async throws -> AnswerResult {
        let api = api()
        return try Self.map(await Task.detached { api.answer(session: session, permission: permission.id, allow: permission.allow) }.value)
    }

    static func map(_ r: Result<RelayAPI.OK, RelayFailure>) throws -> AnswerResult {
        switch r {
        case .success: return .sent
        case .failure(.http(409)): return .alreadyAnswered
        case .failure(.http(404)), .failure(.http(410)): return .gone
        case .failure(let e): throw ProviderError.transport(e.description)
        }
    }
}

// Blocking calls: use them off the main thread.
struct RelayAPI {
    let base: String
    let token: String?

    func send<T: Decodable>(_ method: String, _ path: String, body: [String: Any]? = nil,
                            as: T.Type = T.self) -> Result<T, RelayFailure> {
        exchange(method, path, body: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }, decoder: JSONDecoder())
    }

    /// A typed body. The answer may have ISO 8601 times.
    func send<B: Encodable, T: Decodable>(_ method: String, _ path: String, json: B, as: T.Type = T.self) -> Result<T, RelayFailure> {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(json) else { return .failure(.decode) }
        return exchange(method, path, body: data, decoder: DaemonClient.decoder)
    }

    /// The codes whose `{error}` text goes to the user.
    static let refusals: Set<Int> = [400, 402, 403, 409, 422]

    private func exchange<T: Decodable>(_ method: String, _ path: String, body: Data?, decoder: JSONDecoder) -> Result<T, RelayFailure> {
        guard let url = URL(string: base + path), !base.isEmpty else { return .failure(.notConfigured) }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        if let t = token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var result: Result<T, RelayFailure> = .failure(.network("No response"))
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err = err { result = .failure(.network(err.localizedDescription)); return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { result = .failure(Self.failure(code, data)); return }
            guard let data = data, let v = try? decoder.decode(T.self, from: data) else { result = .failure(.decode); return }
            result = .success(v)
        }.resume()
        sem.wait()
        return result
    }

    static func failure(_ code: Int, _ data: Data?) -> RelayFailure {
        struct Body: Decodable { let error: String }
        if code == 401 { return .unauthorized }
        if refusals.contains(code), let data, let text = try? JSONDecoder().decode(Body.self, from: data).error, !text.isEmpty {
            return .refused(code, text)
        }
        return .http(code)
    }

    struct OK: Decodable {}
    struct Discovery: Decodable { let app: String; let version: String? }
    struct Secret: Decodable { let secret: String }
    struct PairingCode: Decodable { let code: String }

    /// A pairing code of the runner role, for a runner on this Mac.
    func runnerCode() -> Result<PairingCode, RelayFailure> { send("POST", "/v1/pairing") }
    /// A pairing code of the reporter role, for the home daemon.
    func reporterCode() -> Result<PairingCode, RelayFailure> { send("POST", "/v1/pairing", json: ["role": "reporter"]) }
    /// The hub sends the answer to the runner as a work order.
    func answer(session: String, permission: String, allow: Bool) -> Result<OK, RelayFailure> {
        send("POST", "/v1/runner-sessions/\(Self.pathID(session))/permission", body: ["permission": permission, "allow": allow])
    }
    /// The hub sends the answer to the runner as a work order. It waits 60 min for an offline runner.
    func answer(session: String, question: RunnerAnswer) -> Result<OK, RelayFailure> {
        let body = (try? JSONEncoder().encode(question)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return send("POST", "/v1/runner-sessions/\(Self.pathID(session))/answer", body: body)
    }
    static func pathID(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? id }

    func discover() -> Discovery? {
        guard case .success(let d) = send("GET", "/", as: Discovery.self), CLOUD_APPS.contains(d.app) else { return nil }
        return d
    }
    func whoami() -> Result<WhoAmI, RelayFailure> { send("GET", "/v1/whoami") }
    func health() -> Result<RelayHealth, RelayFailure> { send("GET", "/v1/health") }
    func events(after: Int) -> Result<CloudEventsPage, RelayFailure> { send("GET", "/v1/events?after=\(after)&limit=500") }
    func ack(_ seq: Int) -> Bool { (try? send("POST", "/v1/ack", body: ["seq": seq], as: OK.self).get()) != nil }
    func registerSelf(name: String, repos: [String], orgs: [String] = []) -> Result<OK, RelayFailure> {
        send("PUT", "/v1/devices/self", body: ["name": name, "repos": repos, "orgs": orgs])
    }
    func removeDevice(_ id: String) -> Bool { (try? send("DELETE", "/v1/devices/\(id)", as: OK.self).get()) != nil }
    func setRetention(hours: Int) -> Result<OK, RelayFailure> { send("PUT", "/v1/config", body: ["retentionHours": hours]) }
    func webhookSecret() -> String? { try? send("GET", "/v1/webhook-secret", as: Secret.self).get().secret }
    func putHook(repo: String, id: Int) -> Bool { (try? send("PUT", "/v1/hooks/\(repo)", body: ["hookId": id], as: OK.self).get()) != nil }
    func deleteHook(repo: String) -> Bool { (try? send("DELETE", "/v1/hooks/\(repo)", as: OK.self).get()) != nil }
    func putPlaneHook(workspace: String, id: String, secret: String) -> Bool {
        (try? send("PUT", "/v1/plane-hooks/\(workspace)", body: ["hookId": id, "secret": secret], as: OK.self).get()) != nil
    }
    func deletePlaneHook(workspace: String) -> Bool { (try? send("DELETE", "/v1/plane-hooks/\(workspace)", as: OK.self).get()) != nil }
}

// ─── Cloud alerts ────────────────────────────────────────────────────────────

/// The alert routes of the cloud (alerts.json). Blocking calls: use them off the main thread.
protocol AlertsAPI: Sendable {
    func alerts() -> Result<AlertsState, RelayFailure>
    func setAlerts(_ p: AlertSettingsPatch) -> Result<AlertsState, RelayFailure>
    func addAlertChannel(_ a: AlertChannelAdd) -> Result<AlertChannel, RelayFailure>
    func removeAlertChannel(_ id: String) -> Result<RelayAPI.OK, RelayFailure>
    func testAlertChannel(_ id: String) -> Result<AlertTestResult, RelayFailure>
    func testAlertTarget(_ t: AlertChannelTest) -> Result<AlertTestResult, RelayFailure>
    func alertHistory(days: Int) -> Result<AlertHistoryPage, RelayFailure>
    /// POST /v1/pairing {role: reporter}.
    func reporterCode() -> Result<RelayAPI.PairingCode, RelayFailure>
}

extension RelayAPI: AlertsAPI {
    func alerts() -> Result<AlertsState, RelayFailure> { exchange("GET", "/v1/alerts", body: nil, decoder: DaemonClient.decoder) }
    func setAlerts(_ p: AlertSettingsPatch) -> Result<AlertsState, RelayFailure> { send("PUT", "/v1/alerts/settings", json: p) }
    func addAlertChannel(_ a: AlertChannelAdd) -> Result<AlertChannel, RelayFailure> { send("POST", "/v1/alerts/channels", json: a) }
    func removeAlertChannel(_ id: String) -> Result<OK, RelayFailure> { send("DELETE", "/v1/alerts/channels/\(Self.pathID(id))") }
    func testAlertChannel(_ id: String) -> Result<AlertTestResult, RelayFailure> {
        exchange("POST", "/v1/alerts/channels/\(Self.pathID(id))/test", body: nil, decoder: DaemonClient.decoder)
    }
    func testAlertTarget(_ t: AlertChannelTest) -> Result<AlertTestResult, RelayFailure> { send("POST", "/v1/alerts/channels/test", json: t) }
    func alertHistory(days: Int) -> Result<AlertHistoryPage, RelayFailure> {
        exchange("GET", "/v1/alerts/history?days=\(min(max(days, 1), 7))", body: nil, decoder: DaemonClient.decoder)
    }
}

// ─── Webhooks on GitHub ──────────────────────────────────────────────────────

enum HookStatus {
    case unknown
    case live(String)          // detail, e.g. "200 · 2m ago"
    case waiting               // hook exists, no delivery yet
    case pollingOnly(String)   // no admin access to the repo
    case error(String)

    var isDone: Bool {
        switch self {
        case .live, .waiting, .pollingOnly: return true
        default: return false
        }
    }
}

// The webhook health of the tracked repos. Repair installs the missing and failed hooks. A polling-only
// repo is missing, but Repair cannot fix it: it needs an admin.
struct HookHealth {
    private(set) var live: [String] = [], missing: [String] = [], failed: [String] = [], pollingOnly: [String] = []

    init(repos: [String], statuses: [String: HookStatus]) {
        for r in repos {
            switch statuses[r] {
            case .live?, .waiting?: live.append(r)
            case .error?: failed.append(r)
            case .pollingOnly?: pollingOnly.append(r)
            default: missing.append(r)
            }
        }
    }

    var repair: [String] { missing + failed }
    var counts: HealthCounts {
        HealthCounts([.init(count: live.count, kind: .ok, word: "live"), .init(count: missing.count + pollingOnly.count, kind: .warning, word: "missing"),
                      .init(count: failed.count, kind: .failure, word: "failed")])
    }
}

final class HookManager {
    private let lock = NSLock()
    private var _statuses: [String: HookStatus] = [:]
    var statuses: [String: HookStatus] { lock.lock(); defer { lock.unlock() }; return _statuses }

    func setStatus(_ repo: String, _ s: HookStatus) { lock.lock(); _statuses[repo] = s; lock.unlock() }

    struct GHHook: Decodable { let id: Int; let url: String? }
    struct Delivery: Decodable { let status_code: Int; let delivered_at: String }

    private func gh(_ args: [String], body: [String: Any]? = nil) -> CommandOutput? {
        let input = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return try? ghRun(args + (input != nil ? ["--input", "-"] : []), input: input)
    }

    private func denied(_ r: CommandOutput) -> Bool {
        let e = r.stderr.lowercased()
        return e.contains("http 404") || e.contains("http 403") || e.contains("not found") || e.contains("must have admin")
    }

    enum Lookup { case found(Int), missing, failed(HookStatus) }

    /// The first hook at one of `urls`.
    func find(repo: String, urls: [String]) -> Lookup {
        guard let r = gh(["api", "repos/\(repo)/hooks?per_page=100", "--jq", "[.[] | {id, url: .config.url}]"]) else {
            return .failed(.error("gh failed to start"))
        }
        if !r.ok { return .failed(denied(r) ? .pollingOnly("No admin access") : .error(String(r.stderr.prefix(80)))) }
        let hooks = (try? JSONDecoder().decode([GHHook].self, from: r.stdout)) ?? []
        return urls.lazy.compactMap { u in hooks.first { $0.url == u } }.first.map { .found($0.id) } ?? .missing
    }

    // Creates or updates the hook of one repo, records it in the relay, and pings it.
    // A hook at the old URL moves to the new one.
    func ensure(repo: String, urls: HookURLs, secret: String, api: RelayAPI) -> HookStatus {
        let url = urls.github
        let body: [String: Any] = [
            "name": "web", "active": true, "events": RELAY_EVENTS,
            "config": ["url": url, "content_type": "json", "secret": secret, "insecure_ssl": "0"],
        ]
        let existing: Int?
        switch find(repo: repo, urls: [url, urls.oldGitHub]) {
        case .failed(let s): setStatus(repo, s); return s
        case .missing: existing = nil
        case .found(let id): existing = id
        }
        let res = existing.map { gh(["api", "-X", "PATCH", "repos/\(repo)/hooks/\($0)", "--jq", ".id"], body: body) }
            ?? gh(["api", "-X", "POST", "repos/\(repo)/hooks", "--jq", ".id"], body: body)
        guard let r = res else { return .error("gh failed to start") }
        guard r.ok, let id = Int(String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            let s: HookStatus = denied(r) ? .pollingOnly("No admin access") : .error(String(r.stderr.prefix(80)))
            setStatus(repo, s); return s
        }
        _ = api.putHook(repo: repo, id: id)
        _ = gh(["api", "-X", "POST", "repos/\(repo)/hooks/\(id)/pings"])
        setStatus(repo, .waiting)
        return .waiting
    }

    // Reads the last deliveries. 401 means the secrets do not match.
    func check(repo: String, urls: HookURLs) -> HookStatus {
        let id: Int
        switch find(repo: repo, urls: [urls.github, urls.oldGitHub]) {
        case .failed(let s): setStatus(repo, s); return s
        case .missing: setStatus(repo, .error("No hook")); return .error("No hook")
        case .found(let found): id = found
        }
        guard let r = gh(["api", "repos/\(repo)/hooks/\(id)/deliveries?per_page=5",
                          "--jq", "[.[] | {status_code, delivered_at}]"]), r.ok,
              let list = try? JSONDecoder().decode([Delivery].self, from: r.stdout) else {
            setStatus(repo, .waiting); return .waiting
        }
        guard let last = list.first else { setStatus(repo, .waiting); return .waiting }
        let ago = parseISO(last.delivered_at).map { relativeAgo($0) } ?? ""
        let s: HookStatus
        switch last.status_code {
        case 200..<300: s = .live("\(last.status_code) · \(ago)")
        case 401: s = .error("Secret mismatch (401) · \(ago)")
        default: s = .error("HTTP \(last.status_code) · \(ago)")
        }
        setStatus(repo, s)
        return s
    }

    func delete(repo: String, hookId: Int) -> Bool {
        let ok = gh(["api", "-X", "DELETE", "repos/\(repo)/hooks/\(hookId)"])?.ok == true
        lock.lock(); _statuses[repo] = nil; lock.unlock()
        return ok
    }

    static func planeKey(_ slug: String) -> String { "plane:\(slug)" }

    // Plane shows a webhook secret only when it creates the hook. A hook that the
    // relay has no secret for is deleted and created again. Needs a workspace admin.
    // A hook at the old URL is deleted, and one at the new URL is made.
    func ensurePlane(_ client: any WebhookManaging, urls: HookURLs, relayHookId: String?, api: RelayAPI) async -> HookStatus {
        let slug = client.account.id
        let key = HookManager.planeKey(slug)
        let url = urls.plane(slug)
        let existing: [WebhookRegistration]
        switch await Result(awaiting: { try await client.webhooks() }) {
        case .success(let list): existing = list.filter { [url, urls.oldPlane(slug)].contains($0.url.absoluteString) }
        case .failure(let e):
            let s = planeDenied(e) ? HookStatus.pollingOnly("Not a workspace admin") : .error(e.message)
            setStatus(key, s); return s
        }
        if let hook = existing.first(where: { $0.id == relayHookId }), hook.active, existing.count == 1, hook.url.absoluteString == url {
            setStatus(key, .waiting)
            return .waiting
        }
        for hook in existing { _ = await Result(awaiting: { try await client.unregister(hook.id) }) }
        guard let hookURL = URL(string: url) else { setStatus(key, .error("Bad URL")); return .error("Bad URL") }
        switch await Result(awaiting: { try await client.register(url: hookURL) }) {
        case .failure(let e):
            let s = planeDenied(e) ? HookStatus.pollingOnly("Not a workspace admin") : .error(e.message)
            setStatus(key, s); return s
        case .success(let made):
            guard api.putPlaneHook(workspace: slug, id: made.id, secret: made.secret ?? "") else {
                _ = await Result(awaiting: { try await client.unregister(made.id) })
                setStatus(key, .error("The relay did not save the secret")); return .error("The relay did not save the secret")
            }
            setStatus(key, .waiting)
            return .waiting
        }
    }

    // Plane has no delivery log in its API, so the relay gives the last delivery.
    func checkPlane(_ client: any WebhookManaging, urls: HookURLs, relayHook: RelayPlaneHook?) async -> HookStatus {
        let key = HookManager.planeKey(client.account.id)
        let candidates = [urls.plane(client.account.id), urls.oldPlane(client.account.id)]
        let s: HookStatus
        switch await Result(awaiting: { try await client.webhooks() }) {
        case .failure(let e):
            s = planeDenied(e) ? .pollingOnly("Not a workspace admin") : .error(e.message)
        case .success(let list):
            if let hook = candidates.lazy.compactMap({ u in list.first { $0.url.absoluteString == u } }).first {
                if !hook.active { s = .error("Off in Plane. Click Add to turn it on.") }
                else if relayHook?.hookId != hook.id { s = .error("The relay has no secret. Click Add.") }
                else if let at = relayHook?.lastDelivery { s = .live(relativeAgo(Date(timeIntervalSince1970: at / 1000))) }
                else { s = .waiting }
            } else {
                s = relayHook == nil ? .unknown : .error("No hook")
            }
        }
        setStatus(key, s)
        return s
    }

    func deletePlane(_ client: any WebhookManaging, hookId: String) async -> Bool {
        let ok = await Result(awaiting: { try await client.unregister(hookId) }).isSuccess
        lock.withLock { _statuses[HookManager.planeKey(client.account.id)] = nil }
        return ok
    }

    private func planeDenied(_ e: ProviderError) -> Bool { e == .forbidden || e == .unauthorized }
}

extension Result {
    var isSuccess: Bool { if case .success = self { return true }; return false }
}

func relativeAgo(_ d: Date) -> String {
    let s = Int(max(0, -d.timeIntervalSinceNow))
    if s < 60 { return "\(s)s ago" }
    if s < 3600 { return "\(s / 60)m ago" }
    if s < 86400 { return "\(s / 3600)h ago" }
    return "\(s / 86400)d ago"
}

// ─── Cloud setup: connect, hooks, retention, devices ─────────────────────────
// The cloud repo deploys the Worker and issues device tokens. This Mac only connects.

struct SetupState {
    var version: Int?
    var joined = false
    var joinError: String?
    var health: RelayHealth?

    var tooOld: Bool { version.map { $0 < CLOUD_MIN_VERSION } ?? false }
}

/// Why a connect to the cloud failed. The text never holds the credential.
struct CloudSetupFailure: Error, Equatable { let message: String }

final class CloudSetup {
    let secrets = SecretStore()
    let hooks = HookManager()
    private let work = DispatchQueue(label: "com.oversire.app.cloud.setup")

    // Main thread only.
    private(set) var log: [String] = []
    private(set) var busy: String?
    private(set) var state = SetupState()
    var onChange: (() -> Void)?
    var onLog: (() -> Void)?

    var api: RelayAPI { RelayAPI(base: RELAY.workerURL, token: secrets.get(SecretStore.deviceToken)) }

    // MARK: Plumbing

    func append(_ line: String) {
        let masked = maskSecrets(line)
        DispatchQueue.main.async {
            self.log.append(masked)
            if self.log.count > 500 { self.log.removeFirst(self.log.count - 500) }
            self.onLog?()
        }
    }

    /// Takes the one task slot. False when a task runs. Main thread only.
    func begin(_ title: String) -> Bool {
        guard busy == nil else { return false }
        busy = title
        onChange?()
        append("▸ \(title)")
        return true
    }

    /// Gives the task slot back.
    func end(_ title: String, ok: Bool) {
        append(ok ? "✓ \(title)" : "✗ \(title) failed")
        busy = nil
        onChange?()
    }

    // Runs one task at a time in the background. `body` returns false on failure.
    func perform(_ title: String, _ body: @escaping () async -> Bool, then: ((Bool) -> Void)? = nil) {
        guard busy == nil else { return }
        busy = title
        onChange?()
        append("▸ \(title)")
        Task {
            let ok = await body()
            self.append(ok ? "✓ \(title)" : "✗ \(title) failed")
            DispatchQueue.main.async {
                self.busy = nil
                self.onChange?()
                then?(ok)
            }
        }
    }

    // MARK: Inspect

    // Blocking.
    func inspect() -> SetupState {
        var s = SetupState()
        guard !RELAY.workerURL.isEmpty else { return s }
        s.version = api.discover().flatMap { Int($0.version ?? "") }
        switch api.health() {
        case .success(let h):
            s.joined = true; s.health = h
            // A migrated relay now has a hook route. Repair moves the hooks to the new URLs.
            if case .success(let w) = api.whoami(), w.hookRoute != onMain({ RELAY.hookRoute }) {
                onMain { RELAY.hookRoute = w.hookRoute; saveConfig() }
                append("The cloud has new webhook URLs. Click Repair to move the hooks.")
            }
        case .failure(let f): s.joinError = secrets.get(SecretStore.deviceToken) == nil ? nil : f.description
        }
        return s
    }

    // For --uishots: a state without the cloud.
    func seed(_ s: SetupState) { state = s }

    func refreshState(then: (() -> Void)? = nil) {
        work.async {
            let s = self.inspect()
            DispatchQueue.main.async { self.state = s; self.onChange?(); then?() }
        }
    }

    // MARK: Connect

    static func normalize(_ url: String) -> String? {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while u.hasSuffix("/") { u.removeLast() }
        if !u.contains("://") { u = "https://" + u }
        guard let c = URLComponents(string: u), c.scheme == "https", let h = c.host, !h.isEmpty else { return nil }
        return u
    }

    // Checks the URL and the token, then registers this Mac. `credential` is a pairing code or a device token.
    // A failure has its reason. The credential is in no message.
    func connect(url raw: String, credential: String) async -> Result<CloudLoginResult, CloudSetupFailure> {
        func fail(_ message: String) -> Result<CloudLoginResult, CloudSetupFailure> {
            append(message)
            return .failure(CloudSetupFailure(message: message))
        }
        guard let url = CloudSetup.normalize(raw), let base = URL(string: url) else { return fail("Enter an https URL") }
        let open = RelayAPI(base: url, token: nil)
        guard let d = open.discover() else { return fail("No OverSire cloud answers at \(url)") }
        guard Int(d.version ?? "") ?? 0 >= CLOUD_MIN_VERSION else { return fail("The cloud at \(url) is too old") }
        let pairing = CloudPairing(base: base, http: URLSessionTransport.noRedirects)
        var token = credential
        var role: DeviceRole?
        if let code = CloudPairing.code(credential) {
            switch await Result(awaiting: { try await pairing.pair(code: code, name: Host.current().localizedName ?? "Mac") }) {
            case .success(let r): token = r.token; role = r.role; append("Paired as device \(r.deviceId) (\(r.role.rawValue))")
            case .failure(.unauthorized): return fail("The pairing code is not valid or is too old. Get a new one in the console.")
            case .failure(let e): return fail("Pairing: \(e.message)")
            }
        }
        let api = RelayAPI(base: url, token: token)
        var id = onMain { RELAY.deviceID }
        var route: String?
        switch await Result(awaiting: { try await pairing.whoami(token: token) }) {
        case .success(let w): id = w.deviceId; route = w.hookRoute; role = role ?? w.role
        case .failure(.unauthorized): return fail("The cloud rejected the token")
        case .failure(let f):
            // A v3 relay has no whoami. Its health call still checks the token.
            if case .failure(let h) = api.health() { return fail(h.description) }
            if id.isEmpty { append("Device ID unknown (\(f.message)). Hooks of other Macs stay.") }
        }
        secrets.set(SecretStore.deviceToken, token)
        // The webhook secret of an account is not the one of the old relay.
        secrets.delete(SecretStore.webhookSecret)
        onMain { RELAY.workerURL = url; RELAY.deviceID = id; RELAY.hookRoute = route; RELAY.enabled = true; saveConfig() }
        if case .failure(let f) = api.registerSelf(name: Host.current().localizedName ?? "Mac", repos: onMain { REPOS }, orgs: trackedOrgs()) {
            return fail("Register this Mac: \(f.description)")
        }
        if let s = api.webhookSecret() { secrets.set(SecretStore.webhookSecret, s) }
        return .success(CloudLoginResult(url: url, device: id, role: role))
    }

    // Removes this Mac's token and settings. The hooks stay, because other Macs can use them.
    func disconnect() {
        secrets.delete(SecretStore.deviceToken)
        secrets.delete(SecretStore.webhookSecret)
        RELAY = RelayConfig()
        saveConfig()
        state = SetupState()
        onChange?()
    }

    // MARK: Hooks

    // Repos with a hook on the cloud. Nil until the first health read. Main thread only.
    private(set) var hookedRepos: Set<String>?

    func refreshHookedRepos(done: @escaping () -> Void) {
        let api = self.api
        work.async {
            guard case .success(let h) = api.health() else { return }
            let hooked = Set(h.hooks.filter { $0.hookId != nil }.map { $0.repo })
            DispatchQueue.main.async { self.hookedRepos = hooked; done() }
        }
    }

    // Repos that get no webhook events, so they still need the normal poll.
    func unhookedRepos(_ repos: [String]) -> [String] {
        Self.unhooked(repos, hooked: hookedRepos, statuses: hooks.statuses)
    }

    static func unhooked(_ repos: [String], hooked: Set<String>?, statuses: [String: HookStatus]) -> [String] {
        guard let hooked = hooked else { return [] }
        return repos.filter {
            switch statuses[$0] {
            case .pollingOnly?, .error?: return true
            case .live?, .waiting?: return false
            default: return !hooked.contains($0.lowercased())
            }
        }
    }

    // Set by the app. Called on the main thread.
    var planeClient: (String) -> (any WebhookManaging)? = { _ in nil }
    var trackedWorkspaces: () -> [String] = { [] }

    private func onMain<T>(_ f: () -> T) -> T { Thread.isMainThread ? f() : DispatchQueue.main.sync(execute: f) }

    // Plane workspaces register as "plane:<slug>". The cloud sends them to this Mac only.
    func trackedOrgs() -> [String] { onMain { trackedWorkspaces() }.map(HookManager.planeKey) }

    func registerRepos() {
        let api = self.api, repos = REPOS, orgs = trackedOrgs()
        work.async { _ = api.registerSelf(name: Host.current().localizedName ?? "Mac", repos: repos, orgs: orgs) }
    }

    func webhookSecret() -> String? {
        if let s = secrets.get(SecretStore.webhookSecret) { return s }
        let s = api.webhookSecret()
        if let s = s { secrets.set(SecretStore.webhookSecret, s) }
        return s
    }

    func installHooks(repos: [String]) -> Bool {
        guard let secret = webhookSecret() else { append("The webhook secret is not available"); return false }
        let api = self.api, urls = RELAY.hookURLs
        var ok = true
        for repo in repos {
            let s = hooks.ensure(repo: repo, urls: urls, secret: secret, api: api)
            append("\(repo): \(describe(s))")
            if case .error = s { ok = false }
            if case .pollingOnly = s {
                append("If you are an admin of \(repo), run in Terminal: gh auth refresh -s admin:repo_hook")
            }
        }
        return ok
    }

    func checkHooks(repos: [String]) {
        let urls = RELAY.hookURLs
        guard !urls.worker.isEmpty else { return }
        work.async {
            DispatchQueue.concurrentPerform(iterations: repos.count) { _ = self.hooks.check(repo: repos[$0], urls: urls) }
            DispatchQueue.main.async { self.onChange?() }
        }
    }

    func installPlaneHooks(_ slugs: [String]) async -> Bool {
        guard case .success(let h) = api.health() else { append("Cloud health check failed"); return false }
        let api = self.api, urls = RELAY.hookURLs
        var ok = true
        for slug in slugs {
            guard let client = await MainActor.run(body: { planeClient(slug) }) else { append("\(slug): no token"); ok = false; continue }
            let known = h.planeHooks.first { $0.workspace == slug }?.hookId
            let s = await hooks.ensurePlane(client, urls: urls, relayHookId: known, api: api)
            append("\(slug) (Plane): \(describe(s))")
            if case .error = s { ok = false }
            if case .pollingOnly = s { append("A Plane webhook needs a workspace admin. \(slug) stays on polling.") }
        }
        return ok
    }

    func checkPlaneHooks(_ slugs: [String]) {
        let urls = RELAY.hookURLs
        guard !urls.worker.isEmpty, !slugs.isEmpty else { return }
        let api = self.api
        let clients = slugs.compactMap { planeClient($0) }
        Task {
            let h = try? api.health().get()
            for c in clients {
                _ = await self.hooks.checkPlane(c, urls: urls, relayHook: h?.planeHooks.first { $0.workspace == c.account.id })
            }
            DispatchQueue.main.async { self.onChange?() }
        }
    }

    // Deletes Plane hooks of workspaces that no device tracks any more.
    func prunePlaneHooks(removed: [String]) {
        guard !removed.isEmpty, !RELAY.workerURL.isEmpty else { return }
        let api = self.api
        let clients = removed.compactMap { planeClient($0) }
        Task {
            guard case .success(let h) = api.health() else { return }
            let others = Set(h.devices.filter { $0.id != RELAY.deviceID }.flatMap { $0.orgs })
            for c in clients where !others.contains(HookManager.planeKey(c.account.id)) {
                guard let id = h.planeHooks.first(where: { $0.workspace == c.account.id })?.hookId else { continue }
                if await self.hooks.deletePlane(c, hookId: id) { _ = api.deletePlaneHook(workspace: c.account.id) }
            }
        }
    }

    // Before the token goes away: deletes the Plane hook of the workspace, also if other Macs use it.
    func removePlaneHook(_ slug: String) {
        guard !RELAY.workerURL.isEmpty, let client = planeClient(slug) else { return }
        let api = self.api
        Task {
            guard case .success(let h) = api.health(),
                  let id = h.planeHooks.first(where: { $0.workspace == slug })?.hookId else { return }
            if await self.hooks.deletePlane(client, hookId: id) { _ = api.deletePlaneHook(workspace: slug) }
        }
    }

    // Deletes the hooks of repos that no device tracks any more.
    // Without a device ID every device counts as another Mac, so nothing is deleted.
    func pruneHooks(removed: [String]) {
        guard !removed.isEmpty, !RELAY.workerURL.isEmpty else { return }
        let api = self.api
        work.async {
            guard case .success(let h) = api.health() else { return }
            let others = Set(h.devices.filter { $0.id != RELAY.deviceID }.flatMap { $0.repos })
            for repo in removed where !others.contains(repo.lowercased()) {
                guard let hook = h.hooks.first(where: { $0.repo == repo.lowercased() }), let id = hook.hookId else { continue }
                if self.hooks.delete(repo: repo, hookId: id) { _ = api.deleteHook(repo: repo) }
            }
        }
    }

    func setRetention(hours: Int) -> Bool {
        switch api.setRetention(hours: hours) {
        case .success: return true
        case .failure(let f): append(f.description); return false
        }
    }

    // The token of the device stays valid until the cloud deletes its DEVICE_<id> secret.
    func removeDevice(_ id: String) -> Bool { api.removeDevice(id) }

    func describe(_ s: HookStatus) -> String {
        switch s {
        case .unknown: return "not checked"
        case .live(let d): return "live (\(d))"
        case .waiting: return "installed, no delivery yet"
        case .pollingOnly(let d): return "polling only (\(d))"
        case .error(let d): return "error: \(d)"
        }
    }
}

// ─── Live client ─────────────────────────────────────────────────────────────
