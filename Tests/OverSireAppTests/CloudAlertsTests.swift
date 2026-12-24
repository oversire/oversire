import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

@MainActor
final class CloudAlertsTests: XCTestCase {
    static let t0 = Date(timeIntervalSince1970: 1_796_900_000)

    nonisolated static func state(access: AlertsState.Access = .ok, plan: String = "pro", enabled: Bool = true, reporter: Bool = true) -> AlertsState {
        AlertsState(access: access, plan: plan,
                    settings: AlertSettings(enabled: enabled, delayMin: 10, requests: [.permission, .question, .plan], includeText: false),
                    kinds: [NotifierKind(kind: "discord", title: "Discord", available: true)], channels: [],
                    reporter: reporter ? AlertReporterState(machine: "mbp", device: "D9", lastReportAt: t0.addingTimeInterval(-20),
                                                            machines: [ReportedMachine(machine: "mbp", checkedAt: t0, reachable: true),
                                                                       ReportedMachine(machine: "mini", checkedAt: t0, reachable: true),
                                                                       ReportedMachine(machine: "mba", checkedAt: t0, reachable: true)]) : nil)
    }

    /// A page whose home gives one answer to each action.
    private func page(_ answers: [String: ActionResult]) -> CloudAlerts {
        CloudAlerts(now: { Self.t0 }) { id, _ in answers[id] ?? .ok(summary: "") }
    }

    private func shown(_ s: AlertsState) -> ActionResult { .ok(summary: "", data: JSONValue(encoding: s)) }

    func testTheAnswerOfTheHomeGivesThePageState() async {
        let cases: [(ActionResult, CloudAlerts.Access, String)] = [
            (shown(Self.state()), .ok, "Pro plan · 3 machines report their waits · last report from mbp 20 s ago"),
            (shown(Self.state(reporter: false)), .ok, "Pro plan · No machine reports its waits yet"),
            (shown(Self.state(access: .plan, plan: "free", enabled: false)), .plan("free"), "Free plan · 3 machines report their waits · last report from mbp 20 s ago"),
            (.notAllowed(CloudAlerts.noCloudText), .noCloud, ""),
        ]
        for (answer, access, detail) in cases {
            let a = page(["alerts.show": answer])
            await a.load()
            XCTAssertEqual(a.access, access)
            XCTAssertEqual(a.statusDetail(now: Self.t0), detail)
            XCTAssertNil(a.error)
        }
    }

    func testARefusedChangeGoesBack() async {
        let a = page(["alerts.show": shown(Self.state()), "alerts.set": .failed("Cloud alerts need a paid plan.")])
        await a.load()
        a.change(AlertSettingsPatch(delayMin: 15))
        XCTAssertEqual(a.state?.settings.delayMin, 15)
        _ = await Wait.until { a.error != nil }
        XCTAssertEqual(a.state?.settings.delayMin, 10)
        XCTAssertEqual(a.error, "Cloud alerts need a paid plan.")
    }

    func testRefusalKeepsTheCloudText() {
        XCTAssertEqual(RelayAPI.failure(422, Data(#"{"error":"Discord answered 401"}"#.utf8)), .refused(422, "Discord answered 401"))
        XCTAssertEqual(RelayAPI.failure(402, Data(#"{"error":"paid plans only"}"#.utf8)).description, "paid plans only")
        XCTAssertEqual(RelayAPI.failure(401, Data(#"{"error":"x"}"#.utf8)), .unauthorized)
        XCTAssertEqual(RelayAPI.failure(500, Data(#"{"error":"x"}"#.utf8)), .http(500))
        XCTAssertEqual(RelayAPI.failure(409, nil), .http(409))
    }

    func testResultTexts() {
        let cal = Calendar.current
        let day = cal.startOfDay(for: Date())
        let at = { (h: Int, m: Int) in cal.date(bySettingHour: h, minute: m, second: 0, of: day)! }
        let sent = AlertHistoryRow(wait: "w1", request: .permission, machine: "mbp", startedAt: at(22, 19), state: .sent, sentAt: at(22, 29))
        let answered = AlertHistoryRow(wait: "w2", request: .question, machine: "mbp", startedAt: at(21, 58), state: .skipped, reason: .answered, waitedSec: 360)
        let ended = AlertHistoryRow(wait: "w3", request: .plan, machine: "mini", startedAt: at(19, 40), state: .skipped, reason: .sessionEnded)
        let retry = AlertHistoryRow(wait: "w4", request: .permission, machine: "mba", startedAt: at(18, 2), state: .sent, sentAt: at(18, 13),
                                    attempts: [AlertAttempt(channel: "ch_1", status: 429, at: at(18, 12)), AlertAttempt(channel: "ch_1", status: 204, at: at(18, 13))])
        let cleared = AlertHistoryRow(wait: "w5", request: .verifyQueue, machine: "mbp", startedAt: at(17, 28), state: .skipped, reason: .sessionGone)
        let now = at(23, 0)
        XCTAssertEqual(CloudAlerts.result(cleared, now: now), "Not sent: the queue is clear")
        XCTAssertEqual(CloudAlerts.requestTitle(.verifyQueue), "Stuck Verify queue")
        XCTAssertEqual(CloudAlerts.result(sent, now: now), "Sent after 10 min")
        XCTAssertEqual(CloudAlerts.result(answered, now: now), "Not sent: answered after 6 min")
        XCTAssertEqual(CloudAlerts.result(ended, now: now), "Not sent: session ended")
        XCTAssertEqual(CloudAlerts.result(retry, now: now, channels: ["ch_1": "Discord"]), "Discord answered 429; sent again at 18:13")
        XCTAssertEqual(CloudAlerts.requestTitle(.permission, agent: .helper), "Approval (helper agent)")
        XCTAssertEqual(RecentAlertRow.place(AlertHistoryRow(wait: "w", request: .plan, machine: "m", startedAt: now, state: .waiting, repo: "o/dce", item: "DCE-59")), "dce · DCE-59")
    }

    func testDelayClamp() {
        XCTAssertEqual(AlertDelayRow.clamp(0), 1)
        XCTAssertEqual(AlertDelayRow.clamp(2000), 1440)
        XCTAssertEqual(AlertDelayRow.clamp(45), 45)
    }
}
