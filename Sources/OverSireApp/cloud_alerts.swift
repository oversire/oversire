import Cocoa
import OverSireCore

// ─── Cloud alerts ────────────────────────────────────────────────────────────
// Settings › Notifications › Cloud alerts (OVERSIRE-839). The home machine calls the cloud (OVERSIRE-1280): the page
// runs the alerts.* actions, and it keeps no webhook URL.

@MainActor
final class CloudAlerts {
    static let changed = Notification.Name("CloudAlertsChanged")
    static let shared = CloudAlerts { id, args in
        if UIShots.alerts != nil { return UIShots.alertAnswer(id) }
        guard let app = NSApp.delegate as? GHActionsBar else { return .failed(AppActionCatalog.noDaemon) }
        return await app.actions.run(id, ActionArgs(.object(args)))
    }

    static let title = "Sends through OverSire cloud"
    /// A report older than this is silent: the cloud holds the alerts.
    static let silentAfter: TimeInterval = 300
    /// The refusal of the home when it has no sign-in.
    static let noCloudText = "This machine is not connected to the cloud. Run oversire cloud login."

    enum Access: Equatable { case noCloud, plan(String), ok }
    typealias Run = @MainActor (String, [String: JSONValue]) async -> ActionResult

    private let run: Run
    let now: () -> Date

    private(set) var access: Access = .noCloud
    private(set) var state: AlertsState?
    private(set) var history: [AlertHistoryRow] = []
    var error: String?
    private(set) var busy = false
    private(set) var loadedAt: Date?
    /// The last test of each channel id.
    private(set) var tests: [String: AlertTestResult] = [:]

    init(now: @escaping () -> Date = Date.init, run: @escaping Run) {
        self.now = now
        self.run = run
    }

    /// True when the page must read again: never read, or the last read is older than 1 min.
    var stale: Bool { !busy && (loadedAt.map { now().timeIntervalSince($0) > 60 } ?? true) }

    func refresh() { Task { await load() } }

    /// Reads the state and 7 days of history.
    func load() async {
        busy = true
        post()
        let r = await run("alerts.show", [:])
        busy = false
        loadedAt = now()
        switch r {
        case .ok(_, let data):
            if let s: AlertsState = Self.decode(data) {
                apply(s)
                error = data?["error"]?.string
            }
        case .notAllowed(Self.noCloudText):
            access = .noCloud
            state = nil
            history = []
            error = nil
        case .failed(let m), .notAllowed(let m):
            error = m
        }
        if access == .ok, case .ok(_, let data) = await run("alerts.history", [:]), let p: AlertHistoryPage = Self.decode(data) {
            history = p.rows
        }
        post()
    }

    /// For a click: the page shows the change before the home answers, and goes back when it is refused.
    func change(_ p: AlertSettingsPatch) {
        let old = state
        if var s = state {
            s.settings.apply(p)
            state = s
            post()
        }
        Task { await send(p, old: old) }
    }

    private func send(_ p: AlertSettingsPatch, old: AlertsState?) async {
        switch await run("alerts.set", JSONValue(encoding: p)?.object ?? [:]) {
        case .ok(_, let data):
            if let s: AlertsState = Self.decode(data) { apply(s) }
            error = nil
        case .failed(let m), .notAllowed(let m):
            state = old
            error = m
        }
        post()
    }

    /// Adds a channel. The URL lives only in this call.
    func add(kind: String, name: String, url: String) async -> Result<AlertChannel, AlertsError> {
        switch await run("alerts.channelAdd", ["kind": .string(kind), "name": .string(name), "url": .string(url)]) {
        case .ok(_, let data):
            await load()
            guard let c: AlertChannel = Self.decode(data) else { return .failure(AlertsError("The answer is not valid.")) }
            return .success(c)
        case .failed(let m), .notAllowed(let m):
            return .failure(AlertsError(m))
        }
    }

    func remove(_ id: String) async {
        switch await run("alerts.channelRemove", ["id": .string(id)]) {
        case .ok:
            tests[id] = nil
            await load()
        case .failed(let m), .notAllowed(let m):
            error = m
            post()
        }
    }

    /// Sends a test message to a channel.
    func test(_ id: String) async {
        tests[id] = await test(["id": .string(id)])
        post()
    }

    /// Sends a test message to a URL before the add. The cloud does not keep the URL.
    func testURL(kind: String, url: String) async -> AlertTestResult {
        await test(["kind": .string(kind), "url": .string(url)])
    }

    private func test(_ args: [String: JSONValue]) async -> AlertTestResult {
        switch await run("alerts.channelTest", args) {
        case .ok(let m, _): return AlertTestResult(ok: true, message: m)
        case .failed(let m), .notAllowed(let m): return AlertTestResult(ok: false, message: m)
        }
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

    private static func decode<T: Decodable>(_ data: JSONValue?) -> T? {
        data.flatMap { try? DaemonClient.decode(JSONEncoder().encode($0)) }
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
