import Foundation

// The rate cards and the account prices on the home daemon (prices.json). A member forwards each route to home.
// An old home answers 404: `ProviderError.notFound`. A 400 or 409 keeps the home text: `.vendor(code:message:)`.
// A 409 on a put means the record changed: read it again.
extension DaemonClient {
    public func prices() async throws -> PricesPage { try await get("/v1/prices") }

    /// `at` gives `inForce`: the row of each model on that day. The day is in `zone`, the zone of home.
    public func rateCard(_ id: String, at: Date? = nil, zone: TimeZone = .current) async throws -> RateCardView {
        try await get(Self.cardPath(id) + Self.query(["at": at.map { Self.day($0, zone) }]))
    }

    /// `import` marks the put as an import in the event row.
    public func putRateCard(_ c: RateCard, import imported: Bool = false) async throws -> RateCardView {
        try await call("PUT", Self.cardPath(c.id) + Self.query(["via": imported ? "import" : nil]), c)
    }

    /// Only a person removes a card. The built-in card resets.
    public func removeRateCard(_ id: String) async throws {
        _ = try await send(try json("DELETE", Self.cardPath(id), Optional<RateCard>.none))
    }

    public func accountPrice(_ account: String) async throws -> AccountPriceView { try await get(Self.pricePath(account)) }

    public func putAccountPrice(_ p: AccountPricing) async throws -> AccountPriceView { try await call("PUT", Self.pricePath(p.account), p) }

    private static func cardPath(_ id: String) -> String { "/v1/prices/cards/\(escape(id))" }
    private static func pricePath(_ account: String) -> String { "/v1/agent-accounts/\(escape(account))/price" }

    private static func day(_ d: Date, _ zone: TimeZone) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let p = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year ?? 1970, p.month ?? 1, p.day ?? 1)
    }
}
