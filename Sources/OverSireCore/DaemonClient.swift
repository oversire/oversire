import Foundation

/// The REST calls of an oversire daemon. Contract: daemon.json.
/// A nil token sends no Authorization header: the daemon trusts loopback.
public final class DaemonClient: Sendable {
    public static let loopback = URL(string: "http://127.0.0.1:7690")!

    public let base: URL
    let token: String?
    private let http: any HTTPTransport
    private let timeout: TimeInterval

    public init(base: URL, token: String?, http: any HTTPTransport, timeout: TimeInterval = 5) {
        self.base = base
        self.token = token
        self.http = http
        self.timeout = timeout
    }

    public static let sessionSchema = 3

    public func whoami() async throws -> DaemonInfo { try await get("/v1/whoami") }

    /// Loopback only. 409: this daemon is not home.
    public func sync(_ s: VendorAccountsSync) async throws -> VendorAccountsSyncResult {
        try await call("PUT", "/v1/vendor-accounts", s)
    }

    /// Loopback only. The sign-in of the app to the cloud. 409: this daemon is not home.
    public func handOver(_ s: CloudHandover) async throws -> CloudHandoverAnswer {
        try await call("PUT", "/v1/cloud/account", s)
    }

    public func sessions() async throws -> DaemonSessionsPage { try await get("/v1/sessions?schema=\(Self.sessionSchema)") }

    /// Member route. 404: the daemon has no session with this id.
    public func session(id: String) async throws -> DaemonSession {
        try await get("/v1/sessions/\(Self.escape(id))?schema=\(Self.sessionSchema)")
    }

    /// Member route. Resumes a limited session now (`at` nil) or at a time.
    /// 404: the daemon has no session with this id. 409: the session is not limited. 400: the time is too far ahead.
    public func resume(session id: String, at: Date?) async throws -> DaemonSession {
        struct Request: Encodable { let at: Date? }
        return try await post("/v1/sessions/\(Self.escape(id))/resume", Request(at: at))
    }

    /// Member route. The state of a direct work order. 404: the daemon does not know the order.
    public func order(id: String) async throws -> DaemonOrderState { try await get("/v1/orders/\(Self.escape(id))") }

    /// Member route. The daemon sends the text to the session and waits for the end of its turn.
    /// The daemon accepts 1 to 600 s. The HTTP request waits 30 s more than the ask.
    /// Throws SessionAskError for 409 (busy, unsupported) and 504 (timeout), and ProviderError.notFound for 404.
    public func ask(session id: String, text: String, timeout: TimeInterval = 180, readOnly: Bool = true) async throws -> SessionAskReply {
        let sec = min(max(Int(timeout.rounded(.up)), 1), 600)
        var r = try json("POST", "/v1/sessions/\(Self.escape(id))/ask", SessionAsk(text: text, timeoutSec: sec, readOnly: readOnly))
        r.timeoutInterval = TimeInterval(sec + 30)
        let (data, resp) = try await exchange(r)
        if resp.statusCode >= 300, ![401, 403, 404].contains(resp.statusCode),
           let reply = try? Self.decode(data) as SessionAskReply, let code = reply.error {
            throw SessionAskError(status: resp.statusCode, code: code, message: reply.message ?? "", screenTail: reply.screenTail)
        }
        return try Self.decode(try Self.check(data, resp))
    }

    /// Member route. The daemon moves the session to the view at the end of the current turn.
    /// 409: the session ended, has no harness session yet, or moves now. 501: the runtime cannot move it.
    public func handover(session id: String, to view: DaemonSession.View) async throws {
        let _: Done = try await post("/v1/sessions/\(Self.escape(id))/handover", SessionHandover(view: view))
    }

    /// The group with all devices. An old daemon ignores the query.
    public func group() async throws -> Group { try await get("/v1/group?devices=all") }

    /// Member route. The home daemon pairs with the hub as the reporter of the cloud alerts.
    /// Errors: `vendor` with code "409" (this daemon is not the home) or "502" (the hub refused the code).
    public func linkAlerts(_ l: AlertsLink) async throws -> DaemonAlerts { try await post("/v1/alerts/link", l) }

    /// Member route. The daemon installs a newer CLI and then restarts. A download can take minutes.
    public func update() async throws -> DaemonUpdate {
        var r = try json("POST", "/v1/update", Optional<[String: String]>.none)
        r.timeoutInterval = 360
        return try Self.decode(try await send(r))
    }

