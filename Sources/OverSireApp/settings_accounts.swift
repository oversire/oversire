import Cocoa
import OverSireCore
import OverSireSync

// The state of the Live updates section that a rebuild keeps.
final class LiveForm {
    weak var url: NSTextField?
    weak var code: NSSecureTextField?
    weak var retention: NSTextField?
    weak var unit: NSPopUpButton?
    var checked = false
    /// The card on the screen. While it shows, `timer` reads from the home each 30 s.
    weak var card: NSView?
    var timer: Timer?
}

// Settings › Accounts and sync: services and live updates.
extension SettingsPage {
    static let liveForm = LiveForm()
    private var lf: LiveForm { SettingsPage.liveForm }

    func accounts(_ b: NSStackView) {
        if MODE == .client {
            clientProviders(b)
            let v = NSStackView(v: [SectionTitle("Live updates")], spacing: 6)
            v.addFull(NSTextField.text("Live updates come from \(data.clientName).", size: 12, color: Palette.dim, lines: 0))
            v.identifier = SettingsAnchor.live.id
            b.addFull(v)
            return
        }
        providers(b)
        live(b)
    }

    private func live(_ b: NSStackView) {
        // No app delegate in --uishots: the shots never call the cloud.
        if !lf.checked, app != nil { checkCloud() }

        let joined = data.relay.cloudSignedIn
        let (tone, title) = liveStatus()
        var rows: [NSView] = []
        var acts: [NSView] = []
        if joined {
            let check = ActionButton("Check again") { [weak self] in self?.checkCloud() }
            let disc = ActionButton("Disconnect") { [weak self] in self?.disconnect() }
            acts = [check, disc]
        } else {
            let conn = ActionButton("Connect", style: .primary)
            conn.onClick = { [weak self, weak conn] in self?.connect(conn) }
            acts = [conn]
        }
        rows.append(Row([Glyph(tone, size: 14), TwoLine(title, liveDetail(), weight: .medium), Spacer()] + acts, height: 56, label: title))

        if joined {
            rows.append(SwitchRow("Live updates", note: "Off: this Mac polls, and the cloud keeps the webhooks.", on: data.relay.cloudEnabled) { [weak self] in
                guard let self else { return }
                self.data.actions.click("cloud.setEnabled", ["on": .bool($0)], in: self.view.window) { [weak self] _ in self?.reload() }
            })
            if let text = data.relay.daemonCloud?.missingText {
                rows.append(Padded(Banner(.warning, title: "Missing webhooks.", body: text)))
            }
            if let hooks = data.relay.daemonHooks {
                rows.append(githubHooks(hooks.filter { $0.vendor == "github" }))
                rows += planeHooks(hooks.filter { $0.vendor == "plane" })
            }
            rows += streamRows()
        } else {
            let url = NSTextField(string: lf.url?.stringValue ?? data.relay.cloudURL)
            url.placeholderString = "https://oversire-cloud.example.workers.dev"
            url.setAccessibilityLabel("Cloud URL")
            url.widthAnchor.constraint(equalToConstant: 300).isActive = true
            let code = NSSecureTextField()
            code.placeholderString = "Pairing code or device token"
            code.setAccessibilityLabel("Pairing code")
            code.widthAnchor.constraint(equalToConstant: 300).isActive = true
            lf.url = url
            lf.code = code
            rows.append(FieldRow("Cloud URL", note: "The OverSire Cloud console shows it.", url))
            rows.append(FieldRow("Pairing code", note: "Get one in the console. OverSire keeps the device token in the Keychain.", code))
            rows += streamRows()
        }
        if let h = data.relay.daemonCloud?.hub {
            let q = WriteQuota(rowsToday: h.rowsWrittenToday, now: Date())
            if q.warn {
                rows.append(Padded(Banner(.warning, title: "Near the free write quota.",
                                          body: "Projected \(q.projected.formatted()) of \(FREE_ROWS_PER_DAY.formatted()) writes today. Use Workers Paid, or track fewer repos.")))
            }
        }
        if let hub = data.relay.daemonCloud?.hub { rows.append(advanced(hub)) }

        let head = NSStackView(h: [NSTextField.text("LIVE UPDATES", size: 11, weight: .semibold, color: Palette.dim), Pill(.idle, text: "Beta"), Spacer()], spacing: 8)
        let v = NSStackView(v: [head], spacing: 6)
        let card = ListCard()
        rows.forEach { card.add($0) }
        v.addFull(card)
        watchHome(card)
        let direct = liveAccounts.isEmpty ? "" : " Big Timer sends its changes to this Mac directly, with no cloud."
        v.addFull(NSTextField.text("OverSire cloud sends GitHub and Plane webhooks to this Mac, so pages update in seconds." + direct,
                                   size: 11.5, color: Palette.dim, lines: 0))
        v.identifier = SettingsAnchor.live.id
        b.addFull(v)
    }

