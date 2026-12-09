import Cocoa
import OverSireAssistant
import OverSireCore
import ServiceManagement

enum LoginItemState: Equatable {
    case on, off, needsApproval
    case unavailable(String)

    var isUnavailable: Bool { if case .unavailable = self { return true }; return false }
}

protocol LoginItemService: AnyObject {
    var state: LoginItemState { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

/// `SMAppService.mainApp`. Only a bundle in an Applications folder registers.
final class MainAppLoginItem: LoginItemService {
    var state: LoginItemState { LoginItem.state(SMAppService.mainApp.status, inApplications: LoginItem.inApplications(Bundle.main.bundleURL)) }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

enum LoginItem {
    static var service: LoginItemService = MainAppLoginItem()
    static let outsideApplications = "Move OverSire to Applications to use this."

    static func inApplications(_ bundle: URL, home: String = NSHomeDirectory()) -> Bool {
        let path = bundle.standardizedFileURL.path
        return path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/")
    }

    static func state(_ s: SMAppService.Status, inApplications: Bool) -> LoginItemState {
        guard inApplications else { return .unavailable(outsideApplications) }
        switch s {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    /// Registers one time, at the first launch. Later the switch shows the live status, so a removal in System Settings stays.
    /// Returns true when the config changed. This is the default, not a change: it writes no event row.
    static func registerFirstTime(_ g: inout GeneralConfig, service: LoginItemService) -> Bool {
        guard !g.loginItemAsked, !service.state.isUnavailable else { return false }
        if service.state == .off { try? service.register() }
        g.loginItemAsked = true
        return true
    }

    static let approvalText = "macOS needs your approval: System Settings › General › Login Items."

    /// Switches the login item. A change of the state writes one `settings.changed` row.
    @MainActor static func set(_ on: Bool, service: LoginItemService, desk: EventDesk) -> ActionResult {
        let before = service.state
        if case .unavailable(let why) = before { return .notAllowed(why) }
        do {
            if on, before == .off { try service.register() }
            if !on, before != .off { try service.unregister() }
        } catch {
            return .failed("macOS did not accept the change: \(error.localizedDescription)")
        }
        let after = service.state
        if after != before {
            let me = desk.machine()
            desk.action(.settingsChanged, item: nil, verb: "settings", "Startup settings changed from \(me)",
                        payload: ["section": .string("startup"), "keys": .array([.string("loginItem")]), "from": .string(me)])
        }
        return .ok(summary: after == .needsApproval ? approvalText : "Open OverSire at login: \(after == .on ? "on" : "off").")
    }
}