    /// Member route. Asks the daemon to check for an update, and does not wait for the check.
    /// An old daemon ignores the hint and checks at once, so the call can time out. The caller can ignore that.
    public func hintUpdate() async throws {
        var r = try json("POST", "/v1/update?hint=1", Optional<[String: String]>.none)
        r.timeoutInterval = 10
        _ = try await send(r)
    }

    /// Loopback only. The daemon issues a group credential for an app on this machine.
    public func issueApp(name: String) async throws -> DeviceCredential {
        try await post("/v1/group/devices", ["name": name, "kind": DeviceKind.app.rawValue])
    }

    /// Loopback only. Installs the hooks of the named harnesses, and gives the hook state of all harnesses.
    public func hooks(install: [String]) async throws -> [HarnessHooks] {
        try await post("/v1/hooks/install", ["harnesses": install])
    }

    /// Loopback only. The hook state of all harnesses.
    public func hookState() async throws -> [HarnessHooks] { try await get("/v1/hooks/install") }

    /// Loopback only. The hook switches of this machine. Errors: `ProviderError.notFound` from an old daemon.
    public func hookSettings() async throws -> HookSettings { try await get("/v1/hooks/settings") }

    /// Loopback only. Sets the hook switches of this machine, and gives the new value.
    public func setHookSettings(_ s: HookSettings) async throws -> HookSettings {
        try await call("PUT", "/v1/hooks/settings", s)
    }

    /// Loopback only. Whether an app is connected and whether the daemon opens it. Errors: `ProviderError.notFound` from an old daemon.
    public func appOpenState() async throws -> AppOpenState { try await get("/v1/app") }

    /// Loopback only. Sets "open the app for an app call", and gives the new state.
    public func setAppOpenSettings(_ s: AppOpenSettings) async throws -> AppOpenState {
        try await call("PUT", "/v1/app/settings", s)
    }

    /// The Verify settings of a machine: test slots and the take-runs switch. Errors: `ProviderError.notFound` from an old daemon.
    public func verifyMachineSettings() async throws -> VerifyMachineSettings { try await get("/v1/verify/machine") }

    /// Sets the Verify settings of a machine, and gives the new value. An app may call it; a daemon may not.
    public func setVerifyMachineSettings(_ s: VerifyMachineSettings) async throws -> VerifyMachineSettings {
        try await call("PUT", "/v1/verify/machine", s)
    }

    /// The slots and the queue of a machine. Errors: `ProviderError.notFound` from an old daemon.
    public func verifyLoad() async throws -> VerifyLoad { try await get("/v1/verify/load") }

    /// The Verify placement of the group. A member forwards the call to home.
    /// Errors: `ProviderError.notFound` from an old daemon. `vendor` with code "409" (this machine is not home),
    /// "502" (home does not answer) or "503" (home is offline).
    public func verifyPlacement() async throws -> VerifyPlacement { try await get("/v1/verify/placement") }

    /// Sets the Verify placement, and gives the new value. Errors: as `verifyPlacement()`, and `vendor` with
    /// code "400" for a machine that is not in the group, a duplicate name or an unknown place.
    public func setVerifyPlacement(_ p: VerifyPlacement) async throws -> VerifyPlacement {
        try await call("PUT", "/v1/verify/placement", p)
    }

    /// Loopback only. Removes the hooks of the named harnesses, and gives the hook state of all harnesses.
    public func removeHooks(_ names: [String]) async throws -> [HarnessHooks] {
        try await call("DELETE", "/v1/hooks/install", ["harnesses": names])
    }

    // MARK: Group (loopback)

    /// The daemons on the tailnet that answer GET /v1/whoami.
    public func peers() async throws -> [DaemonInfo] { try await get("/v1/group/peers") }

    /// A one-use code that admits a new machine or app to the group of this daemon.
    public func invite() async throws -> GroupInvite { try await post("/v1/group/invites", [String: String]()) }

    /// This daemon joins the group of the member at host with a code from that member.
    public func enter(host: String, code: String) async throws -> Group {
        try await post("/v1/group/enter", ["host": host, "code": code])
    }

    /// This daemon asks the member at host to join. The decision comes as a joinResult frame on the local WebSocket.
    public func ask(host: String) async throws -> JoinPending { try await post("/v1/group/ask", ["host": host]) }

    public func decide(_ request: String, approve: Bool) async throws {
        let _: Done = try await post("/v1/group/requests/\(Self.escape(request))/\(approve ? "approve" : "deny")", [String: String]())
    }

    /// Removes a member from the group.
    public func remove(_ machine: String) async throws {
        let _: Done = try await call("DELETE", "/v1/group/members/\(Self.escape(machine))", Optional<[String: String]>.none)
    }

