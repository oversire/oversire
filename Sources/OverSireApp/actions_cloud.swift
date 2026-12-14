import Foundation
import OverSireAssistant
import OverSireCore

// The cloud connection actions (OVERSIRE-889). They call CloudControl, as Settings › Accounts and sync does.
// The pairing code comes in the args of `cloud.login` and goes to the cloud. No result and no row holds it.
struct CloudActions {
    let link: ActionLink
    var control: () -> CloudControl = { CLOUD_CONTROL }

    var specs: [ActionSpec] { [login, logout, setEnabled] }

    /// Only a person on this Mac changes the cloud connection. An agent, a member Mac and the assistant do not.
    private static func person(_ a: ActionArgs) -> Bool {
        switch a.caller {
        case .user, .cli(agent: nil): return true
        default: return false
        }
    }

    private static let refusal = "Only a person changes the cloud connection. Ask the user to run it."

    private var login: ActionSpec {
        let control = control
        return ActionSpec(id: "cloud.login", title: "Connect this Mac to the cloud",
                          help: "Connects this Mac to OverSire Cloud with a pairing code from the console, or with a device token. A person runs it.",
                          kind: .settings, input: ActionSpec.args([
                              "url": ("string", "The URL of the cloud. Default: the URL that this Mac holds."),
                              "credential": ("string", "The pairing code or the device token. It is a secret: send it in the args, never in a command line."),
                          ], required: ["credential"])) { a in
            guard Self.person(a) else { return .notAllowed(Self.refusal) }
            switch await control().login(url: a.string("url"), credential: a.string("credential") ?? "", actor: a.caller.actor) {
            case .success(let r):
                let role = r.role.map { " (\($0.rawValue))" } ?? ""
                return .ok(summary: "Connected to the cloud at \(r.url) as device \(r.device)\(role).", data: JSONValue(encoding: r))
            case .failure(.failed(let m)): return .failed(m)
            case .failure(let e): return .notAllowed(e.message)
            }
        }
    }

    private var logout: ActionSpec {
        let control = control
        return ActionSpec(id: "cloud.logout", title: "Disconnect this Mac from the cloud",
                          help: "Deletes the device token of this Mac and goes back to polling. The webhooks and the other Macs stay. A person runs it.",
                          kind: .settings) { a in
            guard Self.person(a) else { return .notAllowed(Self.refusal) }
            switch await control().logout(actor: a.caller.actor) {
            case .success: return .ok(summary: "Disconnected from the cloud. This Mac polls.")
            case .failure(let e): return .notAllowed(e.message)
            }
        }
    }

    private var setEnabled: ActionSpec {
        let control = control
        return ActionSpec(id: "cloud.setEnabled", title: "Turn the live updates on or off",
                          help: "Turns the live updates from OverSire Cloud on or off on this Mac. Off: this Mac polls. A person runs it.",
                          kind: .settings, input: ActionSpec.args(["on": ("boolean", "On or off.")], required: ["on"])) { a in
            guard Self.person(a) else { return .notAllowed(Self.refusal) }
            guard let on = a.bool("on") else { return .notAllowed("Give on: true or false.") }
            switch await control().setEnabled(on, actor: a.caller.actor) {
            case .success(let changed):
                let state = on ? "on" : "off"
                return .ok(summary: changed ? "Live updates are \(state)." : "Live updates were \(state) already.", data: .object(["enabled": .bool(on)]))
            case .failure(let e): return .notAllowed(e.message)
            }
        }
    }
}
