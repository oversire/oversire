import OverSireCore
import XCTest
@testable import OverSireApp

/// The rows, the editor and the math box of Settings › Agents › Prices (OVERSIRE-902).
@MainActor
final class PricesTabTests: XCTestCase {
    private func accounts() -> [AgentAccountDef] {
        func oauth(_ id: String) -> AgentAccountDef {
            AgentAccountDef(id: "claude:\(id)", harness: "claude", provider: .anthropic, login: .oauth, secretKey: "CLAUDE_CODE_OAUTH_TOKEN")
        }
        return [AgentAccountDef(id: "claude:personal", harness: "claude", provider: .anthropic, login: .subscription), oauth("btd"), oauth("ocral"),
                AgentAccountDef(id: "codex:personal", harness: "codex", provider: .openai, login: .subscription),
                AgentAccountDef(id: "claude:zai", label: "Z.ai", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN")]
    }

    private func model(_ page: PricesPage? = nil) throws -> PricesTabModel {
        let agents = [CatalogAgent(scope: .shared, def: AgentDef(name: "claude-max", cli: "claude", account: "claude:personal")),
                      CatalogAgent(scope: .shared, def: AgentDef(name: "glm", cli: "claude", account: "claude:zai"))]
        return PricesTabModel(page: try page ?? PricesFixture.page(), accounts: accounts(), agents: agents)
    }

    func testAccountRows() throws {
        let rows = try model().rows
        XCTAssertEqual(rows.count, 6)
        let personal = rows[0]
        XCTAssertEqual(personal.title, "Claude · Personal")
        XCTAssertEqual(personal.kind, "Subscription")
        XCTAssertEqual(personal.detail, "$200 a month, renews on the 3rd")
        XCTAssertEqual(personal.tokens, "18.2B")
        XCTAssertEqual(personal.list, "$6,610")
        XCTAssertEqual(personal.cost, "$200")
        XCTAssertEqual(personal.share, "3.0%")
        let codex = try XCTUnwrap(rows.first { $0.accounts == ["codex:personal"] })
        XCTAssertEqual(codex.list, "⚠ not priced")
        XCTAssertTrue(codex.listWarn)
        XCTAssertNil(codex.share, "no share without a list value")
        let zai = try XCTUnwrap(rows.first { $0.accounts == ["claude:zai"] })
        XCTAssertEqual(zai.mark, "▦")
        XCTAssertEqual(zai.cost, "$77.04", "a final cost has no ≈")
        XCTAssertEqual(zai.sub, "glm · API key on home")
    }

    func testIdleAccountsFoldIntoOneRow() throws {
        var page = try PricesFixture.page()
        var sling = try XCTUnwrap(page.accounts.first { $0.account == "claude:ocral" })
        sling.account = "claude:sling"
        sling.label = "Claude · Sling"
        sling.pricing.account = "claude:sling"
        page.accounts.append(sling)
        let rows = try model(page).rows
        let folded = try XCTUnwrap(rows.last)
        XCTAssertTrue(folded.folded)
        XCTAssertEqual(folded.accounts, ["claude:ocral", "claude:sling"])
        XCTAssertEqual(folded.title, "Claude · Ocral, Claude · Sling")
        XCTAssertEqual(rows.count, 6)
    }

    func testMathComesFromTheView() throws {
        let page = try PricesFixture.page()
        let v = try XCTUnwrap(page.accounts.first { $0.account == "claude:personal" })
        let m = try XCTUnwrap(PricingMath(v, zone: page.tz, cards: page.cards))
        XCTAssertEqual(m.usage, "$6,610")
        XCTAssertEqual(m.fee, "$200")
        XCTAssertEqual(m.factor, "× 0.030")
        XCTAssertEqual(m.example, "$0.20")
        XCTAssertTrue(m.note.contains("provisional (≈)"), m.note)
        XCTAssertNil(PricingMath(try XCTUnwrap(page.accounts.first { $0.account == "claude:zai" }), zone: page.tz, cards: page.cards))
    }

    func testDraftBuildsThePricing() throws {
        var d = PricingDraft(kind: .subscription)
        d.fee = "20"
        d.renewDay = "5"
        let (p, problems) = d.pricing(account: "codex:personal")
        XCTAssertTrue(problems.isEmpty, "\(problems)")
        XCTAssertEqual(p?.fee, 20)
        XCTAssertEqual(p?.renewDay, 5)
        XCTAssertEqual(p?.period, .monthly)
        d.fee = "twenty"
        XCTAssertNil(d.pricing(account: "codex:personal").0)
        XCTAssertEqual(d.pricing(account: "codex:personal").1, ["The fee is a number."])
        d.fee = "-1"
        XCTAssertNil(d.pricing(account: "codex:personal").0, "the record refuses a negative fee")
    }

    func testDraftOfACard() throws {
        var d = PricingDraft(kind: .card)
        d.card = "zai"
        d.discount = "20"
        let p = try XCTUnwrap(d.pricing(account: "claude:zai").0)
        XCTAssertEqual(p.card, "zai")
        XCTAssertEqual(p.discountPct, 20)
        d.discount = "120"
        XCTAssertNil(d.pricing(account: "claude:zai").0)
    }

    func testEditorShowsTheMathBoxAndSaves() async throws {
        let f = try PricesFixture()
        await f.book.load()
        let page = try XCTUnwrap(f.book.page)
        let v = try XCTUnwrap(page.accounts.first { $0.account == "codex:personal" })
        PricesState.reset()
        let env = PricesEnv(book: f.book, window: { nil }, changed: {}, today: { "2026-12-14" })
        let editor = PricingEditor(view: v, page: page, agents: ["codex"], env: env)
        editor.frame = NSRect(x: 0, y: 0, width: 420, height: 600)
        editor.layoutSubtreeIfNeeded()
        XCTAssertNotNil(findLabel(editor, "Fee of Codex · Personal in USD"))
        XCTAssertNotNil(findLabel(editor, "Save the pricing of Codex · Personal"))
        XCTAssertFalse((findLabel(editor, "Save the pricing of Codex · Personal") as? NSControl)?.isEnabled ?? true, "an unchanged editor does not save")
        let fee = try XCTUnwrap(findLabel(editor, "Fee of Codex · Personal in USD") as? ChangeField)
        fee.stringValue = "25"
        fee.onChange?("25")
        XCTAssertTrue((findLabel(editor, "Save the pricing of Codex · Personal") as? NSControl)?.isEnabled ?? false)
        editor.save()
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(f.book.accountPrice("codex:personal")?.pricing.fee, 25)
        PricesState.reset()
    }

    private func findLabel(_ v: NSView, _ label: String) -> NSView? {
        if v.accessibilityLabel() == label, v is NSControl { return v }
        return v.subviews.lazy.compactMap { self.findLabel($0, label) }.first
    }
}