    /// Host only. Revokes the credential of a device. Errors: `ProviderError.notFound`, else the daemon text.
    public func removeDevice(_ id: String) async throws {
        let _: Done = try await call("DELETE", "/v1/group/devices/\(Self.escape(id))", Optional<[String: String]>.none)
    }

    /// Public route of a member: an app on a machine without a daemon joins with a code (kind app).
    public func join(_ r: JoinRequest) async throws -> JoinResult { try await post("/v1/group/join", r) }

    package struct Done: Decodable {}

    public func questions() async throws -> DaemonQuestionsPage { try await get("/v1/questions") }

    public func answer(_ id: String, _ a: RunnerAnswer) async throws -> DaemonAnswerResult {
        try await post("/v1/questions/\(Self.escape(id))/answer", a)
    }

    /// The answer that was given in the session, if the daemon knows it.
    public func given(_ id: String) async throws -> RunnerAnswer? {
        struct Given: Decodable { let answer: RunnerAnswer? }
        let g: Given = try await get("/v1/questions/\(Self.escape(id))/given")
        return g.answer
    }

    // MARK: Runtimes (member routes)

    public func runtimes() async throws -> DaemonRuntimesPage { try await runtimeGet("/v1/runtimes") }

    /// Connects the live view of the runtime again, when it can, and gives its new state.
    public func retryRuntime(_ id: String) async throws -> DaemonRuntime {
        var r = try json("POST", "/v1/runtimes/\(Self.escape(id))/retry", Optional<[String: String]>.none)
        r.timeoutInterval = 30
        return try Self.decode(try await send(r))
    }

    /// The daemon checks the pairing link with the runtime, then keeps it. HTTP 400: the link did not pair.
    public func pairRuntime(_ id: String, link: String) async throws -> DaemonRuntime {
        var r = try json("POST", "/v1/runtimes/\(Self.escape(id))/pair", RuntimePair(link: link))
        r.timeoutInterval = 30
        return try Self.decode(try await send(r))
    }

    public func unpairRuntime(_ id: String) async throws -> DaemonRuntime {
        try Self.decode(try await send(try json("DELETE", "/v1/runtimes/\(Self.escape(id))/pair", Optional<[String: String]>.none)))
    }

    public func repos() async throws -> DaemonReposPage { try await runtimeGet("/v1/repos") }

    /// The models of an agent CLI on the machine. The first call can start the CLI, so it takes more time. 404: an unknown agent.
    public func models(agent: String) async throws -> AgentModels {
        var r = request("/v1/agents/\(Self.escape(agent))/models")
        r.timeoutInterval = 40
        return try Self.decode(try await send(r))
    }

    /// The agent kinds that a runtime detects. 404: an unknown runtime. 501: the runtime does not list agent kinds.
    public func runtimeAgents(runtime id: String) async throws -> RuntimeAgentsPage {
        try await runtimeGet("/v1/runtimes/\(Self.escape(id))/agents")
    }

    /// The models of an agent kind of a runtime. Orca probes for the list, so the call takes more time.
    /// `repo`: the models can differ by workspace. 404: an unknown runtime or agent kind. 501: the runtime does not list agent kinds.
    public func models(agent: String, runtime id: String, repo: String?) async throws -> AgentModels {
        var r = request("/v1/runtimes/\(Self.escape(id))/agents/\(Self.escape(agent))/models" + Self.query(["repo": repo]))
        r.timeoutInterval = 40
        return try Self.decode(try await send(r))
    }

    public func workspaces() async throws -> DaemonWorkspacesPage { try await runtimeGet("/v1/workspaces") }

    /// The daemon asks each runtime. Orca under load, or with many workspaces, takes more than the default timeout.
    private func runtimeGet<T: Decodable>(_ path: String) async throws -> T {
        var r = request(path)
        r.timeoutInterval = 30
        return try Self.decode(try await send(r))
    }

    public func removeWorkspace(_ id: String, _ rm: WorkspaceRemove) async throws -> WorkspaceRemoval {
        var r = try json("DELETE", "/v1/workspaces/\(Self.escape(id))", rm)
        r.timeoutInterval = 120
        return try Self.decode(try await send(r))
    }

    /// The daemon writes the files into a new folder of its own and gives their paths.
    public func writeFiles(_ files: WorkspaceFiles) async throws -> WorkspaceFilesResult {
        var r = try json("POST", "/v1/files", files)
        r.timeoutInterval = 120
        return try Self.decode(try await send(r))
    }

    /// Loopback only. Shows the session in the runtime UI.
    public func reveal(_ s: SessionRef) async throws { _ = try await send(try json("POST", "/v1/reveal", s)) }

