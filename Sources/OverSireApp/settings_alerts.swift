import Cocoa
import OverSireCore

// Settings › Notifications: Cloud alerts, Channels and Recent alerts (OVERSIRE-839). CloudAlerts holds the state.
extension SettingsPage {
    func cloudAlertsSections(_ b: NSStackView) {
        let a = CloudAlerts.shared
        if a.stale { a.refresh() }
        b.addArrangedSubview(AlertsWatch { [weak self] in self?.reloadSoon() })
        let now = a.now()

        let noCloud = !a.hasAPI || a.access == .noCloud && a.state == nil && a.loadedAt != nil && !a.busy && a.error == nil
        guard !noCloud else {
            b.addFull(alertSection(.cloudAlerts, tags: ["CLOUD"], [offer(
                "cloud", "Alerts on your phone need OverSire cloud",
                "The cloud waits for the delay and sends to Discord, also when this Mac sleeps. Connect this Mac first.",
                ActionButton("Open Accounts and sync", style: .primary) { [weak self] in self?.go(SettingsAnchor.live.route) })]))
            return
        }
        guard let s = a.state else {
            let row: NSView
            if let e = a.error {
                row = Banner(.warning, title: "OverSire cloud did not answer", body: e,
                             actions: [ActionButton("Try again") { CloudAlerts.shared.refresh() }])
            } else {
                let spin = Spinner()
                spin.isHidden = false
                row = Row([spin, NSTextField.text("Reading the cloud alerts…", size: 12.5, color: Palette.dim), Spacer()], height: 44, label: "Reading the cloud alerts")
            }
            b.addFull(alertSection(.cloudAlerts, tags: ["CLOUD", "NEW"], [row]))
            return
        }
        if case .plan(let plan) = a.access {
            b.addFull(alertSection(.cloudAlerts, tags: ["CLOUD"], [offer(
                "lock", "Cloud alerts are in the paid plans",
                "Your plan: \(CloudAlerts.planName(plan)). The OverSire Cloud console changes the plan. The settings below stay as you set them.",
                ActionButton("Open the console") { CloudAICard.openConsole() })]))
            return
        }

        let on = s.settings.enabled
        let machine = EVENTS.machine()
        let change = { (p: AlertSettingsPatch) in CloudAlerts.shared.change(p, from: machine) }
        if let e = a.error { b.addFull(Banner(.warning, title: "Cloud alerts", body: e)) }

        let delay = AlertDelayRow(delayMin: s.settings.delayMin) { change(AlertSettingsPatch(delayMin: $0)) }
        let wanted = s.settings.requests
        let chips = ChipGroup(CloudAlerts.requests.map { r, title in
            .init(title, on: wanted.contains(r)) { want in
                let now = CloudAlerts.shared.state?.settings.requests ?? wanted
                let next = CloudAlerts.requests.map(\.0).filter { $0 == r ? want : now.contains($0) }
                change(AlertSettingsPatch(requests: next))
            }
        }, label: "Alert for")
        let kinds = Row([TwoLine("Alert for", "The kinds of request that wait for you."), Spacer(), chips], height: 52, label: "Alert for")
        let text = SwitchRow("Put the request text in the alert",
                             note: "Off: the channel gets the project, the machine and the kind of request. The question text and the command stay on your machines.",
                             noteLines: 2, on: s.settings.includeText) { change(AlertSettingsPatch(includeText: $0)) }
        for r in [delay, kinds, text] as [NSView] { r.alphaValue = on ? 1 : 0.5 }
        let status = AlertStatusRow(tone: a.statusTone(now: now), detail: a.statusDetail(now: now), on: on) { change(AlertSettingsPatch(enabled: $0)) }
        b.addFull(alertSection(.cloudAlerts, tags: ["CLOUD", "NEW"], [status, delay, kinds, text],
                               note: "Before each alert, the cloud checks that the same request still waits and that the session is still open. "
                                   + "An answer, a new prompt or the end of the session cancels the alert."))

        let add = ActionButton("Add channel", symbol: "plus", style: .primary) { [weak self] in self?.addAlertChannel() }
        let channels: [NSView] = s.channels.isEmpty
            ? [EmptyNote("No channel yet. Add a Discord channel to get the alerts.", symbol: "bubble.left")]
            : s.channels.map { c in
                AlertChannelRow(c, kind: a.kindTitle(c.kind), last: a.tests[c.id],
                                test: { Task { await CloudAlerts.shared.test(c.id) } },
                                remove: { [weak self] in self?.removeAlertChannel(c) },
                                addAgain: { [weak self] in self?.addAlertChannel(name: c.name) })
            }
        let chan = alertSection(.alertChannels, action: add, channels,
                                note: "Each alert goes to all channels. The cloud keeps the webhook URL sealed. This Mac does not keep it.")
        b.addFull(chan)

        let kindsOf = a.channelKinds
        let recent: [NSView] = a.history.isEmpty
            ? [EmptyNote("No alerts in the last 7 days.", symbol: "bell")]
            : a.history.prefix(50).map { RecentAlertRow($0, now: now, channels: kindsOf) }
        b.addFull(alertSection(.recentAlerts, recent, note: "A wait that ends before the delay sends nothing. This list keeps 7 days."))
    }

