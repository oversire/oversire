import XCTest
import OverSireCore
import OverSireTestKit

final class PricesClientTests: XCTestCase {
    private let base = "http://127.0.0.1:7690"

    private func body(_ type: String, _ name: String, file: String = #filePath) throws -> String {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"), encoding: .utf8)
    }

    private func client(_ http: RecordedHTTP) -> DaemonClient { DaemonClient(base: DaemonClient.loopback, token: nil, http: http) }

    private func decode<T: Decodable>(_ type: T.Type, _ fixture: String, _ name: String) throws -> T {
        try DaemonClient.decode(Data(try body(fixture, name).utf8))
    }

    func testReadsThePage() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/prices", 200, try body("prices-page", "board"))
        let page = try await client(http).prices()
        XCTAssertEqual(page.accounts.count, 7)
        XCTAssertEqual(page.accounts.last?.macLogin, true)
        XCTAssertEqual(page.accounts.last?.referenceCard, "anthropic-api")
        XCTAssertEqual(page.cards.map(\.card.id), ["anthropic-api", "zai"])
    }

    func testCardAtADayKeepsTheDayInTheQuery() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/prices/cards/zai?at=2026-12-09", 200, try body("rate-card-view", "at-date"))
        let at = ISO8601DateFormatter().date(from: "2026-12-09T15:00:00Z")!
        let v = try await client(http).rateCard("zai", at: at, zone: TimeZone(identifier: "America/Sao_Paulo")!)
        XCTAssertEqual(http.requests.last?.httpMethod, "GET")
        XCTAssertNotNil(v.inForce)
        http.on("GET", base + "/v1/prices/cards/zai", 200, try body("rate-card-view", "at-date"))
        _ = try await client(http).rateCard("zai")
        XCTAssertNil(http.requests.last?.url?.query)
    }

    func testPutCardImportSendsViaAndTheCard() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/prices/cards/zai?via=import", 200, try body("rate-card-view", "at-date"))
        http.on("PUT", base + "/v1/prices/cards/zai", 200, try body("rate-card-view", "at-date"))
        let card = try decode(RateCard.self, "rate-card", "zai")
        _ = try await client(http).putRateCard(card, import: true)
        XCTAssertEqual(http.requests.last?.url?.query, "via=import")
        XCTAssertEqual(http.requests.last?.httpMethod, "PUT")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(http.requests.last?.httpBody)) as? NSDictionary)
        XCTAssertEqual(sent["id"] as? String, "zai")
        XCTAssertEqual((sent["rows"] as? [Any])?.count, card.rows.count)
        _ = try await client(http).putRateCard(card)
        XCTAssertNil(http.requests.last?.url?.query)
    }

    func testRemoveCardDeletes() async throws {
        let http = RecordedHTTP()
        http.on("DELETE", base + "/v1/prices/cards/zai", 204)
        try await client(http).removeRateCard("zai")
        XCTAssertEqual(http.requests.last?.httpMethod, "DELETE")
    }

    func testAccountPriceEscapesTheColon() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/agent-accounts/claude:personal/price", 200, try body("account-price-view", "subscription"))
        http.on("PUT", base + "/v1/agent-accounts/claude:personal/price", 200, try body("account-price-view", "subscription"))
        let v = try await client(http).accountPrice("claude:personal")
        XCTAssertEqual(v.pricing.kind, .subscription)
        let r = try await client(http).putAccountPrice(try decode(AccountPricing.self, "account-pricing", "subscription"))
        XCTAssertEqual(http.requests.last?.httpMethod, "PUT")
        XCTAssertEqual(r.account, "claude:personal")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(http.requests.last?.httpBody)) as? NSDictionary)
        XCTAssertEqual(sent["fee"] as? Double, 200)
    }

    func testAStalePutIsAConflictWithTheHomeText() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/prices/cards/zai", 409, #"{"error":"The card changed. Read it again."}"#)
        do {
            _ = try await client(http).putRateCard(try decode(RateCard.self, "rate-card", "zai"))
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "409", message: "The card changed. Read it again."))
        }
    }

    func testABadCardIsAnErrorWithTheHomeText() async throws {
        let http = RecordedHTTP()
        http.on("PUT", base + "/v1/agent-accounts/claude:personal/price", 400, #"{"error":"A subscription needs a fee."}"#)
        do {
            _ = try await client(http).putAccountPrice(AccountPricing(account: "claude:personal", kind: .subscription))
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .vendor(code: "400", message: "A subscription needs a fee."))
        }
    }

    func testAnOldHomeIsNotFound() async throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/prices", 404, #"{"error":"not_found"}"#)
        do {
            _ = try await client(http).prices()
            XCTFail("no error")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .notFound)
        }
    }
}
