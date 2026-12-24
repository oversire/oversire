import OverSireCore
import XCTest
@testable import OverSireApp

/// The price lines of the Agents and Accounts tabs (OVERSIRE-902).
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
}
