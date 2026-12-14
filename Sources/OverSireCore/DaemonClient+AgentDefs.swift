import Foundation

// The agents and the defined accounts on the home daemon (agents.json, agent-account.json). The app writes the records
// through the store. These calls read the views and run the checks. A member forwards each route to home.
// An old daemon answers 404: `ProviderError.notFound`.
extension DaemonClient {
    public func agentList() async throws -> AgentList { try await get("/v1/agents") }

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
