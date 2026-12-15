import Foundation
import OverSireCore

// The rows and the text of the Prices tab, and the price lines of the Agents and Accounts tabs (OVERSIRE-902). No view code.
// Each number comes from a view of home. The app does not calculate a cost.

enum PriceText {
    /// "$200 a month" or "$2,000 a year".
    static func fee(_ p: AccountPricing) -> String {
        "\(CostFormat.usd(p.fee ?? 0)) a \(p.period == .yearly ? "year" : "month")"
    }

    /// "renews on the 3rd" or "renews on Mar 3".
    static func renews(_ p: AccountPricing) -> String {
        let day = p.renewDay ?? 1
        if p.period == .yearly {
            let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            return "renews on \(months[((p.renewMonth ?? 1) - 1) % 12]) \(day)"
        }
        return "renews on the \(CostFormat.ordinal(day))"
    }

    /// The name of a card, or its id when home has no such card.
    static func cardName(_ id: String, _ cards: [RateCardView]) -> String { cards.first { $0.card.id == id }?.card.name ?? id }

    /// "Subscription · $200 a month", "Rate card · Z.ai", "not set". For a card of the Accounts tab.
    static func summary(_ p: AccountPricing?, cards: [RateCardView]) -> String {
        guard let p else { return "not set" }
        switch p.kind {
        case .subscription: return "Subscription · " + fee(p)
        case .card: return "Rate card · " + cardName(p.card ?? "", cards)
        default: return "not set"
        }
    }

    /// The line of the Agents tab editor under the model.
    static func agentLine(_ v: AgentPriceView?, cards: [RateCardView], accountLabel: String?) -> String {
        guard let v else { return "Price: not read yet." }
        let onCard = v.card.map { cardName($0, cards) } ?? "Anthropic API"
        func rates(_ r: RateRow) -> String {
            "\(CostFormat.rateShort(r.input)) in, \(CostFormat.rateShort(r.output)) out, \(CostFormat.rateShort(r.cacheRead)) cache read for each 1M"
        }
        switch v.kind {
        case .card:
            guard let m = v.model, let r = v.row else {
                return "Price: \(v.model ?? "this model") has no row on \(onCard). Add it on the Prices tab."
            }
            return "Price: \(m) on \(onCard): \(rates(r))." + (v.discountPct.map { $0 > 0 ? " A discount of \(Int($0.rounded()))% applies." : "" } ?? "")
        case .subscription:
            let pay = "The account pays a subscription, so the cost is a share of \(CostFormat.usd(v.fee ?? 0)) a \(v.period == .yearly ? "year" : "month")."
            guard let m = v.model else { return "Price: \(pay)" }
            guard let r = v.row else { return "Price: \(m) has no row on \(onCard), so OverSire weighs its tokens by kind. \(pay)" }
            return "Price: \(m) on \(onCard): \(rates(r)). \(pay)"
        default:
            return "Price: none. The account has no price" + (accountLabel.map { ": set it for \($0) on the Prices tab." } ?? ".")
        }
    }

    /// The cell of the Agents table: "$4 / $20", "Subscription · ≈ 3.0%", "—".
    static func agentCell(_ v: AgentPriceView?) -> (text: String, warn: Bool) {
        guard let v else { return ("—", false) }
        switch v.kind {
        case .card:
            guard let r = v.row else { return ("⚠ no row", true) }
            return ("\(CostFormat.rateShort(r.input)) / \(CostFormat.rateShort(r.output))", false)
        case .subscription:
            return ("Subscription" + (v.factor.map { " · ≈ \(CostFormat.percent($0))" } ?? ""), false)
        default: return ("—", false)
        }
    }
}

/// One line of the account table.
struct PriceRowModel: Equatable {
    var account: String
    var title: String
    var sub: String
    var login: String
    var mark: String
    var kind: String
    var detail: String
    var tokens: String
    var list: String
    var listWarn: Bool
    var cost: String
    var share: String?

    var label: String {
        var out = "\(title). \(kind)\(detail.isEmpty ? "" : ", " + detail). \(tokens) tokens"
        out += ". At list price \(list.replacingOccurrences(of: "⚠", with: "not priced:")). Estimated cost \(cost)"
        if let share { out += ", \(share) of the list price" }
        return out
    }
}

