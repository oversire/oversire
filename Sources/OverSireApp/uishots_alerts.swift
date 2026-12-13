import Cocoa
import OverSireCore

// The cloud alert scenes of --uishots (OVERSIRE-839). The fakes make no network call and write no file.
extension UIShots {
    /// settings-alerts (on), -free, -nocloud and -paused: Settings › Notifications. alerts-add-channel(-error): the Add channel sheet.
    static let alertScenes: Set<String> = ["settings-alerts", "settings-alerts-free", "settings-alerts-nocloud", "settings-alerts-paused",
                                           "alerts-add-channel", "alerts-add-channel-error"]

    /// Returns the window of the sheet, else nil.
    func alertsScene(_ scene: String, in w: AppWindow) -> NSWindow? {
        switch scene {
        case "settings-alerts-free": UIShots.alerts = "free"
        case "settings-alerts-nocloud": UIShots.alerts = "nocloud"
        case "settings-alerts-paused": UIShots.alerts = "paused"
        default: UIShots.alerts = "on"
        }
        guard scene.hasPrefix("alerts-add-channel") else {
            MainActor.assumeIsolated {
                AlertDelayRow.custom = false
                Task { @MainActor in
                    await CloudAlerts.shared.load()
                    w.router.go(.settings(.general))
                    w.router.go(.settings(.notifications))
                }
            }
            return nil
        }
        let sheet = AlertChannelSheet(kinds: UIShots.alertKinds, add: { _, _, _ in .failure(AlertsError("No add in a shot.")) },
                                      test: { _, _ in AlertTestResult(ok: true, status: 204, message: "Sent.") })
        let win = NSWindow(contentRect: NSRect(x: 1360, y: 200, width: 600, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
        win.title = "Add a channel"
        win.contentViewController = sheet
        sheet.fill(name: "#agent-alerts", url: "https://discord.com/api/webhooks/1316000000/abcdefk3Qa")
        if scene.hasSuffix("error") { sheet.showError("Discord answered 401: this URL is not a valid webhook.") }
        win.orderFrontRegardless()
        return win
    }

    static let alertKinds = [
        NotifierKind(kind: "discord", title: "Discord", available: true,
                     help: "In Discord: **Server Settings › Integrations › Webhooks › New Webhook › Copy Webhook URL**."),
        NotifierKind(kind: "slack", title: "Slack", available: false),
        NotifierKind(kind: "email", title: "Email", available: false),
        NotifierKind(kind: "webhook", title: "Webhook", available: false),
    ]

    /// The state of the scene: a Pro plan with one Discord channel, or the free plan.
    static var alertsState: AlertsState? {
        guard let scene = alerts, scene != "nocloud" else { return nil }
        let now = Date()
        let settings = AlertSettings(enabled: true, delayMin: 10, requests: [.permission, .question, .plan], includeText: false, onAt: now.addingTimeInterval(-3 * 86400))
        var channels = [AlertChannel(id: "ch_7f3a91", kind: "discord", name: "#agent-alerts", target: "https://discord.com/api/webhooks/1316…/••••k3Qa",
                                     state: .active, lastSentAt: now.addingTimeInterval(-20 * 60), createdAt: now.addingTimeInterval(-3 * 86400))]
        if scene == "paused" {
            channels.append(AlertChannel(id: "ch_2b8c40", kind: "discord", name: "#team-alerts", target: "https://discord.com/api/webhooks/1209…/••••Q7xb",
                                         state: .paused, pausedAt: now.addingTimeInterval(-2 * 3600), pausedStatus: 404, createdAt: now.addingTimeInterval(-9 * 86400)))
        }
        let reporter = AlertReporterState(machine: "mbp", device: "4C5D6E7F8091A2B3", lastReportAt: now.addingTimeInterval(-20), machines: [
            ReportedMachine(machine: "mbp", checkedAt: now, reachable: true), ReportedMachine(machine: "mini", checkedAt: now, reachable: true),
            ReportedMachine(machine: "mba", checkedAt: now, reachable: true),
        ])
        if scene == "free" { return AlertsState(access: .plan, plan: "free", settings: .defaults, kinds: alertKinds, channels: []) }
        return AlertsState(access: .ok, plan: "pro", settings: settings, kinds: alertKinds, channels: channels, reporter: reporter)
    }

    /// The four result kinds of the brief.
    static var alertHistory: [AlertHistoryRow] {
        guard alertsState?.access == .ok else { return [] }
        let now = Date()
        let a = now.addingTimeInterval(-30 * 60), b = now.addingTimeInterval(-61 * 60), c = now.addingTimeInterval(-229 * 60), d = now.addingTimeInterval(-317 * 60)
        return [
            AlertHistoryRow(wait: "w1", request: .permission, machine: "mbp", startedAt: a, state: .sent, repo: "big-time-data/dce", item: "DCE-59",
                            agent: .helper, sentAt: a.addingTimeInterval(600)),
            AlertHistoryRow(wait: "w2", request: .question, machine: "mbp", startedAt: b, state: .skipped, repo: "flarco/oversire-workspace",
                            agent: .main, reason: .answered, endedAt: b.addingTimeInterval(360), endCause: .answer, waitedSec: 360),
            AlertHistoryRow(wait: "w3", request: .plan, machine: "mini", startedAt: c, state: .skipped, repo: "big-time-data/big-timer",
                            agent: .main, reason: .sessionEnded, endedAt: c.addingTimeInterval(240), endCause: .sessionEnd, waitedSec: 240),
            AlertHistoryRow(wait: "w4", request: .permission, machine: "mba", startedAt: d, state: .sent, repo: "oversire/cli", item: "OVERSIRE-801",
                            agent: .main, sentAt: d.addingTimeInterval(660), attempts: [
                                AlertAttempt(channel: "ch_7f3a91", status: 429, at: d.addingTimeInterval(600)),
                                AlertAttempt(channel: "ch_7f3a91", status: 204, at: d.addingTimeInterval(660)),
                            ]),
        ]
    }
}

/// The cloud of a shot: it answers with the fakes of the scene.
struct UIShotsAlertsAPI: AlertsAPI {
    private func state() -> Result<AlertsState, RelayFailure> {
        let s = DispatchQueue.main.sync { UIShots.alertsState }
        return s.map { .success($0) } ?? .failure(.notConfigured)
    }
    func alerts() -> Result<AlertsState, RelayFailure> { state() }
    func setAlerts(_ p: AlertSettingsPatch) -> Result<AlertsState, RelayFailure> { state() }
    func addAlertChannel(_ a: AlertChannelAdd) -> Result<AlertChannel, RelayFailure> { .failure(.refused(422, "No add in a shot.")) }
    func removeAlertChannel(_ id: String) -> Result<RelayAPI.OK, RelayFailure> { .success(RelayAPI.OK()) }
    func testAlertChannel(_ id: String) -> Result<AlertTestResult, RelayFailure> { .success(AlertTestResult(ok: true, status: 204, message: "Sent.")) }
    func testAlertTarget(_ t: AlertChannelTest) -> Result<AlertTestResult, RelayFailure> { .success(AlertTestResult(ok: true, status: 204, message: "Sent.")) }
    func alertHistory(days: Int) -> Result<AlertHistoryPage, RelayFailure> {
        .success(AlertHistoryPage(from: Date().addingTimeInterval(-7 * 86400), rows: DispatchQueue.main.sync { UIShots.alertHistory }))
    }
    func reporterCode() -> Result<RelayAPI.PairingCode, RelayFailure> { .failure(.notConfigured) }
}
