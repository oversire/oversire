import Cocoa
import OverSireCore

// ─── Cloud alerts ────────────────────────────────────────────────────────────
// Settings › Notifications › Cloud alerts (OVERSIRE-839). The cloud keeps the settings, the channels and the
// history. The app only shows what the cloud answers, and it keeps no webhook URL.

@MainActor
final class CloudAlerts {
    static let changed = Notification.Name("CloudAlertsChanged")
    static let shared = CloudAlerts(
        api: {
            if let s = UIShots.alerts { return s == "nocloud" ? nil : UIShotsAlertsAPI() }
            guard RELAY.enabled, !RELAY.workerURL.isEmpty, !RELAY.deviceID.isEmpty else { return nil }
            return RelayAPI(base: RELAY.workerURL, token: SecretStore().get(SecretStore.deviceToken))
        },
        home: {
            if UIShots.alerts != nil { return nil }
            return await MainActor.run { (NSApp.delegate as? GHActionsBar)?.alertsHome() }
        },
        desk: { EVENTS })

    /// The section of the settings.changed rows.
    static let section = "cloudAlerts"
    static let title = "Sends through OverSire cloud"
    /// At most one link try in this time.
    static let linkEvery: TimeInterval = 600
    /// A report older than this is silent: the cloud holds the alerts.
    static let silentAfter: TimeInterval = 300
    static let noCloudText = "Connect this Mac to OverSire cloud first: Settings › Accounts and sync."

    enum Access: Equatable { case noCloud, plan(String), ok }

    private let api: () -> (any AlertsAPI)?
    private let home: () async -> DaemonClient?
    private let desk: () -> EventDesk
    private let hub: () -> String
    let now: () -> Date

    private(set) var access: Access = .noCloud
    private(set) var state: AlertsState?
    private(set) var history: [AlertHistoryRow] = []
    var error: String?
    private(set) var busy = false
    private(set) var loadedAt: Date?
    /// The last test of each channel id.
    private(set) var tests: [String: AlertTestResult] = [:]
    private var linkTriedAt: Date?

    init(api: @escaping () -> (any AlertsAPI)?, home: @escaping () async -> DaemonClient?, desk: @escaping () -> EventDesk,
         hub: @escaping () -> String = { RELAY.workerURL }, now: @escaping () -> Date = Date.init) {
        self.api = api
        self.home = home
        self.desk = desk
        self.hub = hub
        self.now = now
    }

    var hasAPI: Bool { api() != nil }

    /// True when the page must read again: never read, or the last read is older than 1 min.
    var stale: Bool { !busy && (loadedAt.map { now().timeIntervalSince($0) > 60 } ?? true) }

    func refresh() { Task { await load() } }

    /// Reads the state and 7 days of history. With alerts on, it also links the home daemon.
    func load() async {
        guard let api = api() else {
            access = .noCloud
            state = nil
            history = []
            error = nil
            loadedAt = now()
            post()
            return
        }
        busy = true
        post()
        let (s, h) = await Task.detached { (api.alerts(), api.alertHistory(days: 7)) }.value
        busy = false
        loadedAt = now()
        switch s {
        case .success(let st):
            apply(st)
            error = nil
        case .failure(.notConfigured):
            access = .noCloud
            state = nil
        case .failure(let e):
            error = Self.text(e)
        }
        if case .success(let p) = h { history = p.rows }
        post()
        if access == .ok, state?.settings.enabled == true { await linkHome() }
    }

    /// Changes the settings. The page shows the change at once, and goes back when the cloud refuses it.
    @discardableResult
    func set(_ p: AlertSettingsPatch, from machine: String, actor: EventActor = .user) async -> Result<AlertsState, AlertsError> {
        let old = state
        show(p)
        return await send(p, old: old, from: machine, actor: actor)
    }

    /// For a click: the page shows the change before the cloud answers.
    func change(_ p: AlertSettingsPatch, from machine: String) {
        let old = state
        show(p)
        Task { await send(p, old: old, from: machine, actor: .user) }
    }

    private func show(_ p: AlertSettingsPatch) {
        guard var s = state else { return }
        s.settings.apply(p)
        state = s
        post()
    }

