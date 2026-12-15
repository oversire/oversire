import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// A home daemon with the prices of the board fixture.
@MainActor
final class PricesFixture {
    let daemon = FakeDaemon(machine: "mini")
    var home: LimitsBook.Home
    lazy var book: PriceBook = PriceBook(home: { [weak self] in self?.home ?? .noDaemon })

    init(feature: Bool = true) throws {
        daemon.prices = try verifyFixture(PricesPage.self, "prices-page", "board")
        var info = daemon.info
        info.features = (info.features ?? []) + (feature ? [DaemonInfo.prices] : [])
        daemon.info = info
        home = .ok(machine: "mini", client: DaemonClient(base: URL(string: "http://mini:7690")!, token: nil, http: daemon))
    }

    static func page() throws -> PricesPage { try verifyFixture(PricesPage.self, "prices-page", "board") }
}

@MainActor
final class PriceBookTests: XCTestCase {
    func testLoadAndAgentPrice() async throws {
        let f = try PricesFixture()
        await f.book.load()
        XCTAssertEqual(f.book.status, .ok)
        XCTAssertTrue(f.book.available)
        XCTAssertEqual(f.book.page?.accounts.count, 7)
        XCTAssertEqual(f.book.agentPrice("claude-max")?.factor, 0.030257)
        XCTAssertEqual(f.book.card("zai")?.card.name, "Z.ai")
    }

    func testEmptyWithoutFeature() async throws {
        let f = try PricesFixture(feature: false)
        await f.book.load()
        XCTAssertNil(f.book.page)
        XCTAssertFalse(f.book.available)
        guard case .oldHome = f.book.status else { return XCTFail("status \(f.book.status)") }
    }

    func testNoDaemon() async throws {
        let f = try PricesFixture()
        f.home = .noDaemon
        await f.book.load()
        XCTAssertEqual(f.book.status, .noDaemon)
        XCTAssertNil(f.book.page)
    }

    func testReloadOnPriceChangedFrame() async throws {
        let f = try PricesFixture()
        await f.book.load()
        var page = try PricesFixture.page()
        page.accounts[0].pricing.fee = 250
        f.daemon.prices = page
        let e = Event(seq: 1, seenAt: Date(), draft: EventDraft(id: "x:price", at: Date(), kind: .priceChanged, actorType: .system, actor: "daemon",
                                                                via: "daemon", summary: "", payload: nil))
        f.book.received(e)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(f.book.accountPrice("claude:personal")?.pricing.fee, 250)
    }

    func testStaleSaveReloads() async throws {
        let f = try PricesFixture()
        await f.book.load()
        var changed = try PricesFixture.page()
        changed.accounts[0].pricing.fee = 300
        f.daemon.prices = changed
        f.daemon.priceConflicts = 1
        var p = try XCTUnwrap(f.book.accountPrice("claude:personal")).pricing
        p.fee = 210
        do {
            try await f.book.save(p)
            XCTFail("no refusal")
        } catch {
            XCTAssertTrue(PriceBook.why(error).contains("Edit once more"), PriceBook.why(error))
        }
        XCTAssertEqual(f.book.accountPrice("claude:personal")?.pricing.fee, 300, "the book read the page again")
    }

    func testSaveCardReloads() async throws {
        let f = try PricesFixture()
        await f.book.load()
        var c = try XCTUnwrap(f.book.card("zai")).card
        c.rows[0].input = 0.6
        try await f.book.save(c)
        XCTAssertEqual(f.book.card("zai")?.card.rows[0].input, 0.6)
    }
}
