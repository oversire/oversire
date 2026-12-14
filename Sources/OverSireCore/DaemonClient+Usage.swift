import Foundation

// The token usage on the home daemon (token-usage.json). A member forwards the route to home.
// An old daemon answers 404: `ProviderError.notFound`. A 400 or 503 keeps the daemon text: `.vendor(code:message:)`.
extension DaemonClient {
    public func usage(_ q: UsageQuery) async throws -> TokenUsagePage {
        var c = URLComponents()
        c.queryItems = q.queryItems
        // Go reads "+" in a query as a space.
        let query = (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return try await get("/v1/usage" + (query.isEmpty ? "" : "?" + query))
    }
}
