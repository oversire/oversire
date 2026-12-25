import Foundation
import ServiceManagement

enum LoginItemState: Equatable {
    case on, off, needsApproval
    case unavailable(String)

    /// The text of `--login-item`.
    var text: String {
        switch self {
        case .on: "on"
        case .off: "off"
        case .needsApproval: "macOS needs your approval: System Settings › General › Login Items."
        case .unavailable(let why): why
        }
    }
}

/// `SMAppService.mainApp`. Tests give a fake.
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

struct MainAppLoginItem: LoginItemService {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

/// Open at login. Only a bundle in an Applications folder registers.
struct LoginItem {
    private static let askedKey = "loginItemAsked"

    var service: any LoginItemService = MainAppLoginItem()
    var bundle = Bundle.main.bundleURL

    var state: LoginItemState {
        let path = bundle.standardizedFileURL.path
        // Out of an Applications folder, macOS is not asked.
        guard path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/") else {
            return .unavailable("Move OverSire to Applications to use this.")
        }
        switch service.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    /// Switches the login item and gives the state after it.
    func set(_ on: Bool) throws -> LoginItemState {
        let before = state
        if case .unavailable = before { return before }
        if on, before == .off { try service.register() }
        if !on, before != .off { try service.unregister() }
        return state
    }

    /// A new Mac registers one time. A Mac that ran the app keeps its setting.
    func registerFirstTime(appConfig: URL, defaults: UserDefaults) {
        guard !defaults.bool(forKey: Self.askedKey), !FileManager.default.fileExists(atPath: appConfig.path) else { return }
        if case .unavailable = state { return }
        _ = try? set(true)
        defaults.set(true, forKey: Self.askedKey)
    }
}