    private func send(_ p: AlertSettingsPatch, old: AlertsState?, from machine: String, actor: EventActor) async -> Result<AlertsState, AlertsError> {
        guard let api = api() else { return .failure(AlertsError(Self.noCloudText)) }
        switch await Task.detached(operation: { api.setAlerts(p) }).value {
        case .success(let s):
            apply(s)
            error = nil
            let keys = Self.keys(p, old: old?.settings)
            if !keys.isEmpty {
                desk().action(.settingsChanged, item: nil, verb: "settings", "Cloud alerts settings changed from \(machine)",
                              payload: ["section": .string(Self.section), "keys": .array(keys.map(JSONValue.string)), "from": .string(machine)],
                              actorType: actor.type, actor: actor.name, via: actor.via)
            }
            post()
            if p.enabled == true { await linkHome() }
            return .success(s)
        case .failure(let e):
            state = old
            error = Self.text(e)
            post()
            return .failure(AlertsError(Self.text(e)))
        }
    }

    /// Adds a channel. The URL lives only in this call. The first channel also turns the alerts on.
    func add(kind: String, name: String, url: String, actor: EventActor = .user) async -> Result<AlertChannel, AlertsError> {
        guard let api = api() else { return .failure(AlertsError(Self.noCloudText)) }
        let first = state.map { $0.channels.isEmpty && !$0.settings.enabled } ?? false
        let body = AlertChannelAdd(kind: kind, name: name, url: url)
        switch await Task.detached(operation: { api.addAlertChannel(body) }).value {
        case .success(let c):
            desk().action(.alertChannelAdded, item: nil, verb: "alert", "\(kindTitle(c.kind)) alert channel \(c.name) added",
                          payload: ["channel": .string(c.id), "kind": .string(c.kind), "name": .string(c.name)],
                          actorType: actor.type, actor: actor.name, via: actor.via)
            if first { await set(AlertSettingsPatch(enabled: true), from: desk().machine(), actor: actor) }
            await load()
            return .success(c)
        case .failure(let e):
            return .failure(AlertsError(Self.text(e)))
        }
    }

    func remove(_ id: String, actor: EventActor = .user) async -> Result<Void, AlertsError> {
        guard let api = api() else { return .failure(AlertsError(Self.noCloudText)) }
        let c = state?.channels.first { $0.id == id }
        switch await Task.detached(operation: { api.removeAlertChannel(id) }).value {
        case .success:
            let kind = c?.kind ?? "unknown", name = c?.name ?? id
            desk().action(.alertChannelRemoved, item: nil, verb: "alert", "\(kindTitle(kind)) alert channel \(name) removed",
                          payload: ["channel": .string(id), "kind": .string(kind), "name": .string(name)],
                          actorType: actor.type, actor: actor.name, via: actor.via)
            tests[id] = nil
            await load()
            return .success(())
        case .failure(let e):
            error = Self.text(e)
            post()
            return .failure(AlertsError(Self.text(e)))
        }
    }

    /// Sends a test message to a channel.
    func test(_ id: String, actor: EventActor = .user) async -> AlertTestResult {
        guard let api = api() else { return AlertTestResult(ok: false, message: Self.noCloudText) }
        let r = Self.result(await Task.detached { api.testAlertChannel(id) }.value)
        tests[id] = r
        let kind = state?.channels.first { $0.id == id }?.kind ?? "unknown"
        tested(kind: kind, channel: id, r, actor: actor)
        post()
        return r
    }

    /// Sends a test message to a URL before the add. The cloud does not keep the URL.
    func testURL(kind: String, url: String, actor: EventActor = .user) async -> AlertTestResult {
        guard let api = api() else { return AlertTestResult(ok: false, message: Self.noCloudText) }
        let body = AlertChannelTest(kind: kind, url: url)
        let r = Self.result(await Task.detached { api.testAlertTarget(body) }.value)
        tested(kind: kind, channel: nil, r, actor: actor)
        return r
    }

    private func tested(kind: String, channel: String?, _ r: AlertTestResult, actor: EventActor) {
        var p: [String: JSONValue] = ["kind": .string(kind), "ok": .bool(r.ok)]
        if let channel { p["channel"] = .string(channel) }
        if let s = r.status { p["status"] = .int(s) }
        desk().action(.alertChannelTested, item: nil, verb: "alert", "\(kindTitle(kind)) alert test \(r.ok ? "sent" : "failed")", payload: p,
                      actorType: actor.type, actor: actor.name, via: actor.via)
    }