    func addAlertChannel(name: String = "") {
        let kinds = CloudAlerts.shared.state?.kinds ?? []
        let sheet = AlertChannelSheet(kinds: kinds,
                                      add: { k, n, u in await CloudAlerts.shared.add(kind: k, name: n, url: u) },
                                      test: { k, u in await CloudAlerts.shared.testURL(kind: k, url: u) })
        presentAsSheet(sheet)
        if !name.isEmpty { sheet.fill(name: name, url: "") }
    }

    private func removeAlertChannel(_ c: AlertChannel) {
        let r = AlertConfirm.run(.init(title: "Remove \(c.name)?", info: "The cloud deletes the webhook URL of this channel. To use it again, add it with the URL.",
                                       buttons: ["Remove", "Cancel"], destructive: true))
        guard r.button == 0 else { return }
        Task { _ = await CloudAlerts.shared.remove(c.id) }
    }

    /// A section with its own head: the title, tags such as CLOUD, and an action at the right.
    func alertSection(_ anchor: SettingsAnchor?, title name: String? = nil, tags: [String] = [], action: NSView? = nil, _ rows: [NSView], note: String? = nil) -> NSView {
        let name = name ?? anchor?.title ?? ""
        var head: [NSView] = [NSTextField.text(name.uppercased(), size: 11, weight: .semibold, color: Palette.dim)]
        for t in tags {
            let c = Chiplet(t, color: Palette.acc, fill: .clear)
            c.border = Palette.acc.withAlphaComponent(0.5)
            c.setAccessibilityLabel(t == "NEW" ? "New" : "Needs OverSire cloud")
            head.append(c)
        }
        head.append(Spacer())
        if let action { head.append(action) }
        let title = NSStackView(h: head, spacing: 6)
        title.setAccessibilityElement(true)
        title.setAccessibilityRole(.staticText)
        title.setAccessibilityLabel(name)
        let card = ListCard()
        rows.forEach { card.add($0) }
        let v = NSStackView(v: [], spacing: 6)
        v.addFull(title)
        v.addFull(card)
        if let note { v.addFull(NSTextField.text(note, size: 11.5, color: Palette.dim, lines: 3)) }
        v.identifier = anchor?.id
        return v
    }

    /// The card of a state with no alerts: a symbol, a title, a line and one button.
    private func offer(_ symbol: String, _ title: String, _ body: String, _ button: ActionButton) -> NSView {
        let glyph = Glyph(symbol, color: Palette.mut, size: 15)
        let text = NSStackView(v: [NSTextField.text(title, size: 13, weight: .semibold),
                                   NSTextField.text(body, size: 12, color: Palette.mut, lines: 3)], spacing: 3)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        let top = NSStackView(h: [glyph, text], spacing: 10, align: .top)
        let col = NSStackView(v: [top, button], spacing: 10)
        let p = Padded(col)
        p.setAccessibilityElement(true)
        p.setAccessibilityRole(.group)
        p.setAccessibilityLabel(title)
        return p
    }
}

/// Reloads the page when a notification posts, by default a change of the cloud alerts. It goes with the views of one build.
final class AlertsWatch: NSView {
    private var observer: Any?

    /// Nil watches the cloud alerts.
    init(_ name: Notification.Name? = nil, _ changed: @escaping () -> Void) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        observer = NotificationCenter.default.addObserver(forName: name ?? CloudAlerts.changed, object: nil, queue: .main) { _ in changed() }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { observer.map(NotificationCenter.default.removeObserver) }
}

