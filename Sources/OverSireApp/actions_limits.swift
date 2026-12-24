import Foundation
import OverSireCore

// The agent limits actions (OVERSIRE-844). They have no body: the daemon runs them (OVERSIRE-1282).
enum LimitActions {
    static let specs: [ActionSpec] = [
        ActionSpec(id: "limits.show", title: "Agent limits",
            help: "Reads the agent accounts of the group from the home daemon: the plan limit windows, the levels and the acknowledges.",
            kind: .read, input: ActionSpec.args(["refresh": ("boolean", "Ask home to read the limits again.")])),
        ActionSpec(id: "limits.ack", title: "Acknowledge agent limits",
            help: "Acknowledges the open level of an account. No account acknowledges all accounts. `undo` takes the acknowledge of an account back.",
            kind: .change, input: ActionSpec.args([
                "account": ("string", "The account id. None: all accounts."),
                "undo": ("boolean", "Take the acknowledge back."),
            ])),
        ActionSpec(id: "limits.setLevels", title: "Set the limit levels",
            help: "Sets the Warn and High steps in percent on the home daemon. All Macs of the group use them.",
            kind: .settings, input: ActionSpec.args([
                "warnAt": ("integer", "The Warn step in percent, for example 70."),
                "highAt": ("integer", "The High step in percent, for example 90."),
            ], required: ["warnAt", "highAt"])),
    ]
}
