import XCTest
@testable import OverSireCore

/// The checks of a rate card and of the pricing of an account (OVERSIRE-899). The Go tests of cli/wire have the same cases.
final class PricesTests: XCTestCase {
    private func row(_ model: String, _ day: String = "2026-11-01", input: Double = 2) -> RateRow {
        RateRow(model: model, validFrom: day, input: input, output: 10, write5m: 2.5, write1h: 4, cacheRead: 0.1)
    }

    private func card(_ edit: (inout RateCard) -> Void = { _ in }) -> RateCard {
        var c = RateCard(id: "zai", name: "Z.ai", baseModel: "glm-5.3", rows: [row("glm-5.3")])
        edit(&c)
        return c
    }

    func testCardProblems() {
        XCTAssertEqual(card().problems(), [])
        XCTAssertEqual(card { $0.id = "Z ai" }.problems().count, 1)
        XCTAssertEqual(card { $0.name = "" }.problems().count, 1)
        XCTAssertEqual(card { $0.rows = [self.row("glm-5.3", input: -1)] }.problems().count, 1)
        XCTAssertEqual(card { $0.rows = [self.row("glm-5.3", input: 0.1234567)] }.problems().count, 1)
        XCTAssertEqual(card { $0.rows = [self.row("glm-5.3", input: 0.125)] }.problems(), [])
        XCTAssertEqual(card { $0.baseModel = "glm-9" }.problems(), ["The base model glm-9 has no row."])
        XCTAssertEqual(card { $0.discountPct = 101 }.problems().count, 1)
        XCTAssertEqual(card { $0.rows = [self.row("glm-5.3", "2026-13-01")] }.problems().count, 1)
        let dup = card { $0.baseModel = nil; $0.rows = [self.row("claude-opus-5-5"), self.row("claude-opus-5-5-20261101")] }.problems()
        XCTAssertEqual(dup.count, 1)
        XCTAssertTrue(dup[0].contains("claude-opus-5-5") && dup[0].contains("claude-opus-5-5-20261101"), dup[0])
        XCTAssertEqual(card { $0.baseModel = nil; $0.rows = [self.row("claude-opus-5-5"), self.row("claude-opus-5-5-20261101", "2026-12-01")] }.problems(), [])
    }

    func testPricingProblems() {
        let sub = AccountPricing(account: "claude:personal", kind: .subscription, fee: 200, renewDay: 3)
        XCTAssertEqual(sub.problems(), [])
        var p = sub
        p.fee = nil
        XCTAssertEqual(p.problems(), ["A subscription needs a fee."])
        p = sub
        p.discountPct = 10
        XCTAssertEqual(p.problems(), ["discountPct is only for the kind card."])
        p = sub
        p.renewMonth = 3
        XCTAssertEqual(p.problems().count, 1)
        p.period = .yearly
        XCTAssertEqual(p.problems(), [])
        XCTAssertEqual(AccountPricing(account: "claude:zai", kind: .card).problems(), ["A rate card account needs a card."])
        XCTAssertEqual(AccountPricing(account: "claude:zai", kind: .card, fee: 5, card: "zai").problems().count, 1)
        XCTAssertEqual(AccountPricing(account: "claude:btd", kind: .none).problems(), [])
        XCTAssertEqual(AccountPricing(account: "claude:btd", kind: .none, discountPct: 5).problems().count, 1)
        XCTAssertEqual(AccountPricing(account: "claude", kind: .none).problems().count, 1)
        XCTAssertEqual(AccountPricing(account: "claude:btd", kind: "free").problems().count, 1)
    }

    func testNormalModel() {
        for (id, want) in [
            ("claude-opus-5-5-20261101", "claude-opus-5-5"), ("claude-opus-5-5[1m]", "claude-opus-5-5"),
            ("us.anthropic.claude-opus-5-5-20261101-v1:0", "claude-opus-5-5"), ("claude-opus-5-5@20261101", "claude-opus-5-5"),
            ("anthropic/claude-sonnet-5-5", "claude-sonnet-5-5"), ("GLM-5.3", "glm-5.3"), ("claude-opus-5", "claude-opus-5"),
        ] {
            XCTAssertEqual(RateRow.normalModel(id), want, id)
        }
    }
}