    func liveStatus() -> (Tone, String) {
        guard data.relay.cloudSignedIn else { return (.idle, "Not connected") }
        if !data.relay.cloudEnabled { return (.idle, "Off · polling") }
        if data.relay.isHealthy || UIShots.live != nil { return (.ok, "Live via OverSire cloud") }
        return (.warning, data.relay.statusDot?.1 ?? "Connecting · polling meanwhile")
    }

    private func liveDetail() -> String {
        guard data.relay.cloudSignedIn else { return "Pair this Mac to get webhooks in place of polls." }
        guard let h = data.relay.daemonCloud?.hub else { return "This Mac is connected" }
        let n = h.devices.count
        let last = h.lastWebhookAt.map { "last event " + relativeAgo($0) } ?? "no event yet"
        return "\(n) device\(n == 1 ? "" : "s") · \(last) · \(h.rowsWrittenToday.formatted()) of \(FREE_ROWS_PER_DAY / 1000)k writes today"
    }

    private var liveAccounts: [AccountID] {
        SettingsPage.providersForm.rows.filter { $0.layer == Layer.tracker.rawValue }.map(\.account).filter(ENV.hasLiveFeed)
    }

    /// One row for each tracker account with a live feed. It needs no cloud.
    private func streamRows() -> [NSView] {
        liveAccounts.map { a in
            let vendor = ENV.trackerName(a)
            let m = Self.streamRow(data.relay.feedState(a), pollMinutes: PROJECTS_CFG.pollMinutes, vendor: vendor)
            let pill = Pill(Self.tone(m.tone), text: m.pill)
            pill.toolTip = m.tip
            return Row([TwoLine("\(vendor) stream", "Server \(a.id)", weight: .medium), Spacer(), pill], height: 52, label: "\(vendor) stream \(a.id)")
        }
    }

    struct StreamRowModel: Equatable {
        let pill: String
        let tone: String
        let symbol: String
        let tip: String
    }

    static func tone(_ word: String) -> Tone {
        switch word {
        case "ok": return .ok
        case "running": return .running
        case "warning": return .warning
        case "bad": return .bad
        case "idle": return .idle
        default: return .queued
        }
    }

    /// The pill and the tooltip of the stream row. The tone is a word, because `Tone` is not Equatable.
    static func streamRow(_ s: LiveFeedState, pollMinutes n: Int, vendor: String = "Big Timer") -> StreamRowModel {
        let polls = "Projects poll every \(n) min."
        func model(_ pill: String, _ tone: String, _ tip: String) -> StreamRowModel {
            StreamRowModel(pill: pill, tone: tone, symbol: Self.tone(tone).symbol, tip: tip)
        }
        switch s {
        case .live:
            return model("Live", "ok", "\(vendor) sends each change to the home daemon.")
        case .connecting:
            return model("Connecting", "running", "OverSire opens the stream. Projects poll every \(n) min meanwhile.")
        case .retrying(let e):
            return model("Polls · reconnects", "warning", "The stream stopped: \(e.message). \(polls) OverSire connects again soon.")
        case .stopped(.unauthorized):
            return model("Token refused", "bad", "\(vendor) refused the token. \(polls) Edit the token on the \(vendor) card.")
        case .stopped(.forbidden):
            return model("No access", "bad", "The token cannot read the stream. \(polls)")
        case .stopped(.notFound):
            return model("Polls · no stream", "idle", "This \(vendor) server has no live stream. Update the server to get live updates. \(polls)")
        case .stopped(let e):
            return model("Failed", "bad", "The stream stopped: \(e.message). \(polls)")
        case .off:
            return model("Off", "queued", "Add a token for this account to get live updates.")
        }
    }

    private func githubHooks(_ repos: [HookStatus]) -> NSView {
        let live = repos.filter(\.isLive).count
        let failed = repos.filter { $0.state == "error" }.count
        let repair = repos.filter(\.fixable).map(\.target)
        var top: [NSView] = [NSTextField.text("GitHub webhooks", size: 13, weight: .medium), Spacer(),
                             NSTextField.text("\(live) of \(repos.count) repos", size: 12, color: Palette.dim)]
        if !repair.isEmpty {
            let fix = ActionButton("Repair \(repair.count)", style: .primary)
            fix.onClick = { [weak self, weak fix] in self?.repairHooks(repair, fix) }
            top.append(fix)
        }
        let col = NSStackView(v: [], spacing: 10)
        col.addFull(NSStackView(h: top, spacing: 12))
        if repos.isEmpty {
            col.addFull(NSTextField.text("Track a repo to add a webhook.", size: 12, color: Palette.dim))
        } else {
            let counts = HealthCounts([.init(count: live, kind: .ok, word: "live"), .init(count: repos.count - live - failed, kind: .warning, word: "missing"),
                                       .init(count: failed, kind: .failure, word: "failed")])
            col.addFull(HealthBar(counts, trailing: [ActionButton("Show in the repo list ›", style: .link) { [weak self] in
                self?.go(.settings(.projects, tab: .repos, anchor: "problems"))
            }]))
        }
        return Padded(col)
    }

