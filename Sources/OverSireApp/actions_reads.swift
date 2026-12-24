import OverSireCore

// The read actions.
struct ReadActions {
    var specs: [ActionSpec] {
        [sessionList]
    }

    private var sessionList: ActionSpec {
        ActionSpec(id: "session.list", title: "Sessions", help: "Lists the agent sessions: the item sessions on this Mac and the sessions on the other machines of the group. "
                   + "Returns {sessions}, each with the item key when OverSire knows it.", kind: .read)
    }
}