    /// Gives the home daemon a reporter code, when the cloud has no reporter or the home has no credential.
    func linkHome() async {
        guard let api = api(), let state else { return }
        if let t = linkTriedAt, now().timeIntervalSince(t) < Self.linkEvery { return }
        guard let client = await home() else { return }
        linkTriedAt = now()
        guard let info = try? await client.whoami() else { return }
        let daemon = info.alerts?.state
        guard state.reporter == nil || daemon == .unpaired, daemon != .reporting else { return }
        let machine = info.machine.rawValue
        guard info.has(DaemonInfo.cloudAlerts) else {
            error = "Update oversire on \(machine). Then it sends its waits to the cloud."
            post()
            return
        }
        switch await Task.detached(operation: { api.reporterCode() }).value {
        case .failure(let e):
            error = Self.text(e)
        case .success(let code):
            do {
                let a = try await client.linkAlerts(AlertsLink(hub: hub(), code: code.code, name: machine))
                error = a.error
            } catch let e as ProviderError {
                switch e {
                case .vendor("409", let m): error = "\(machine) is not the home of the group: \(m)"
                case .vendor("502", let m): error = "The cloud refused the code of \(machine): \(m)"
                default: error = "\(machine) did not link: \(e.message)"
                }
            } catch {
                self.error = "\(machine) did not link: \(error.localizedDescription)"
            }
        }
        post()
    }

    // MARK: Text

    func kindTitle(_ kind: String) -> String {
        state?.kinds.first { $0.kind == kind }?.title ?? (kind == "unknown" ? "Unknown" : kind.capitalized)
    }

    /// The channel id → the title of its kind, for the history.
    var channelKinds: [String: String] { Dictionary(state?.channels.map { ($0.id, kindTitle($0.kind)) } ?? [], uniquingKeysWith: { a, _ in a }) }

    /// For example "Pro plan · 3 machines report their waits · last report from mbp 20 s ago".
    func statusDetail(now: Date) -> String {
        guard let s = state else { return "" }
        let plan = "\(Self.planName(s.plan)) plan"
        guard let r = s.reporter else { return "\(plan) · No machine reports its waits yet" }
        let n = max(r.machines.count, 1)
        let machines = n == 1 ? "1 machine reports its waits" : "\(n) machines report their waits"
        return "\(plan) · \(machines) · last report from \(r.machine.rawValue) \(Self.age(now.timeIntervalSince(r.lastReportAt))) ago"
    }

    func statusLine(now: Date) -> String {
        let d = statusDetail(now: now)
        return d.isEmpty ? Self.title : Self.title + " · " + d
    }

    /// No report yet, or a silent reporter, is a warning.
    func statusTone(now: Date) -> Tone {
        guard let s = state, s.settings.enabled else { return Tone(symbol: "bell.slash", color: Palette.dim, word: "Off") }
        guard let r = s.reporter else { return Tone(symbol: "exclamationmark.triangle.fill", color: Palette.warn, word: "No reports") }
        if now.timeIntervalSince(r.lastReportAt) > Self.silentAfter { return Tone(symbol: "exclamationmark.triangle.fill", color: Palette.warn, word: "Silent") }
        return Tone(symbol: "checkmark.circle.fill", color: Palette.ok, word: "Connected")
    }

    static func planName(_ plan: String) -> String { plan.isEmpty ? "Free" : plan.prefix(1).uppercased() + plan.dropFirst() }

    static func age(_ sec: TimeInterval) -> String {
        let s = max(0, Int(sec))
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86400 { return "\(s / 3600) h" }
        return "\(s / 86400) d"
    }

