import OverSireCore

// The autopilot actions (OVERSIRE-1100). The daemon runs them (OVERSIRE-1273): they have no body.
// The ⌘K palette reads the args.
enum AutopilotActions {
    static let specs: [ActionSpec] = {
        let project = ("string", "The project identifier. Optional.")
        let dirs = ("array", "Folders of the caller. The workspace folder that holds one of them picks the project.")
        let epic = ("string", "The id or the key of an epic: autopilot takes its ready items. Not with keys.")
        let keys = ("array", "The keys of the items that autopilot takes. Not with epic.")
        let plans = ("string", "auto: a plan that passes its review goes on to Ship. review: it stops for you.")
        let pause = ("string", "How long: 1h to 72h, 1d to 7d, until HH:MM, until tomorrow, or until mon to sun.")
        let folder = ActionSpec.args(["project": project, "dirs": dirs])
        return [
            ActionSpec(id: "autopilot.get", title: "Autopilot status", help: "Gives the Autopilot switch of a project and what runs.",
                       kind: .read, input: folder),
            ActionSpec(id: "autopilot.preview", title: "Autopilot dry run", help: "Gives what autopilot does in a project when it is on. It changes nothing.",
                       kind: .read,
                       input: ActionSpec.args(["project": project, "dirs": dirs, "slots": ("integer", "1 to 4."), "epic": epic, "keys": keys, "plans": plans])),
            ActionSpec(id: "autopilot.set", title: "Turn autopilot on or off",
                       help: "Turns autopilot on or off for a project. On: it plans, ships, merges on the home and sets Done. It never pushes.",
                       kind: .outward,
                       input: ActionSpec.args(["project": project, "dirs": dirs, "on": ("boolean", "True: turn autopilot on. False: turn it off."),
                                               "slots": ("integer", "1 to 4. The other args apply with on."), "epic": epic, "keys": keys, "plans": plans],
                                              required: ["on"])),
            ActionSpec(id: "autopilot.pause", title: "Pause autopilot", help: "Pauses the new starts of a project until a time.",
                       kind: .change, input: ActionSpec.args(["project": project, "dirs": dirs, "for": pause], required: ["for"])),
            ActionSpec(id: "autopilot.resume", title: "Resume autopilot", help: "Ends the pause of a project now.", kind: .change, input: folder),
            ActionSpec(id: "autopilot.skip", title: "Skip an item", help: "Autopilot no longer follows the item, until the next turn on.",
                       kind: .change, input: ActionSpec.args(["key": ItemActions.key], required: ["key"])),
            ActionSpec(id: "autopilot.list", title: "List autopilot", help: "Gives the Autopilot switch of each project, and the global pause.",
                       kind: .read, input: folder),
            ActionSpec(id: "autopilot.pauseAll", title: "Pause all projects", help: "Pauses the new starts of all projects until a time.",
                       kind: .change, input: ActionSpec.args(["for": pause], required: ["for"])),
            ActionSpec(id: "autopilot.resumeAll", title: "Resume all projects", help: "Ends the global pause now.", kind: .change),
        ]
    }()
}
