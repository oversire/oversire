import Foundation
import OverSireCore

// The agent time action (OVERSIRE-931). It has no body: the daemon runs it (OVERSIRE-1282).
enum TimeActions {
    static let specs: [ActionSpec] = [
        ActionSpec(id: "time.tie", title: "Tie agent time to an item",
            help: "Ties the agent time of a session to an item by hand, or unties it. The tie wins over each inferred tie. "
            + "Since and until limit the time. No agent ties all agents of the session.",
            kind: .change, input: ActionSpec.args([
                "item": ("string", "The item key. Not with untie."),
                "session": ("string", "The harness session id, or a unique start of 8 or more characters."),
                "agent": ("string", "main, or a subagent id. None: all agents."),
                "since": ("string", "The start of the time, RFC 3339."),
                "until": ("string", "The end of the time, RFC 3339."),
                "untie": ("boolean", "Remove the manual tie."),
            ], required: ["session"])),
    ]
}