/// The first row of Cloud alerts: the state of the reports, and the switch.
final class AlertStatusRow: Row {
    private let flip: (Bool) -> Void

    init(tone: Tone, detail: String, on: Bool, _ flip: @escaping (Bool) -> Void) {
        self.flip = flip
        let sw = NSSwitch()
        sw.state = on ? .on : .off
        sw.controlSize = .small
        sw.setAccessibilityLabel("Send cloud alerts")
        let glyph = Glyph(tone, size: 16)
        super.init([glyph, TwoLine(CloudAlerts.title, subView: NSTextField.text(detail, size: 11.5, color: Palette.dim, lines: 2), weight: .semibold),
                    Spacer(), sw], height: 52, label: "\(CloudAlerts.title). \(detail)")
        sw.target = self
        sw.action = #selector(changed(_:))
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed(_ sw: NSSwitch) { flip(sw.state == .on) }
}

/// Alert after: 5, 10, 15 or 30 min, 1 h, or a custom number of minutes.
final class AlertDelayRow: Row {
    static let presets = [5, 10, 15, 30, 60]
    static let labels = ["5 min", "10 min", "15 min", "30 min", "1 h", "Custom"]
    /// Custom stays picked after a rebuild of the page.
    static var custom = false
    private let field = NSTextField()
    private let onChange: (Int) -> Void
    private var value: Int

    init(delayMin: Int, onChange: @escaping (Int) -> Void) {
        self.onChange = onChange
        value = delayMin
        let isCustom = Self.custom || !Self.presets.contains(delayMin)
        let seg = Segmented(Self.labels, selected: isCustom ? Self.presets.count : Self.presets.firstIndex(of: delayMin) ?? 1, label: "Alert after") { i in
            AlertDelayRow.custom = i == AlertDelayRow.presets.count
            if i < AlertDelayRow.presets.count { onChange(AlertDelayRow.presets[i]) }
        }
        field.stringValue = "\(delayMin)"
        field.alignment = .right
        field.setAccessibilityLabel("Custom delay in minutes")
        field.widthAnchor.constraint(equalToConstant: 52).isActive = true
        field.translatesAutoresizingMaskIntoConstraints = false
        let unit = NSTextField.text("min", size: 12, color: Palette.dim)
        let custom = NSStackView(h: [field, unit], spacing: 4)
        custom.isHidden = !isCustom
        super.init([TwoLine("Alert after", "Only when the same request still waits after this time."), Spacer(), seg, custom], height: 52, label: "Alert after")
        field.target = self
        field.action = #selector(commit)
    }
    required init?(coder: NSCoder) { fatalError() }

    static func clamp(_ v: Int) -> Int { min(max(v, 1), 1440) }

