import OverSireCore
import XCTest
@testable import OverSireApp

/// A cloud with alert routes. It counts the calls.
final class FakeAlertsAPI: AlertsAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: Result<AlertsState, RelayFailure>
    private var _addResult: Result<AlertChannel, RelayFailure>?
    private var _codes = 0
    private var _adds: [AlertChannelAdd] = []
    private var _patches: [AlertSettingsPatch] = []

    init(_ state: Result<AlertsState, RelayFailure>) { _state = state }

    var codes: Int { lock.withLock { _codes } }
    var adds: [AlertChannelAdd] { lock.withLock { _adds } }
    var patches: [AlertSettingsPatch] { lock.withLock { _patches } }
    func refuseAdds(_ f: RelayFailure) { lock.withLock { _addResult = .failure(f) } }

    func alerts() -> Result<AlertsState, RelayFailure> { lock.withLock { _state } }
    func setAlerts(_ p: AlertSettingsPatch) -> Result<AlertsState, RelayFailure> {
        lock.withLock {
            _patches.append(p)
            if case .success(var s) = _state { s.settings.apply(p); _state = .success(s) }
            return _state
        }
    }
    func addAlertChannel(_ a: AlertChannelAdd) -> Result<AlertChannel, RelayFailure> {
        lock.withLock {
            _adds.append(a)
            if let r = _addResult { return r }
            let c = AlertChannel(id: "ch_1", kind: a.kind, name: a.name, target: "https://discord.com/api/webhooks/1/****", state: .active,
                                 createdAt: Date(timeIntervalSince1970: 0))
            if case .success(var s) = _state { s.channels.append(c); _state = .success(s) }
            return .success(c)
        }
    }
    func removeAlertChannel(_ id: String) -> Result<RelayAPI.OK, RelayFailure> { .success(RelayAPI.OK()) }
    func testAlertChannel(_ id: String) -> Result<AlertTestResult, RelayFailure> { .success(AlertTestResult(ok: true, status: 204, message: "Sent.")) }
    func testAlertTarget(_ t: AlertChannelTest) -> Result<AlertTestResult, RelayFailure> { .failure(.refused(422, "Discord answered 401: this URL is not a valid webhook.")) }
    func alertHistory(days: Int) -> Result<AlertHistoryPage, RelayFailure> { .success(AlertHistoryPage(from: Date(timeIntervalSince1970: 0), rows: [])) }
    func reporterCode() -> Result<RelayAPI.PairingCode, RelayFailure> {
        lock.withLock { _codes += 1 }
        return .success(RelayAPI.PairingCode(code: "K7Q2-M9XD"))
    }
}

@MainActor
final class CloudAlertsTests: XCTestCase {
    actor Outlet: EventOutlet {
        var rows: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { rows += drafts }
        func link(_ l: [ItemLink]) async {}
    }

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

    private func make(_ api: FakeAlertsAPI?, outlet: Outlet = Outlet(), home: DaemonClient? = nil) -> (CloudAlerts, EventDesk) {
        let desk = EventDesk(outlet: outlet)
        desk.machine = { "mba" }
        desk.email = { "me@example.com" }
        let a = CloudAlerts(api: { api }, home: { home }, desk: { desk }, hub: { "https://hub.test" }, now: { Self.t0 })
        return (a, desk)
    }

    func testNoCloudGivesTheConnectState() async {
        let (a, _) = make(nil)
        await a.load()
        XCTAssertEqual(a.access, .noCloud)
        XCTAssertNil(a.state)
        let (b, _) = make(FakeAlertsAPI(.failure(.notConfigured)))
        await b.load()
        XCTAssertEqual(b.access, .noCloud)
    }

    func testFreePlanGivesThePlanState() async {
        let (a, _) = make(FakeAlertsAPI(.success(Self.state(access: .plan, plan: "free", enabled: false))))
        await a.load()
        XCTAssertEqual(a.access, .plan("free"))
        let (b, _) = make(FakeAlertsAPI(.success(Self.state())))
        await b.load()
        XCTAssertEqual(b.access, .ok)
        XCTAssertEqual(b.statusLine(now: Self.t0), "Sends through OverSire cloud · Pro plan · 3 machines report their waits · last report from mbp 20 s ago")
        let (c, _) = make(FakeAlertsAPI(.success(Self.state(reporter: false))))
        await c.load()
        XCTAssertEqual(c.statusDetail(now: Self.t0), "Pro plan · No machine reports its waits yet")
    }

