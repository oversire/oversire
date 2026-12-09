import Cocoa
import OverSireCore

// ─── --uishots: Settings › General › Startup and updates ─────────────────────
// startup:<scene> seeds the login item and the daemon state in memory. No call leaves the app.

final class FixedLoginItem: LoginItemService {
    var state: LoginItemState
    init(_ state: LoginItemState) { self.state = state }
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
}

extension UIShots {
    static let startupScenes = ["on", "off", "approval", "unavailable"]

    /// startup:on (both on, with the last open), off (both off, the caution line), approval (the Needs approval pill)
    /// or unavailable (not in Applications, and a daemon without app-open).
    func startupState(_ scene: String, in w: AppWindow) {
        guard Self.startupScenes.contains(scene) else { print("UISHOTS bad startup scene \(scene)"); return }
        let at = Calendar.current.startOfDay(for: Date()).addingTimeInterval(17 * 60)
        let last = AppOpenRecord(at: at, command: "item create", agent: "claude s1", result: .ok, waitMs: 6000)
        let on = AppOpenState(connected: false, canOpen: true, autoOpen: true, opening: false, last: last)
        let off = AppOpenState(connected: false, canOpen: true, autoOpen: false, opening: false)
        let login: LoginItemState, state: AppOpenState?
        switch scene {
        case "on": (login, state) = (.on, on)
        case "off": (login, state) = (.off, off)
        case "approval": (login, state) = (.needsApproval, on)
        default: (login, state) = (.unavailable(LoginItem.outsideApplications), nil)
        }
        LoginItem.service = FixedLoginItem(login)
        MainActor.assumeIsolated {
            StartupController.shared.frozen = true
            StartupController.shared.seed(state)
        }
        w.router.go(SettingsAnchor.startup.route)
    }

    static func endStartup() {
        LoginItem.service = MainAppLoginItem()
        MainActor.assumeIsolated {
            StartupController.shared.frozen = false
            StartupController.shared.seed(nil)
        }
    }
}