    @objc private func commit() {
        let v = Self.clamp(Int(field.stringValue.trimmingCharacters(in: .whitespaces)) ?? value)
        field.stringValue = "\(v)"
        guard v != value else { return }
        value = v
        onChange(v)
    }
}

/// One channel. A paused channel shows the reason, Add again and Remove.
final class AlertChannelRow: Row {
    init(_ c: AlertChannel, kind: String = "Discord", last: AlertTestResult? = nil, test: @escaping () -> Void, remove: @escaping () -> Void, addAgain: @escaping () -> Void) {
        let name = NSTextField.text(c.name, size: 13, weight: .semibold)
        let kindLabel = NSTextField.text("· \(kind)", size: 11.5, weight: .medium, color: Palette.dim)
        let title = NSStackView(h: [name, kindLabel], spacing: 5)
        let removeButton = ActionButton("Remove", style: .danger, remove)
        removeButton.setAccessibilityLabel("Remove \(c.name)")
        if c.state == .paused {
            let at = c.pausedAt.map { " at \(CloudAlerts.clock($0))" } ?? ""
            let status = c.pausedStatus.map { "\(kind) answered \($0)\(at)" } ?? "\(kind) refused the alert\(at)"
            let why = c.pausedStatus == 404 ? " Someone deleted the webhook." : c.pausedStatus.map { [401, 403].contains($0) } == true ? " The webhook refuses the messages." : ""
            let paused = NSTextField.text("Paused: \(status).\(why)", size: 12, color: Palette.warn, lines: 2)
            let note = NSTextField.text("The cloud tries no more alerts on this channel. Add the channel again with a new URL.", size: 12, color: Palette.dim, lines: 2)
            let text = NSStackView(v: [title, paused, note], spacing: 3)
            let top = NSStackView(h: [Glyph(.warning, size: 15), text], spacing: 10, align: .top)
            let again = ActionButton("Add again", style: .primary, addAgain)
            let col = NSStackView(v: [top, NSStackView(h: [again, removeButton], spacing: 8)], spacing: 10)
            super.init([col, Spacer()], height: 96, label: "\(c.name), \(kind). Paused: \(status).")
            return
        }
        let icon = Box(fill: Palette.acc.withAlphaComponent(0.15), border: nil, radius: 8)
        let g = Glyph("bubble.left", color: Palette.acc, size: 14)
        icon.addSubview(g)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 30), icon.heightAnchor.constraint(equalToConstant: 30),
            g.centerXAnchor.constraint(equalTo: icon.centerXAnchor), g.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
        ])
        let target = NSTextField.text(Self.short(c.target), size: 11.5, color: Palette.dim, mono: true)
        let main = NSStackView(v: [title, target], spacing: 2)
        main.setContentHuggingPriority(.init(1), for: .horizontal)
        let line: (Tone, String)
        if let t = last {
            line = t.ok ? (Tone(symbol: "checkmark.circle.fill", color: Palette.ok, word: "Sent"), "Test sent just now") : (.bad, t.message)
        } else if let at = c.lastSentAt {
            line = (Tone(symbol: "checkmark.circle.fill", color: Palette.ok, word: "Sent"), "Last alert \(CloudAlerts.clock(at))")
        } else {
            line = (Tone(symbol: "circle", color: Palette.dim, word: "None"), "No alert yet")
        }
        let state = NSStackView(h: [Glyph(line.0.symbol, color: line.0.color, size: 11),
                                    NSTextField.text(line.1, size: 12, color: line.0.color == Palette.dim ? Palette.dim : line.0.color, lines: 2)], spacing: 5)
        state.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        let testButton = ActionButton("Send test", test)
        testButton.setAccessibilityLabel("Send a test to \(c.name)")
        super.init([icon, main, Spacer(), state, testButton, removeButton], height: 56, label: "\(c.name), \(kind). \(line.1)")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The masked URL with no scheme.
    static func short(_ target: String) -> String {
        target.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }
}

/// One alert of the history: time, repo · item, kind, machine and result.
final class RecentAlertRow: Row {
    init(_ r: AlertHistoryRow, now: Date, channels: [String: String] = [:]) {
        let time = NSTextField.text(CloudAlerts.clock(r.startedAt), size: 12, color: Palette.dim)
        time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let where_ = Self.place(r)
        let session = NSTextField.text(where_, size: 12, weight: .semibold)
        let kind = NSTextField.text(CloudAlerts.requestTitle(r.request, agent: r.agent), size: 12)
        let machine = NSTextField.text(r.machine.rawValue, size: 12, color: Palette.dim)
        let tone = CloudAlerts.resultTone(r)
        let text = CloudAlerts.result(r, now: now, channels: channels)
        let result = NSStackView(h: [Glyph(tone.symbol, color: tone.color, size: 11, label: tone.word),
                                     NSTextField.text(text, size: 12, weight: .medium, color: tone.color == Palette.dim ? Palette.mut : tone.color, lines: 2)], spacing: 5)
        for (v, w) in [(time, 44), (session, 150), (kind, 140), (machine, 44)] as [(NSView, CGFloat)] { v.widthAnchor.constraint(equalToConstant: w).isActive = true }
        result.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        super.init([time, session, kind, machine, result], height: 36, label: "\(CloudAlerts.clock(r.startedAt)), \(where_), \(kind.stringValue), \(r.machine.rawValue). \(text)")
        stack.distribution = .fill
    }
    required init?(coder: NSCoder) { fatalError() }

    /// "repo · ITEM", the repo with no owner.
    static func place(_ r: AlertHistoryRow) -> String {
        let repo = r.repo.map { String($0.split(separator: "/").last ?? Substring($0)) } ?? r.project ?? r.machine.rawValue
        return r.item.map { "\(repo) · \($0)" } ?? repo
    }
}