    /// Starts a direct work order. nil: the daemon runs it (202). Else the daemon knows the id and gives its state (200).
    public func start(_ order: WorkOrder) async throws -> DaemonOrderState? {
        let (data, resp) = try await exchange(try json("POST", "/v1/orders", order))
        return resp.statusCode == 202 ? nil : try Self.decode(try Self.check(data, resp))
    }

    /// The WebSocket of the live view of a session (session-stream.json). The socket stays open for a long time.
    public func streamRequest(session id: String) -> URLRequest {
        var r = request("/v1/sessions/\(Self.escape(id))/stream")
        r.timeoutInterval = 300
        if let u = r.url, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) {
            c.scheme = c.scheme == "https" ? "wss" : "ws"
            r.url = c.url
        }
        return r
    }

    // MARK: Leases (member routes on the home daemon)

    /// 409 with a Lease: another holder has it. 409 with error and home: throws StoreNotHome.
    /// 403 with a home: the app is not on the home Mac. Throws LeaseRefused with that home.
    /// `reads` goes in the query: an old daemon has a strict decode of the body.
    public func acquire(_ name: String, _ r: LeaseRequest, reads: String?) async throws -> LeaseResult {
        let path = "/v1/leases/\(Self.escape(name))" + (reads.map { "?reads=\($0)" } ?? "")
        let (data, resp) = try await exchange(try json("POST", path, r))
        if resp.statusCode == 409 {
            if let l = try? Self.decode(data) as Lease { return .other(l) }
            struct Body: Decodable { let error: String?; let home: String? }
            let b = try? JSONDecoder().decode(Body.self, from: data)
            throw StoreNotHome(home: b?.home, message: b?.error ?? "This machine is not home")
        }
        if resp.statusCode == 403 {
            struct Body: Decodable { let home: String? }
            if let home = (try? JSONDecoder().decode(Body.self, from: data))?.home { throw LeaseRefused(home: home) }
        }
        return .held(try Self.decode(try Self.check(data, resp)))
    }

    public func release(_ name: String, holder: String) async throws {
        var c = URLComponents()
        c.queryItems = [URLQueryItem(name: "holder", value: holder)]
        _ = try await send(try json("DELETE", "/v1/leases/\(Self.escape(name))\(c.percentEncodedQuery.map { "?" + $0 } ?? "")", Optional<[String: String]>.none))
    }

    // MARK: Runbook runs (member routes)

    /// 400 throws RunbookRefusal with the problems of the runbook. 409: the item has an open run.
    public func startRunbook(_ s: RunbookStart) async throws -> RunbookRun {
        var r = try json("POST", "/v1/runbook-runs", s)
        r.timeoutInterval = 30
        let (data, resp) = try await exchange(r)
        if resp.statusCode == 400 {
            struct Body: Decodable { let error: String?; let problems: [RunbookProblem]? }
            let b = try? JSONDecoder().decode(Body.self, from: data)
            throw RunbookRefusal(message: b?.error ?? "The daemon refused the runbook.", problems: b?.problems ?? [])
        }
        return try Self.decode(try Self.check(data, resp))
    }

    public func runbookRuns(item: String?, open: Bool) async throws -> [RunbookRun] {
        var c = URLComponents()
        c.queryItems = (item.map { [URLQueryItem(name: "item", value: $0)] } ?? []) + (open ? [URLQueryItem(name: "open", value: "1")] : [])
        return try await get("/v1/runbook-runs\(c.percentEncodedQuery.map { "?" + $0 } ?? "")")
    }

    public func runbookRun(_ id: RunbookRunID) async throws -> RunbookRun { try await get("/v1/runbook-runs/\(Self.escape(id.rawValue))") }

    // MARK: Insights (member routes, ci-stats.json, verify-stats.json, verify-run.json, verify-finding.json)

    /// The CI stats of the home. Days is 7 or 30.
    public func ciStats(days: Int, org: String?) async throws -> CIStats {
        try await get("/v1/ci/stats" + Self.query(["days": String(days), "org": org]))
    }

    /// The Verify stats of the ledger of this daemon.
    public func verifyStats(days: Int, org: String?) async throws -> VerifyStats {
        try await get("/v1/verify/stats" + Self.query(["days": String(days), "org": org]))
    }

    /// Open gives the queued and running runs, at most 200 of each. Else the newest 50 runs.
    public func verifyRuns(open: Bool) async throws -> [VerifyRun] {
        guard open else { return (try await get("/v1/verify/runs?limit=50") as VerifyRunsPage).runs }
        let queued: VerifyRunsPage = try await get("/v1/verify/runs?state=queued&limit=200")
        let running: VerifyRunsPage = try await get("/v1/verify/runs?state=running&limit=200")
        return running.runs + queued.runs
    }

    public func verifyRun(_ id: String) async throws -> VerifyRun { try await get("/v1/verify/runs/\(Self.escape(id))") }

    /// The log of a run from a byte offset. A `wait` holds the call until new output comes. The daemon caps it at 30 s.
    public func verifyLog(_ id: String, after: Int, wait: TimeInterval) async throws -> VerifyLog {
        let secs = max(0, Int(min(wait, 30)))
        var r = request("/v1/verify/runs/\(Self.escape(id))/log" + Self.query(["after": "\(after)", "wait": "\(secs)s"]))
        r.timeoutInterval = TimeInterval(secs) + 10
        return try Self.decode(try await send(r))
    }

    public func findings(states: [VerifyFindingState], org: String?) async throws -> VerifyFindingsPage {
        let state = states.isEmpty ? nil : states.map(\.rawValue).joined(separator: ",")
        return try await get("/v1/verify/findings" + Self.query(["state": state, "org": org, "limit": "200"]))
    }

    public func finding(_ id: String) async throws -> VerifyFinding { try await get("/v1/verify/findings/\(Self.escape(id))") }

    /// `by` is `.human` or `.agent`. The event of the change names it.
    public func setFindingState(_ id: String, _ change: VerifyFindingPatch, by: VerifyChangedBy = .human) async throws -> VerifyFinding {
        try await post("/v1/verify/findings/\(Self.escape(id))/state?by=\(by == .agent ? "agent" : "human")", change)
    }

    /// Writes the result of the weekly AI job. Gives the number of findings that changed.
    public func putFindingsAI(_ a: VerifyFindingsAI) async throws -> Int {
        let r: VerifyFindingsAIResult = try await post("/v1/verify/findings/ai", a)
        return r.updated
    }

    /// The newest What changed note. Nil: the home has none, or it is an old daemon.
    public func verifyNote() async throws -> VerifyNote? {
        do { return try await get("/v1/verify/note") } catch ProviderError.notFound { return nil }
    }

    public func act(_ a: RunbookAction, on id: RunbookRunID) async throws -> RunbookRun {
        try await post("/v1/runbook-runs/\(Self.escape(id.rawValue))/\(a.rawValue)", [String: String]())
    }

    public func act(_ a: StepAction, step: String, on id: RunbookRunID) async throws -> RunbookRun {
        let path = "/v1/runbook-runs/\(Self.escape(id.rawValue))/steps/\(Self.escape(step))"
        switch a {
        case .done(let d): return try await post(path + "/done", d)
        case .retry: return try await post(path + "/retry", [String: String]())
        case .skip: return try await post(path + "/skip", [String: String]())
        case .patch(let p): return try await call("PATCH", path, p)
        }
    }

    // MARK: Worktrees (member route, daemon.json)

    /// An old daemon gives 404, so this throws `ProviderError.notFound`.
    public func worktrees(changed: Bool, dir: String?) async throws -> WorktreesPage {
        var r = request("/v1/worktrees" + Self.query(["changed": changed ? "1" : nil, "dir": dir]))
        r.timeoutInterval = 30
        return try Self.decode(try await send(r))
    }

    // MARK: Reviews (member routes, review.json)

    /// A background read. A daemon with many groups can need more than the default timeout.
    public func reviews(kind: ReviewKind?, fold: ReviewFold = .off, merged: Bool = false) async throws -> ReviewsPage {
        var r = request("/v1/reviews" + Self.query(["kind": kind?.rawValue, "fold": fold.fold, "nofold": fold.nofold, "merged": merged ? "1" : nil]))
        r.timeoutInterval = 30
        return try Self.decode(try await send(r))
    }

    public func review(_ key: String, kind: ReviewKind, fold: ReviewFold = .off) async throws -> ReviewDetail {
        try await get(Self.reviewPath(key) + Self.query(["kind": kind.rawValue, "fold": fold.fold]))
    }

    public func diff(_ key: String, repo: String, path: String, full: Bool) async throws -> FileDiff {
        try await get(Self.reviewPath(key, "/diff") + Self.query(["repo": repo, "path": path, "context": full ? "full" : nil]))
    }

    public func addComment(_ key: String, _ d: CommentDraft) async throws -> ReviewComment {
        try await post(Self.reviewPath(key, "/comments"), d)
    }

    public func editComment(_ key: String, id: String, _ e: CommentEdit) async throws {
        _ = try await send(try json("PATCH", Self.reviewPath(key, "/comments/\(Self.escape(id))"), e))
    }

    public func deleteComment(_ key: String, id: String, kind: ReviewKind) async throws {
        let path = Self.reviewPath(key, "/comments/\(Self.escape(id))") + Self.query(["kind": kind.rawValue])
        _ = try await send(try json("DELETE", path, Optional<[String: String]>.none))
    }

    /// Gives the daemon the bindings of the store. A daemon that is not the home finds the review groups through them.
    public func putBindings(_ bindings: [WorktreeBinding]) async throws {
        _ = try await send(try json("PUT", "/v1/worktree-bindings", WorktreeBindingsPage(bindings: bindings)))
    }

    public func markViewed(_ key: String, _ m: ViewedMark) async throws {
        _ = try await send(try json("PUT", Self.reviewPath(key, "/viewed"), m))
    }

    public func submit(_ key: String, _ s: SubmitReview) async throws -> ReviewRound {
        var r = try json("POST", Self.reviewPath(key, "/submit"), s)
        r.timeoutInterval = 60
        return try Self.decode(try await send(r))
    }

    public func unapprove(_ key: String) async throws {
        _ = try await send(try json("DELETE", Self.reviewPath(key, "/approval"), Optional<[String: String]>.none))
    }

    public func merge(_ key: String, _ m: MergeRequest) async throws -> MergeResult {
        var r = try json("POST", Self.reviewPath(key, "/merge"), m)
        r.timeoutInterval = 120
        return try Self.decode(try await send(r))
    }

    public func updatePR(_ key: String, _ u: PRUpdate) async throws -> PRUpdateResult {
        var r = try json("PUT", Self.reviewPath(key, "/prs"), u)
        r.timeoutInterval = 60
        return try Self.decode(try await send(r))
    }

    public func fix(_ key: String) async throws -> ReviewRound {
        var r = try json("POST", Self.reviewPath(key, "/fix") + Self.query(["kind": ReviewKind.code.rawValue]), [String: String]())
        r.timeoutInterval = 60
        return try Self.decode(try await send(r))
    }

    private static func reviewPath(_ key: String, _ tail: String = "") -> String { "/v1/reviews/\(escape(key))\(tail)" }

    // MARK: Agent secrets (home only, OVERSIRE-399)

    /// The home keeps the value. No call gives it back to the app.
    public func setAgentSecret(scope: String, agent: String, key: String, value: String) async throws {
        _ = try await send(try json("PUT", Self.secretPath(scope, agent, key), AgentSecretSet(value: value)))
    }

    public func removeAgentSecret(scope: String, agent: String, key: String) async throws {
        _ = try await send(try json("DELETE", Self.secretPath(scope, agent, key), Optional<AgentSecretSet>.none))
    }

    /// The keys and their set times, never the values.
    public func agentSecrets() async throws -> AgentSecretList { try await get("/v1/agent-secrets") }

    private static func secretPath(_ scope: String, _ agent: String, _ key: String) -> String {
        "/v1/agent-secrets/\(escape(scope))/\(escape(agent))/\(escape(key))"
    }

    // MARK: Events (member routes, event.json)

    /// A member daemon keeps the rows and sends them home through its outbox.
    @discardableResult
    public func appendEvents(_ drafts: [EventDraft]) async throws -> Event.AppendResult {
        try await post("/v1/events", Event.Append(events: drafts))
    }

    public func setItemLinks(_ links: [ItemLink]) async throws {
        _ = try await send(try json("POST", "/v1/events/links", ItemLinks(links: links)))
    }

    public func events(_ q: Event.Query) async throws -> Event.Page {
        var c = URLComponents()
        c.queryItems = q.queryItems
        return try await get("/v1/items/\(Self.escape(q.item))/events?" + (c.percentEncodedQuery ?? ""))
    }

    /// The rows of the events table after `after`, oldest first (GET /v1/events/rows). `kinds` is a comma list, `project`
    /// has no case, and `since` is the oldest `at`. Member route. Errors: `vendor` with code "400" for a bad `since`.
    /// An old daemon ignores `project` and `since`, and gives all the rows.
    public func eventRows(kinds: [String], project: String? = nil, since: Date? = nil, after: Int64 = 0,
                          limit: Int? = nil) async throws -> Event.Page {
        let from = since.map { ISO8601DateFormatter().string(from: $0) }
        let filter: String? = kinds.isEmpty ? nil : kinds.joined(separator: ",")
        let cursor: String? = after > 0 ? String(after) : nil
        return try await get("/v1/events/rows" + Self.query(["kinds": filter, "project": project, "since": from,
                                                             "after": cursor, "limit": limit.map(String.init)]))
    }

    package static func query(_ items: KeyValuePairs<String, String?>) -> String {
        var c = URLComponents()
        c.queryItems = items.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
        // Go reads "+" in a query as a space.
        guard let q = c.percentEncodedQuery, !q.isEmpty else { return "" }
        return "?" + q.replacingOccurrences(of: "+", with: "%2B")
    }

    // Question ids hold ":" and other characters that a path segment must escape.
    package static func escape(_ id: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
    }

    // MARK: Artifacts (artifact.json)

    /// The artifacts of a ticket (`item`), of a project (`project`), or of this Mac when both are nil.
    /// `limit` takes the newest rows first. Member route. Errors: `ProviderError.notFound` from an old daemon.
    public func artifacts(item: String? = nil, project: String? = nil, limit: Int? = nil) async throws -> ArtifactsPage {
        try await get("/v1/artifacts" + Self.query(["item": item, "project": project, "limit": limit.map(String.init)]))
    }

    /// The versions and the copies of one artifact. `id` is the id of the artifact. Member route. 404: no such artifact.
    public func artifact(_ id: String) async throws -> ArtifactDetail {
        try await get("/v1/artifacts/\(Self.escape(id))")
    }

    /// Publishes the latest version again to its target. Member route.
    public func publishArtifact(_ id: String) async throws -> ArtifactAnswer {
        try await post("/v1/artifacts/\(Self.escape(id))/publish", Optional<[String: String]>.none)
    }

    /// Adds and removes ticket links of an artifact. Member route. Errors: `ProviderError.notFound` for an old
    /// daemon or an unknown id.
    public func setArtifactTickets(_ id: String, _ t: ArtifactTickets) async throws -> ArtifactRow {
        try await post("/v1/artifacts/\(Self.escape(id))/tickets", t)
    }

    /// The share links of an artifact, with the info of each scope. Member route. Errors: `ProviderError.notFound`
    /// from an old daemon or for an unknown artifact.
    public func artifactShares(_ id: String) async throws -> ArtifactSharesPage {
        try await get("/v1/artifacts/\(Self.escape(id))/shares")
    }

    /// Makes a share link of an artifact, or gives the active one when `reuse` is set. Member route. Errors:
    /// `ProviderError.notFound` from an old daemon or for an unknown artifact; `vendor` with the message of a refusal
    /// ("Tailscale is off on this Mac", "Save a version first").
    public func makeArtifactShare(_ id: String, _ s: ArtifactShareNew) async throws -> ArtifactShare {
        try await post("/v1/artifacts/\(Self.escape(id))/shares", s)
    }

    /// Ends a share link: the link stops at the next load. Member route. Errors: `ProviderError.notFound` from an
    /// old daemon or for an unknown share.
    public func revokeArtifactShare(_ id: String, share: String) async throws -> ArtifactShare {
        try await post("/v1/artifacts/\(Self.escape(id))/shares/\(Self.escape(share))/revoke", Optional<[String: String]>.none)
    }

    /// Moves each artifact of a project, or one artifact, to another target. Member route.
    /// Errors: `ProviderError.notFound` from an old daemon; `vendor` with code "400" for a bad target.
    public func moveArtifacts(_ m: ArtifactMove) async throws -> ArtifactMoveResult {
        try await post("/v1/artifacts/move", m)
    }

    /// Marks the Claude page of the artifact as shared. Member route. 403 to an agent: a person
    /// confirms the share in claude.ai. 409: the copy is not a published Claude page.
    public func artifactShared(_ id: String) async throws -> ArtifactRow {
        try await post("/v1/artifacts/\(Self.escape(id))/shared", Optional<[String: String]>.none)
    }

    /// The link of an artifact to one agent session, its history and the running sessions that a person can pick.
    /// Member route. Errors: `ProviderError.notFound` from an old daemon or for an unknown artifact.
    public func artifactSession(_ id: String) async throws -> ArtifactSessionPage {
        try await get("/v1/artifacts/\(Self.escape(id))/session")
    }

    /// Sets or clears the linked session: send one of `session`, `here` or `clear`. Member route. Errors:
    /// `ProviderError.notFound` from an old daemon or for an unknown artifact; `vendor` with the message of a 409.
    public func setArtifactSession(_ id: String, _ s: ArtifactSessionSet) async throws -> ArtifactSessionPage {
        try await post("/v1/artifacts/\(Self.escape(id))/session", s)
    }

    /// The project targets that this daemon has. Member route. Errors: `ProviderError.notFound` from an old daemon.
    public func artifactTargets() async throws -> ArtifactTargets { try await get("/v1/artifact-targets") }

    /// Pushes the project targets of the app to this daemon, and gives the new value. An app may
    /// call it; a daemon or a paired CLI gets 403.
    public func putArtifactTargets(_ t: ArtifactTargets) async throws -> ArtifactTargets {
        try await call("PUT", "/v1/artifact-targets", t)
    }

    /// Who reads the vendor data on the home daemon.
    public func vendorData() async throws -> VendorDataState { try await get("/v1/vendor-data") }

    /// Asks the daemon to read now. The call can take as long as `wait`.
    public func refreshVendorData(_ r: VendorRefresh) async throws -> VendorRefreshAnswer {
        var req = try json("POST", "/v1/vendor-data/refresh", r)
        req.timeoutInterval = TimeInterval((r.wait ?? 0) + 10)
        return try Self.decode(try await send(req))
    }

    package func request(_ path: String) -> URLRequest {
        var r = URLRequest(url: URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path)!,
                           timeoutInterval: timeout)
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        r.setValue(String(format: "%08x", UInt32.random(in: 0...UInt32.max)), forHTTPHeaderField: Self.requestID)
        return r
    }

    /// The app log and the daemon log both show it.
    public static let requestID = "X-Request-Id"

    package func get<T: Decodable>(_ path: String) async throws -> T {
        try Self.decode(try await send(request(path)))
    }

    package func post<T: Decodable, B: Encodable>(_ path: String, _ body: B) async throws -> T {
        try await call("POST", path, body)
    }

    package func call<T: Decodable, B: Encodable>(_ method: String, _ path: String, _ body: B?) async throws -> T {
        try Self.decode(try await send(try json(method, path, body)))
    }

    package func json<B: Encodable>(_ method: String, _ path: String, _ body: B?) throws -> URLRequest {
        var r = request(path)
        r.httpMethod = method
        // The loopback listener refuses a write that is not JSON, also with no body.
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            r.httpBody = try enc.encode(body)
        }
        return r
    }

    package func exchange(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do { return try await http.send(r) } catch let e as ProviderError { throw e } catch {
            throw ProviderError.transport(error.localizedDescription)
        }
    }

    package func send(_ r: URLRequest) async throws -> Data {
        let (data, resp) = try await exchange(r)
        return try Self.check(data, resp)
    }

    package static func check(_ data: Data, _ resp: HTTPURLResponse) throws -> Data {
        if (200..<300).contains(resp.statusCode) { return data }
        throw refusal(resp.statusCode, data)
    }

    /// The error of a reply that is not 2xx. A 403 with a JSON `{"error": ...}` body keeps the daemon text.
    public static func refusal(_ status: Int, _ data: Data) -> ProviderError {
        struct Body: Decodable { let error: String }
        let text = (try? JSONDecoder().decode(Body.self, from: data))?.error
        switch status {
        case 401: return .unauthorized
        case 403: return text.map { .vendor(code: "forbidden", message: $0) } ?? .forbidden
        case 404: return .notFound
        default: return .vendor(code: String(status), message: text ?? String(decoding: data.prefix(200), as: UTF8.self))
        }
    }

    /// ISO 8601 times with or without fractions, as the daemon writes them.
    package static let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            guard let date = parseISO(s) else {
                throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "not an ISO 8601 time: \(s)"))
            }
            return date
        }
        return dec
    }()

    package static func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try decoder.decode(T.self, from: data) } catch { throw ProviderError.decoding(String(describing: error)) }
    }
}

/// The daemon did not give a reply to an ask. The status is 409 (busy, unsupported), 504 (timeout), 410 (gone) or 502 (sendFailed).
public struct SessionAskError: Error, Hashable, Sendable, LocalizedError {
    /// A turn is active and the session takes no steering.
    public static let busy = "busy"
    /// OverSire cannot type into the session.
    public static let unsupported = "unsupported"
    /// The turn did not end in time.
    public static let timeout = "timeout"

    public let status: Int
    /// Open set: busy, unsupported, timeout, gone, sendFailed.
    public let code: String
    public let message: String
    /// The last lines of the screen, when the runtime has a screen.
    public let screenTail: String?

    public init(status: Int, code: String, message: String, screenTail: String? = nil) {
        self.status = status
        self.code = code
        self.message = message
        self.screenTail = screenTail
    }

    public var errorDescription: String? { message.isEmpty ? "The ask failed: \(code)" : message }
}