struct PricesTabModel: Equatable {
    /// The rows that show with the fold closed, in the order of the page.
    var rows: [PriceRowModel]
    /// The accounts with no tokens and no price, in the fold. Empty with fewer than two: one idle account is a plain row.
    var idle: [PriceRowModel]
    var unpriced: [UnpricedModel]

    static let idleSub = "no tokens, not priced"
    var idleTitle: String { "\(idle.count) idle accounts" }

    init(page: PricesPage, accounts: [AgentAccountDef], agents: [CatalogAgent]) {
        func defOf(_ id: String) -> AgentAccountDef? { accounts.first { $0.id == id } }
        func sub(_ v: AccountPriceView) -> String {
            if v.macLogin == true { return "no account set" }
            let names = v.agentNames(agents)
            let who = names.isEmpty ? "no agent yet" : names.count <= 2 ? names.joined(separator: ", ") : "\(names.count) agents"
            let how: String
            switch defOf(v.account)?.login {
            case .subscription?: how = "each Mac login"
            case .oauth?: how = "OAuth token on home"
            case .apiKey?: how = "API key on home"
            default: how = ""
            }
            return how.isEmpty ? who : who + " · " + how
        }
        func login(_ v: AccountPriceView) -> String {
            if v.macLogin == true { return "each Mac" }
            switch defOf(v.account)?.login {
            case .subscription?: return "subscription"
            case .oauth?: return "token"
            case .apiKey?: return "api_key"
            default: return "—"
            }
        }
        func row(_ v: AccountPriceView) -> PriceRowModel {
            let p = v.pricing
            let c = v.cost
            var m = PriceRowModel(account: v.account, title: v.label ?? defOf(v.account)?.displayLabel ?? v.account, sub: sub(v),
                                  login: login(v), mark: "○", kind: "Not priced", detail: "", tokens: v.tokens == 0 ? "—" : CostFormat.tokens(v.tokens),
                                  list: "—", listWarn: false, cost: "—", share: nil)
            switch p.kind {
            case .subscription:
                m.mark = "◷"
                m.kind = "Subscription"
                m.detail = PriceText.fee(p) + ", " + PriceText.renews(p)
            case .card:
                m.mark = "▦"
                m.kind = "Rate card"
                m.detail = PriceText.cardName(p.card ?? "", page.cards) + (p.discountPct.map { $0 > 0 ? " · \(Int($0.rounded()))% off" : "" } ?? "")
            default:
                m.detail = v.tokens == 0 ? "set a price when an agent uses them" : "tokens only"
            }
            guard v.tokens > 0 else { return m }
            if p.kind == .none {
                if let r = v.referenceUsd { m.list = CostFormat.usd(r) }
                m.cost = "○ not priced"
                return m
            }
            let unpriced = !(c.unpricedModels ?? []).isEmpty
            if c.listUsd == 0, unpriced {
                m.list = "⚠ not priced"
                m.listWarn = true
            } else {
                m.list = CostFormat.usd(c.listUsd) + (unpriced ? " ⚠" : "")
                m.listWarn = unpriced
            }
            // A subscription total is the fee, so only a card cost is marked as an estimate.
            m.cost = p.kind == .subscription ? CostFormat.usd(c.usd) : CostFormat.cost(c)
            if p.kind == .subscription, c.listUsd > 0 { m.share = CostFormat.percent(c.usd / c.listUsd) }
            return m
        }
        let isIdle = { (v: AccountPriceView) in v.tokens == 0 && v.pricing.kind == .none && v.macLogin != true }
        let fold = page.accounts.filter(isIdle).count >= 2
        rows = page.accounts.filter { !(fold && isIdle($0)) }.map(row)
        idle = fold ? page.accounts.filter(isIdle).map(row) : []
        unpriced = page.unpriced
    }

    func row(for account: String) -> PriceRowModel? { (rows + idle).first { $0.account == account } }

    /// The first row of the table with the fold closed.
    var firstShown: String? { rows.first?.account ?? idle.first?.account }
}

// MARK: Pricing editor

/// The fields of the pricing editor as text. Save builds the record, and the record checks itself.
struct PricingDraft: Equatable {
    var kind: PricingKind
    var fee = ""
    var period: PricePeriod = .monthly
    var renewDay = "1"
    var renewMonth = "1"
    var weighCard = RateCard.builtInID
    var card = ""
    var discount = ""

