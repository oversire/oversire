import Cocoa
import OverSireCore

/// The state of the daemon for "Open OverSire for agent calls". Main thread only.
@MainActor
final class StartupController {
    static let shared = StartupController()
    static let changed = Notification.Name("StartupControllerChanged")

    var local: DaemonClient = MachinesController.shared.local
    /// Nil: no daemon, or a daemon without `app-open`.
    private(set) var state: AppOpenState?
    /// For `--uishots`: the state does not change.
    var frozen = false

    func load() {
        guard !frozen else { return }
        let local = local
        Task { @MainActor in
            let info = try? await local.whoami()
            let new = info?.has(DaemonInfo.appOpen) == true ? try? await local.appOpenState() : nil
            guard !self.frozen else { return }
            self.state = new
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    /// The daemon writes the event row.
    func setAutoOpen(_ on: Bool) {
        guard !frozen else { return }
        let local = local
        let via = "app@\(EVENTS.machine())"
        Task { @MainActor in
            do {
                self.state = try await local.setAppOpenSettings(AppOpenSettings(autoOpen: on, via: via))
                NotificationCenter.default.post(name: Self.changed, object: self)
            } catch {
                self.load()
            }
        }
    }

    func seed(_ s: AppOpenState?) {
        state = s
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

/// What the startup rows show. It holds no AppKit types.
struct StartupModel: Equatable {
    static let loginNote = "macOS opens the app after you log in. The daemon already starts at login."
    static let autoNote = "When the app is closed, an agent command such as oversire item, epic or project opens it. The command waits up to 30 s for the app."
    static let oldDaemonNote = "Update oversire to use this."
    static let cautionText = "Off: agents get exit 3 while the app is closed."

    var login: LoginItemState
    var loginNote: String
    var loginPill: String?
    /// Nil: the daemon cannot do it (old daemon).
    var autoOpen: Bool?
    var autoOpenNote: String
    /// False for an old daemon, and for a daemon that cannot open the app.
    var autoOpenEnabled: Bool
    var caution: String?
    var last: String?

    init(login: LoginItemState, state: AppOpenState?, machine: String, now: Date = Date(), calendar: Calendar = .current) {
        self.login = login
        switch login {
        case .unavailable(let why): loginNote = why
        default: loginNote = Self.loginNote
        }
        loginPill = login == .needsApproval ? "Needs approval" : nil
        autoOpen = state?.autoOpen
        autoOpenEnabled = state?.canOpen == true
        if let state {
            autoOpenNote = state.canOpen ? Self.autoNote : "This daemon cannot open the app on this system."
        } else {
            autoOpenNote = Self.oldDaemonNote
        }
        caution = state?.autoOpen == false ? Self.cautionText : nil
        last = state?.last.map { Self.line($0, machine: machine, now: now, calendar: calendar) }
    }

    /// "Last time: 00:17, for oversire item create, by claude on mbp. The app was ready in 6 s."
    static func line(_ r: AppOpenRecord, machine: String, now: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = calendar.isDate(r.at, inSameDayAs: now) ? "HH:mm" : "MMM d, HH:mm"
        var text = "Last time: \(f.string(from: r.at))"
        if let c = r.command, !c.isEmpty { text += ", for oversire \(c)" }
        if let a = r.agent?.split(separator: " ").first { text += ", by \(a)" }
        text += " on \(machine)."
        switch r.result {
        case .ok: text += " The app was ready in \(max(1, Int((Double(r.waitMs ?? 0) / 1000).rounded()))) s."
        case .timeout: text += " The app did not connect in time."
        case .failed: text += " The app did not open."
        }
        return text
    }
}

/// The rows "Open OverSire at login" and "Open OverSire for agent calls". They follow the login item and the daemon.
final class StartupRows: NSStackView {
    private let actions: AppActionCatalog
    private let host: () -> NSWindow?
    private var observers: [Any] = []

    init(actions: AppActionCatalog, window: @escaping () -> NSWindow?) {
        self.actions = actions
        self.host = window
        super.init(frame: .zero)
        orientation = .vertical
        translatesAutoresizingMaskIntoConstraints = false
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: StartupController.changed, object: nil, queue: .main) { [weak self] _ in self?.render() },
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.render() },
        ]
        render()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func render() {
        let m = MainActor.assumeIsolated { StartupModel(login: LoginItem.service.state, state: StartupController.shared.state, machine: EVENTS.machine()) }
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        var extra: [NSView] = []
        if let pill = m.loginPill {
            extra = [Pill(Tone(symbol: "exclamationmark.triangle.fill", color: Palette.warn, word: pill)),
                     ActionButton("Open Login Items…") { LoginItem.service.openSystemSettings() }]
        }
        add(SwitchRow("Open OverSire at login", note: m.loginNote, noteLines: 2, on: m.login == .on, enabled: !m.login.isUnavailable, actions: extra) { [weak self] on in
            guard let self else { return }
            self.actions.click("app.setLoginItem", ["on": .bool(on)], in: self.host()) { _ in self.render() }
        })
        if !m.login.isUnavailable { add(note("Also in System Settings › General › Login Items.")) }
        add(SwitchRow("Open OverSire for agent calls", note: m.autoOpenNote, noteLines: 2, on: m.autoOpen ?? false, enabled: m.autoOpenEnabled) { on in
            MainActor.assumeIsolated { StartupController.shared.setAutoOpen(on) }
        })
        if let c = m.caution {
            add(Row([Glyph(Tone.warning, size: 12), NSTextField.text(c, size: 12, color: Palette.mut), Spacer()], height: 28, label: c))
        }
        if let l = m.last { add(note(l)) }
    }

    private func note(_ s: String) -> NSView { Row([NSTextField.text(s, size: 11.5, color: Palette.dim), Spacer()], height: 24, label: s) }

    private func add(_ v: NSView) {
        addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}
