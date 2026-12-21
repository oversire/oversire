import Foundation

// The pace of the agent accounts of the group (pace.json). Home routes only.
// A member that is not home answers 409 `{"error":"<home> is home"}`: `.vendor(code: "409", …)`.
extension DaemonClient {
    /// `account` filters the page to one account. An old home throws `ProviderError.notFound`.
    public func pace(account: AgentAccountID? = nil) async throws -> PacePage {
        try await get("/v1/pace" + Self.query(["account": account?.rawValue]))
    }

    /// A PUT sends the revision that it read. An old revision gives `.vendor(code: "409", …)`, a bad value `.vendor(code: "400", …)`.
    public func setPaceSettings(_ s: PaceSettings) async throws -> PaceSettings {
        try await call("PUT", "/v1/pace/settings", s)
    }
}
