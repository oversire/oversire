import OverSireCore
import XCTest
@testable import OverSireApp

/// The rate cards of Settings › Agents › Prices (OVERSIRE-902).
@MainActor
final class RateCardsViewTests: XCTestCase {
    override func setUp() async throws { PricesState.reset() }
    override func tearDown() async throws { PricesState.reset() }

    private func make(_ f: PricesFixture) async throws -> RateCardsView {
        await f.book.load()
        let env = PricesEnv(book: f.book, window: { nil }, changed: {}, today: { "2026-12-14" })
        let v = RateCardsView(page: try XCTUnwrap(f.book.page), env: env)
        v.frame = NSRect(x: 0, y: 0, width: 560, height: 800)
        v.layoutSubtreeIfNeeded()
        return v
    }

    private func labels(_ v: NSView) -> [String] {
        var out: [String] = []
        func walk(_ n: NSView) {
            if let l = n.accessibilityLabel() { out.append(l) }
            n.subviews.forEach(walk)
        }
        walk(v)
        return out
    }

    func testChipsAndReference() async throws {
        let v = try await make(try PricesFixture())
        let l = labels(v)
        XCTAssertTrue(l.contains("Rate card Anthropic API · reference, shown") || l.contains("Rate card Anthropic API, shown"), "\(l)")
        XCTAssertTrue(l.contains("Rate card Z.ai"))
        XCTAssertTrue(l.contains("New rate card"))
    }

    func testRowsOfTheShownDay() async throws {
        PricesState.card = "zai"
        let v = try await make(try PricesFixture())
        let l = labels(v)
        XCTAssertTrue(l.contains("Input price of glm-5.3 from Dec 1, 2026"), "\(l)")
        XCTAssertFalse(l.contains("Input price of glm-5.3 from Nov 1, 2026"), "one day shows at a time")
    }

    func testValidFromPopupHasEachDay() async throws {
        PricesState.card = "zai"
        let v = try await make(try PricesFixture())
        func find(_ n: NSView) -> PopUp? { (n as? PopUp).flatMap { $0.accessibilityLabel()?.hasPrefix("Valid from") == true ? $0 : nil } ?? n.subviews.lazy.compactMap(find).first }
        let pop = try XCTUnwrap(find(v))
        XCTAssertEqual(pop.itemTitles, ["Nov 1, 2026", "Dec 1, 2026"])
        XCTAssertEqual(pop.titleOfSelectedItem, "Dec 1, 2026")
    }

    func testNewDateCopiesRows() throws {
        let card = try XCTUnwrap(PricesFixture.page().cards.first { $0.card.id == "zai" }).card
        let next = try card.copying(from: "2026-12-01", to: "2027-01-01")
        XCTAssertEqual(next.rows.count, card.rows.count + 2)
        XCTAssertEqual(next.rows(on: "2027-01-01").map(\.row.model), ["glm-5.3", "glm-5.3-air"])
        XCTAssertThrowsError(try card.copying(from: "2026-12-01", to: "2026-12-01"))
        XCTAssertThrowsError(try card.copying(from: "2026-12-01", to: "2027-13-01"))
    }

    func testAddModelNeedsAllPrices() {
        var p = PendingRate(model: "glm-6")
        XCTAssertNil(p.rate(validFrom: "2026-12-01"))
        for f in RateField.allCases { p.values[f] = "1" }
        XCTAssertEqual(p.rate(validFrom: "2026-12-01")?.model, "glm-6")
        p.values[.output] = "x"
        XCTAssertNil(p.rate(validFrom: "2026-12-01"), "a bad number blocks the save")
    }

    func testEditRefusesABadNumber() throws {
        let card = try XCTUnwrap(PricesFixture.page().cards.first { $0.card.id == "zai" }).card
        XCTAssertThrowsError(try card.setting(.input, at: 0, to: "abc"))
        XCTAssertThrowsError(try card.setting(.input, at: 0, to: "-2"))
        XCTAssertEqual(try card.setting(.input, at: 0, to: "0.7").rows[0].input, 0.7)
    }

    func testImportShowsProblemsAndSaves() async throws {
        let f = try PricesFixture()
        let v = try await make(f)
        let bad = #"{"name":"Mistral","rows":[{"model":"m","validFrom":"2026-13-40","input":1,"output":1,"write5m":0,"write1h":0,"cacheRead":0}]}"#
        v.importCard(Data(bad.utf8))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(PricesState.cardMessage?.ok, false)
        XCTAssertTrue(PricesState.cardMessage?.text.contains("validFrom") ?? false, PricesState.cardMessage?.text ?? "")
        XCTAssertNil(f.book.card("mistral"))
        let good = #"{"name":"Mistral","rows":[{"model":"m","validFrom":"2026-12-01","input":1,"output":2,"write5m":0,"write1h":0,"cacheRead":0.1}]}"#
        v.importCard(Data(good.utf8))
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(f.book.card("mistral")?.card.rows.count, 1)
        XCTAssertEqual(PricesState.cardMessage?.ok, true)
        v.importCard(Data("[1]".utf8))
        XCTAssertEqual(PricesState.cardMessage?.ok, false)
    }

    func testRemoveCard() async throws {
        let f = try PricesFixture()
        await f.book.load()
        do {
            try await f.book.remove(card: "zai")
            XCTFail("a card in use stays")
        } catch {
            XCTAssertTrue(PriceBook.why(error, put: false).contains("use this card"), PriceBook.why(error, put: false))
        }
        try await f.book.save(RateCard(id: "tmp", name: "Tmp"))
        XCTAssertNotNil(f.book.card("tmp"))
        try await f.book.remove(card: "tmp")
        XCTAssertNil(f.book.card("tmp"))
    }

    func testIDFromName() {
        XCTAssertEqual(RateCard.id(fromName: "Open Router"), "open-router")
        XCTAssertNil(RateCard.id(fromName: "☃"))
    }
}
