import Foundation

// The agent accounts of the group (agent-account.json). Home routes only.
// A member that is not home answers 409 `{"error":"<home> is home"}`: `.vendor(code: "409", …)`.
extension DaemonClient {
    /// A fresh read asks each daemon of the group, so it can take long.
    public static let agentAccountsRefreshTimeout: TimeInterval = 30

    /// `refresh` reads the limits again. An old home throws `ProviderError.notFound`.
    public func agentAccounts(refresh: Bool = false) async throws -> AgentAccountsPage {
        guard refresh else { return try await get("/v1/agent-accounts") }
        var r = request("/v1/agent-accounts" + Self.query(["refresh": "1"]))
        r.timeoutInterval = Self.agentAccountsRefreshTimeout
        return try Self.decode(try await send(r))
    }

    /// A 404 for an unknown account or window keeps the home text: `.vendor(code: "404", …)`.
    public func ackAgentAccounts(_ req: AgentAccountAckRequest) async throws -> AgentAccountAckResult {
        let (data, resp) = try await exchange(try json("POST", "/v1/agent-accounts/ack", req))
        if resp.statusCode == 404, let text = Self.errorText(data) { throw ProviderError.vendor(code: "404", message: text) }
        return try Self.decode(try Self.check(data, resp))
    }

    /// A bad pair gives `.vendor(code: "400", …)` with the home text.
    public func setAgentLimitLevels(_ levels: AgentLimitLevels) async throws -> AgentLimitLevels {
        try await call("PUT", "/v1/agent-accounts/levels", levels)
    }
}
