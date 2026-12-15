import Foundation

// The agents and the defined accounts on the home daemon (agents.json, agent-account.json). The app reads and writes
// them here (OVERSIRE-937). A member forwards each route to home. An old daemon answers 404: `ProviderError.notFound`.
// A 400 or 409 keeps the home text: `.vendor(code:message:)`. A 409 on a put means the record changed: read it again.
// `agent` names the agent that calls: home then makes an agent the actor of the event and refuses its remove.
extension DaemonClient {
    /// The header of an agent caller (server.AgentHeader).
    public static let agentHeader = "X-OverSire-Agent"

    public func agentList() async throws -> AgentList { try await get("/v1/agents") }

    /// The env for all agents (the record `*`). nil: home has none.
    public func allAgentsEnv() async throws -> AgentDef? {
        do { return (try await agentView(AgentDef.allAgents)).def } catch ProviderError.notFound { return nil }
    }

    /// Home sets `updatedAt` and `updatedBy`. The `updatedAt` of `d` is the stamp that the app read.
    public func putAgent(_ d: AgentDef, agent: String? = nil) async throws -> AgentView {
        try Self.decode(try await send(try write("PUT", "/v1/agents/\(Self.escape(d.name))", d, agent: agent)))
    }

    public func removeAgent(_ name: String, agent: String? = nil) async throws {
        _ = try await send(try write("DELETE", "/v1/agents/\(Self.escape(name))", Optional<AgentDef>.none, agent: agent))
    }

    public func putAgentAccount(_ a: AgentAccountDef, agent: String? = nil) async throws -> AgentAccountView {
        try Self.decode(try await send(try write("PUT", "/v1/agent-accounts/\(Self.escape(a.id))", a, agent: agent)))
    }

    public func removeAgentAccount(_ id: String, agent: String? = nil) async throws {
        _ = try await send(try write("DELETE", "/v1/agent-accounts/\(Self.escape(id))", Optional<AgentAccountDef>.none, agent: agent))
    }

    private func write<B: Encodable>(_ method: String, _ path: String, _ body: B?, agent: String?) throws -> URLRequest {
        var r = try json(method, path, body)
        if let agent, !agent.isEmpty { r.setValue(agent, forHTTPHeaderField: Self.agentHeader) }
        return r
    }

    public func agentView(_ name: String) async throws -> AgentView { try await get("/v1/agents/\(Self.escape(name))") }

    public func agentAccountView(_ id: String) async throws -> AgentAccountView { try await get("/v1/agent-accounts/\(Self.escape(id))") }

    /// Reads the limits with the env of the account. A failed check is `ok: false`, not an error.
    public func checkAgentAccount(_ id: String, machine: MachineName? = nil) async throws -> AgentAccountCheck {
        var r = try json("POST", "/v1/agent-accounts/\(Self.escape(id))/check", AgentAccountCheckRequest(machine: machine))
        r.timeoutInterval = Self.agentAccountsRefreshTimeout
        return try Self.decode(try await send(r))
    }

    /// One short turn with the env of the account of the agent.
    public func testAgent(_ name: String, _ req: AgentTestRequest = AgentTestRequest()) async throws -> AgentTestResult {
        var r = try json("POST", "/v1/agents/\(Self.escape(name))/test", req)
        r.timeoutInterval = Self.agentAccountsRefreshTimeout
        return try Self.decode(try await send(r))
    }

    /// `dryRun` reads the wrapper scripts and writes nothing. The answer holds env keys, never a value.
    public func importAgentAccounts(_ req: AgentAccountImportRequest) async throws -> AgentAccountImportResult {
        var r = try json("POST", "/v1/agent-accounts/import", req)
        r.timeoutInterval = Self.agentAccountsRefreshTimeout
        return try Self.decode(try await send(r))
    }
}
