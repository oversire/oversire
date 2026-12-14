import XCTest
import OverSireCore
@testable import OverSireApp

/// The import banner and the import sheet (OVERSIRE-888).
@MainActor
final class ImportBannerTests: XCTestCase {
    private var rig = CatalogRig()

    override func setUp() async throws {
        rig = CatalogRig()
        RuntimeConfig.shared = SharedAgents()
        ImportScan.shared.reset()
    }

    override func tearDown() async throws {
        ImportScan.shared.reset()
        RuntimeConfig.shared = SharedAgents()
        rig.cleanUp()
    }

    private func env() throws -> AgentsEnv {
        AgentsEnv(catalog: try rig.app("mbp").catalog, secrets: AgentSecrets(device: "mbp") { .failure(.noHome) },
                  places: AgentPlaces(this: "mbp"), window: { nil })
    }

    private func script(_ n: String, login: AgentAccountLogin = .oauth, exists: Bool = false, skipped: String? = nil) -> ImportScript {
        ImportScript(script: n, path: "~/bin/\(n)", account: "claude:\(n)", provider: .anthropic, login: login,
                     secretKey: "CLAUDE_CODE_OAUTH_TOKEN", envKeys: ["API_TIMEOUT_MS"], skipped: skipped, exists: exists)
    }

    func testCountsScripts() throws {
        ImportScan.shared.seed([script("a"), script("b"), script("c", exists: true), script("d", skipped: "no token")])
        XCTAssertEqual(ImportScan.shared.pending.map(\.script), ["a", "b"], "an imported or skipped script is not pending")
        let banner = ImportBanner(plan: ImportScan.shared.pending, env: try env())
        XCTAssertEqual(banner.accessibilityLabel()?.hasPrefix("Warning: 2 commands on this Mac set an account outside OverSire"), true)
        XCTAssertEqual(banner.accessibilityLabel()?.contains("**"), false)
        let one = ImportBanner(plan: [script("a")], env: try env())
        XCTAssertEqual(one.accessibilityLabel()?.contains("1 command on this Mac"), true)
    }

    func testHiddenWithoutDaemon() async throws {
        let calls = AgentCalls(importer: { _ in throw URLError(.cannotConnectToHost) }, check: { _ in throw URLError(.badURL) }, test: { _ in throw URLError(.badURL) })
        ImportScan.shared.scanIfDue(calls, force: true)
        for _ in 0..<200 where !ImportScan.shared.failed { await Task.yield() }
        XCTAssertTrue(ImportScan.shared.failed)
        XCTAssertTrue(ImportScan.shared.plan.isEmpty)
        XCTAssertTrue(ImportScan.shared.pending.isEmpty, "no banner when the daemon does not answer")
    }

    func testScanThrottle() async throws {
        var reads = 0
        let calls = AgentCalls(importer: { _ in reads += 1; return AgentAccountImportResult(plan: AgentAccountImportPlan(scripts: [])) },
                               check: { _ in throw URLError(.badURL) }, test: { _ in throw URLError(.badURL) })
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        ImportScan.shared.now = { now }
        defer { ImportScan.shared.now = Date.init }
        ImportScan.shared.scanIfDue(calls, force: true)
        for _ in 0..<200 where reads == 0 { await Task.yield() }
        ImportScan.shared.scanIfDue(calls)
        await Task.yield()
        XCTAssertEqual(reads, 1, "no second read inside ten minutes")
        now = now.addingTimeInterval(ImportScan.every + 1)
        ImportScan.shared.scanIfDue(calls)
        for _ in 0..<200 where reads < 2 { await Task.yield() }
        XCTAssertEqual(reads, 2)
    }

    func testSheetShowsNoValue() throws {
        var s = script("claudez", login: .apiKey)
        s.secretKey = "ANTHROPIC_AUTH_TOKEN"
        s.secretEnvKeys = ["SECRET_ONE"]
        s.baseUrl = "https://api.z.ai/api/anthropic"
        s.agent = "glm"
        let line = ImportSheet.lines(s)
        XCTAssertEqual(line, "claudez → claude:claudez · API key · api.z.ai · keys ANTHROPIC_AUTH_TOKEN, API_TIMEOUT_MS, SECRET_ONE · agent glm")
        let sheet = ImportSheet(plan: [s], env: try env())
        let boxes = (sheet.accessory as? NSStackView)?.arrangedSubviews.compactMap { ($0 as? NSButton)?.title } ?? []
        XCTAssertEqual(boxes, [line, "Make an agent for each script"])
    }
}
