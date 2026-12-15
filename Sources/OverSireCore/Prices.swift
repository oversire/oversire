import Foundation

// ─── Prices ─────────────────────────────────────────────────────────────────
// The price of each agent account and the estimated cost. Home keeps the rate cards (collection
// rate-cards) and the pricing of each account (collection agent-prices), and calculates the cost in one
// place. A cost is never stored. The JSON form is in Contract/schema/store.json (RateRow, RateCard,
// AccountPricing), token-usage.json (CostKinds, UsageCost) and prices.json. USD only.

/// How an account is priced. Open set: subscription, card, none.
public struct PricingKind: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// A fee for each period, spread over the work of the period.
    public static let subscription: PricingKind = "subscription"
    /// A rate card: a price for each 1M tokens of each model.
    public static let card: PricingKind = "card"
    /// No price. The tokens show as not priced.
    public static let none: PricingKind = "none"
}

/// The period of a subscription fee. Open set: monthly, yearly.
public struct PricePeriod: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let monthly: PricePeriod = "monthly"
    public static let yearly: PricePeriod = "yearly"
}

/// One price row of a rate card: the price of one model from one day. USD for each 1M tokens.
public struct RateRow: Codable, Hashable, Sendable {
    public var model: String
    /// The first day of the row, `YYYY-MM-DD`.
    public var validFrom: String
    public var input: Double
    /// Includes the reasoning tokens.
    public var output: Double
    public var write5m: Double
    public var write1h: Double
    public var cacheRead: Double
    public var note: String?

    public init(model: String, validFrom: String, input: Double, output: Double, write5m: Double, write1h: Double,
                cacheRead: Double, note: String? = nil) {
        self.model = model
        self.validFrom = validFrom
        self.input = input
        self.output = output
        self.write5m = write5m
        self.write1h = write1h
        self.cacheRead = cacheRead
        self.note = note
    }

    /// The compare form of a model id: lower case, no `[..]` suffix, no vendor prefix, no Bedrock or date suffix.
    /// The Go function `wire.NormalModel` follows the same five steps.
    public static func normalModel(_ id: String) -> String {
        var s = id.trimmingCharacters(in: .whitespaces).lowercased()
        s.replace(/\[[^\]]*\]$/, with: "")
        if let i = s.lastIndex(of: "/") { s = String(s[s.index(after: i)...]) }
        s.replace(/^(us|eu|apac|global)\./, with: "")
        s.replace(/^anthropic\./, with: "")
        s.replace(/-v\d+(:\d+)?$/, with: "")
        s.replace(/(@|-)\d{8}$/, with: "")
        return s
    }
}

/// Collection rate-cards. The id is `id`. The id `anthropic-api` replaces the built-in reference card.
public struct RateCard: StoreRecord {
    public static let collection = "rate-cards"
    public static let builtInID = "anthropic-api"
    public static let maxRows = 500

    public var id: String
    public var name: String
    public var provider: String?
    public var discountPct: Double?
    /// The model of the row whose input price is one weight unit for a model with no row.
    public var baseModel: String?
    public var rows: [RateRow]
    public var updatedAt: Date
    public var updatedBy: String?

    public init(id: String, name: String, provider: String? = nil, discountPct: Double? = nil, baseModel: String? = nil,
                rows: [RateRow] = [], updatedAt: Date = Date(), updatedBy: String? = nil) {
        self.id = id
        self.name = name
        self.provider = provider
        self.discountPct = discountPct
        self.baseModel = baseModel
        self.rows = rows
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
    }

    public static func validID(_ s: String) -> Bool { s.wholeMatch(of: /[a-z0-9][a-z0-9-]{0,47}/) != nil }

