import OverSireAssistant
import OverSireCore
import XCTest
@testable import OverSireApp

/// The price lines of the Agents and Accounts tabs, and the price actions (OVERSIRE-902).
@MainActor
final class PricesAgentsTests: XCTestCase {
    private let me = AgentAccountDef(id: "claude:personal", harness: "claude", provider: .anthropic, login: .subscription)

    private func input(prices: PricesPage?) -> AgentsTableModel.Input {
        let agents = [AgentDef(name: "claude-max", cli: "claude", account: "claude:personal", model: "opus"),
                      AgentDef(name: "glm", cli: "claude", account: "claude:zai"), AgentDef(name: "intake", cli: "claude")]
        return AgentsTableModel.Input(agents: agents.map { CatalogAgent(scope: .shared, def: $0) }, accounts: [me], defaultAgent: "claude-max", intakeAgent: "intake",
                                      machine: "mbp", prices: prices)
    }

    func testPriceColumn() throws {
        let rows = AgentsTableModel(input(prices: try PricesFixture.page())).rows
        let by = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0) })
        XCTAssertEqual(by["claude-max"]?.price, "Subscription · ≈ 3.0%")
        XCTAssertEqual(by["glm"]?.price, "$0.5 / $2")
        XCTAssertEqual(by["intake"]?.price, "—")
        XCTAssertTrue(AgentsTableModel(input(prices: nil)).rows.allSatisfy { $0.price.isEmpty }, "no prices, no column text")
    }

    func testEditorPriceLine() throws {
        let page = try PricesFixture.page()
        let max = PriceText.agentLine(page.agents.first { $0.agent == "claude-max" }, cards: page.cards, accountLabel: "Claude · Personal")
        XCTAssertTrue(max.hasPrefix("Price: claude-opus-5-5 on Anthropic API: $4 in, $20 out, $0.2 cache read for each 1M."), max)
        XCTAssertTrue(max.contains("subscription, so the cost is a share of $200 a month"), max)
        let glm = PriceText.agentLine(page.agents.first { $0.agent == "glm" }, cards: page.cards, accountLabel: "Z.ai")
        XCTAssertTrue(glm.contains("glm-5.3 on Z.ai") && glm.contains("A discount of 20% applies."), glm)
        let intake = PriceText.agentLine(page.agents.first { $0.agent == "intake" }, cards: page.cards, accountLabel: nil)
        XCTAssertTrue(intake.hasPrefix("Price: none."), intake)
    }

    func testAccountCardPriceLine() throws {
        let page = try PricesFixture.page()
        let m = AccountsModel(.init(accounts: [me], agents: [], prices: page))
        XCTAssertEqual(m.cards[0].lines.first { $0.key == "Price" }?.value, "Subscription · $200 a month")
        let without = AccountsModel(.init(accounts: [me], agents: []))
        XCTAssertNil(without.cards[0].lines.first { $0.key == "Price" })
        let keys = m.cards[0].lines.map(\.key)
        XCTAssertEqual(keys.firstIndex(of: "Price"), keys.firstIndex(of: "Agents")! + 1, "the Price line comes after Agents")
    }

    // MARK: Actions

    private func spec(_ id: String, _ f: PricesFixture) -> ActionSpec {
        PriceActions(link: ActionLink(TestAppData()), book: { withExtendedLifetime(f) { f.book } }).specs.first { $0.id == id }!
    }

    func testActionsListAndCard() async throws {
        let f = try PricesFixture()
        let list = await spec("prices.list", f).perform(ActionArgs())
        guard case .ok(let s, let data, _) = list else { return XCTFail("\(list)") }
        XCTAssertTrue(s.hasPrefix("2 rate cards, 7 accounts"), s)
        XCTAssertNotNil(data?["accounts"])
        let card = await spec("prices.card", f).perform(ActionArgs(.object(["card": .string("zai")])))
        guard case .ok(_, let d, _) = card else { return XCTFail("\(card)") }
        XCTAssertEqual(d?["card"]?["id"]?.string, "zai")
    }

    func testActionSetAccountKeepsAndChecks() async throws {
        let f = try PricesFixture()
        let set = spec("prices.setAccount", f)
        let ok = await set.perform(ActionArgs(.object(["account": .string("codex:personal"), "kind": .string("subscription"), "fee": .int(30)])))
        guard case .ok = ok else { return XCTFail("\(ok)") }
        XCTAssertEqual(f.book.accountPrice("codex:personal")?.pricing.fee, 30)
        XCTAssertEqual(f.book.accountPrice("codex:personal")?.pricing.renewDay, 3, "a field that is left out keeps its value")
        let bad = await set.perform(ActionArgs(.object(["account": .string("codex:personal"), "kind": .string("subscription"), "fee": .int(-5)])))
        guard case .notAllowed = bad else { return XCTFail("\(bad)") }
        let kind = await set.perform(ActionArgs(.object(["account": .string("codex:personal"), "kind": .string("free")])))
        guard case .notAllowed = kind else { return XCTFail("\(kind)") }
    }

    func testActionSaveCardAndRemoveOnlyByAPerson() async throws {
        let f = try PricesFixture()
        let card: JSONValue = .object(["name": .string("Mistral"), "rows": .array([.object([
            "model": .string("m"), "validFrom": .string("2026-12-01"), "input": .int(1), "output": .int(2), "write5m": .int(0), "write1h": .int(0), "cacheRead": .int(0)])])])
        let save = await spec("prices.saveCard", f).perform(ActionArgs(.object(["card": card])))
        guard case .ok = save else { return XCTFail("\(save)") }
        XCTAssertNotNil(f.book.card("mistral"))
        let remove = spec("prices.removeCard", f)
        let agent = await remove.perform(ActionArgs(.object(["card": .string("mistral")]), caller: .cli(agent: "claude")))
        guard case .notAllowed = agent else { return XCTFail("an agent must not remove a card: \(agent)") }
        XCTAssertNotNil(f.book.card("mistral"))
        let person = await remove.perform(ActionArgs(.object(["card": .string("mistral")]), caller: .cli(agent: nil)))
        guard case .ok = person else { return XCTFail("\(person)") }
        XCTAssertNil(f.book.card("mistral"))
    }
}
