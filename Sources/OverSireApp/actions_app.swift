import Foundation
import OverSireAssistant
import OverSireCore

// The startup actions: "Open OverSire at login". The setting of the daemon (auto-open) is not here. The CLI sends it to the daemon.
struct AppStartupActions {
    let link: ActionLink
    var service: () -> LoginItemService = { LoginItem.service }
    var desk: () -> EventDesk = { EVENTS }

    var specs: [ActionSpec] {
        let service = service, desk = desk
        return [
            ActionSpec(id: "app.loginItem", title: "Open OverSire at login", help: "Tells if macOS opens the app after you log in.", kind: .read) { _ in
                let s = service().state
                var data: [String: JSONValue] = ["state": .string(Self.word(s))]
                if case .unavailable(let why) = s { data["reason"] = .string(why) }
                return .ok(summary: Self.summary(s), data: .object(data))
            },
            ActionSpec(id: "app.setLoginItem", title: "Set Open OverSire at login", help: "Turns the login item of the app on or off. A change of macOS may need your approval in System Settings.",
                       kind: .settings, input: ActionSpec.args(["on": ("boolean", "On or off.")], required: ["on"])) { a in
                switch a.caller {
                case .user, .cli(agent: nil): break
                default: return .notAllowed("Only you change the login item.")
                }
                guard let on = a.bool("on") else { return .notAllowed("Give on: true or false.") }
                return await MainActor.run { LoginItem.set(on, service: service(), desk: desk()) }
            },
        ]
    }

    static func word(_ s: LoginItemState) -> String {
        switch s {
        case .on: return "on"
        case .off: return "off"
        case .needsApproval: return "needsApproval"
        case .unavailable: return "unavailable"
        }
    }

    static func summary(_ s: LoginItemState) -> String {
        switch s {
        case .on: return "Open OverSire at login: on."
        case .off: return "Open OverSire at login: off."
        case .needsApproval: return LoginItem.approvalText
        case .unavailable(let why): return "Open OverSire at login: not available. \(why)"
        }
    }
}
