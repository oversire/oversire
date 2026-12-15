import Foundation
import OverSireCore

extension MachineRuntime {
    /// The agent time of an item, from this daemon. A member daemon forwards the read to home.
    /// A daemon with no feature `agent-time`, or a 404 of the route (an old home), gives `ProviderError.notFound`.
    public func agentTime(_ q: AgentTimeQuery) async throws -> AgentTimePage {
        try await needAgentTime()
        return try await client.agentTime(q)
    }

    /// One page of the spans of an item.
    public func agentSpans(_ q: AgentSpanQuery, after: Int?) async throws -> AgentSpanPage {
        try await needAgentTime()
        return try await client.agentSpans(q, after: after)
    }

    /// A manual tie or an untie of agent time. A member daemon sends the call to home.
    /// A daemon with no feature `agent-time-tie`, or a 404 of the route (an old home), gives `ProviderError.notFound`.
    public func tieTime(_ r: AgentSpanTieRequest) async throws -> AgentSpanTieResult {
        guard try await timeTieReady() else { throw ProviderError.notFound }
        return try await client.tieTime(r)
    }

    /// True when the daemon has the feature `agent-time-tie`.
    public func timeTieReady() async throws -> Bool { try await client.whoami().has(DaemonInfo.agentTimeTie) }

    private func needAgentTime() async throws {
        guard try await client.whoami().has(DaemonInfo.agentTime) else { throw ProviderError.notFound }
    }
}
