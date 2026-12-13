import Foundation

/// The daemon refused a PUT of the approval settings because the revision is old.
public struct ApprovalConflict: Error, Hashable, Sendable {
    /// The settings now on the daemon. nil when the reply has no valid body.
    public let current: ApprovalSettings?
    public init(current: ApprovalSettings?) { self.current = current }
}

// Auto-approve and Keep going (approvals.json). An old daemon answers 404: `ProviderError.notFound`.
extension DaemonClient {
    public func approvalSettings() async throws -> ApprovalSettings { try await get("/v1/approvals/settings") }

    /// 409: `ApprovalConflict`. 400: `.vendor(code: "400", …)` with the daemon text.
    public func setApprovalSettings(_ s: ApprovalSettings) async throws -> ApprovalSettings {
        let (data, resp) = try await exchange(try json("PUT", "/v1/approvals/settings", s))
        if resp.statusCode == 409 {
            let current: ApprovalSettings? = try? Self.decode(data)
            throw ApprovalConflict(current: current)
        }
        return try Self.decode(try Self.check(data, resp))
    }

    public func approvalActivity(since: Date, limit: Int = 20) async throws -> ApprovalActivity {
        let t = ISO8601DateFormatter().string(from: since)
        return try await get("/v1/approvals/activity" + Self.query(["since": t, "limit": String(limit)]))
    }

    /// The user presses Wait for me. 404: the question is gone, `ProviderError.notFound`.
    public func holdKeepGoing(question id: String) async throws -> KeepGoingPlan {
        try await call("POST", "/v1/questions/\(Self.escape(id))/hold", Optional<KeepGoingSwitch>.none)
    }

    public func setKeepGoing(session id: String, on: Bool) async throws -> DaemonSession.Auto {
        try await call("PUT", "/v1/sessions/\(Self.escape(id))/keep-going", KeepGoingSwitch(on: on))
    }
}
