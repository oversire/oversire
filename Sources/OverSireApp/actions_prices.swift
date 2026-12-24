import Foundation
import OverSireCore

// The price actions (OVERSIRE-902). They have no body: the daemon runs them (OVERSIRE-1282).
enum PriceActions {
    private static let cardID = ("string", "The id of the rate card, for example anthropic-api.")

    static let specs: [ActionSpec] = [
        ActionSpec(id: "prices.list", title: "Prices",
            help: "Reads the rate cards, the price and the cost of each agent account, the price of each agent, and the models with no price, from the home daemon.",
            kind: .read, input: ActionSpec.noArgs),
        ActionSpec(id: "prices.card", title: "Rate card", help: "Reads one rate card with its rows. The JSON is the form that prices.saveCard takes.",
            kind: .read, input: ActionSpec.args(["card": cardID], required: ["card"])),
        ActionSpec(id: "prices.saveCard", title: "Save a rate card",
            help: "Saves a whole rate card on the home daemon. A card that exists is replaced. `import` marks the save as an import in the event row.",
            kind: .settings, input: ActionSpec.args([
                "card": ("object", "The rate card: id, name, rows with model, validFrom and the five prices for each 1M tokens."),
                "import": ("boolean", "Mark the save as an import."),
            ], required: ["card"])),
        ActionSpec(id: "prices.removeCard", title: "Remove a rate card",
            help: "Removes a rate card. The built-in card resets to its prices. Only a person runs it. Home refuses when an account uses the card.",
            kind: .settings, input: ActionSpec.args(["card": cardID], required: ["card"])),
        ActionSpec(id: "prices.setAccount", title: "Set the price of an account",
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
            ], required: ["account", "kind"])),
    ]
}