    /// The problems of the card, one line each, in a fixed order. The Go `RateCard.Problems` gives the same lines.
    public func problems() -> [String] {
        var out: [String] = []
        if !Self.validID(id) { out.append("The card id has 1 to 48 characters: a-z, 0-9 and -.") }
        if name.isEmpty || name.count > 80 { out.append("The name has 1 to 80 characters.") }
        if let p = provider, p.isEmpty || p.count > 40 { out.append("The provider has 1 to 40 characters.") }
        if let d = discountPct, !PriceRules.inRange(d, 0, 100) { out.append("The discount is a number from 0 to 100.") }
        if let b = baseModel {
            if b.isEmpty || b.count > 200 { out.append("The base model has 1 to 200 characters.") }
            else if !rows.contains(where: { $0.model == b || RateRow.normalModel($0.model) == RateRow.normalModel(b) }) {
                out.append("The base model \(b) has no row.")
            }
        }
        if rows.count > Self.maxRows { out.append("A card has at most \(Self.maxRows) rows.") }
        for (i, r) in rows.enumerated() {
            let n = i + 1
            if r.model.isEmpty || r.model.count > 200 || r.model.unicodeScalars.contains(where: PriceRules.isControl) {
                out.append("Row \(n): the model has 1 to 200 characters, with no control character.")
            }
            if !PriceRules.validDay(r.validFrom) { out.append("Row \(n): validFrom is a day, YYYY-MM-DD.") }
            for (key, v) in [("input", r.input), ("output", r.output), ("write5m", r.write5m), ("write1h", r.write1h), ("cacheRead", r.cacheRead)]
            where !PriceRules.money(v, 0, 10000) {
                out.append("Row \(n): \(key) is a number from 0 to 10000 with at most 6 decimals.")
            }
            if let note = r.note, note.isEmpty || note.count > 120 { out.append("Row \(n): the note has 1 to 120 characters.") }
        }
        var seen: [String: (row: Int, model: String)] = [:]
        for (i, r) in rows.enumerated() {
            let key = RateRow.normalModel(r.model) + "|" + r.validFrom
            if let first = seen[key] {
                out.append("Rows \(first.row) and \(i + 1): the models \(first.model) and \(r.model) are the same model on \(r.validFrom).")
            } else {
                seen[key] = (i + 1, r.model)
            }
        }
        return out
    }
}

/// Collection agent-prices. The id is `account`. How one defined account is priced.
public struct AccountPricing: StoreRecord {
    public static let collection = "agent-prices"
    public static let maxFee = 100_000.0

    public var account: String
    public var kind: PricingKind
    /// USD for each period. Subscription only.
    public var fee: Double?
    /// Subscription only. Absent: monthly.
    public var period: PricePeriod?
    /// Subscription only. Absent: 1.
    public var renewDay: Int?
    /// Yearly only. Absent: 1.
    public var renewMonth: Int?
    /// Subscription only. The card that weighs the tokens. Absent: `anthropic-api`.
    public var weighCard: String?
    /// Card only.
    public var card: String?
    /// Card only. It multiplies with the discount of the card.
    public var discountPct: Double?
    public var updatedAt: Date
    public var updatedBy: String?

    public var id: String { account }

    public init(account: String, kind: PricingKind, fee: Double? = nil, period: PricePeriod? = nil, renewDay: Int? = nil,
                renewMonth: Int? = nil, weighCard: String? = nil, card: String? = nil, discountPct: Double? = nil,
                updatedAt: Date = Date(), updatedBy: String? = nil) {
        self.account = account
        self.kind = kind
        self.fee = fee
        self.period = period
        self.renewDay = renewDay
        self.renewMonth = renewMonth
        self.weighCard = weighCard
        self.card = card
        self.discountPct = discountPct
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
    }

