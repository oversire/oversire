import Cocoa
import OverSireCore

/// The local daemon: its status, and "Use this Mac as the runner". Main thread only.
final class DaemonSetup {
    static let shared = DaemonSetup()
    static let changed = Notification.Name("DaemonSetupChanged")
    private static let updateOfferedKey = "daemonUpdateOffered"
    static let linkAskedKey = "daemonLinkAsked"

    let installer: DaemonInstaller
    private let confirm: (AlertConfirm.Spec) -> Int
    private let desk: () -> EventDesk
    private let defaults: UserDefaults
    private(set) var local: DaemonStatus?
    private(set) var busy = false
    private(set) var error: String?
    private var loaded = false

    init(installer: DaemonInstaller = DaemonInstaller(http: URLSessionTransport(), commands: ProcessRunner()),
         confirm: @escaping (AlertConfirm.Spec) -> Int = { NSApp?.activate(ignoringOtherApps: true); return AlertConfirm.run($0).button },
         desk: @escaping () -> EventDesk = { EVENTS }, defaults: UserDefaults = .standard) {
        self.installer = installer
        self.confirm = confirm
        self.desk = desk
        self.defaults = defaults
    }

    var statusText: String {
        if busy { return "Installing…" }
        if let error { return error }
        return local?.summary ?? (installer.isInstalled ? "Installed" : "Not installed")
    }

    func refresh() {
        guard !busy else { return }
        Task { @MainActor in
            self.local = try? await self.installer.status()
            self.loaded = true
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    /// Asks one time to replace an old oversire-runner install with the oversire CLI.
    func offerUpdateOnce() {
        guard !UserDefaults.standard.bool(forKey: Self.updateOfferedKey), !installer.isInstalled,
              FileManager.default.fileExists(atPath: DaemonInstaller.legacyConfig.path) else { return }
        UserDefaults.standard.set(true, forKey: Self.updateOfferedKey)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let r = AlertConfirm.run(.init(title: "Update the OverSire runner?",
                                           info: "oversire-runner is now the oversire CLI. The update keeps the pairing, the allow list and the orders, and starts the OverSire daemon in place of the runner.",
                                           buttons: ["Update", "Not now"]))
            guard r.button == 0 else { return }
            self.install(keepAwake: false, pair: false)
        }
    }

    /// At launch: moves an old install from /usr/local/bin to ~/.local/bin, then links the old path to it.
    func migrateOnce() async {
        guard !busy else { return }
        if installer.layout().needsMove { await move() }
        await linkOldCopy()
    }

    /// Moves the install to ~/.local/bin and writes the daemon.moved row.
    func move() async {
        guard !busy else { return }
        let from = installer.layout().oldFile?.path ?? installer.linkDir.path
        busy = true
        error = nil
        NotificationCenter.default.post(name: Self.changed, object: self)
        do {
            let status = try await installer.moveToUserDir()
            local = status
            let to = installer.exe.path
            desk().system(.daemonMoved, item: nil, project: nil, actor: "daemon-installer", verb: "daemon-moved",
                          "Moved oversire from \(from) to \(to)",
                          payload: ["from": .string(from), "to": .string(to), "version": .string(status.version), "reason": .string("app-install")])
            log.info("Daemon: moved to \(to)")
        } catch {
            self.error = "Move to \(installer.exe.path) failed: \(error)"
            log.error("Daemon: \(String(describing: error), privacy: .public)")
        }
        busy = false
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// An old real file stays in /usr/local/bin. A link replaces it. A password is needed only when root owns the folder.
    private func linkOldCopy() async {
        let layout = installer.layout()
        guard layout.needsLink, layout.oldFile != nil else { return }
        if installer.linkNeedsAdmin {
            guard !defaults.bool(forKey: Self.linkAskedKey) else { return }
            defaults.set(true, forKey: Self.linkAskedKey)
            let button = confirm(.init(title: "Link /usr/local/bin/oversire to ~/.local/bin/oversire?",
                                       info: "Your terminal then runs the current oversire. macOS asks for your password.",
                                       buttons: ["Link", "Not now"]))
            guard button == 0 else { return }
        }
        do {
            try await installer.linkOnPath()
        } catch {
            self.error = "Link failed: \(error)"
            log.error("Daemon: \(String(describing: error), privacy: .public)")
        }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func offer() {
        guard !busy else { return }
        NSApp.activate(ignoringOtherApps: true)
        let r = AlertConfirm.run(.init(title: "Make this Mac the runner?",
                                       info: "The runner starts the Orca sessions of the suggestions that you accept, also when you accept them on the phone. It takes only typed orders that your allow list permits. Edit the list in ~/.config/oversire/daemon/allow.json.",
                                       buttons: ["Use this Mac", "Not now"], suppression: "Keep this Mac awake on power while orders wait"))
        guard r.button == 0 else { return }
        install(keepAwake: r.checked, pair: true)
    }

    func install(keepAwake: Bool, pair: Bool) {
        busy = true
        error = nil
        NotificationCenter.default.post(name: Self.changed, object: self)
        let hub = (NSApp?.delegate as? AppData)?.relay.cloudURL ?? ""
        let name = Host.current().localizedName ?? "Mac"
        Task { @MainActor in
            do {
                let pairing = pair ? DaemonInstaller.Pairing(hub: hub, name: name) { try await Self.runnerCode() } : nil
                self.local = try await self.installer.install(keepAwake: keepAwake, pairing: pairing)
                log.info("Daemon: installed\(pair ? " and paired" : "")")
            } catch {
                self.error = "Install failed: \(error)"
                log.error("Daemon: \(String(describing: error), privacy: .public)")
            }
            self.busy = false
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    var needsLoad: Bool { !loaded }

    /// A runner code of the cloud account. The home daemon holds the sign-in.
    @MainActor
    private static func runnerCode() async throws -> String {
        guard let forward = (NSApp?.delegate as? AppData)?.actions.forward else { throw ProviderError.transport("No home daemon.") }
        let r = try await forward(MemberCallRequest(action: "cloud.runnerCode"))
        guard r.status == .ok, let code = r.data?["code"]?.string else { throw ProviderError.transport(r.summary) }
        return code
    }
}

/// The local runner row of the Cloud AI card.
final class RunnerSetupRow: Row {
    private let status = NSTextField.text("", size: 12, color: Palette.dim)
    private let button = ActionButton("Use this Mac")
    private var observer: Any?

    init() {
        let glyph = Glyph("desktopcomputer", color: Palette.dim, size: 13)
        glyph.widthAnchor.constraint(equalToConstant: 18).isActive = true
        super.init([glyph, TwoLine("This Mac", "Run the work orders here, with the OverSire daemon as a login item."), Spacer(), status, button],
                   height: 52)
        button.onClick = { DaemonSetup.shared.offer() }
        observer = NotificationCenter.default.addObserver(forName: DaemonSetup.changed, object: nil, queue: .main) { [weak self] _ in
            self?.update()
        }
        update()
        if DaemonSetup.shared.needsLoad { DaemonSetup.shared.refresh() }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { observer.map(NotificationCenter.default.removeObserver) }

    private func update() {
        let s = DaemonSetup.shared
        status.stringValue = s.statusText
        button.isHidden = s.local?.paired == true && s.local?.roles?.contains("runner") != false
        button.isEnabled = !s.busy
        setAccessibilityLabel("This Mac. \(s.statusText)")
    }
}
