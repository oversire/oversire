import Foundation
import OverSireCore
import OverSireAssistant

// The price actions (OVERSIRE-902). Each one calls the home daemon through PriceBook.
// The CLI has its own commands: `oversire agent prices ...` and `oversire agent account price`.
struct PriceActions {
    let link: ActionLink
    var book: @MainActor @Sendable () -> PriceBook = { PRICES }

    var specs: [ActionSpec] { [list, card, saveCard, removeCard, setAccount] }

    private static let cardID = ("string", "The id of the rate card, for example anthropic-api.")

    @MainActor private func home(_ book: PriceBook) async -> ActionResult? {
        if book.page == nil { await book.load() }
        guard book.page != nil else { return .failed(book.status.text ?? "The home daemon sent no prices.") }
        return nil
    }

    private var list: ActionSpec {
        let book = book
        return ActionSpec(id: "prices.list", title: "Prices",
                          help: "Reads the rate cards, the price and the cost of each agent account, the price of each agent, and the models with no price, from the home daemon.",
                          kind: .read, input: ActionSpec.noArgs) { _ in
            let b = await MainActor.run { book() }
            if let e = await home(b) { return e }
            guard let page = await b.page else { return .failed("The home daemon sent no prices.") }
            let n = page.cards.count, m = page.accounts.count
            return .ok(summary: "\(n) rate \(n == 1 ? "card" : "cards"), \(m) \(m == 1 ? "account" : "accounts"), \(page.unpriced.count) with no price.",
                       data: JSONValue(encoding: page))
        }
    }

    private var card: ActionSpec {
        let book = book
        return ActionSpec(id: "prices.card", title: "Rate card", help: "Reads one rate card with its rows. The JSON is the form that prices.saveCard takes.",
                          kind: .read, input: ActionSpec.args(["card": Self.cardID], required: ["card"])) { a in
            let b = await MainActor.run { book() }
            if let e = await home(b) { return e }
            guard let id = a.string("card"), let v = await b.card(id) else { return .notAllowed("No rate card \(a.string("card") ?? "").") }
            return .ok(summary: "\(v.card.name): \(v.card.rows.count) rows.", data: JSONValue(encoding: v))
        }
    }

    private var saveCard: ActionSpec {
        let book = book
        return ActionSpec(id: "prices.saveCard", title: "Save a rate card",
                          help: "Saves a whole rate card on the home daemon. A card that exists is replaced. `import` marks the save as an import in the event row.",
                          kind: .settings, input: ActionSpec.args([
                              "card": ("object", "The rate card: id, name, rows with model, validFrom and the five prices for each 1M tokens."),
                              "import": ("boolean", "Mark the save as an import."),
                          ], required: ["card"])) { a in
            guard let json = a["card"], let data = try? JSONSerialization.data(withJSONObject: json.any) else { return .notAllowed("Give the rate card as an object.") }
            let b = await MainActor.run { book() }
            if let e = await home(b) { return e }
            do {
                let existing = await b.page?.cards.map(\.card) ?? []
                let c = try RateCard.fromJSON(data, existing: existing)
                let problems = c.problems()
                if !problems.isEmpty { return .notAllowed(problems.joined(separator: " ")) }
                let v = try await b.save(c, import: a.bool("import") ?? false)
                return .ok(summary: "Saved \(v.card.name) with \(v.card.rows.count) rows.", data: JSONValue(encoding: v))
            } catch let e as RateProblem {
                return .notAllowed(e.text)
            } catch {
                return .failed(PriceBook.why(error))
            }
        }
    }

    private var removeCard: ActionSpec {
        let book = book
        return ActionSpec(id: "prices.removeCard", title: "Remove a rate card",
                          help: "Removes a rate card. The built-in card resets to its prices. Only a person runs it. Home refuses when an account uses the card.",
                          kind: .settings, input: ActionSpec.args(["card": Self.cardID], required: ["card"])) { a in
            if case .cli(let agent?) = a.caller { _ = agent; return .notAllowed("Only a person removes a rate card.") }
            if case .assistant = a.caller { return .notAllowed("Only a person removes a rate card.") }
            guard let id = a.string("card"), !id.isEmpty else { return .notAllowed("Give the id of the rate card.") }
            let b = await MainActor.run { book() }
            do {
                try await b.remove(card: id)
                return .ok(summary: "Removed the rate card \(id).")
            } catch {
                return .failed(PriceBook.why(error, put: false))
            }
        }
    }

    private var setAccount: ActionSpec {
        let book = book
        return ActionSpec(id: "prices.setAccount", title: "Set the price of an account",
                          help: "Sets how an agent account is priced: a subscription with a fee, a rate card, or no price. A field that you leave out keeps its value.",
                          kind: .settings, input: ActionSpec.args([
                              "account": ("string", "The account id, for example claude:personal."),
                              "kind": ("string", "subscription, card or none."),
                              "fee": ("number", "The fee in USD for each period. A subscription needs it."),
                              "period": ("string", "monthly or yearly."),
                              "renewDay": ("integer", "The day of the month that the fee renews, 1 to 31."),
                              "renewMonth": ("integer", "The month of a yearly fee, 1 to 12."),
                              "weighCard": ("string", "The id of the card that weighs the tokens of a subscription."),
                              "card": ("string", "The id of the rate card of a card account."),
                              "discountPct": ("number", "A discount for the account in percent, 0 to 100."),
                          ], required: ["account", "kind"])) { a in
            guard let account = a.string("account"), !account.isEmpty else { return .notAllowed("Give the account id.") }
            let b = await MainActor.run { book() }
            if let e = await home(b) { return e }
            guard let view = await b.accountPrice(account) else { return .notAllowed("No agent account \(account).") }
            var p = view.pricing
            guard let kind = a.string("kind"), ["subscription", "card", "none"].contains(kind) else { return .notAllowed("The kind is subscription, card or none.") }
            p.kind = PricingKind(rawValue: kind)
            func number(_ key: String) -> Double? { a[key].flatMap { $0.int.map(Double.init) ?? { if case .double(let d) = $0 { return d }; return nil }($0) } }
            if let v = number("fee") { p.fee = v }
            if let v = a.string("period") { p.period = PricePeriod(rawValue: v) }
            if let v = a.int("renewDay") { p.renewDay = v }
            if let v = a.int("renewMonth") { p.renewMonth = v }
            if let v = a.string("weighCard") { p.weighCard = v.isEmpty ? nil : v }
            if let v = a.string("card") { p.card = v.isEmpty ? nil : v }
            if let v = number("discountPct") { p.discountPct = v }
            if kind == "subscription", p.period == nil { p.period = .monthly }
            let problems = p.problems()
            if !problems.isEmpty { return .notAllowed(problems.joined(separator: " ")) }
            do {
                let v = try await b.save(p)
                return .ok(summary: "\(account) is priced as \(PriceText.summary(v.pricing, cards: await b.page?.cards ?? [])).", data: JSONValue(encoding: v))
            } catch {
                return .failed(PriceBook.why(error))
            }
        }
    }
}