    static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "EEE HH:mm"
        return f.string(from: d)
    }

    private static func minutes(_ sec: TimeInterval) -> Int { max(1, Int((sec / 60).rounded())) }

    static func requestTitle(_ r: AlertRequest, agent: AlertAgent? = nil) -> String {
        let t: String
        switch r {
        case .permission: t = "Approval"
        case .question: t = "Question"
        case .plan: t = "Plan approval"
        case .turnQuestion: t = "Question at turn end"
        case .verifyQueue: t = "Stuck Verify queue"
        default: t = r.rawValue
        }
        return agent == .helper ? t + " (helper agent)" : t
    }

    /// The chips of "Alert for", in this order.
    static let requests: [(AlertRequest, String)] = [
        (.permission, "Approvals"), (.question, "Questions"), (.plan, "Plan approvals"), (.turnQuestion, "Questions at the end of a turn"),
        (.verifyQueue, "Stuck Verify queue"),
    ]

    /// The first failed try before the send that worked, if any.
    private static func retry(_ r: AlertHistoryRow) -> (bad: AlertAttempt, ok: AlertAttempt)? {
        let a = r.attempts ?? []
        guard let ok = a.last(where: { (200..<300).contains($0.status) }),
              let bad = a.first(where: { !(200..<300).contains($0.status) && $0.at <= ok.at }) else { return nil }
        return (bad, ok)
    }

    /// The result column of a history row.
    static func result(_ r: AlertHistoryRow, now: Date, channels: [String: String] = [:]) -> String {
        func kind(_ id: String) -> String { channels[id] ?? "Discord" }
        switch r.state {
        case .waiting: return "Waits for \(minutes(now.timeIntervalSince(r.startedAt))) min"
        case .held: return "Held: no recent report from the machines"
        case .sent:
            if let t = retry(r) { return "\(kind(t.bad.channel)) answered \(t.bad.status); sent again at \(clock(t.ok.at))" }
            return "Sent after \(minutes((r.sentAt ?? now).timeIntervalSince(r.startedAt))) min"
        case .skipped:
            let waited = TimeInterval(r.waitedSec ?? Int((r.endedAt ?? now).timeIntervalSince(r.startedAt)))
            switch r.reason {
            case .answered?: return "Not sent: answered after \(minutes(waited)) min"
            case .newPrompt?: return "Not sent: new prompt after \(minutes(waited)) min"
            case .agentContinued?: return "Not sent: the agent continued"
            case .sessionEnded?: return "Not sent: session ended"
            case .sessionGone?: return r.request == .verifyQueue ? "Not sent: the queue is clear" : "Not sent: session is gone"
            case .alertsOff?: return "Not sent: alerts were off"
            case .requestOff?: return "Not sent: this kind of request is off"
            case .notPaid?: return "Not sent: the plan has no alerts"
            case .noChannel?: return "Not sent: no channel"
            case .beforeOn?: return "Not sent: the wait started before alerts went on"
            case .failed?:
                if let a = r.attempts?.last { return "Not sent: \(kind(a.channel)) answered \(a.status)" }
                return "Not sent: the send failed"
            case nil: return "Not sent"
            }
        }
    }

    static func resultTone(_ r: AlertHistoryRow) -> Tone {
        switch r.state {
        case .waiting: return Tone(symbol: "clock", color: Palette.run, word: "Waits")
        case .held: return Tone(symbol: "pause.circle", color: Palette.warn, word: "Held")
        case .sent: return retry(r) == nil ? Tone(symbol: "checkmark", color: Palette.ok, word: "Sent") : Tone(symbol: "exclamationmark", color: Palette.bad, word: "Sent again")
        case .skipped: return r.reason == .failed ? Tone(symbol: "exclamationmark", color: Palette.bad, word: "Failed") : Tone(symbol: "minus", color: Palette.dim, word: "Not sent")
        }
    }

    // MARK: Plumbing

    private func apply(_ s: AlertsState) {
        state = s
        access = s.access == .ok ? .ok : .plan(s.plan)
    }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: self) }

    /// The keys of the patch that change the old settings.
    static func keys(_ p: AlertSettingsPatch, old: AlertSettings?) -> [String] {
        var k: [String] = []
        if let v = p.enabled, v != old?.enabled { k.append("enabled") }
        if let v = p.delayMin, v != old?.delayMin { k.append("delayMin") }
        if let v = p.requests, v != old?.requests { k.append("requests") }
        if let v = p.includeText, v != old?.includeText { k.append("includeText") }
        return k
    }

    static func text(_ e: RelayFailure) -> String {
        switch e {
        case .notConfigured: return noCloudText
        case .unauthorized: return "The cloud refused the device token of this Mac. Connect it again in Settings › Accounts and sync."
        case .http(404): return "This cloud has no alerts. Update the cloud."
        default: return e.description
        }
    }

    private static func result(_ r: Result<AlertTestResult, RelayFailure>) -> AlertTestResult {
        switch r {
        case .success(let t): return t
        case .failure(.refused(let code, let text)): return AlertTestResult(ok: false, status: code, message: text)
        case .failure(let e): return AlertTestResult(ok: false, message: text(e))
        }
    }
}

/// The text of the cloud, for the user.
struct AlertsError: Error, Hashable, CustomStringConvertible {
    let text: String
    init(_ text: String) { self.text = text }
    var description: String { text }
}

extension AlertSettings {
    mutating func apply(_ p: AlertSettingsPatch) {
        if let v = p.enabled { enabled = v }
        if let v = p.delayMin { delayMin = v }
        if let v = p.requests { requests = v }
        if let v = p.includeText { includeText = v }
    }
}
