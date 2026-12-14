import Cocoa
import OverSireCore
import OverSireSync

// The state of the Live updates section that a rebuild keeps.
final class LiveForm {
    weak var url: NSTextField?
    weak var code: NSSecureTextField?
    weak var log: TermView?
    weak var retention: NSTextField?
    weak var unit: NSPopUpButton?
    var checked = false
    var lastHookCheck = Date.distantPast
}

// Settings › Accounts and sync: services, live updates and polling.
extension SettingsPage {
    static let liveForm = LiveForm()
    static let pollNormal = [15, 30, 60, 120, 300]
    static let pollActive = [5, 10, 20, 30]
    private var lf: LiveForm { SettingsPage.liveForm }
    private var setup: CloudSetup { data.cloudSetup }

    func accounts(_ b: NSStackView) {
        if MODE == .client {
            clientProviders(b)
            clientVendors(b)
            let v = NSStackView(v: [SectionTitle("Live updates")], spacing: 6)
            v.addFull(NSTextField.text("Live updates come from \(data.clientName).", size: 12, color: Palette.dim, lines: 0))
            v.identifier = SettingsAnchor.live.id
            b.addFull(v)
            return
        }
        providers(b)
        vendors(b)
        live(b)
    }

    private func live(_ b: NSStackView) {
        setup.onChange = { [weak self] in self?.reloadSoon() }
        setup.onLog = { [weak self] in
            guard let self else { return }
            self.lf.log?.set(self.setup.log)
        }
        // No app delegate in --uishots: the shots never call the cloud.
        if !lf.checked, setup.busy == nil, app != nil { checkCloud() }

        let s = setup.state
        let idle = setup.busy == nil
        let (tone, title) = liveStatus()
        var rows: [NSView] = []
        var acts: [NSView] = []
        if s.joined {
            let check = ActionButton("Check again") { [weak self] in self?.checkCloud() }
            check.isEnabled = idle
            let disc = ActionButton("Disconnect") { [weak self] in self?.disconnect() }
            disc.isEnabled = idle
            acts = [check, disc]
        } else {
            let conn = ActionButton("Connect", style: .primary) { [weak self] in self?.connect() }
            conn.isEnabled = idle
            acts = [conn]
        }
        rows.append(Row([Glyph(tone, size: 14), TwoLine(title, liveDetail(), weight: .medium), Spacer()] + acts, height: 56, label: title))

        if s.joined {
            rows.append(SwitchRow("Live updates", note: "Off: this Mac polls, and the cloud keeps the webhooks.", on: RELAY.enabled) { [weak self] in
                _ = CLOUD_CONTROL.setEnabled($0, actor: .user)
                self?.reload()
            })
            rows.append(githubHooks())
            rows += planeHooks()
            rows += streamRows()
        } else {
            let url = NSTextField(string: lf.url?.stringValue ?? RELAY.workerURL)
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
        if let h = s.health {
            let q = WriteQuota(rowsToday: h.rowsWrittenToday, now: Date())
            if q.warn {
                rows.append(Padded(Banner(.warning, title: "Near the free write quota.",
                                          body: "Projected \(q.projected.formatted()) of \(FREE_ROWS_PER_DAY.formatted()) writes today. Use Workers Paid, or track fewer repos.")))
            }
        }
        rows.append(FieldRow("Poll every", note: "For repos without a webhook, and when the cloud is off.",
                             Segmented(Self.pollNormal.map(Self.seconds), selected: Self.pollNormal.firstIndex(of: Int(POLL_NORMAL)) ?? 2, label: "Poll every") { [weak self] i in
            POLL_NORMAL = TimeInterval(Self.pollNormal[i])
            self?.pollChanged()
        }))
        rows.append(FieldRow("Poll a run in progress every", note: "While the popover is open.",
                             Segmented(Self.pollActive.map(Self.seconds), selected: Self.pollActive.firstIndex(of: Int(POLL_ACTIVE)) ?? 1,
                                       label: "Poll a run in progress every") { [weak self] i in
            POLL_ACTIVE = TimeInterval(Self.pollActive[i])
            self?.pollChanged()
        }))
        rows.append(advanced())

        let head = NSStackView(h: [NSTextField.text("LIVE UPDATES", size: 11, weight: .semibold, color: Palette.dim), Pill(.idle, text: "Beta"), Spacer()], spacing: 8)
        let v = NSStackView(v: [head], spacing: 6)
        let card = ListCard()
        rows.forEach { card.add($0) }
        v.addFull(card)
        let direct = ENV.accounts.contains { ENV.hasLiveFeed($0.account) } ? " Big Timer sends its changes to this Mac directly, with no cloud." : ""
        v.addFull(NSTextField.text("OverSire cloud sends GitHub and Plane webhooks to this Mac, so pages update in seconds. With the cloud live, a poll only checks the state at the reconcile time." + direct,
                                   size: 11.5, color: Palette.dim, lines: 0))
        v.identifier = SettingsAnchor.live.id
        b.addFull(v)
    }

    static func seconds(_ s: Int) -> String { s < 60 ? "\(s) s" : "\(s / 60) min" }

    func liveStatus() -> (Tone, String) {
        let s = setup.state
        if let busy = setup.busy { return (.running, busy) }
        if s.joined {
            if !RELAY.enabled { return (.idle, "Off · polling") }
            if data.relay.isHealthy || UIShots.live != nil { return (.ok, "Live via OverSire cloud") }
            return (.warning, data.relay.statusDot?.1 ?? "Connecting · polling meanwhile")
        }
        if RELAY.workerURL.isEmpty { return (.idle, "Not connected") }
        if !lf.checked { return (.running, "Checks the cloud…") }
        return (.bad, s.joinError ?? "Cannot reach the cloud")
    }

    private func liveDetail() -> String {
        let s = setup.state
        guard s.joined else { return "Pair this Mac to get webhooks in place of polls." }
        guard let h = s.health else { return "This Mac is connected" + (s.version.map { " · cloud v\($0)" } ?? "") }
        let n = h.devices.count
        let last = h.lastWebhookAt.map { "last event " + relativeAgo(Date(timeIntervalSince1970: $0 / 1000)) } ?? "no event yet"
        return "\(n) device\(n == 1 ? "" : "s") · \(last) · \(h.rowsWrittenToday.formatted()) of \(FREE_ROWS_PER_DAY / 1000)k writes today"
    }

    /// One row for each tracker account with a live feed. It needs no cloud.
    private func streamRows() -> [NSView] {
        ENV.accounts(.tracker).map(\.account).filter(ENV.hasLiveFeed).map { a in
            let vendor = ENV.trackerName(a)
            let m = Self.streamRow(data.relay.feedState(a), pollMinutes: PROJECTS_CFG.pollMinutes, vendor: vendor)
            let pill = Pill(Self.tone(m.tone), text: m.pill)
            pill.toolTip = m.tip
            var views: [NSView] = [TwoLine("\(vendor) stream", "Server \(a.id)", weight: .medium), Spacer(), pill]
            if let action = m.action {
                views.append(ActionButton(action) { [weak self] in self?.data.relay.reconnectFeed(a) })
            }
            return Row(views, height: 52, label: "\(vendor) stream \(a.id)")
        }
    }

    struct StreamRowModel: Equatable {
        let pill: String
        let tone: String
        let symbol: String
        let tip: String
        let action: String?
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

    /// The pill, the tooltip and the button of the stream row. The tone is a word, because `Tone` is not Equatable.
    static func streamRow(_ s: LiveFeedState, pollMinutes n: Int, vendor: String = "Big Timer") -> StreamRowModel {
        let polls = "Projects poll every \(n) min."
        func model(_ pill: String, _ tone: String, _ tip: String, retry: Bool) -> StreamRowModel {
            StreamRowModel(pill: pill, tone: tone, symbol: Self.tone(tone).symbol, tip: tip, action: retry ? "Connect again" : nil)
        }
        switch s {
        case .live:
            return model("Live", "ok", "\(vendor) sends each change to this Mac. A project polls only when its data is older than 30 min.", retry: false)
        case .connecting:
            return model("Connecting", "running", "OverSire opens the stream. Projects poll every \(n) min meanwhile.", retry: false)
        case .retrying(let e):
            return model("Polls · reconnects", "warning", "The stream stopped: \(e.message). \(polls) OverSire connects again soon.", retry: true)
        case .stopped(.unauthorized):
            return model("Token refused", "bad", "\(vendor) refused the token. \(polls) Edit the token on the \(vendor) card.", retry: true)
        case .stopped(.forbidden):
            return model("No access", "bad", "The token cannot read the stream. \(polls)", retry: true)
        case .stopped(.notFound):
            return model("Polls · no stream", "idle", "This \(vendor) server has no live stream. Update the server to get live updates. \(polls)", retry: false)
        case .stopped(let e):
            return model("Failed", "bad", "The stream stopped: \(e.message). \(polls)", retry: true)
        case .off:
            return model("Off", "queued", "Add a token for this account to get live updates.", retry: false)
        }
    }

    private func githubHooks() -> NSView {
        let health = HookHealth(repos: REPOS, statuses: setup.hooks.statuses)
        let repair = health.repair
        var top: [NSView] = [NSTextField.text("GitHub webhooks", size: 13, weight: .medium), Spacer(),
                             NSTextField.text("\(health.live.count) of \(REPOS.count) repos", size: 12, color: Palette.dim)]
        if !repair.isEmpty {
            let fix = ActionButton("Repair \(repair.count)", style: .primary) { [weak self] in self?.installHooks(repair) }
            fix.isEnabled = setup.busy == nil
            top.append(fix)
        }
        let col = NSStackView(v: [], spacing: 10)
        col.addFull(NSStackView(h: top, spacing: 12))
        if REPOS.isEmpty {
            col.addFull(NSTextField.text("Track a repo to add a webhook.", size: 12, color: Palette.dim))
        } else {
            col.addFull(HealthBar(health.counts, trailing: [ActionButton("Show in the repo list ›", style: .link) { [weak self] in
                self?.go(.settings(.projects, tab: .repos, anchor: "problems"))
            }]))
        }
        return Padded(col)
    }

    private func planeHooks() -> [NSView] {
        let slugs = setup.trackedWorkspaces()
        guard !slugs.isEmpty else { return [FieldRow("Plane webhooks", note: "Track a Plane project to add a workspace webhook.", NSView())] }
        return slugs.map { slug in
            let st = setup.hooks.statuses[HookManager.planeKey(slug)] ?? .unknown
            let pill: Pill
            var done = false
            switch st {
            case .live: pill = Pill(.ok, text: "Live"); done = true
            case .waiting: pill = Pill(.ok, text: "No delivery yet"); done = true
            case .pollingOnly: pill = Pill(.warning, text: "Polls · needs an admin")
            case .error: pill = Pill(.bad, text: "Failed")
            case .unknown: pill = Pill(.queued, text: "Not checked")
            }
            pill.toolTip = setup.describe(st)
            let act = ActionButton(done ? "Check again" : "Add webhook") { [weak self] in self?.planeHookAction(slug, done: done) }
            act.isEnabled = setup.busy == nil
            return Row([TwoLine("Plane webhooks", "Workspace \(slug)", weight: .medium), Spacer(), pill, act], height: 52, label: "Plane webhooks \(slug)")
        }
    }

    private func advanced() -> NSView {
        let d = Disclosure("Advanced: event retention, reconcile poll, devices, log", id: "live-advanced")
        if let h = setup.state.health {
            let days = h.retentionHours % 24 == 0 && h.retentionHours >= 24
            let n = NSTextField(string: String(days ? h.retentionHours / 24 : h.retentionHours))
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
        }
        let rec = TextInput(String(Int((RELAY.reconcileInterval ?? 600) / 60)), label: "Reconcile poll") { [weak self] v in
            RELAY.reconcileInterval = TimeInterval(min(max(Int(v) ?? 10, 1), 120) * 60)
            saveConfig()
            self?.data.relay.update()
        }
        rec.alignment = .right
        rec.widthAnchor.constraint(equalToConstant: 56).isActive = true
        d.add(FieldRow("Reconcile poll while live", note: "Minutes, from 1 to 120.", rec))
        for dev in setup.state.health?.devices ?? [] {
            let me = dev.id == RELAY.deviceID
            let seen = dev.connected ? "Connected" : (dev.lastSeen.map { "Seen " + relativeAgo(Date(timeIntervalSince1970: $0 / 1000)) } ?? "Never seen")
            var row: [NSView] = [Glyph(dev.connected ? .ok : .idle, size: 13), TwoLine((dev.name ?? dev.id) + (me ? " (this Mac)" : ""), "\(seen) · lag \(dev.lag)"), Spacer()]
            if !me {
                let rm = ActionButton("Remove") { [weak self] in self?.removeDevice(dev.id) }
                rm.isEnabled = setup.busy == nil
                row.append(rm)
            }
            d.add(Row(row, height: 44, label: dev.name ?? dev.id))
        }
        let log = TermView(lines: setup.log, height: 140)
        log.setAccessibilityLabel("Cloud log")
        lf.log = log
        d.add(Padded(log, vertical: 10))
        return d
    }

    func pollChanged() {
        saveConfig()
        app?.relay.update()
        app?.updatePolling()
        ChangeBus.shared.post(.config())
    }

    // MARK: Actions

    private func checkCloud() {
        lf.checked = true
        setup.refreshState { [weak self] in
            guard let self else { return }
            if self.setup.state.joined, Date().timeIntervalSince(self.lf.lastHookCheck) > 5 {
                self.setup.checkHooks(repos: REPOS)
                self.setup.checkPlaneHooks(self.setup.trackedWorkspaces())
                self.lf.lastHookCheck = Date()
            }
        }
    }

    private func connect() {
        let url = lf.url?.stringValue ?? ""
        let typed = lf.code?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let token = typed.isEmpty ? setup.secrets.get(SecretStore.deviceToken) : typed else {
            setup.append("Enter a pairing code from the console")
            return
        }
        Task { @MainActor [weak self] in
            switch await CLOUD_CONTROL.login(url: url, credential: token, actor: .user) {
            case .success:
                self?.lf.lastHookCheck = .distantPast
                self?.lf.checked = false
            case .failure(.failed): break
            case .failure(let e): self?.setup.append(e.message)
            }
            self?.reload()
        }
    }

    private func disconnect() {
        let r = AlertConfirm.run(.init(title: "Disconnect this Mac?",
                                       info: "OverSire deletes the device token from the Keychain and goes back to polling. The webhooks and the other Macs stay.",
                                       buttons: ["Disconnect", "Cancel"], style: .warning))
        guard r.button == 0 else { return }
        if case .failure(let e) = CLOUD_CONTROL.logout(actor: .user) { setup.append(e.message) }
        reload()
    }

    private func installHooks(_ repos: [String]) {
        let s = setup
        s.perform("Install webhooks", { s.installHooks(repos: repos) }) { [weak self] _ in
            s.checkHooks(repos: REPOS)
            self?.reload()
        }
    }

    private func planeHookAction(_ slug: String, done: Bool) {
        if done { setup.checkPlaneHooks([slug]); return }
        let s = setup
        s.perform("Install Plane webhook for \(slug)", { await s.installPlaneHooks([slug]) }) { _ in s.checkPlaneHooks([slug]) }
    }

    @objc private func retentionChanged() {
        let n = Int(lf.retention?.stringValue.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        let hours = lf.unit?.indexOfSelectedItem == 1 ? n * 24 : n
        guard (1...720).contains(hours) else { setup.append("Retention must be from 1 hour to 30 days."); return }
        guard hours != setup.state.health?.retentionHours else { return }
        let s = setup
        s.perform("Set retention to \(hours) h", { s.setRetention(hours: hours) }) { [weak self] _ in self?.checkCloud() }
    }

    private func removeDevice(_ id: String) {
        let s = setup
        s.perform("Remove device \(id)", { s.removeDevice(id) }) { [weak self] _ in self?.checkCloud() }
    }
}
