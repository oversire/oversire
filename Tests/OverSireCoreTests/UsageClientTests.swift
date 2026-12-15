import XCTest
import OverSireCore
import OverSireTestKit

final class UsageClientTests: XCTestCase {
    private func page(_ name: String, file: String = #filePath) throws -> TokenUsagePage {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("Contract/fixtures/token-usage-page/\(name).json")))
    }

    private func client(_ fake: FakeDaemon) -> DaemonClient { DaemonClient(base: DaemonClient.loopback, token: nil, http: fake) }

    private func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func testQueryItems() {
        let q = UsageQuery(by: [.item, .phase], item: "OVERSIRE-859", tree: true, since: utc("2026-11-14T00:00:00Z"), tz: "Europe/Berlin")
        var c = URLComponents()
        c.queryItems = q.queryItems
        XCTAssertEqual(c.percentEncodedQuery, "by=item,phase&item=OVERSIRE-859&tree=1&since=2026-11-14T00:00:00Z&tz=Europe/Berlin")
        XCTAssertEqual(UsageQuery().queryItems, [], "nil and empty values are left out")
        XCTAssertEqual(UsageQuery(account: "", model: nil).queryItems, [])
        XCTAssertEqual(UsageQuery(by: [.session, .account], cost: true, limit: 50).queryItems.map(\.name), ["by", "cost", "limit"])
    }

    func testPlusIsEscapedOnTheWire() async throws {
        let fake = FakeDaemon()
        fake.usage = { _ in try? self.page("empty") }
        _ = try await client(fake).usage(UsageQuery(by: [.day], tz: "Etc/GMT+1"))
        XCTAssertEqual(fake.usageQueries.last?.percentEncodedQuery, "by=day&tz=Etc/GMT%2B1")
        XCTAssertEqual(fake.usageQueries.last?.queryItems?.first { $0.name == "tz" }?.value, "Etc/GMT+1")
    }

    func testUsageWaitsTwentySeconds() async throws {
        let fake = FakeDaemon()
        fake.usage = { _ in try? self.page("empty") }
        _ = try await client(fake).usage(UsageQuery(by: [.day]))
        XCTAssertEqual(fake.requests.last?.timeoutInterval, 20)
    }

    func testDecodesPage() async throws {
        let fake = FakeDaemon()
        let want = try page("by-session")
        fake.usage = { _ in want }
        let got = try await client(fake).usage(UsageQuery(by: [.session]))
        XCTAssertEqual(got, want)
        XCTAssertEqual(got.groups.first?.key["session"], "5f1c2a77-3b0e-4d6a-9c1d-0a7e51b4c2f8")
        XCTAssertEqual(fake.calls, ["GET /v1/usage"])
    }

    func testQueryReachesTheRouteAsParsed() async throws {
        let fake = FakeDaemon()
        var seen: UsageQuery?
        fake.usage = { seen = $0; return try? self.page("empty") }
        let q = UsageQuery(by: [.session, .item], account: UsageQuery.unknownAccount, item: "OVERSIRE-859", tree: true, since: utc("2026-12-01T10:00:00Z"))
        _ = try await client(fake).usage(q)
        XCTAssertEqual(seen, q)
    }

    func testOldDaemonIsNotFound() async {
        let fake = FakeDaemon()
        do {
            _ = try await client(fake).usage(UsageQuery())
            XCTFail("expected an error")
        } catch {
            guard case ProviderError.notFound = error else { return XCTFail("\(error)") }
        }
    }

    func testBadQueryKeepsText() async {
        let fake = FakeDaemon()
        fake.usageStatus = (400, "tree needs item")
        do {
            _ = try await client(fake).usage(UsageQuery(tree: true))
            XCTFail("expected an error")
        } catch {
            guard case ProviderError.vendor(let code, let text) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(code, "400")
            XCTAssertEqual(text, "tree needs item")
        }
    }

    func testHomeOfflineKeepsText() async {
        let fake = FakeDaemon()
        fake.usageStatus = (503, "The home daemon on devbox does not answer.")
        do {
            _ = try await client(fake).usage(UsageQuery())
            XCTFail("expected an error")
        } catch {
            guard case ProviderError.vendor(let code, let text) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(code, "503")
            XCTAssertEqual(text, "The home daemon on devbox does not answer.")
        }
    }
}
