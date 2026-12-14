import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

@MainActor
final class ApprovalsPageTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_797_000_000)

    private func fixture<T: Decodable>(_: T.Type, _ type: String, _ name: String, file: String = #filePath) throws -> T {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try DaemonClient.decode(try Data(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json")))
    }

    private func daemon(features: [String] = [DaemonInfo.approvals, DaemonInfo.keepGoing]) throws -> FakeDaemon {
        let d = FakeDaemon(machine: "mini")
        var info = d.info
        info.features = features
        d.info = info
        d.approvals = try fixture(ApprovalSettings.self, "approval-settings", "defaults")
        d.approvalActivity = try fixture(ApprovalActivity.self, "approval-activity", "recent")
        return d
    }

    private func model(_ d: FakeDaemon?) -> ApprovalsModel {
        let at = self.at
        return ApprovalsModel(client: { d.map { DaemonClient(base: DaemonClient.loopback, token: nil, http: $0) } }, now: { at })
    }

    func testLoadsFromHome() async throws {
        let m = model(try daemon())
        await m.load()
        XCTAssertEqual(m.state, .ready)
        XCTAssertEqual(m.home, "mini")
        XCTAssertTrue(m.hasKeepGoing)
        XCTAssertEqual(m.settings?.revision, 0)
        XCTAssertEqual(m.activity?.counts["worktreeBash"], 41)
        XCTAssertEqual(m.recent.count, 4)
    }

    func testOldDaemonShowsBanner() async throws {
        let m = model(try daemon(features: []))
        await m.load()
        XCTAssertEqual(m.state, .oldDaemon("mini"))
        XCTAssertNil(m.settings)
    }

    func testNoKeepGoingFeatureHidesTheSection() async throws {
        let m = model(try daemon(features: [DaemonInfo.approvals]))
        await m.load()
        XCTAssertEqual(m.state, .ready)
        XCTAssertFalse(m.hasKeepGoing)
    }

    func testNoHomeState() async {
        let m = model(nil)
        await m.load()
        XCTAssertEqual(m.state, .noHome)
    }

    func testChangeSendsRevision() async throws {
        let d = try daemon()
        var s = try XCTUnwrap(d.approvals)
        s.revision = 7
        d.approvals = s
        let m = model(d)
        await m.load()
        await m.change { $0.autoApprove = true }
        XCTAssertEqual(m.settings?.revision, 8)
        XCTAssertEqual(d.approvals?.autoApprove, true)
        XCTAssertNil(m.notice)
    }

    func testConflictAppliesTheEditAgainOnce() async throws {
        let d = try daemon()
        let m = model(d)
        await m.load()
        // Another Mac changes the delay first.
        var other = try XCTUnwrap(d.approvals)
        other.revision = 1
        other.keepGoing.afterSec = 300
        d.approvals = other
        await m.change { $0.alwaysAsk.deploy = false }
        XCTAssertEqual(d.approvals?.revision, 2)
        XCTAssertEqual(d.approvals?.alwaysAsk.deploy, false)
        XCTAssertEqual(d.approvals?.keepGoing.afterSec, 300, "the other change stays")
        XCTAssertNil(m.notice)
    }

    func testSecondConflictShowsTheNotice() async throws {
        let http = RecordedHTTP()
        let body = String(data: try JSONEncoder.iso.encode(ApprovalSettings.defaults), encoding: .utf8) ?? ""
        http.on("PUT", "http://127.0.0.1:7690/v1/approvals/settings", 409, body)
        let m = ApprovalsModel(client: { DaemonClient(base: DaemonClient.loopback, token: nil, http: http) }, now: { self.at })
        m.seed(.ready, settings: .defaults, home: "mini")
        await m.change { $0.autoApprove = true }
        XCTAssertEqual(m.notice, "Changed on mini. Look again.")
        XCTAssertEqual(http.requests.filter { $0.httpMethod == "PUT" }.count, 2)
    }

    func testUsedText() async throws {
        let m = model(try daemon())
        await m.load()
        XCTAssertEqual(m.usedText(.worktreeBash), "used 41 times today")
        XCTAssertEqual(m.usedText(.testsBuilds), "off")
        await m.change { $0.rules.testsBuilds = true }
        XCTAssertEqual(m.usedText(.testsBuilds), "used 6 times today")
        await m.change { $0.rules.worktreeEdits = false }
        XCTAssertEqual(m.usedText(.worktreeEdits), "off")
        XCTAssertEqual(m.usedText(.allBash), "off")
        await m.change { $0.rules.allBash = true }
        XCTAssertEqual(m.usedText(.allBash), "not used today")
    }

    func testRecentRows() async throws {
        let m = model(try daemon())
        await m.load()
        let rows = m.recent
        XCTAssertEqual(rows.map(\.what), [.notAnswered, .answered, .askedYou, .allowed])
        XCTAssertEqual(rows.map(\.what.word), ["NOT ANSWERED", "ANSWERED", "ASKED YOU", "ALLOWED"])
        XCTAssertEqual(rows[3].text, "go test ./hooks/...")
        XCTAssertEqual(rows[3].why, "OVERSIRE-856 · helper agent · rule \"Bash commands in worktree groups\"")
        XCTAssertEqual(rows[2].text, "git push origin oversire-856")
        XCTAssertEqual(rows[2].why, "OVERSIRE-856 · on the Always ask me list")
        XCTAssertEqual(rows[1].text, "\"Shall I go on with the next step?\" → Yes, continue.")
        XCTAssertEqual(rows[1].why, "OVERSIRE-856 · Keep going · 1 of 3 in a row")
        XCTAssertEqual(rows[0].text, "\"Which store should the hub use, D1 or Durable Object storage?\"")
        XCTAssertEqual(rows[0].why, "OVERSIRE-856 · a choice, not a go on question · waits for you")
    }

    func testRecentRowInquiry() throws {
        let json = """
        {"seq": 605, "id": "keepgoing:turn:cli:7c6b5a49:1797000400000:skipped", "at": "2026-12-13T09:50:10Z",
         "seenAt": "2026-12-13T09:50:11Z", "kind": "keepgoing.skipped", "item": "OVERSIRE-856", "project": "oversire",
         "machine": "mini", "session": "work:OVERSIRE-856", "actorType": "system", "actor": "oversire", "via": "daemon",
         "summary": "Keep going did not answer: a reply to your question",
         "payload": {"reason": "inquiry", "question": "Do you want me to add it to your dce.yaml?", "inRow": 0}}
        """
        let event: Event = try DaemonClient.decode(Data(json.utf8))
        let row = try XCTUnwrap(ApprovalsModel.row(event))
        XCTAssertEqual(row.what, .notAnswered)
        XCTAssertEqual(row.why, "OVERSIRE-856 · a reply to your question · waits for you")
    }

    func testReplyRefusesNewlineAndEmpty() async throws {
        let d = try daemon()
        let m = model(d)
        await m.load()
        for bad in ["", "   ", "Yes\nno"] {
            let ok = await m.setReply(bad)
            XCTAssertFalse(ok, bad)
        }
        XCTAssertEqual(d.approvals?.revision, 0, "nothing was sent")
        XCTAssertNotNil(m.notice)
        let ok = await m.setReply("  Go on.  ")
        XCTAssertTrue(ok)
        XCTAssertEqual(d.approvals?.keepGoing.reply, "Go on.")
        XCTAssertNil(m.notice)
    }

    func testRoutesAndAnchors() {
        XCTAssertEqual(SettingsAnchor.keepGoing.page, .agents)
        XCTAssertEqual(SettingsAnchor.alwaysAsk.route, .settings(.agents, tab: .approvals, anchor: "always-ask"))
        XCTAssertEqual(SettingsAnchor.approvals.path, "Agents and queue › Approvals")
    }
}

private extension JSONEncoder {
    static var iso: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
