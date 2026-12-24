import OverSireCore

// The queue and Planner actions. The daemon runs them (OVERSIRE-1273): they have no body.
// The ⌘K palette reads the args.
enum QueueActions {
    static let specs: [ActionSpec] = {
        let key = ItemActions.key, project = ItemActions.project
        let id = ("string", "The suggestion id.")
        return [
            ActionSpec(id: "queue.add", title: "Add to queue", help: "Adds items to the queue lane of their project.", kind: .change,
                       input: ActionSpec.args(["key": key, "keys": ("array", "The keys of many items."), "runbook": ("string", "A runbook id.")])),
            ActionSpec(id: "queue.remove", title: "Remove from queue", help: "Removes the item from its queue lane.", kind: .change,
                       input: ActionSpec.args(["key": key], required: ["key"])),
            ActionSpec(id: "queue.pin", title: "Pin to the top", help: "Pins the item to the top of the queue of its project, before the map order.",
                       kind: .change, input: ActionSpec.args(["key": key, "off": ("boolean", "True: remove the pin.")], required: ["key"])),
            ActionSpec(id: "queue.move", title: "Move in queue", help: "Moves a pinned entry up or down among the pins of its lane.", kind: .change,
                       input: ActionSpec.args(["key": key, "by": ("integer", "Steps: -1 is one up, 1 is one down.")], required: ["key", "by"])),
            ActionSpec(id: "queue.start", title: "Start now", help: "Starts the queue entry now, also when no slot is free.", kind: .outward,
                       input: ActionSpec.args(["key": key, "root": ("string", "The Orca workspace path.")], required: ["key"]), capability: .sessionInput),
            ActionSpec(id: "queue.setSlots", title: "Set slots", help: "Sets how many sessions of a project run at a time (1 to 4).", kind: .settings,
                       input: ActionSpec.args(["project": project, "slots": ("integer", "1 to 4.")], required: ["project", "slots"])),
            ActionSpec(id: "queue.setRules", title: "Set the queue rules", help: "Sets the queue rules of a project.", kind: .settings,
                       input: ActionSpec.args(["project": project, "startWhen": ("string", "slot, ciPassed, done or tonight."),
                                               "afterPlan": ("string", "ship or stop.")], required: ["project"])),
            ActionSpec(id: "plan.accept", title: "Apply plan", help: "Applies a Planner change.", kind: .change,
                       input: ActionSpec.args(["id": id, "drop": ("array", "Line indexes to leave out.")], required: ["id"])),
            ActionSpec(id: "plan.dismiss", title: "Dismiss plan", help: "Dismisses a Planner change.", kind: .change,
                       input: ActionSpec.args(["id": id], required: ["id"])),
        ]
    }()
}