    init(kind: PricingKind = .none) { self.kind = kind }

    init(_ p: AccountPricing, firstCard: String?) {
        kind = p.kind
        if let f = p.fee { fee = CostFormat.rate(f) }
        period = p.period ?? .monthly
        renewDay = String(p.renewDay ?? 1)
        renewMonth = String(p.renewMonth ?? 1)
        weighCard = p.weighCard ?? RateCard.builtInID
        card = p.card ?? firstCard ?? ""
        if let d = p.discountPct { discount = CostFormat.rate(d) }
    }

    /// The record, or the problems. A bad number gives its own line.
    func pricing(account: String) -> (AccountPricing?, [String]) {
        var bad: [String] = []
        func number(_ s: String, _ what: String) -> Double? {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return nil }
            guard let v = Double(t) else { bad.append("\(what) is a number."); return nil }
            return v
        }
        var p = AccountPricing(account: account, kind: kind)
        switch kind {
        case .subscription:
            p.fee = number(fee, "The fee")
            p.period = period
            p.renewDay = Int(renewDay.trimmingCharacters(in: .whitespaces))
            if p.renewDay == nil { bad.append("The renew day is a number from 1 to 31.") }
            if period == .yearly {
                p.renewMonth = Int(renewMonth.trimmingCharacters(in: .whitespaces))
                if p.renewMonth == nil { bad.append("The renew month is a number from 1 to 12.") }
            }
            p.weighCard = weighCard
        case .card:
            p.card = card.isEmpty ? nil : card
            if !discount.trimmingCharacters(in: .whitespaces).isEmpty { p.discountPct = number(discount, "The discount") }
        default: break
        }
        guard bad.isEmpty else { return (nil, bad) }
        let problems = p.problems()
        return problems.isEmpty ? (p, []) : (nil, problems)
    }
}

/// The box "How OverSire spreads the fee". Every number is from the view of home.
struct PricingMath: Equatable {
    var usageLabel: String
    var usage: String
    var fee: String
    var factor: String
    var exampleLabel: String?
    var example: String?
    var note: String

    init?(_ v: AccountPriceView, zone: String, cards: [RateCardView]) {
        guard v.pricing.kind == .subscription, let weighed = v.weighedUsd, let factor = v.factor else { return nil }
        let weigh = v.pricing.weighCard ?? RateCard.builtInID
        usageLabel = weigh == RateCard.builtInID ? "Usage this period, at the reference card" : "Usage this period, at the card \(PriceText.cardName(weigh, cards))"
        usage = CostFormat.usd(weighed)
        fee = CostFormat.usd(v.pricing.fee ?? 0)
        self.factor = CostFormat.factor(factor)
        if let e = v.example {
            exampleLabel = "\(e.item): \(CostFormat.usd(e.listUsd)) at list price"
            example = CostFormat.usd(e.usd)
        }
        let until = CostFormat.monthDay(v.period.until, zone: zone)
        note = v.period.ended ? "The period ended on \(until). The factor is final."
            : "Until \(until) the factor can change, so the costs of this period show as provisional (≈)."
    }
}

// MARK: Rate cards

enum RateField: Int, CaseIterable {
    case input, output, write5m, write1h, cacheRead

    var title: String { ["Input", "Output", "Write 5m", "Write 1h", "Cache read"][rawValue] }

    func value(_ r: RateRow) -> Double { [r.input, r.output, r.write5m, r.write1h, r.cacheRead][rawValue] }

    func set(_ r: inout RateRow, _ v: Double) {
        switch self {
        case .input: r.input = v
        case .output: r.output = v
        case .write5m: r.write5m = v
        case .write1h: r.write1h = v
        case .cacheRead: r.cacheRead = v
        }
    }

    /// "Output price of claude-opus-5-5 from Nov 1, 2026".
    func label(model: String, date: String) -> String { "\(title) price of \(model) from \(CostFormat.day(date))" }
}

/// A refusal of a card edit, in one line for the person.
struct RateProblem: Error, Equatable {
    let text: String
}

/// A row that is not on the card yet: it saves when the model and all five prices are valid.
struct PendingRate: Equatable {
    var model = ""
    var values: [RateField: String] = [:]

