import Foundation
import OverSireCore

extension MachineRuntime {
    /// The token usage of the group, from this daemon. A member daemon forwards the read to home.
    public func usage(_ q: UsageQuery) async throws -> TokenUsagePage { try await client.usage(q) }
}