    /// The problems of the pricing, one line each, in a fixed order. The Go `AccountPricing.Problems` gives the same lines.
    public func problems() -> [String] {
        var out: [String] = []
        if !AgentAccountDef.validID(account) { out.append("The account id is <harness>:<name>, for example claude:btd.") }
        if let c = card, !RateCard.validID(c) { out.append("The card id has 1 to 48 characters: a-z, 0-9 and -.") }
        if let c = weighCard, !RateCard.validID(c) { out.append("The weigh card id has 1 to 48 characters: a-z, 0-9 and -.") }
        func only(_ field: String, _ present: Bool, for kind: String) {
            if present { out.append("\(field) is only for the kind \(kind).") }
        }
        switch kind {
        case .subscription:
            if let f = fee {
                if !PriceRules.money(f, 0.000001, Self.maxFee) { out.append("The fee is a number above 0 and at most 100000, with at most 6 decimals.") }
            } else {
                out.append("A subscription needs a fee.")
            }
            if let p = period, p != .monthly, p != .yearly { out.append("The period is monthly or yearly.") }
            if let d = renewDay, !(1...31).contains(d) { out.append("The renew day is a number from 1 to 31.") }
            if let m = renewMonth {
                if period != .yearly { out.append("renewMonth is only for the period yearly.") }
                else if !(1...12).contains(m) { out.append("The renew month is a number from 1 to 12.") }
            }
            only("card", card != nil, for: "card")
            only("discountPct", discountPct != nil, for: "card")
        case .card:
            if card == nil { out.append("A rate card account needs a card.") }
            if let d = discountPct, !PriceRules.inRange(d, 0, 100) { out.append("The discount is a number from 0 to 100.") }
            only("fee", fee != nil, for: "subscription")
            only("period", period != nil, for: "subscription")
            only("renewDay", renewDay != nil, for: "subscription")
            only("renewMonth", renewMonth != nil, for: "subscription")
            only("weighCard", weighCard != nil, for: "subscription")
        case .none:
            for (field, present) in [("fee", fee != nil), ("period", period != nil), ("renewDay", renewDay != nil), ("renewMonth", renewMonth != nil),
                                     ("weighCard", weighCard != nil), ("card", card != nil), ("discountPct", discountPct != nil)] where present {
                out.append("\(field) is not for the kind none.")
            }
        default:
            out.append("The kind is subscription, card or none.")
        }
        return out
    }
}

enum PriceRules {
    static func inRange(_ v: Double, _ lo: Double, _ hi: Double) -> Bool { v.isFinite && v >= lo && v <= hi }

    /// A number in [lo, hi] with at most 6 decimals.
    static func money(_ v: Double, _ lo: Double, _ hi: Double) -> Bool {
        inRange(v, lo, hi) && abs(v * 1e6 - (v * 1e6).rounded()) < 0.01
    }

    static func isControl(_ s: Unicode.Scalar) -> Bool { s.value < 0x20 || s.value == 0x7f }

    static func validDay(_ s: String) -> Bool {
        guard s.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil else { return false }
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, (1...12).contains(p[1]), p[2] >= 1 else { return false }
        let leap = (p[0] % 4 == 0 && p[0] % 100 != 0) || p[0] % 400 == 0
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return p[2] <= days[p[1] - 1]
    }
}

// ─── Cost ───────────────────────────────────────────────────────────────────

/// The parts of `UsageCost.usd`, for each token kind. USD.
public struct CostKinds: Codable, Hashable, Sendable {
    public var input: Double
    /// Includes the reasoning tokens.
    public var output: Double
    public var cacheRead: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double

    public init(input: Double = 0, output: Double = 0, cacheRead: Double = 0, cacheWrite5m: Double = 0, cacheWrite1h: Double = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
    }
}

/// The estimated cost of a group of rows. The home daemon calculates it. A subscription spreads its fee over
/// the work of its period, and the cost is provisional until the period ends.
public struct UsageCost: Codable, Hashable, Sendable {
    public var usd: Double
    /// The value at list price of the priced tokens.
    public var listUsd: Double
    public var provisional: Bool
    /// The tokens with no cost: no pricing, or a model with no row on the rate card.
    public var unpricedTokens: Int
    public var unpricedModels: [String]?
    public var byKind: CostKinds?

    public init(usd: Double, listUsd: Double, provisional: Bool, unpricedTokens: Int, unpricedModels: [String]? = nil,
                byKind: CostKinds? = nil) {
        self.usd = usd
        self.listUsd = listUsd
        self.provisional = provisional
        self.unpricedTokens = unpricedTokens
        self.unpricedModels = unpricedModels
        self.byKind = byKind
    }
}

// ─── Views of GET /v1/prices ────────────────────────────────────────────────

/// One rate card with what home knows about it.
public struct RateCardView: Codable, Hashable, Sendable {
    public var card: RateCard
    /// The card is the built-in Anthropic API card, edited or not.
    public var builtIn: Bool
    /// A store record replaces the built-in card.
    public var edited: Bool
    /// The distinct `validFrom` days of the rows, in order.
    public var dates: [String]
    public var usedBy: [String]
    public var weighFor: [String]
    /// Only with `at`: one row for each model, the row of that day.
    public var inForce: [RateRow]?