    var complete: Bool { rate(validFrom: "2000-01-01") != nil }

    func rate(validFrom: String) -> RateRow? {
        let m = model.trimmingCharacters(in: .whitespaces)
        guard !m.isEmpty else { return nil }
        var v: [RateField: Double] = [:]
        for f in RateField.allCases {
            guard let d = Double((values[f] ?? "").trimmingCharacters(in: .whitespaces)) else { return nil }
            v[f] = d
        }
        return RateRow(model: m, validFrom: validFrom, input: v[.input]!, output: v[.output]!, write5m: v[.write5m]!, write1h: v[.write1h]!,
                       cacheRead: v[.cacheRead]!)
    }
}

extension RateCard {
    /// The days of the rows, in order.
    var days: [String] { Array(Set(rows.map(\.validFrom))).sorted() }

    /// The row of a model on a day.
    func index(model: String, on day: String) -> Int? { rows.firstIndex { $0.model == model && $0.validFrom == day } }

    /// The rows of one day, in card order.
    func rows(on day: String) -> [(index: Int, row: RateRow)] {
        rows.enumerated().filter { $0.element.validFrom == day }.map { ($0.offset, $0.element) }
    }

    /// The latest day on or before `today`, else the first day.
    func shownDay(today: String) -> String? { days.last { $0 <= today } ?? days.first }

    func setting(_ field: RateField, at index: Int, to text: String) throws -> RateCard {
        guard let v = Double(text.trimmingCharacters(in: .whitespaces)) else { throw RateProblem(text: "Type a number, for example 4 or 0.125.") }
        var c = self
        field.set(&c.rows[index], v)
        if let p = c.problems().first { throw RateProblem(text: p) }
        return c
    }

    func adding(_ row: RateRow) throws -> RateCard {
        var c = self
        c.rows.append(row)
        if let p = c.problems().first { throw RateProblem(text: p) }
        return c
    }

    /// New rates from a day: the rows of `source` copy to `day`.
    func copying(from source: String, to day: String) throws -> RateCard {
        guard CostFormat.validDay(day) else { throw RateProblem(text: "The date is a day, YYYY-MM-DD.") }
        guard !days.contains(day) else { throw RateProblem(text: "The card has rates from \(CostFormat.day(day)) already.") }
        var c = self
        for r in rows(on: source).map(\.row) {
            var n = r
            n.validFrom = day
            c.rows.append(n)
        }
        return c
    }

    /// A card from JSON that may lack `id` and `updatedAt`. The id comes from the name.
    /// A card that exists keeps its `updatedAt`, so home accepts the put.
    static func fromJSON(_ data: Data, existing: [RateCard]) throws -> RateCard {
        guard var o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw RateProblem(text: "The file is not a JSON object.") }
        if o["id"] == nil, let name = o["name"] as? String, let id = id(fromName: name) { o["id"] = id }
        o["updatedAt"] = "2000-01-01T00:00:00Z"
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var c: RateCard
        do { c = try dec.decode(RateCard.self, from: try JSONSerialization.data(withJSONObject: o)) } catch {
            throw RateProblem(text: "The file is not a rate card: it needs a name and rows with model, validFrom and the five prices.")
        }
        c.updatedAt = existing.first { $0.id == c.id }?.updatedAt ?? Date()
        return c
    }

    /// The id of a new card from its name: "Open Router" gives "open-router". nil: no usable letter or digit.
    static func id(fromName name: String) -> String? {
        var slug = ""
        for c in name.lowercased() {
            if c.isASCII, c.isLetter || c.isNumber { slug.append(c) } else if !slug.isEmpty, !slug.hasSuffix("-") { slug.append("-") }
        }
        slug = String(slug.prefix(48))
        while slug.hasSuffix("-") { slug.removeLast() }
        return validID(slug) ? slug : nil
    }
}

extension AccountPriceView {
    /// The agents of the account, for the editor title. A Mac login row has the agents of its harness with no account.
    func agentNames(_ agents: [CatalogAgent]) -> [String] {
        let harness = macLogin == true ? AgentAccountDef.loginHarness(account) : nil
        return agents.filter { a in harness.map { a.def.account == nil && a.def.cli == $0 } ?? (a.def.account == account) }.map(\.name).sorted()
    }
}
