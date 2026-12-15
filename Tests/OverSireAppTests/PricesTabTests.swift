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
        XCTAssertEqual(rows.count, 7, "one idle account is a plain row")
        let personal = rows[0]
        XCTAssertEqual(personal.title, "Claude · Personal")
        XCTAssertEqual(personal.kind, "Subscription")
        XCTAssertEqual(personal.detail, "$200 a month, renews on the 3rd")
        XCTAssertEqual(personal.tokens, "18.2B")
        XCTAssertEqual(personal.list, "$6,610")
        XCTAssertEqual(personal.cost, "$200")
        XCTAssertEqual(personal.share, "3.0%")
        let codex = try XCTUnwrap(rows.first { $0.account == "codex:personal" })
        XCTAssertEqual(codex.list, "⚠ not priced")
        XCTAssertTrue(codex.listWarn)
        XCTAssertNil(codex.share, "no share without a list value")
        let zai = try XCTUnwrap(rows.first { $0.account == "claude:zai" })
        XCTAssertEqual(zai.mark, "▦")
        XCTAssertEqual(zai.cost, "$77.04", "a final cost has no ≈")
        XCTAssertEqual(zai.sub, "glm · API key on home")
    }

    private func withSling() throws -> PricesPage {
        var page = try PricesFixture.page()
        var sling = try XCTUnwrap(page.accounts.first { $0.account == "claude:ocral" })
        sling.account = "claude:sling"
        sling.label = "Claude · Sling"
        sling.pricing.account = "claude:sling"
        page.accounts.append(sling)
        return page
    }

    func testIdleAccountsFold() throws {
        let m = try model(withSling())
        XCTAssertEqual(m.idleTitle, "2 idle accounts")
        XCTAssertEqual(m.idle.map(\.account), ["claude:ocral", "claude:sling"])
        XCTAssertEqual(m.idle.map(\.title), ["Claude · Ocral", "Claude · Sling"], "each idle account keeps its own title")
        XCTAssertEqual(m.idle[0].sub, "no agent yet · OAuth token on home")
        XCTAssertFalse(m.rows.contains { $0.account == "claude:ocral" })
        XCTAssertEqual(m.rows.count, 6)
        XCTAssertEqual(m.firstShown, "claude:personal")
        XCTAssertEqual(m.row(for: "claude:sling")?.title, "Claude · Sling")
    }

    func testOneIdleAccountStaysARow() throws {
        let m = try model()
        XCTAssertTrue(m.idle.isEmpty)
        XCTAssertEqual(m.row(for: "claude:ocral")?.kind, "Not priced")
    }

    func testMacLoginRow() throws {
        let page = try PricesFixture.page()
        let login = try XCTUnwrap(model(page).rows.first { $0.account == "claude:login" })
        XCTAssertEqual(login.title, "Claude · Mac login")
        XCTAssertEqual(login.sub, "no account set")
        XCTAssertEqual(login.login, "each Mac")
        XCTAssertEqual(login.tokens, "2.4B")
        XCTAssertEqual(login.list, "$1,843", "the value at the reference card")
        XCTAssertEqual(login.cost, "○ not priced")
        let v = try XCTUnwrap(page.accounts.first { $0.account == "claude:login" })
        let agents = [CatalogAgent(scope: .shared, def: AgentDef(name: "claude", cli: "claude")),
                      CatalogAgent(scope: .shared, def: AgentDef(name: "codex", cli: "codex")),
                      CatalogAgent(scope: .shared, def: AgentDef(name: "glm", cli: "claude", account: "claude:zai"))]
        XCTAssertEqual(v.agentNames(agents), ["claude"], "the agents of the harness with no account")
    }

    func testFoldButtonTogglesInPlace() throws {
        PricesState.reset()
        defer { PricesState.reset() }
        var picked: String?
        let table = AccountPricesTable(model: try model(withSling()), selected: "claude:sling") { picked = $0 }
        let fold = try XCTUnwrap(find(table) as IdleFoldRow?)
        let button = fold.button
        XCTAssertEqual(button.accessibilityLabel(), "Show the 2 idle accounts")
        XCTAssertFalse(button.refusesFirstResponder, "the button takes the focus")
        XCTAssertFalse(fold.canBecomeKeyView)
        XCTAssertTrue(fold.selected, "a closed fold shows the selected account in it")
        let sling = try XCTUnwrap(rows(table).first { $0.accessibilityLabel()?.hasPrefix("Claude · Sling.") == true })
        XCTAssertTrue(sling.isHidden, "closed by default")
        button.state = .on
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertTrue(PricesState.idleOpen)
        XCTAssertFalse(sling.isHidden)
        XCTAssertEqual(button.accessibilityLabel(), "Hide the 2 idle accounts")
        XCTAssertFalse(fold.selected)
        sling.onClick?()
        XCTAssertEqual(picked, "claude:sling")
        fold.onClick?()
        XCTAssertTrue(sling.isHidden)
        XCTAssertEqual(button.state, .off)
    }

    private func find<T: NSView>(_ v: NSView) -> T? { (v as? T) ?? v.subviews.lazy.compactMap { self.find($0) as T? }.first }

    private func rows(_ v: NSView) -> [Row] { (v as? Row).map { [$0] } ?? v.subviews.flatMap(rows) }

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
