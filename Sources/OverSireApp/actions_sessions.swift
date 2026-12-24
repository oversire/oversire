import Foundation
import OverSireCore

// The agent session actions. The daemon runs each one.
enum SessionActions {
    static let specs: [ActionSpec] = {
        let key = ItemActions.key
        return [
            ActionSpec(id: "session.start", title: "Start session", help: "Starts a coding agent session for the item: `in` tab (the default of the project) opens a pane of the tab of its epic in the main workspace, "
                            + "`in` workspace opens an own Orca workspace. `root` is the workspace path; without it the saved workspace of the project is used. "
                            + "`agent` is an OverSire agent, or `orca:<id>` for an agent kind of Orca; `model` is the model of that agent.",
                       kind: .outward, input: ActionSpec.args(["key": key, "agent": ("string", "The agent: a CLI such as claude, an added agent, or orca:<id> for an agent kind of Orca. Empty: the project default."),
                                                               "model": ("string", "The model of the agent, for example a model of an Orca agent. Empty: the model of the agent or of the project."),
                                                               "root": ("string", "The Orca workspace path."),
                                                               "in": ("string", "tab or workspace. Empty: the project setting."),
                                                               "machine": ("string", "Another machine of the group. Use order.start for it.")],
                                                              required: ["key"]), capability: .sessionInput),
            ActionSpec(id: "session.plan", title: "Plan items together",
                       help: "Starts one Plan session for many items of one project, in the given order (at most 20). "
                             + "The agent of step 1 of the Plan runbook of the project plans each item, and each plan comes to Work › Review.",
                       kind: .outward, input: ActionSpec.args(["keys": ("array", "The item keys, 1 to 20, in the order of the plan. They belong to one project."),
                                                               "why": ("string", "One sentence in the prompt, for example why the items are one chain.")],
                                                              required: ["keys"]), capability: .sessionInput),
            ActionSpec(id: "session.send", title: "Send to session", help: "Types the text into the agent terminal of the item and presses Return.", kind: .outward,
                       input: ActionSpec.args(["key": key, "text": ("string", "The text.")], required: ["key", "text"]), capability: .sessionInput),
            ActionSpec(id: "session.reveal", title: "Show terminal", help: "Shows the agent terminal of the item in Orca.", kind: .change,
                       input: ActionSpec.args(["key": key, "card": ("string", "An Orca card id, in place of a key.")]), capability: .reveal),
            ActionSpec(id: "session.history", title: "Session history", help: "Reads the turns of the agent session of the item: the first prompt, earlier turns and the last turn.",
                       kind: .read, input: ActionSpec.args(["key": key], required: ["key"]), capability: .sessionHistory),
            ActionSpec(id: "session.tail", title: "Session screen", help: "Reads the last lines of the agent terminal of the item.", kind: .read,
                       input: ActionSpec.args(["key": key, "lines": ("integer", "The number of lines, at most 200. Default 40.")], required: ["key"]),
                       capability: .sessionTail),
            ActionSpec(id: "question.answer", title: "Answer question", help: "Answers an open agent question. `answers` maps each question item id to an option label, a list of labels, or free text. With one item, `answer` is enough.",
                       kind: .change, input: ActionSpec.args(["id": ("string", "The question id."), "answers": ("object", "Item id → label, labels or text."),
                                                              "answer": ("string", "The answer of a question with one item."), "note": ("string", "A note for the agent.")],
                                                             required: ["id"]), capability: .questions),
            ActionSpec(id: "question.dismiss", title: "Dismiss question", help: "Hides an open question in OverSire. The agent still waits.", kind: .change,
                       input: ActionSpec.args(["id": ("string", "The question id.")], required: ["id"]), capability: .questions),
            ActionSpec(id: "status.approve", title: "Approve result", help: "Accepts the end-of-turn result of the session. A stuck session gets its nudge. Give the item key or the status id.", kind: .change,
                       input: ActionSpec.args(["key": key, "id": ("string", "The status id.")])),
            ActionSpec(id: "status.ask", title: "Ask the agent", help: "Asks the agent to go on with the open steps of a result that is not finished. Give the item key or the status id.", kind: .change,
                       input: ActionSpec.args(["key": key, "id": ("string", "The status id.")])),
            ActionSpec(id: "status.hold", title: "Hold result", help: "Keeps the result open for later. Give the item key or the status id.", kind: .change,
                       input: ActionSpec.args(["key": key, "id": ("string", "The status id.")])),
            ActionSpec(id: "status.markBlocked", title: "Mark blocked", help: "Marks the session as not finished: it waits for the developer. Give the item key or the status id.", kind: .change,
                       input: ActionSpec.args(["key": key, "id": ("string", "The status id.")])),
            ActionSpec(id: "status.snooze", title: "Snooze result", help: "Hides the result for one day. Give the item key or the status id.", kind: .change,
                       input: ActionSpec.args(["key": key, "id": ("string", "The status id.")])),
            ActionSpec(id: "worktree.remove", title: "Remove worktree", help: "Removes the finished worktrees of the item: orca worktree rm, plus merged branches. `force` also removes worktrees with changes that are not in the base branch. `lines` limits the cleanup lines.",
                       kind: .outward, input: ActionSpec.args(["key": key, "force": ("boolean", "Remove also the lines that are not safe."),
                                                               "lines": ("array", "Cleanup line ids. Empty: all lines.")], required: ["key"]),
                       capability: .removeWorkspace),
        ]
    }()
}

extension JSONValue {
    /// Any Encodable value as JSON. nil when it does not encode.
    init?<T: Encodable>(encoding v: T) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(v), let j = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        self = j
    }
}
