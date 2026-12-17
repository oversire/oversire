import Foundation
import OverSireCore
import OverSireSync

// ─── Config watcher ──────────────────────────────────────────────────────────
// Another process (an agent, the CLI, an editor) can change config.json. The watcher reads the file
// after a change and gives the new config to ConfigReload. The running app then needs no restart.

/// Calls `onChange` when the file at `path` changes. The watch stops when the token goes away.
protocol FileWatching {
    func watch(_ path: String, _ onChange: @escaping () -> Void) -> AnyObject
}

/// Watches the folder of the file for a replace (an atomic write), and the file for a write in place.
final class DirectoryWatch: FileWatching {
    func watch(_ path: String, _ onChange: @escaping () -> Void) -> AnyObject { Token(path: path, onChange: onChange) }

    private final class Token {
        private let path: String
        private let onChange: () -> Void
        private let queue = DispatchQueue(label: "com.oversire.config-watch")
        private var folder: DispatchSourceFileSystemObject?
        private var file: DispatchSourceFileSystemObject?

        init(path: String, onChange: @escaping () -> Void) {
            self.path = path
            self.onChange = onChange
            queue.sync {
                folder = source(of: (path as NSString).deletingLastPathComponent, mask: .write) { [weak self] in
                    self?.openFile()
                    self?.fire()
                }
                openFile()
            }
        }

        deinit {
            folder?.cancel()
            file?.cancel()
        }

        private func fire() { DispatchQueue.main.async(execute: onChange) }

        /// Opens the file again after a delete or a rename. A missing file waits for the next folder event.
        private func openFile() {
            file?.cancel()
            file = source(of: path, mask: [.write, .extend, .delete, .rename]) { [weak self] in
                guard let self else { return }
                if self.file?.data.contains(.delete) == true || self.file?.data.contains(.rename) == true { self.openFile() }
                self.fire()
            }
        }

        private func source(of p: String, mask: DispatchSource.FileSystemEvent, _ handler: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
            let fd = open(p, O_EVTONLY)
            guard fd >= 0 else { return nil }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: queue)
            s.setEventHandler(handler: handler)
            s.setCancelHandler { close(fd) }
            s.resume()
            return s
        }
    }
}

@MainActor
final class ConfigWatcher {
    private let file: ConfigFile
    private let watch: FileWatching
    private let delay: TimeInterval
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let decode: (Data) -> AppConfig?
    private let apply: (AppConfig) -> Void
    private var token: AnyObject?
    private var pending = false

    init(file: ConfigFile = .shared, watch: FileWatching = DirectoryWatch(), delay: TimeInterval = 0.3,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = ChangeBus.mainAfter,
         decode: @escaping (Data) -> AppConfig? = { try? JSONDecoder().decode(AppConfig.self, from: $0) },
         apply: @escaping (AppConfig) -> Void) {
        self.file = file
        self.watch = watch
        self.delay = delay
        self.schedule = schedule
        self.decode = decode
        self.apply = apply
    }

    func start() {
        token = watch.watch(file.path) { [weak self] in
            MainActor.assumeIsolated { self?.changed() }
        }
    }

    func stop() {
        token = nil
        pending = false
    }

    /// A burst of events gives one check.
    private func changed() {
        guard !pending else { return }
        pending = true
        schedule(delay) { [weak self] in
            MainActor.assumeIsolated {
                self?.pending = false
                self?.check()
            }
        }
    }

    /// Reads the file when it differs from the last read or write. The own save of the app gives no change.
    func check() {
        guard let data = file.fresh() else { return }
        guard let config = decode(data) else {
            log.error("Cannot decode \(self.file.path, privacy: .public). OverSire keeps the settings in use and does not save the config.")
            file.markBroken("Cannot decode config.json.")
            return
        }
        file.markBroken(nil)
        file.noteRead(data)
        apply(config)
    }
}

// ─── What changed ────────────────────────────────────────────────────────────

struct ConfigDiff: Equatable {
    var parts: Set<ConfigPart> = []
    /// The project keys whose `projects.settings` entry changed.
    var projects: [String] = []

    var isEmpty: Bool { parts.isEmpty }

