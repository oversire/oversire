import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

@MainActor
final class FindingFixerTests: XCTestCase {
    private var applied: [VerifyFinding] = []

    private func reply() throws -> ScriptedHTTP.Reply { .init(body: try verifyFixtureData("verify-finding", "ranked-in-progress")) }

    private func fixer(_ rig: EpicRig, _ http: ScriptedHTTP, runtime: FakeRuntime? = nil, project: String? = "FAKE") -> FindingFixer {
        let c = DaemonClient(base: URL(string: "http://127.0.0.1:1")!, token: nil, http: http)
        var starter = RunbookStarter()
        starter.runtime = { runtime }
        starter.root = { _ in "/src/fake" }
        starter.cfg = { ProjectsConfig() }
        let f = FindingFixer(data: rig.d, client: { c }, starter: starter, resolver: { _ in project })
        f.apply = { [weak self] in self?.applied.append($0) }
        f.review = { _ in nil }
        f.runbook = { ProjectsConfig().runtime.runbook(Runbook.fixID) }
        f.clock = { Date(timeIntervalSince1970: 1_000_000) }
        return f
    }

    func testMakeItemSetsOpenWithItemLink() async throws {
        let rig = try await EpicRig(items: 0, epics: [])
        let http = ScriptedHTTP([try reply()])
        let f = try sampleFinding("f1")
        let item = try await fixer(rig, http).makeItem(f, project: nil)
        XCTAssertEqual(item.title, FindingText.itemTitle(f))
        XCTAssertTrue(item.body?.contains("oversire verify findings show f1 --json") ?? false)
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(http.requests[0].url?.path, "/v1/verify/findings/f1/state")
        XCTAssertEqual(http.body(0)["state"] as? String, "open")
        XCTAssertEqual(http.body(0)["item"] as? String, item.key)
        XCTAssertEqual(applied.count, 1, "the book gets the new state")
    }

    func testFixInSessionStartsFixRunbookAndSetsInProgress() async throws {
        let rig = try await EpicRig(items: 0, epics: [])
        let http = ScriptedHTTP([try reply()])
        let rt = FakeRuntime()
        let run = try await fixer(rig, http, runtime: rt).fixInSession(try sampleFinding("f1"), project: nil)
        XCTAssertEqual(run.runbook.id, Runbook.fixID)
        XCTAssertEqual(http.body(0)["state"] as? String, "inProgress")
        XCTAssertEqual(http.body(0)["run"] as? String, run.id.rawValue)
        XCTAssertEqual(http.body(0)["item"] as? String, run.item.key)
    }

    func testNoProjectError() async throws {
        let rig = try await EpicRig(items: 0, epics: [], tracking: false)
        do {
            _ = try await fixer(rig, ScriptedHTTP(), project: nil).makeItem(try sampleFinding("f1"), project: nil)
            XCTFail("no project")
        } catch { XCTAssertEqual(error as? FindingFixError, .noProject("trebi-ai/trebi-ui")) }
    }

    func testNoFixRunbookError() async throws {
        let rig = try await EpicRig(items: 0, epics: [], tracking: false)
        let f = fixer(rig, ScriptedHTTP())
        f.runbook = { nil }
        do {
            _ = try await f.fixInSession(try sampleFinding("f1"), project: "FAKE")
            XCTFail("no Fix runbook")
        } catch { XCTAssertEqual(error as? FindingFixError, .noFixRunbook) }
        XCTAssertTrue(FindingFixError.noFixRunbook.localizedDescription.contains("Settings › Runbooks"))
    }

    func testIgnoreThirtyDaysAndAlways() async throws {
        let rig = try await EpicRig(items: 0, epics: [], tracking: false)
        let http = ScriptedHTTP([try reply(), try reply()])
        let f = fixer(rig, http)
        try await f.ignore(try sampleFinding("f1"), reason: "Known.", days: 30)
        try await f.ignore(try sampleFinding("f1"), reason: "Known.", days: nil)
        XCTAssertEqual(http.body(0)["state"] as? String, "ignored")
        XCTAssertEqual(http.body(0)["reason"] as? String, "Known.")
        let until = try XCTUnwrap(http.body(0)["until"] as? String)
        XCTAssertEqual(until, ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_000_000 + 30 * 86_400)))
        XCTAssertNil(http.body(1)["until"])
    }

    func testCopyPromptWritesPasteboard() async throws {
        let rig = try await EpicRig(items: 0, epics: [], tracking: false)
        let f = fixer(rig, ScriptedHTTP())
        var copied: [String] = []
        f.pasteboard = { copied.append($0) }
        var finding = try sampleFinding("f1")
        finding.detector = "noTimeout"
        f.copyPrompt(finding)
        XCTAssertEqual(copied.count, 1)
        XCTAssertTrue(copied[0].contains("timeout-minutes"))
    }
}