    func testSetWritesOneSettingsChangedRow() async {
        let outlet = Outlet()
        let api = FakeAlertsAPI(.success(Self.state()))
        let (a, desk) = make(api, outlet: outlet)
        await a.load()
        let r = await a.set(AlertSettingsPatch(delayMin: 15), from: "mba")
        XCTAssertEqual(try? r.get().settings.delayMin, 15)
        _ = await a.set(AlertSettingsPatch(delayMin: 15), from: "mba")
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .settingsChanged)
        XCTAssertEqual(rows.first?.payload?["section"], .string("cloudAlerts"))
        XCTAssertEqual(rows.first?.payload?["keys"], .array([.string("delayMin")]))
        XCTAssertEqual(rows.first?.payload?["from"], .string("mba"))
        XCTAssertEqual(rows.first?.actorType, .human)
    }

    func testAddChannelWritesARowAndKeepsNoURL() async throws {
        let outlet = Outlet()
        let api = FakeAlertsAPI(.success(Self.state(enabled: false)))
        let (a, desk) = make(api, outlet: outlet)
        await a.load()
        let secret = "https://discord.com/api/webhooks/1316000000/s3cretT0ken"
        let c = try await a.add(kind: "discord", name: "#agent-alerts", url: secret).get()
        XCTAssertEqual(c.name, "#agent-alerts")
        XCTAssertEqual(api.adds.map(\.url), [secret])
        // The first channel turns the alerts on.
        XCTAssertEqual(api.patches, [AlertSettingsPatch(enabled: true)])
        XCTAssertEqual(a.state?.settings.enabled, true)
        await desk.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.map(\.kind), [.alertChannelAdded, .settingsChanged])
        XCTAssertEqual(rows.first?.payload, ["channel": .string("ch_1"), "kind": .string("discord"), "name": .string("#agent-alerts")])
        XCTAssertEqual(rows.first?.summary, "Discord alert channel #agent-alerts added")
        for r in rows { XCTAssertFalse(String(describing: r).contains("s3cretT0ken")) }
        var dump = ""
        Swift.dump(a, to: &dump)
        XCTAssertFalse(dump.contains("s3cretT0ken"), "CloudAlerts keeps the URL")
    }

    func testRefusedAddShowsTheCloudText() async {
        let api = FakeAlertsAPI(.success(Self.state()))
        api.refuseAdds(.refused(422, "Discord answered 401: this URL is not a valid webhook."))
        let (a, _) = make(api)
        await a.load()
        let r = await a.add(kind: "discord", name: "x", url: "https://discord.com/api/webhooks/1/x")
        guard case .failure(let m) = r else { return XCTFail("added") }
        XCTAssertEqual(m.text, "Discord answered 401: this URL is not a valid webhook.")
        let t = await a.testURL(kind: "discord", url: "https://discord.com/api/webhooks/1/x")
        XCTAssertEqual(t, AlertTestResult(ok: false, status: 422, message: "Discord answered 401: this URL is not a valid webhook."))
    }

    func testRefusalKeepsTheCloudText() {
        XCTAssertEqual(RelayAPI.failure(422, Data(#"{"error":"Discord answered 401"}"#.utf8)), .refused(422, "Discord answered 401"))
        XCTAssertEqual(RelayAPI.failure(402, Data(#"{"error":"paid plans only"}"#.utf8)).description, "paid plans only")
        XCTAssertEqual(RelayAPI.failure(401, Data(#"{"error":"x"}"#.utf8)), .unauthorized)
        XCTAssertEqual(RelayAPI.failure(500, Data(#"{"error":"x"}"#.utf8)), .http(500))
        XCTAssertEqual(RelayAPI.failure(409, nil), .http(409))
    }

    func testLinkHomeAsksForOneReporterCode() async throws {
        let http = DaemonFakeHTTP()
        let info = DaemonInfo(machine: "mbp", version: "0.9.0", contract: 1, roles: ["serve"], runtimes: [], harnesses: [],
                              features: [DaemonInfo.cloudAlerts], listen: .init(loopback: "127.0.0.1:7690"), alerts: DaemonAlerts(state: .unpaired))
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        http.routes["http://127.0.0.1:7690/v1/whoami"] = (200, try enc.encode(info))
        http.routes["http://127.0.0.1:7690/v1/alerts/link"] = (200, try enc.encode(DaemonAlerts(state: .reporting, device: "D9")))
        let api = FakeAlertsAPI(.success(Self.state(reporter: false)))
        let (a, _) = make(api, home: DaemonClient(base: DaemonClient.loopback, token: nil, http: http))
        await a.load()
        XCTAssertEqual(api.codes, 1)
        XCTAssertEqual(http.asked.filter { $0.hasSuffix("/v1/alerts/link") }.count, 1)
        XCTAssertNil(a.error)
        await a.load()
        XCTAssertEqual(api.codes, 1)
        XCTAssertEqual(http.asked.count, 2, "a second refresh within 10 min makes no call")
    }

    func testLinkHomeShowsANotHomeError() async throws {
        let http = DaemonFakeHTTP()
        let info = DaemonInfo(machine: "mini", version: "0.9.0", contract: 1, roles: ["serve"], runtimes: [], harnesses: [],
                              features: [DaemonInfo.cloudAlerts], listen: .init(loopback: "127.0.0.1:7690"), alerts: DaemonAlerts(state: .unpaired))
        http.routes["http://127.0.0.1:7690/v1/whoami"] = (200, try JSONEncoder().encode(info))
        http.routes["http://127.0.0.1:7690/v1/alerts/link"] = (409, Data(#"{"error":"not home: mbp"}"#.utf8))
        let (a, _) = make(FakeAlertsAPI(.success(Self.state(reporter: false))), home: DaemonClient(base: DaemonClient.loopback, token: nil, http: http))
        await a.load()
        XCTAssertEqual(a.error, "mini is not the home of the group: not home: mbp")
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
