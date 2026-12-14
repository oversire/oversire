import Foundation
import OverSireCore
import OverSireTestKit
import RuntimeDaemon
import XCTest

final class MachineRuntimeUsageTests: XCTestCase {
    func testUsageForwards() async throws {
        let fake = FakeDaemon(machine: "mini")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let want: TokenUsagePage = try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("Contract/fixtures/token-usage-page/by-phase.json")))
        fake.usage = { _ in want }
        let rt = MachineRuntime(machine: "mini", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: fake))
        let got = try await rt.usage(UsageQuery(by: [.phase], item: "SLING-1"))
        XCTAssertEqual(got, want)
        XCTAssertEqual(fake.calls, ["GET /v1/usage"])
        XCTAssertEqual(fake.usageQueries.first?.queryItems?.map(\.name), ["by", "item"])
    }
}