    public init(card: RateCard, builtIn: Bool, edited: Bool, dates: [String], usedBy: [String], weighFor: [String], inForce: [RateRow]? = nil) {
        self.card = card
        self.builtIn = builtIn
        self.edited = edited
        self.dates = dates
        self.usedBy = usedBy
        self.weighFor = weighFor
        self.inForce = inForce
    }
}

/// The period of an account now.
public struct AccountPeriod: Codable, Hashable, Sendable {
    public var since: Date
    public var until: Date
    public var ended: Bool

    public init(since: Date, until: Date, ended: Bool) {
        self.since = since
        self.until = until
        self.ended = ended
    }
}

/// The item with the largest list value of the account in the period.
public struct CostExample: Codable, Hashable, Sendable {
    public var item: String
    public var listUsd: Double
    public var usd: Double

    public init(item: String, listUsd: Double, usd: Double) {
        self.item = item
        self.listUsd = listUsd
        self.usd = usd
    }
}

/// One defined account, or the Mac login of one harness, with its pricing, its tokens and its cost in the period.
public struct AccountPriceView: Codable, Hashable, Sendable {
    public var account: String
    public var label: String?
    /// Kind none when no record exists.
    public var pricing: AccountPricing
    public var period: AccountPeriod
    public var tokens: Int
    public var cost: UsageCost
    /// Subscription only: fee divided by `weighedUsd`.
    public var factor: Double?
    /// Subscription only: the weighed value of all rows of the account in the period.
    public var weighedUsd: Double?
    public var example: CostExample?
    /// The usage with no defined account of one harness. The account is `<harness>:login`.
    public var macLogin: Bool?
    /// Kind none only: the value of the tokens on `referenceCard`, the reference card of the provider.
    public var referenceUsd: Double?
    public var referenceCard: String?

    public init(account: String, label: String? = nil, pricing: AccountPricing, period: AccountPeriod, tokens: Int, cost: UsageCost,
                factor: Double? = nil, weighedUsd: Double? = nil, example: CostExample? = nil, macLogin: Bool? = nil,
                referenceUsd: Double? = nil, referenceCard: String? = nil) {
        self.account = account
        self.label = label
        self.pricing = pricing
        self.period = period
        self.tokens = tokens
        self.cost = cost
        self.factor = factor
        self.weighedUsd = weighedUsd
        self.example = example
        self.macLogin = macLogin
        self.referenceUsd = referenceUsd
        self.referenceCard = referenceCard
    }
}

/// The price of one agent: the pricing of its account plus the row of its model, today.
public struct AgentPriceView: Codable, Hashable, Sendable {
    public var agent: String
    public var account: String?
    public var kind: PricingKind
    public var card: String?
    public var model: String?
    /// The row on the rate card of the account (kind card) or on the weigh card (kind subscription).
    public var row: RateRow?
    public var discountPct: Double?
    public var fee: Double?
    public var period: PricePeriod?
    public var factor: Double?

    public init(agent: String, account: String? = nil, kind: PricingKind, card: String? = nil, model: String? = nil, row: RateRow? = nil,
                discountPct: Double? = nil, fee: Double? = nil, period: PricePeriod? = nil, factor: Double? = nil) {
        self.agent = agent
        self.account = account
        self.kind = kind
        self.card = card
        self.model = model
        self.row = row
        self.discountPct = discountPct
        self.fee = fee
        self.period = period
        self.factor = factor
    }
}

/// A model with tokens in the last 30 days and no row on any card.
public struct UnpricedModel: Codable, Hashable, Sendable {
    public var model: String
    public var tokens: Int
    public var accounts: [String]

    public init(model: String, tokens: Int, accounts: [String]) {
        self.model = model
        self.tokens = tokens
        self.accounts = accounts
    }
}

/// The answer of `GET /v1/prices`.
public struct PricesPage: Codable, Hashable, Sendable {
    public var at: Date
    /// The time zone of home.
    public var tz: String
    public var cards: [RateCardView]
    public var accounts: [AccountPriceView]
    public var agents: [AgentPriceView]
    public var unpriced: [UnpricedModel]

    public init(at: Date, tz: String, cards: [RateCardView], accounts: [AccountPriceView], agents: [AgentPriceView], unpriced: [UnpricedModel]) {
        self.at = at
        self.tz = tz
        self.cards = cards
        self.accounts = accounts
        self.agents = agents
        self.unpriced = unpriced
    }
}