    /// `old` is the config of the globals, `new` the config of the file. A section that is absent in `new` is unchanged.
    init(old: AppConfig, new: AppConfig) {
        for s in homeSettings(from: new).changed(since: homeSettings(from: old)) { parts.insert(.shared(s)) }
        let oldSettings = old.projects?.settings ?? [:], newSettings = new.projects?.settings ?? [:]
        projects = Set(oldSettings.keys).union(newSettings.keys).filter { oldSettings[$0] != newSettings[$0] }.sorted()
        if let p = new.projects, !sameJSON(p, old.projects ?? ProjectsConfig()) { parts.insert(.shared(.projects)) }
        if max(5, new.pollInterval ?? 30) != max(5, old.pollInterval ?? 30) || max(5, new.pollActiveInterval ?? 10) != max(5, old.pollActiveInterval ?? 10) {
            parts.insert(.polling)
        }
        if let g = new.general, !sameJSON(g, old.general ?? GeneralConfig()) { parts.insert(.general) }
        if let n = new.notifications, !sameJSON(n, old.notifications ?? NotificationSettings()) { parts.insert(.notifications) }
        if let t = new.tabs, !sameJSON(t, old.tabs ?? TabVisibility()) { parts.insert(.tabs) }
        if let l = new.logs, !sameJSON(l, old.logs ?? LogConfig()) { parts.insert(.logs) }
        if let a = new.ai, !sameJSON(a, old.ai ?? AIConfig()) { parts.insert(.ai) }
        if let m = new.machines, m != (old.machines ?? MachinesConfig()) { parts.insert(.machines) }
        if let r = new.relay, !sameJSON(r, old.relay ?? RelayConfig()) { parts.insert(.relay) }
        if (new.mode ?? .full) != (old.mode ?? .full) { parts.insert(.mode) }
        if new.email != old.email { parts.insert(.email) }
        if (new.autoUpdate ?? true) != (old.autoUpdate ?? true) { parts.insert(.autoUpdate) }
        if (new.mode ?? .full) == .full, (old.mode ?? .full) == .full, new.accountsToLoad() != (old.accounts ?? []) { parts.insert(.accounts) }
    }
}

extension ConfigPart {
    /// The word in the event row.
    var name: String {
        switch self {
        case .shared(let s): return s.rawValue
        case .polling: return "polling"
        case .general: return "general"
        case .notifications: return "notifications"
        case .tabs: return "tabs"
        case .logs: return "logs"
        case .ai: return "ai"
        case .accounts: return "accounts"
        case .machines: return "machines"
        case .relay: return "relay"
        case .mode: return "mode"
        case .email: return "email"
        case .autoUpdate: return "autoUpdate"
        }
    }
}

// ─── The reload ──────────────────────────────────────────────────────────────

/// The hooks of the app that a reload runs after it sets the globals. `GHActionsBar` conforms.
@MainActor
protocol ConfigApplying: AnyObject {
    func applyRepoSelection()
    func applyProjectSelection()
    func refresh(force: Bool, completion: (() -> Void)?)
    func updatePolling()
    func applyShowIn()
    @discardableResult func applyWindowHotKey() -> Bool
    @discardableResult func applyAssistantHotKey() -> Bool
    @discardableResult func applyCaptureHotKey() -> Bool
    func showRestartNotice(_ text: String)
}

enum ConfigReload {
    /// Sets the safe globals from a config that another process wrote, runs the follow-up, and writes one `settings.reloaded` row.
    /// A part that needs a restart (mode, relay, machine switch) keeps its value in memory and gives a notice.
    /// The file keeps the value of the other process in later saves, for the next start.
    @MainActor @discardableResult
    static func apply(_ new: AppConfig, app: ConfigApplying?, desk: EventDesk, mode: AppMode = MODE, bus: ChangeBus = .shared,
                       file: ConfigFile = .shared) -> ConfigDiff {
        var effective = new
        if mode == .client { ClientSettings.shared.overlay(&effective) }
        let diff = ConfigDiff(old: currentConfig(), new: effective)
        let restart = adoptLive(new, mode: mode)
        // The file keeps these values in the next saves. They apply at the next start.
        file.setPending(restart.compactMap(\.restartPath), from: file.last)
        guard !diff.isEmpty else { return diff }
        let live = diff.parts.subtracting(restart)
        if let app {
            if live.contains(.shared(.repos)) { app.applyRepoSelection() }
            if live.contains(.shared(.ci)) || live.contains(.shared(.repos)) { app.refresh(force: true, completion: nil) }
            if live.contains(.polling) { app.updatePolling() }
            if live.contains(.shared(.projects)) {
                app.applyProjectSelection()
                app.applyCaptureHotKey()
                // The artifact targets of the projects live in the shared settings: the daemons get them again (OVERSIRE-700).
                NotificationCenter.default.post(name: ArtifactTargetPush.changed, object: nil)
            }
            if live.contains(.general) { app.applyShowIn(); app.applyWindowHotKey() }
            if live.contains(.general) || live.contains(.ai) { app.applyAssistantHotKey() }
            if !restart.isEmpty {
                let names = restart.map(\.name).sorted()
                app.showRestartNotice(restart.contains(.mode) ? "Restart OverSire to use the mode in config.json."
                                                             : "Restart OverSire to use the \(names.joined(separator: " and ")) settings of config.json.")
            }
        }
        bus.post(.config(.event))
        if mode == .full { onConfigSaved() }
        var summary = "config.json changed: \(diff.parts.map(\.name).sorted().joined(separator: ", "))"
        if !diff.projects.isEmpty { summary += " (\(diff.projects.joined(separator: ", ")))" }
        var payload: [String: JSONValue] = ["parts": .array(diff.parts.map(\.name).sorted().map(JSONValue.string))]
        if !diff.projects.isEmpty { payload["projects"] = .array(diff.projects.map(JSONValue.string)) }
        if !restart.isEmpty { payload["restart"] = .array(restart.map(\.name).sorted().map(JSONValue.string)) }
        desk.system(.settingsReloaded, item: nil, project: nil, actor: "config-watch", verb: "reload", summary, payload: payload)
        return diff
    }
}