    private func planeHooks(_ workspaces: [HookStatus]) -> [NSView] {
        guard !workspaces.isEmpty else { return [FieldRow("Plane webhooks", note: "Track a Plane project to add a workspace webhook.", NSView())] }
        return workspaces.map { hook in
            let pill: Pill
            switch hook.state {
            case "live": pill = Pill(.ok, text: "Live")
            case "waiting": pill = Pill(.ok, text: "No delivery yet")
            case "pollingOnly": pill = Pill(.warning, text: "Polls · needs an admin")
            case "error": pill = Pill(.bad, text: "Failed")
            default: pill = Pill(.queued, text: "No webhook")
            }
            pill.toolTip = hook.help
            var views: [NSView] = [TwoLine("Plane webhooks", "Workspace \(hook.target)", weight: .medium), Spacer(), pill]
            if hook.fixable {
                let add = ActionButton("Add webhook")
                add.onClick = { [weak self, weak add] in self?.repairHooks([hook.target], add) }
                views.append(add)
            }
            return Row(views, height: 52, label: "Plane webhooks \(hook.target)")
        }
    }

    private func advanced(_ hub: CloudStatus.Hub) -> NSView {
        let d = Disclosure("Advanced: event retention", id: "live-advanced")
        let days = hub.retentionHours % 24 == 0 && hub.retentionHours >= 24
        let n = NSTextField(string: String(days ? hub.retentionHours / 24 : hub.retentionHours))
        n.alignment = .right
        n.setAccessibilityLabel("Keep events for")
        n.widthAnchor.constraint(equalToConstant: 56).isActive = true
        n.target = self
        n.action = #selector(retentionChanged)
        let unit = NSPopUpButton()
        unit.addItems(withTitles: ["hours", "days"])
        unit.selectItem(at: days ? 1 : 0)
        unit.setAccessibilityLabel("Unit")
        unit.target = self
        unit.action = #selector(retentionChanged)
        lf.retention = n
        lf.unit = unit
        d.add(FieldRow("Keep events for", note: "1 hour to 30 days.", NSStackView(h: [n, unit], spacing: 6)))
        return d
    }

    // MARK: Actions

    private func checkCloud() {
        lf.checked = true
        data.relay.refreshCloud(data.actions)
        data.relay.refreshHooks(data.actions)
    }

    /// While the card shows, reads the cloud status and the accounts of the home each 30 s.
    private func watchHome(_ card: NSView) {
        lf.card = card
        guard lf.timer == nil, app != nil else { return }
        readAccounts()
        lf.timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.lf.card?.window != nil else {
                    timer.invalidate()
                    SettingsPage.liveForm.timer = nil
                    return
                }
                self.data.relay.refreshCloud(self.data.actions)
                self.readAccounts()
            }
        }
    }

    private func connect(_ button: ActionButton?) {
        let code = lf.code?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !code.isEmpty else {
            MainActor.assumeIsolated { ClickToast.show("Enter a pairing code from the console", bad: true) }
            return
        }
        var args: [String: JSONValue] = ["credential": .string(code)]
        let url = lf.url?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !url.isEmpty { args["url"] = .string(url) }
        button?.busy("Connecting…")
        data.actions.click("cloud.login", args, in: view.window) { [weak self, weak button] _ in
            button?.done()
            self?.reload()
        }
    }

    private func disconnect() {
        let r = AlertConfirm.run(.init(title: "Disconnect this Mac?",
                                       info: "OverSire deletes the device token from the Keychain and goes back to polling. The webhooks and the other Macs stay.",
                                       buttons: ["Disconnect", "Cancel"], style: .warning))
        guard r.button == 0 else { return }
        data.actions.click("cloud.logout", in: view.window) { [weak self] _ in self?.reload() }
    }

    private func repairHooks(_ targets: [String], _ button: ActionButton?) {
        button?.busy("Repairing…")
        data.actions.click("cloud.repairHooks", ["targets": .array(targets.map { .string($0) })], in: view.window) { [weak button] _ in button?.done() }
    }

    @objc private func retentionChanged() {
        let n = Int(lf.retention?.stringValue.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        let hours = lf.unit?.indexOfSelectedItem == 1 ? n * 24 : n
        guard hours != data.relay.daemonCloud?.hub?.retentionHours else { return }
        data.actions.click("cloud.setRetention", ["hours": .int(hours)], in: view.window)
    }
}
