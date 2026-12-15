import Foundation

// The token usage on the home daemon (token-usage.json). A member forwards the route to home.
// An old daemon answers 404: `ProviderError.notFound`. A 400 or 503 keeps the daemon text: `.vendor(code:message:)`.
extension DaemonClient {
    /// A cold read of 30 days takes seconds on a slow home. A late answer is better than an error.
    public static let usageTimeout: TimeInterval = 20

    public func usage(_ q: UsageQuery) async throws -> TokenUsagePage {
        var c = URLComponents()
        c.queryItems = q.queryItems
        // Go reads "+" in a query as a space.
        let query = (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        var r = request("/v1/usage" + (query.isEmpty ? "" : "?" + query))
        r.timeoutInterval = Self.usageTimeout
        return try Self.decode(try await send(r))
    }
}
