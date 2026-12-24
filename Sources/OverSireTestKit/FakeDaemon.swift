import Foundation
import OverSireCore
import OverSireSync

/// An oversire daemon in memory: the REST routes of daemon.json and a WebSocket that pokes.
/// Set `token` to ask for a credential. Set `online` to false to refuse all calls.
public final class FakeDaemon: HTTPTransport, WebSocketConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var _info: DaemonInfo
    private var _group: Group?
    private var _sessions: [DaemonSession] = []
    private var _questions: [DaemonQuestion] = []
    private var _events: [ProviderEvent] = []
    private var _results: [String: DaemonAnswerResult] = [:]
    private var _given: [String: RunnerAnswer] = [:]
    private var _answered: Set<String> = []
    private var _answers: [(id: String, answer: RunnerAnswer)] = []
    private var _requests: [URLRequest] = []
    private var _acks: [Int] = []
    private var _issued = 0
    private var _online = true
    private var _sessionsError: ProviderError?
    private var _peers: [DaemonInfo] = []
    private var _hooks: [HarnessHooks] = []
    private var _hookSettings: HookSettings? = HookSettings(ciRedirect: true)
    private var _verifySettings: VerifyMachineSettings?
    private var _verifyPlacement: VerifyPlacement?
    private var _verifyLoad: VerifyLoad?
    private var _codes: Set<String> = []
    private var _pending: [JoinRequestFrame] = []
    private var _decisions: [(id: String, approve: Bool)] = []
    private var _asked: JoinPending?
    private var _joined: JoinResult?
    private var _update: DaemonUpdate?
    private var _leases: [String: Lease] = [:]
    private var _storeDown = false
    private var _cloudHandover: CloudHandoverAnswer?
    private var _leaseCallers: ((String) -> Bool)?
    private var _models: [String: AgentModels] = [:]
    private var _runtimeAgents: [String: RuntimeAgentsPage] = [:]
    private var _runtimeModels: [String: AgentModels] = [:]
    private var _rows: [Event] = []
    private var _links: [String: String] = [:]
    private var _watches: [CIWatch] = []
    private var _secrets: [String: (value: String, at: Date)] = [:]   // "scope/agent/key"
    private var _agentAccounts: AgentAccountsPage?
    private var _pace: PacePage?
    private var _agentAckRequests: [AgentAccountAckRequest] = []
    private var _agentList: AgentList?
    private var _conductRuns: [ConductRun]? = []
    private var _conductPreview: ConductPreview?
    private var _agentDefs: [String: AgentDef]?
    private var _accountDefs: [String: AgentAccountDef] = [:]
    private var _agentCheck: AgentAccountCheck?
    private var _agentTest: AgentTestResult?
    private var _agentImport: AgentAccountImportResult?
    private var _prices: PricesPage?
    private var _usage: (UsageQuery) -> TokenUsagePage? = { _ in nil }
    private var _usageStatus: (code: Int, text: String)?
    private var _usageQueries: [URLComponents] = []
    private var _agentTime: (AgentTimeQuery) -> AgentTimePage? = { _ in nil }
    private var _agentSpans: (AgentSpanQuery, Int?) -> AgentSpanPage? = { _, _ in nil }
    private var _timeQueries: [URLComponents] = []
    private var _timeTie: (AgentSpanTieRequest) -> AgentSpanTieResult? = { _ in nil }
    private var _timeTieRequests: [AgentSpanTieRequest] = []
    private var _priceConflicts = 0
    private var _approvals: ApprovalSettings?
    private var _approvalActivity: ApprovalActivity?
    private var sockets: [FakeDaemonSocket] = []

    /// The credential that a call must carry. nil: no check (loopback).
    public let token: String?
    /// The runtime routes: runtimes, workspaces, files and orders.
    public let runtime = FakeDaemonRuntimes()
    /// The runbook routes. Each change of a run pushes a runbookRun frame.
    public let runbooks: FakeRunbookEngine

    public init(info: DaemonInfo, group: Group? = nil, token: String? = nil) {
        _info = info
        _group = group
        self.token = token
        runbooks = FakeRunbookEngine(machine: info.machine)
        runbooks.observe { [weak self] r in self?.push(Self.frame(r)) }
    }

    /// The {"type":"runbookRun"} frame of a run.
    public static func frame(_ r: RunbookRun) -> String {
        struct Frame: Encodable { let type = "runbookRun"; let run: RunbookRun }
        return (try? encoder.encode(Frame(run: r))).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// A daemon on loopback with the fixture values of daemon-info/loopback.json.
    public convenience init(machine: String = "mba", group: Group? = nil, token: String? = nil) {
        self.init(info: DaemonInfo(machine: MachineName(rawValue: machine), version: "0.4.0", contract: 1, roles: ["serve"], runtimes: ["orca"],
                                   harnesses: [], group: group?.id, listen: .init(loopback: "127.0.0.1:7690")),
                  group: group, token: token)
    }

    private func with<T>(_ f: () throws -> T) rethrows -> T { try lock.withLock(f) }

    public var online: Bool { get { with { _online } } set { with { _online = newValue } } }
    /// True: the store routes answer 503.
    public var storeDown: Bool { get { with { _storeDown } } set { with { _storeDown = newValue } } }
    /// The answer of PUT /v1/cloud/account. nil gives 404, like an old daemon.
    public var cloudHandover: CloudHandoverAnswer? { get { with { _cloudHandover } } set { with { _cloudHandover = newValue } } }
    public var info: DaemonInfo { get { with { _info } } set { with { _info = newValue } } }
    public var group: Group? { get { with { _group } } set { with { _group = newValue } } }
    public var sessions: [DaemonSession] { get { with { _sessions } } set { with { _sessions = newValue } } }
    public var questions: [DaemonQuestion] { get { with { _questions } } set { with { _questions = newValue } } }
    /// The error of the next GET /v1/sessions calls.
    public var sessionsError: ProviderError? { get { with { _sessionsError } } set { with { _sessionsError = newValue } } }
    public var requests: [URLRequest] { with { _requests } }
    /// GET /v1/group/peers.
    public var peers: [DaemonInfo] { get { with { _peers } } set { with { _peers = newValue } } }
    /// GET /v1/hooks/install. POST sets the named ones to installed, DELETE to missing.
    public var hooks: [HarnessHooks] { get { with { _hooks } } set { with { _hooks = newValue } } }
    /// GET and PUT /v1/hooks/settings. nil: 404, as from an old daemon.
    public var hookSettings: HookSettings? { get { with { _hookSettings } } set { with { _hookSettings = newValue } } }
    /// GET and PUT /v1/verify/machine. nil gives 404, like an old daemon.
    public var verifySettings: VerifyMachineSettings? { get { with { _verifySettings } } set { with { _verifySettings = newValue } } }
    /// GET and PUT /v1/verify/placement. nil gives 404, like an old daemon.
    public var verifyPlacement: VerifyPlacement? { get { with { _verifyPlacement } } set { with { _verifyPlacement = newValue } } }
    /// GET /v1/verify/load. nil gives 404, like an old daemon.
    public var verifyLoad: VerifyLoad? { get { with { _verifyLoad } } set { with { _verifyLoad = newValue } } }
    /// The codes that POST /v1/group/join and POST /v1/group/enter accept. A code works once.
    public var codes: Set<String> { get { with { _codes } } set { with { _codes = newValue } } }
    /// The agent secrets, as "scope/agent/key" to the value. Only a test reads a value.
    public var secrets: [String: String] { with { _secrets.mapValues(\.value) } }
    /// GET /v1/group/requests.
    public var pending: [JoinRequestFrame] { get { with { _pending } } set { with { _pending = newValue } } }
    /// The answer of POST /v1/group/ask. nil: 502, the host does not answer.
    public var asked: JoinPending? { get { with { _asked } } set { with { _asked = newValue } } }
    /// The answer of POST /v1/group/join for a valid code. Default: the group with a credential for the app.
    public var joined: JoinResult? { get { with { _joined } } set { with { _joined = newValue } } }
    /// The answer of POST /v1/update. nil: 404, as from a CLI before 0.2.2.
    public var update: DaemonUpdate? { get { with { _update } } set { with { _update = newValue } } }
    /// The leases of /v1/leases/{name}, as on a home daemon. The lease routes answer 409 when this daemon is not home.
    public var leases: [String: Lease] { get { with { _leases } } set { with { _leases = newValue } } }
    /// The devices that may ask for a lease (OVERSIRE-1022). The rule gets the `holder` of the POST body.
    /// nil: each device may ask, as on an old daemon. A POST of another device answers 403 with `home`.
    public var leaseCallers: ((String) -> Bool)? { get { with { _leaseCallers } } set { with { _leaseCallers = newValue } } }
    /// GET /v1/agents/{agent}/models, by agent. A missing agent gives 404.
    public var models: [String: AgentModels] { get { with { _models } } set { with { _models = newValue } } }
    /// GET /v1/runtimes/{id}/agents (OVERSIRE-1075), by runtime. A missing runtime gives 404.
    public var runtimeAgents: [String: RuntimeAgentsPage] { get { with { _runtimeAgents } } set { with { _runtimeAgents = newValue } } }
    /// GET /v1/runtimes/{id}/agents/{agent}/models, by "runtime/agent". A missing pair gives 404.
    public var runtimeModels: [String: AgentModels] { get { with { _runtimeModels } } set { with { _runtimeModels = newValue } } }
    /// GET /v1/agent-accounts. nil gives 404, like an old home.
    public var agentAccounts: AgentAccountsPage? { get { with { _agentAccounts } } set { with { _agentAccounts = newValue } } }
    /// GET /v1/pace. nil gives 404, like an old home.
    public var pace: PacePage? { get { with { _pace } } set { with { _pace = newValue } } }
    /// GET /v1/agents. nil gives 404, like a daemon with no feature agent-defs.
    public var agentList: AgentList? { get { with { _agentList } } set { with { _agentList = newValue } } }
    /// The conductor runs of a home: GET /v1/runs[?open=1], GET /v1/runs/{id} and the routes that pause, resume and stop.
    /// nil gives 404, like an old home.
    public var conductRuns: [ConductRun]? { get { with { _conductRuns } } set { with { _conductRuns = newValue } } }
    /// The answer of POST /v1/runs with a dry run. nil gives 404, like an old home.
    public var conductPreview: ConductPreview? { get { with { _conductPreview } } set { with { _conductPreview = newValue } } }
    /// The agents of a home with feature agent-defs (with the record `*`). Set it to serve GET, PUT and DELETE
    /// /v1/agents[/{name}], the PUT and DELETE of /v1/agent-accounts/{id}, and `defined` in GET /v1/agent-accounts.
    /// nil: GET /v1/agents gives `agentList`. A put stamps `updatedAt` with `now` and adds an event row, as home does.
    public var agentDefs: [AgentDef]? {
        get { with { _agentDefs.map { $0.values.sorted { $0.name < $1.name } } } }
        set { with { _agentDefs = newValue.map { Dictionary($0.map { ($0.name, $0) }, uniquingKeysWith: { _, b in b }) } } }
    }
    /// The defined accounts of the home. They serve only when `agentDefs` is set.
    public var accountDefs: [AgentAccountDef] {
        get { with { _accountDefs.values.sorted { $0.id < $1.id } } }
        set { with { _accountDefs = Dictionary(newValue.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b }) } }
    }
    /// The answer of POST /v1/agent-accounts/{id}/check. nil gives 404.
    public var agentCheck: AgentAccountCheck? { get { with { _agentCheck } } set { with { _agentCheck = newValue } } }
    /// The answer of POST /v1/agents/{name}/test. nil gives 404.
    public var agentTest: AgentTestResult? { get { with { _agentTest } } set { with { _agentTest = newValue } } }
    /// The answer of POST /v1/agent-accounts/import. nil gives 404.
    public var agentImport: AgentAccountImportResult? { get { with { _agentImport } } set { with { _agentImport = newValue } } }
    /// GET /v1/prices, the card routes and the price routes of the accounts. nil gives 404, like a home with no feature prices.
    public var prices: PricesPage? { get { with { _prices } } set { with { _prices = newValue } } }
    /// GET /v1/usage. The closure gets the parsed query. nil gives 404, like an old daemon.
    public var usage: (UsageQuery) -> TokenUsagePage? { get { with { _usage } } set { with { _usage = newValue } } }
    /// A forced status for GET /v1/usage, for example a 400 or a 503 with its text.
    public var usageStatus: (code: Int, text: String)? { get { with { _usageStatus } } set { with { _usageStatus = newValue } } }
    /// The query of each GET /v1/usage call.
    public var usageQueries: [URLComponents] { with { _usageQueries } }
    /// GET /v1/items/{key}/time. nil gives 404, like an old daemon.
    public var agentTime: (AgentTimeQuery) -> AgentTimePage? { get { with { _agentTime } } set { with { _agentTime = newValue } } }
    /// GET /v1/items/{key}/spans with the seq `after`. nil gives 404, like an old daemon.
    public var agentSpans: (AgentSpanQuery, Int?) -> AgentSpanPage? { get { with { _agentSpans } } set { with { _agentSpans = newValue } } }
    /// The query of each time or spans call.
    public var timeQueries: [URLComponents] { with { _timeQueries } }
    /// POST /v1/spans/ties. nil gives 404 with no JSON, like an old daemon.
    public var timeTie: (AgentSpanTieRequest) -> AgentSpanTieResult? { get { with { _timeTie } } set { with { _timeTie = newValue } } }
    /// The bodies of POST /v1/spans/ties.
    public var timeTieRequests: [AgentSpanTieRequest] { with { _timeTieRequests } }
    /// The next puts of a card or an account price answer 409.
    public var priceConflicts: Int { get { with { _priceConflicts } } set { with { _priceConflicts = newValue } } }
    /// The bodies of POST /v1/agent-accounts/ack.
    public var agentAckRequests: [AgentAccountAckRequest] { with { _agentAckRequests } }
    /// GET and PUT /v1/approvals/settings. nil gives 404, like an old daemon. A PUT needs the current revision, else 409.
    public var approvals: ApprovalSettings? { get { with { _approvals } } set { with { _approvals = newValue } } }
    /// GET /v1/approvals/activity. nil: an empty answer when `approvals` is set.
    public var approvalActivity: ApprovalActivity? { get { with { _approvalActivity } } set { with { _approvalActivity = newValue } } }
    /// The time of the lease routes.
    public var now: @Sendable () -> Date = Date.init
    /// POST /v1/group/requests/{id}/approve and deny calls.
    public var decisions: [(id: String, approve: Bool)] { with { _decisions } }
    /// The body of each call, as a JSON object.
    public func body(of call: String) -> [String: Any]? {
        requests.last { "\($0.httpMethod ?? "GET") \($0.url!.path)" == call }
            .flatMap { $0.httpBody }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    /// "<METHOD> <path>" of each call.
    public var calls: [String] { requests.map { "\($0.httpMethod ?? "GET") \($0.url!.path)" } }
    public var answers: [(id: String, answer: RunnerAnswer)] { with { _answers } }
    public var acks: [Int] { with { _acks } }
    /// POST /v1/group/devices calls.
    public var issued: Int { with { _issued } }

    /// The answer of POST /v1/questions/{id}/answer. Default: sent.
    public func result(_ id: String, _ r: DaemonAnswerResult) { with { _results[id] = r } }
    public func given(_ id: String, _ a: RunnerAnswer) { with { _given[id] = a } }

    /// Appends an event to the log and pokes the sockets.
    public func emit(_ e: ProviderEvent) {
        with { _events.append(e) }
        push(#"{"type":"poke"}"#)
    }

    /// The rows of the events table, in seq order.
    public var rows: [Event] { with { _rows } }
    /// Item → parent, from POST /v1/events/links.
    public var itemLinks: [String: String] { with { _links } }

    /// The daemon sends this after a roster change.
    public func groupChanged() { push(#"{"type":"group"}"#) }

    /// Sets the CI watches. GET /v1/ci/watches answers them.
    public func setWatches(_ w: [CIWatch]) { with { _watches = w } }

    /// Sets the CI watches and pushes the {"type":"ci"} frame with the full list.
    public func pushWatches(_ w: [CIWatch]) {
        setWatches(w)
        push((try? Self.encoder.encode(CIFrame(watches: w))).map { String(decoding: $0, as: UTF8.self) } ?? "")
    }

    public func push(_ frame: String) { with { sockets }.forEach { $0.push(frame) } }

    // MARK: WebSocketConnecting

    public func connect(_ request: URLRequest) async throws -> any WebSocketConnection {
        try with {
            _requests.append(request)
            guard _online else { throw ProviderError.transport("connection refused") }
            guard authorized(request) else { throw ProviderError.unauthorized }
            let s = FakeDaemonSocket()
            sockets.append(s)
            return s
        }
    }

    // MARK: HTTPTransport

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let parts = (c?.percentEncodedPath ?? url.path).split(separator: "/").map(String.init).map { $0.removingPercentEncoding ?? $0 }
        var (status, body): (Int, Data) = try with {
            _requests.append(request)
            guard _online else { throw ProviderError.transport("connection refused") }
            guard authorized(request) else { return (401, Data(#"{"error":"unauthorized"}"#.utf8)) }
            if parts.starts(with: ["v1", "runbook-runs"]) { return (0, Data()) }
            let method = request.httpMethod ?? "GET"
            if let r = try defsRoute(method, parts, body: request.httpBody, agent: request.value(forHTTPHeaderField: DaemonClient.agentHeader)) { return r }
            return try route(method, url, body: request.httpBody)
        }
        // Out of the lock: a change of a run pushes a frame.
        if status == 0 {
            (status, body) = runbooks.route(request.httpMethod ?? "GET", parts, query: c?.queryItems ?? [], body: request.httpBody) ?? (404, Data())
        }
        return (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!)
    }

    private func authorized(_ r: URLRequest) -> Bool {
        guard let token else { return true }
        return r.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)"
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = .sortedKeys
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private func ok<T: Encodable>(_ v: T) throws -> (Int, Data) { (200, try Self.encoder.encode(v)) }
    private var missing: (Int, Data) { (404, Data(#"{"error":"not_found"}"#.utf8)) }
    private var conflict: (Int, Data) { (409, Data(#"{"error":"The record changed. Read it again."}"#.utf8)) }

    // Runs under the lock.
    private func route(_ method: String, _ url: URL, body: Data?) throws -> (Int, Data) {
        // Split the escaped path: an id can hold an escaped "/".
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        let parts = path.split(separator: "/").map(String.init).map { $0.removingPercentEncoding ?? $0 }
        switch (method, parts) {
        case ("GET", ["v1", "whoami"]): return try ok(_info)
        case ("GET", ["v1", "health"]): return (200, Data(#"{"ok":true}"#.utf8))
        case ("GET", ["v1", "ci", "watches"]): return try ok(_watches)
        case ("PUT", let p) where p.count == 5 && p[1] == "agent-secrets":
            let v = try Self.decoder.decode(AgentSecretSet.self, from: body ?? Data())
            _secrets[p[2...].joined(separator: "/")] = (v.value, Date())
            return (204, Data())
        case ("DELETE", let p) where p.count == 5 && p[1] == "agent-secrets":
            _secrets[p[2...].joined(separator: "/")] = nil
            return (204, Data())
        case ("GET", ["v1", "agent-secrets"]):
            let keys = _secrets.keys.sorted().map { k in
                let f = k.split(separator: "/", maxSplits: 2).map(String.init)
                return AgentSecretKey(scope: f[0], agent: f[1], key: f[2], setAt: _secrets[k]!.at)
            }
            return try ok(AgentSecretList(secrets: keys))
        case ("GET", ["v1", "agent-accounts"]): return try _agentAccounts.map(ok) ?? missing
        case ("GET", ["v1", "pace"]): return try _pace.map(ok) ?? missing
        case ("PUT", ["v1", "pace", "settings"]): return try putPace(body)
        case ("GET", ["v1", "agents"]): return try _agentList.map(ok) ?? missing
        case (_, let p) where p.count >= 2 && p[1] == "runs": return try runsRoute(method, p, url: url, body: body)
        case ("GET", ["v1", "prices"]): return try _prices.map(ok) ?? missing
        case ("GET", ["v1", "usage"]): return try usageRoute(url)
        case (_, let p) where p.count == 4 && p[1] == "prices" && p[2] == "cards": return try priceCard(method, p[3], url, body: body)
        case (_, let p) where p.count == 4 && p[1] == "agent-accounts" && p[3] == "price": return try priceAccount(method, p[2], body: body)
        case ("POST", ["v1", "agent-accounts", "import"]): return try _agentImport.map(ok) ?? missing
        case ("POST", let p) where p.count == 4 && p[1] == "agent-accounts" && p[3] == "check": return try _agentCheck.map(ok) ?? missing
        case ("POST", let p) where p.count == 4 && p[1] == "agents" && p[3] == "test": return try _agentTest.map(ok) ?? missing
        case ("POST", ["v1", "agent-accounts", "ack"]):
            guard _agentAccounts != nil else { return missing }
            return try ackAgentAccounts(try DaemonClient.decode(body ?? Data()))
        case ("PUT", ["v1", "agent-accounts", "levels"]):
            guard _agentAccounts != nil else { return missing }
            let l = try DaemonClient.decode(body ?? Data()) as AgentLimitLevels
            guard l.warnAt < l.highAt else { return (400, Data(#"{"error":"warnAt must be below highAt"}"#.utf8)) }
            _agentAccounts?.levels = AgentLimitLevels(warnAt: l.warnAt, highAt: l.highAt)
            return try ok(_agentAccounts!.levels)
        case ("GET", ["v1", "approvals", "settings"]): return try _approvals.map(ok) ?? missing
        case ("PUT", ["v1", "approvals", "settings"]): return try putApprovals(body)
        case ("GET", ["v1", "approvals", "activity"]):
            guard _approvals != nil else { return missing }
            return try ok(_approvalActivity ?? ApprovalActivity(since: now(), counts: [:], answered: 0, recent: []))
        case ("POST", let p) where p.count == 4 && p[1] == "questions" && p[3] == "hold":
            guard let i = _questions.firstIndex(where: { $0.id.rawValue == p[2] }) else { return missing }
            let old = _questions[i].keepGoing
            let plan = KeepGoingPlan(state: .held, reply: old?.reply, inRow: old?.inRow, limit: old?.limit, reason: .held)
            _questions[i].keepGoing = plan
            return try ok(plan)
        case ("PUT", let p) where p.count == 4 && p[1] == "sessions" && p[3] == "keep-going":
            guard let i = _sessions.firstIndex(where: { $0.id == p[2] }) else { return missing }
            let on = try Self.decoder.decode(KeepGoingSwitch.self, from: body ?? Data()).on
            var auto = _sessions[i].auto ?? DaemonSession.Auto(keepGoing: on, allowed: 0, answered: 0, inRow: 0)
            auto.keepGoing = on
            _sessions[i].auto = auto
            return try ok(auto)
        case ("POST", ["v1", "update"]):
            if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "hint" && $0.value == "1" }) == true {
                return (202, Data(#"{"ok":true}"#.utf8))
            }
            guard let u = _update else { return missing }
            return try ok(u)
        case ("GET", ["v1", "sessions"]):
            if let e = _sessionsError { throw e }
            let (n, bad) = Self.sessionSchema(url)
            if let bad { return (400, try JSONSerialization.data(withJSONObject: ["error": bad])) }
            return try ok(DaemonSessionsPage(sessions: _sessions.map { Self.forSchema($0, n) }))
        case ("GET", let p) where p.count == 3 && p[1] == "sessions":
            let (n, bad) = Self.sessionSchema(url)
            if let bad { return (400, try JSONSerialization.data(withJSONObject: ["error": bad])) }
            return try _sessions.first { $0.id == p[2] }.map { try ok(Self.forSchema($0, n)) } ?? missing
        case ("POST", let p) where p.count == 4 && p[1] == "sessions" && p[3] == "resume":
            guard let i = _sessions.firstIndex(where: { $0.id == p[2] }) else { return missing }
            guard _sessions[i].state == .limited else { return (409, Data(#"{"error":"the session is not limited"}"#.utf8)) }
            struct ResumeBody: Decodable { let at: Date? }
            let req = try? Self.decoder.decode(ResumeBody.self, from: body ?? Data())
            var l = _sessions[i].limit ?? DaemonSession.Limit(resume: .planned, inRow: 0, cap: 3)
            l.resume = .planned
            l.resumeAt = req?.at ?? now()
            _sessions[i].limit = l
            return try ok(_sessions[i])
        case ("GET", ["v1", "questions"]): return try ok(DaemonQuestionsPage(questions: _questions))
        case ("POST", let p) where p.count == 4 && p[1] == "questions" && p[3] == "answer":
            let a = try Self.decoder.decode(RunnerAnswer.self, from: body ?? Data())
            _answers.append((p[2], a))
            let open = _questions.contains { $0.id.rawValue == p[2] }
            let r = _results[p[2]] ?? DaemonAnswerResult(result: open ? .sent : _answered.contains(p[2]) ? .alreadyAnswered : .gone)
            if r.result == .sent {
                _questions.removeAll { $0.id.rawValue == p[2] }
                _answered.insert(p[2])
            }
            return try ok(r)
        case ("GET", let p) where p.count == 4 && p[1] == "questions" && p[3] == "given":
            struct Given: Encodable { let answer: RunnerAnswer? }
            return try ok(Given(answer: _given[p[2]]))
        case ("GET", ["v1", "group"]): return try _group.map(ok) ?? missing
        case ("POST", ["v1", "group", "devices"]):
            _issued += 1
            return try ok(DeviceCredential(deviceId: "APP\(_issued)", token: "osd1.APP\(_issued).secret"))
        case ("GET", ["v1", "group", "peers"]): return try ok(_peers)
        case ("POST", ["v1", "group", "invites"]):
            let code = "K7Q2-M9XD"
            _codes.insert(code)
            return try ok(GroupInvite(code: code, via: _info.machine, expiresAt: Date().addingTimeInterval(600)))
        case ("POST", ["v1", "group", "enter"]):
            let d = try JSONSerialization.jsonObject(with: body ?? Data()) as? [String: String] ?? [:]
            guard let code = d["code"], _codes.remove(code) != nil else { return (502, Data(#"{"error":"group: the code is not valid or was used"}"#.utf8)) }
            return try _group.map(ok) ?? missing
        case ("POST", ["v1", "group", "ask"]):
            guard let p = _asked else { return (502, Data(#"{"error":"ask: the host does not answer"}"#.utf8)) }
            return try ok(p)
        case ("POST", ["v1", "group", "join"]):
            let r = try Self.decoder.decode(JoinRequest.self, from: body ?? Data())
            guard let code = r.code, _codes.remove(code) != nil else { return (403, Data(#"{"error":"group: the code is not valid or was used"}"#.utf8)) }
            guard let g = _group else { return (409, Data(#"{"error":"group: this machine has no group"}"#.utf8)) }
            _issued += 1
            return try ok(_joined ?? JoinResult(group: g, credential: DeviceCredential(deviceId: "APP\(_issued)", token: "osd1.APP\(_issued).secret")))
        case ("GET", ["v1", "group", "requests"]): return try ok(_pending)
        case ("POST", let p) where p.count == 5 && p[1] == "group" && p[2] == "requests" && ["approve", "deny"].contains(p[4]):
            guard _pending.contains(where: { $0.request == p[3] }) else { return missing }
            _pending.removeAll { $0.request == p[3] }
            _decisions.append((p[3], p[4] == "approve"))
            return (200, Data(#"{"ok":true}"#.utf8))
        case ("POST", ["v1", "group", "home"]):
            let d = try JSONSerialization.jsonObject(with: body ?? Data()) as? [String: String] ?? [:]
            guard let m = d["machine"], var g = _group, g.members.contains(where: { $0.machine.rawValue == m }) else { return missing }
            g.home = MachineName(rawValue: m)
            _group = g
            return (200, Data(#"{"ok":true}"#.utf8))
        case ("DELETE", let p) where p.count == 4 && p[1] == "group" && p[2] == "members":
            guard var g = _group, g.members.contains(where: { $0.machine.rawValue == p[3] }) else { return missing }
            g.members.removeAll { $0.machine.rawValue == p[3] }
            _group = g
            return (200, Data(#"{"ok":true}"#.utf8))
        case ("DELETE", let p) where p.count == 4 && p[1] == "group" && p[2] == "devices":
            guard var g = _group, g.devices.contains(where: { $0.deviceId == p[3] }) else { return missing }
            g.devices.removeAll { $0.deviceId == p[3] }
            g.revoked.append(p[3])
            _group = g
            return (200, Data(#"{"ok":true}"#.utf8))
        case (_, let p) where p.count == 3 && p[1] == "leases":
            return try lease(method, p[2], url: url, body: body)
        case (_, ["v1", "store", "ops"]):
            if _storeDown { return (503, Data(#"{"error":"down"}"#.utf8)) }
            if method == "GET" { return (200, Data(#"{"ops":[],"cursor":0,"more":false,"reset":false}"#.utf8)) }
            let sent = try JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any]
            return (200, try JSONSerialization.data(withJSONObject: ["accepted": sent?["ops"] ?? []]))
        case ("PUT", ["v1", "cloud", "account"]): return try _cloudHandover.map(ok) ?? missing
        case ("POST", ["v1", "state-owner"]): return (200, Data(#"{"ok":true}"#.utf8))
        case ("GET", let p) where p.count == 4 && p[1] == "agents" && p[3] == "models": return try _models[p[2]].map(ok) ?? missing
        case ("GET", let p) where p.count == 4 && p[1] == "runtimes" && p[3] == "agents": return try _runtimeAgents[p[2]].map(ok) ?? missing
        case ("GET", let p) where p.count == 6 && p[1] == "runtimes" && p[3] == "agents" && p[5] == "models":
            return try _runtimeModels[p[2] + "/" + p[4]].map(ok) ?? missing
        case ("GET", ["v1", "hooks", "install"]): return try ok(_hooks)
        case (let m, ["v1", "hooks", "install"]) where m == "POST" || m == "DELETE":
            let d = try body.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: [String]] } ?? [:]
            let names = Set(d["harnesses"] ?? [])
            _hooks = _hooks.map { h in names.contains(h.name) ? HarnessHooks(name: h.name, hooks: m == "POST" ? .installed : .missing) : h }
            return try ok(_hooks)
        case ("GET", ["v1", "verify", "machine"]): return try _verifySettings.map(ok) ?? missing
        case ("PUT", ["v1", "verify", "machine"]):
            guard _verifySettings != nil else { return missing }
            _verifySettings = try DaemonClient.decode(body ?? Data()) as VerifyMachineSettings
            return try ok(_verifySettings)
        case ("GET", ["v1", "verify", "placement"]): return try _verifyPlacement.map(ok) ?? missing
        case ("PUT", ["v1", "verify", "placement"]):
            guard _verifyPlacement != nil else { return missing }
            _verifyPlacement = try DaemonClient.decode(body ?? Data()) as VerifyPlacement
            return try ok(_verifyPlacement)
        case ("GET", ["v1", "verify", "load"]): return try _verifyLoad.map(ok) ?? missing
        case ("GET", ["v1", "hooks", "settings"]): return try _hookSettings.map(ok) ?? missing
        case ("PUT", ["v1", "hooks", "settings"]):
            guard _hookSettings != nil else { return missing }
            _hookSettings = try DaemonClient.decode(body ?? Data()) as HookSettings
            return try ok(_hookSettings)
        case ("POST", ["v1", "events"]):
            let a = try DaemonClient.decode(body ?? Data()) as Event.Append
            var n = 0
            for d in a.events where !_rows.contains(where: { $0.id == d.id }) {
                var d = d
                if d.parentItem == nil, let k = d.item { d.parentItem = _links[k.uppercased()] }
                _rows.append(Event(seq: Int64(_rows.count + 1), seenAt: Date(), draft: d))
                n += 1
            }
            return try ok(Event.AppendResult(accepted: n, head: Int64(_rows.count)))
        case ("POST", ["v1", "events", "links"]):
            let l = try DaemonClient.decode(body ?? Data()) as ItemLinks
            for x in l.links { _links[x.item.uppercased()] = x.parent?.uppercased() }
            return (200, Data(#"{"updated":\#(l.links.count)}"#.utf8))
        case ("POST", ["v1", "spans", "ties"]):
            let r = try DaemonClient.decode(body ?? Data()) as AgentSpanTieRequest
            _timeTieRequests.append(r)
            return try _timeTie(r).map(ok) ?? (404, Data("404 page not found".utf8))
        case ("GET", let p) where p.count == 4 && p[1] == "items" && (p[3] == "time" || p[3] == "spans"):
            return try timeRoute(p[2], spans: p[3] == "spans", url)
        case ("GET", let p) where p.count == 4 && p[1] == "items" && p[3] == "events":
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let tree = q.first { $0.name == "tree" }?.value == "1"
            let after = Int64(q.first { $0.name == "after" }?.value ?? "") ?? 0
            let k = p[2].uppercased()
            let list = _rows.filter { $0.seq > after && ($0.item == k || (tree && $0.parentItem == k)) }
            return try ok(Event.Page(events: list, next: list.last?.seq ?? after, head: Int64(_rows.count), more: false))
        case ("GET", ["v1", "events"]):
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let after = q.first { $0.name == "after" }.flatMap { $0.value.flatMap(Int.init) } ?? 0
            let page = _events.enumerated().filter { $0.offset + 1 > after }
            let events = try page.map { try JSONSerialization.jsonObject(with: Self.encoder.encode($0.element)) }
            let d: [String: Any] = ["events": events, "head": _events.count, "next": max(after, _events.count), "more": false, "truncated": false]
            return (200, try JSONSerialization.data(withJSONObject: d))
        case ("POST", ["v1", "ack"]):
            if let body, let d = try JSONSerialization.jsonObject(with: body) as? [String: Int], let seq = d["seq"] { _acks.append(seq) }
            return (200, Data(#"{"ok":true}"#.utf8))
        default:
            let known = Set(_sessions.map(\.id))
            let res = try runtime.route(method, parts, body: body, machine: _info.machine, sessions: &_sessions) ?? missing
            for s in _sessions where !known.contains(s.id) { addRows(Self.startRows(s)) }
            return res
        }
    }

    private static func sessionSchema(_ url: URL) -> (n: Int, bad: String?) {
        let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "schema" }?.value
        switch v {
        case nil, "", "2": return (2, nil)
        case "3": return (3, nil)
        default: return (0, "unknown schema \(v ?? "")")
        }
    }

    /// As the daemon: an old reader gets done with reason error for a limited session. limit stays.
    private static func forSchema(_ s: DaemonSession, _ n: Int) -> DaemonSession {
        guard n < 3, s.state == .limited else { return s }
        var out = s
        out.state = .done
        out.reason = .error
        return out
    }

    // Runs under the lock.
    private func putApprovals(_ body: Data?) throws -> (Int, Data) {
        guard let current = _approvals else { return missing }
        var s = try DaemonClient.decode(body ?? Data()) as ApprovalSettings
        guard s.revision == current.revision else { return (409, try Self.encoder.encode(current)) }
        guard [0, 120, 300, 600].contains(s.keepGoing.afterSec), [0, 1, 3, 5].contains(s.keepGoing.limit) else {
            return (400, Data(#"{"error":"keepGoing.afterSec or keepGoing.limit is not allowed"}"#.utf8))
        }
        s.revision = current.revision + 1
        s.updatedAt = now()
        s.updatedBy = "fake"
        _approvals = s
        return try ok(s)
    }

    // Runs under the lock. A PUT needs the current revision. A stale one gives 409 with the error and the current settings, as home does.
    private func putPace(_ body: Data?) throws -> (Int, Data) {
        struct Stale: Encodable { let error: String; let current: PaceSettings }
        guard var page = _pace else { return missing }
        let s = try DaemonClient.decode(body ?? Data()) as PaceSettings
        guard s.revision == page.settings.revision else {
            return (409, try Self.encoder.encode(Stale(error: "the settings changed since you read them", current: page.settings)))
        }
        var saved = s
        saved.revision = page.settings.revision + 1
        saved.updatedAt = now()
        saved.updatedBy = "fake"
        saved.via = nil
        page.settings = saved
        _pace = page
        return try ok(saved)
    }

    // Runs under the lock. The /v1/runs routes of a home, as cli/conduct: a dry run and a launch make no run.
    private func runsRoute(_ method: String, _ p: [String], url: URL, body: Data?) throws -> (Int, Data) {
        func refuse(_ code: Int, _ text: String) throws -> (Int, Data) { (code, try JSONSerialization.data(withJSONObject: ["error": text])) }
        guard var runs = _conductRuns else { return missing }
        let id = p.count > 2 ? ConductRunID(rawValue: p[2]) : nil
        switch (method, p.count) {
        case ("GET", 2):
            let open = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "open" && $0.value == "1" } ?? false
            return try ok(runs.filter { !open || $0.state.isOpen })
        case ("GET", 3):
            guard let r = runs.first(where: { $0.id == id }) else { return missing }
            return try ok(r)
        case ("POST", 2):
            let s = try Self.decoder.decode(ConductStart.self, from: body ?? Data())
            if s.dryRun == true { return try _conductPreview.map(ok) ?? missing }
            guard s.launch == true else { return try refuse(400, "A dry run does not launch the conductor.") }
            let name = (s.scope.kind == .epic ? s.scope.shortID ?? s.scope.key ?? s.scope.epic ?? "" : s.scope.key ?? "").lowercased()
            return (202, try Self.encoder.encode(ConductLaunched(scope: s.scope, machine: s.machine, key: "conduct:r-\(name)")))
        case ("POST", 4):
            guard let a = ConductAction(rawValue: p[3]), let i = runs.firstIndex(where: { $0.id == id }) else { return missing }
            let state = runs[i].state
            switch a {
            case .pause:
                guard state == .running else { return try refuse(409, "Only a running run can pause. The run is \(state.rawValue).") }
                runs[i].state = .paused
                runs[i].reason = "Paused by you."
            case .resume:
                guard state == .paused else { return try refuse(409, "The run is not paused. It is \(state.rawValue).") }
                runs[i].state = .running
                runs[i].reason = nil
            case .stop:
                runs[i].state = .stopped
                runs[i].reason = "Stopped by you."
                runs[i].ended = now()
            }
            runs[i].updated = now()
            _conductRuns = runs
            return try ok(runs[i])
        default:
            return missing
        }
    }

    // Runs under the lock. One ack for each window at Warn or higher, at the level of the request. An undo removes them.
    // Runs under the lock.
    private func priceCard(_ method: String, _ id: String, _ url: URL, body: Data?) throws -> (Int, Data) {
        guard var page = _prices else { return missing }
        func view(_ c: RateCard, at: String? = nil) -> RateCardView {
            let old = page.cards.first { $0.card.id == c.id }
            let dates = Array(Set(c.rows.map(\.validFrom))).sorted()
            var inForce: [RateRow]?
            if let at {
                var best: [String: RateRow] = [:]
                for r in c.rows.sorted(by: { $0.validFrom < $1.validFrom }) where r.validFrom <= at { best[RateRow.normalModel(r.model)] = r }
                inForce = best.values.sorted { $0.model < $1.model }
            }
            return RateCardView(card: c, builtIn: id == RateCard.builtInID, edited: id == RateCard.builtInID && old?.edited != false,
                                dates: dates, usedBy: old?.usedBy ?? [], weighFor: old?.weighFor ?? [], inForce: inForce)
        }
        switch method {
        case "GET":
            guard let c = page.cards.first(where: { $0.card.id == id }) else { return missing }
            let at = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "at" }?.value
            return try ok(view(c.card, at: at))
        case "PUT":
            if _priceConflicts > 0 { _priceConflicts -= 1; return conflict }
            var c = try DaemonClient.decode(body ?? Data()) as RateCard
            c.updatedAt = Date()
            let problems = c.problems()
            guard problems.isEmpty, c.id == id else { return (400, try Self.encoder.encode(["error": problems.first ?? "The id in the body must be the id in the path."])) }
            let v = view(c)
            if let i = page.cards.firstIndex(where: { $0.card.id == id }) { page.cards[i] = v } else { page.cards.append(v) }
            _prices = page
            return try ok(v)
        case "DELETE":
            guard page.cards.contains(where: { $0.card.id == id }) else { return missing }
            if let c = page.cards.first(where: { $0.card.id == id }), !c.usedBy.isEmpty {
                return (409, try Self.encoder.encode(["error": "The accounts \(c.usedBy.joined(separator: ", ")) use this card."]))
            }
            page.cards.removeAll { $0.card.id == id }
            _prices = page
            return (204, Data())
        default: return missing
        }
    }

    // Runs under the lock.
    // Runs under the lock.
    private func usageRoute(_ url: URL) throws -> (Int, Data) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return missing }
        _usageQueries.append(c)
        if let s = _usageStatus { return (s.code, Data("{\"error\":\"\(s.text)\"}".utf8)) }
        let v = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        let time = { (k: String) -> Date? in v[k].flatMap { ISO8601DateFormatter().date(from: $0) } }
        let q = UsageQuery(by: (v["by"] ?? "").split(separator: ",").map { UsageDimension(rawValue: String($0)) }, agent: v["agent"],
                           account: v["account"], item: v["item"], epic: v["epic"], project: v["project"], model: v["model"],
                           phase: v["phase"], harness: v["harness"], machine: v["machine"], session: v["session"], scope: v["scope"],
                           day: v["day"], tree: v["tree"] == "1", cost: v["cost"] == "1", since: time("since"), until: time("until"),
                           tz: v["tz"], limit: v["limit"].flatMap(Int.init))
        return try _usage(q).map(ok) ?? missing
    }

    private func timeRoute(_ key: String, spans: Bool, _ url: URL) throws -> (Int, Data) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return missing }
        _timeQueries.append(c)
        let v = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        let time = { (k: String) -> Date? in parseISO(v[k]) }
        if spans {
            let q = AgentSpanQuery(key: key, tree: v["tree"] == "1", agent: v["agent"] ?? "", since: time("since"), until: time("until"))
            return try _agentSpans(q, v["after"].flatMap(Int.init)).map(ok) ?? missing
        }
        let q = AgentTimeQuery(key: key, tree: v["tree"] == "1", wall: v["wall"] == "1", agent: v["agent"] ?? "", since: time("since"), until: time("until"))
        return try _agentTime(q).map(ok) ?? missing
    }

    private func priceAccount(_ method: String, _ id: String, body: Data?) throws -> (Int, Data) {
        guard var page = _prices, let i = page.accounts.firstIndex(where: { $0.account == id }) else { return missing }
        switch method {
        case "GET": return try ok(page.accounts[i])
        case "PUT":
            if _priceConflicts > 0 { _priceConflicts -= 1; return conflict }
            var p = try DaemonClient.decode(body ?? Data()) as AccountPricing
            p.updatedAt = Date()
            guard p.account == id, p.problems().isEmpty else { return (400, try Self.encoder.encode(["error": p.problems().first ?? "The account in the body must be the id in the path."])) }
            page.accounts[i].pricing = p
            _prices = page
            return try ok(page.accounts[i])
        default: return missing
        }
    }

    // Runs under the lock. nil: not a route of the defs, or `agentDefs` is not set.
    private func defsRoute(_ method: String, _ parts: [String], body: Data?, agent: String?) throws -> (Int, Data)? {
        guard var agents = _agentDefs, parts.count >= 2, parts[0] == "v1" else { return nil }
        func refuse(_ code: Int, _ text: String) throws -> (Int, Data) { (code, try JSONSerialization.data(withJSONObject: ["error": text])) }
        func view(_ d: AgentDef) -> AgentView { AgentView(def: d, command: AgentCommand.derived(d).template, accountLabel: d.account.flatMap { _accountDefs[$0]?.displayLabel }) }
        func row(_ kind: Event.Kind, _ id: String, _ summary: String) {
            addRows([EventDraft(id: "fake:\(id):\(_rows.count)", at: now(), kind: kind, actorType: agent == nil ? .human : .agent, actor: agent ?? "",
                                via: "app", summary: summary)])
        }
        // The JSON of the fake has whole seconds, so the stamp has too.
        func stamp() -> Date { Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down)) }
        defer { _agentDefs = agents }
        switch (method, Array(parts.dropFirst())) {
        case ("GET", ["agents"]):
            return try ok(AgentList(agents: agents.values.filter { $0.name != AgentDef.allAgents }.sorted { $0.name < $1.name }.map(view)))
        case ("GET", let p) where p.count == 2 && p[0] == "agents":
            return try agents[p[1]].map { try ok(view($0)) } ?? refuse(404, "No agent \(p[1]).")
        case ("PUT", let p) where p.count == 2 && p[0] == "agents":
            var d = try Self.decoder.decode(AgentDef.self, from: body ?? Data())
            guard d.name == p[1] else { return try refuse(400, "The name in the body must be the name in the path.") }
            if let id = d.account, _accountDefs[id] == nil { return try refuse(400, "The account \(id) does not exist.") }
            let old = agents[d.name]
            if let old, d.updatedAt < old.updatedAt { return try refuse(409, "The agent \(d.name) changed after you read it. Read it again.") }
            if let old, old.sameDefinition(as: d) { return try ok(view(old)) }
            d.updatedAt = stamp()
            d.updatedBy = agent ?? "app"
            agents[d.name] = d
            row(.agentChanged, d.name, "Agent \(d.name) \(old == nil ? "created" : "saved") (shared)")
            return try ok(view(d))
        case ("DELETE", let p) where p.count == 2 && p[0] == "agents":
            guard agent == nil else { return try refuse(403, "only a person removes an agent") }
            guard agents.removeValue(forKey: p[1]) != nil else { return try refuse(404, "No agent \(p[1]).") }
            row(.agentRemoved, p[1], "Agent \(p[1]) removed (shared)")
            return (204, Data())
        case ("GET", ["agent-accounts"]):
            var page = _agentAccounts ?? AgentAccountsPage(accounts: [], acks: [], levels: .defaults)
            page.defined = _accountDefs.values.sorted { $0.id < $1.id }.map { a in
                AgentAccountView(def: a, agents: agents.values.filter { $0.account == a.id }.map(\.name).sorted(), env: a.envPreview())
            }
            return try ok(page)
        case ("PUT", let p) where p.count == 2 && p[0] == "agent-accounts" && p[1] != "levels":
            var a = try Self.decoder.decode(AgentAccountDef.self, from: body ?? Data())
            guard a.id == p[1] else { return try refuse(400, "The id in the body must be the id in the path.") }
            let old = _accountDefs[a.id]
            if let old, a.updatedAt < old.updatedAt { return try refuse(409, "The account \(a.id) changed after you read it. Read it again.") }
            if old.map({ !$0.sameDefinition(as: a) }) ?? true {
                a.updatedAt = stamp()
                a.updatedBy = agent ?? "app"
                _accountDefs[a.id] = a
                row(.accountChanged, a.id, "Account \(a.id) \(old == nil ? "created" : "saved")")
            }
            return try ok(AgentAccountView(def: _accountDefs[a.id]!, env: a.envPreview()))
        case ("DELETE", let p) where p.count == 2 && p[0] == "agent-accounts":
            guard agent == nil else { return try refuse(403, "only a person removes an account") }
            guard _accountDefs[p[1]] != nil else { return try refuse(404, "No account \(p[1]).") }
            let users = agents.values.filter { $0.account == p[1] }.map(\.name).sorted()
            guard users.isEmpty else { return try refuse(409, "The account \(p[1]) is used by the agents \(users.joined(separator: ", ")).") }
            _accountDefs[p[1]] = nil
            row(.accountRemoved, p[1], "Account \(p[1]) removed")
            return (204, Data())
        default:
            return nil
        }
    }

    private func ackAgentAccounts(_ r: AgentAccountAckRequest) throws -> (Int, Data) {
        _agentAckRequests.append(r)
        guard var page = _agentAccounts else { return missing }
        if let id = r.account, !page.accounts.contains(where: { $0.id == id }) {
            return (404, try JSONSerialization.data(withJSONObject: ["error": "No agent account \(id.rawValue)."]))
        }
        let ids = Set(r.account.map { [$0] } ?? page.accounts.map(\.id))
        let hit = { (a: AgentAccountAck) in ids.contains(a.account) && (r.window == nil || a.window == r.window) }
        if r.undo == true {
            let removed = page.acks.filter(hit)
            page.acks.removeAll(where: hit)
            _agentAccounts = page
            return try ok(AgentAccountAckResult(acks: removed))
        }
        var added: [AgentAccountAck] = []
        for a in page.accounts where ids.contains(a.id) {
            var windows = (a.limits?.windows ?? []).filter { $0.level.rank >= AgentLimitLevel.warn.rank }
            if windows.isEmpty, a.limits?.rejected == true, a.level.rank >= AgentLimitLevel.warn.rank {
                windows = [AgentLimitWindow(key: "rejected", minutes: 0, usedPercent: 0, level: a.level)]
            }
            for w in windows where r.window == nil || w.ref == r.window {
                added.append(AgentAccountAck(account: a.id, window: w.ref, level: r.level ?? w.level, resetsAt: w.resetsAt,
                                             by: r.via ?? "cli", at: now()))
            }
        }
        page.acks.removeAll { a in added.contains { $0.account == a.account && $0.window == a.window } }
        page.acks += added
        _agentAccounts = page
        return try ok(AgentAccountAckResult(acks: added))
    }

    // Runs under the lock.
    private func addRows(_ drafts: [EventDraft]) {
        for d in drafts where !_rows.contains(where: { $0.id == d.id }) {
            _rows.append(Event(seq: Int64(_rows.count + 1), seenAt: Date(), draft: d))
        }
    }

    /// As capture.SessionRows of the daemon: a new session gives session.started, and turn.started when it works.
    /// The item comes from the key, else from the branch or the folder.
    static func startRows(_ s: DaemonSession) -> [EventDraft] {
        let at = s.startedAt ?? s.stateSince
        let ms = String(Int64(at.timeIntervalSince1970 * 1000))
        let item = [s.key, s.branch, (s.cwd as NSString).lastPathComponent].compactMap { t in
            t.flatMap { $0.range(of: "[A-Za-z][A-Za-z0-9]*-[0-9]+", options: .regularExpression).map { r in t![r].uppercased() } }
        }.first
        let actor = s.harness.isEmpty ? "agent" : s.harness
        var payload: [String: JSONValue] = ["harness": .string(actor), "runtime": .string(s.runtime)]
        if !s.cwd.isEmpty { payload["cwd"] = .string(s.cwd) }
        var out = [EventDraft(id: "session:\(s.id):\(ms):started", at: at, kind: .sessionStarted, item: item, machine: s.machine.rawValue,
                              session: s.key ?? s.id, actorType: .agent, actor: actor, via: "daemon", summary: "Session started", payload: payload)]
        if s.state == .working {
            let id = "session:\(s.id):\(ms):turn.started"
            out.append(EventDraft(id: id, at: at, kind: .turnStarted, item: item, machine: s.machine.rawValue, session: s.key ?? s.id, corr: id,
                                  actorType: .agent, actor: actor, via: "daemon", summary: "Turn 1 started",
                                  payload: ["turn": .int(1), "steer": .bool(false)]))
        }
        return out
    }

    // Runs under the lock. The rules of cli/lease: a renew keeps the epoch, a new holder increases it.
    private func lease(_ method: String, _ name: String, url: URL, body: Data?) throws -> (Int, Data) {
        guard let g = _group else { return (409, Data(#"{"error":"this machine has no group"}"#.utf8)) }
        guard g.home == _info.machine else {
            return (409, try JSONSerialization.data(withJSONObject: ["error": "\(g.home.rawValue) is home", "home": g.home.rawValue]))
        }
        let t = now()
        let cur = _leases[name]
        switch method {
        case "POST":
            let r = try Self.decoder.decode(LeaseRequest.self, from: body ?? Data())
            // The daemon refuses the lease to an app that is not on the home machine.
            if let allowed = _leaseCallers, !allowed(r.holder) {
                return (403, try JSONSerialization.data(withJSONObject: ["error": "Only an app on \(g.home.rawValue) asks for the lease.", "home": g.home.rawValue]))
            }
            if let cur, cur.holder != r.holder, cur.until > t, r.take != true { return (409, try Self.encoder.encode(cur)) }
            let epoch = (cur?.epoch ?? 0) + (cur?.holder == r.holder ? 0 : 1)
            let l = Lease(name: name, holder: r.holder, holderName: r.holderName, epoch: epoch, until: t.addingTimeInterval(TimeInterval(r.ttlSeconds)))
            _leases[name] = l
            return try ok(l)
        case "DELETE":
            let holder = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "holder" }?.value
            guard var cur, cur.until > t else { return (204, Data()) }
            guard cur.holder == holder else { return (403, Data(#"{"error":"the caller does not hold the lease"}"#.utf8)) }
            cur.until = t
            _leases[name] = cur
            return (204, Data())
        default:
            guard let cur, cur.until > t else { return missing }
            return try ok(cur)
        }
    }
}

/// One WebSocket of a FakeDaemon. It answers "ping" with "pong". `sent` keeps the other messages of the client.
public final class FakeDaemonSocket: WebSocketConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [WebSocketMessage] = []
    private var waiter: CheckedContinuation<WebSocketMessage, Error>?
    private var closed = false
    private var _sent: [WebSocketMessage] = []

    public init() {}

    public var sent: [WebSocketMessage] { lock.withLock { _sent } }
    public var isClosed: Bool { lock.withLock { closed } }

    public func receive() async throws -> String {
        switch try await receiveMessage() {
        case .text(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        }
    }

    public func receiveMessage() async throws -> WebSocketMessage {
        try await withCheckedThrowingContinuation { c in
            let next: Result<WebSocketMessage, Error>? = lock.withLock {
                if closed { return .failure(ProviderError.transport("closed")) }
                if queue.isEmpty { waiter = c; return nil }
                return .success(queue.removeFirst())
            }
            if let next { c.resume(with: next) }
        }
    }

    public func send(_ text: String) async throws {
        if text == "ping" { push("pong"); return }
        try lock.withLock {
            if closed { throw ProviderError.transport("closed") }
            _sent.append(.text(text))
        }
    }

    public func send(data: Data) async throws {
        try lock.withLock {
            if closed { throw ProviderError.transport("closed") }
            _sent.append(.data(data))
        }
    }

    public func close() {
        let w: CheckedContinuation<WebSocketMessage, Error>? = lock.withLock {
            closed = true
            defer { waiter = nil }
            return waiter
        }
        w?.resume(throwing: ProviderError.transport("closed"))
    }

    public func push(_ text: String) { push(.text(text)) }

    public func push(_ m: WebSocketMessage) {
        let w: CheckedContinuation<WebSocketMessage, Error>? = lock.withLock {
            if closed { return nil }
            if let w = waiter { waiter = nil; return w }
            queue.append(m)
            return nil
        }
        w?.resume(returning: m)
    }
}
