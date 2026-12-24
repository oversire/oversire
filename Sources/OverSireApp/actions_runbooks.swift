import Foundation
import OverSireCore
import OverSireAI

// The runbook actions. The daemon runs them (OVERSIRE-1277, 1272): they have no body.
struct RunbookActions {
    static let id: (String, String) = ("string", "The runbook id, for example full.")
    static let runbook: (String, String) = ("object", "The runbook: {id?, name, steps: [{id?, name, agent, prompt, pauseBefore?, review?: {fix, rounds}}]}.")
    static let rules = "Rules: ids use only a-z, 0-9 and - (a missing id comes from the name). Each step has a name, an agent of runbook.get `agents`, "
        + "and a prompt with {done}. Placeholders: {key} item key, {url} item link, {title}, {item} item id, {workspace} tracker workspace, "
        + "{project} project key, {round} review round, {notes} the notes of the steps before, {worktree} .wt/<key>, {done} the command that ends the step. "
        + "The first step cannot pause before. A review step has review {fix: a later step that is not a review, rounds: 0 to \(Runbook.maxRounds)}; "
        + "a fix step serves one review. Verdicts: a review ends with pass or gaps (gaps runs the fix step, then the review again), "
        + "the other steps with done; blocked pauses the run for the user. The steps get the item and the notes through the tracker."

    var specs: [ActionSpec] { definitions + runs }

    // MARK: Runbooks

    private var definitions: [ActionSpec] {
        [ActionSpec(id: "runbook.list", title: "Runbooks", help: "Lists the runbooks: id, name, step names, and the projects that use each one as default.",
                    kind: .read),
         ActionSpec(id: "runbook.get", title: "Runbook", help: "Reads one runbook as JSON, and `agents`: the agent names that a step can use.",
                    kind: .read, input: ActionSpec.args(["id": Self.id], required: ["id"])),
         ActionSpec(id: "runbook.validate", title: "Check runbook", help: "Checks a runbook (JSON) or a saved runbook (id) and lists its problems. "
                        + "`valid` is false only for an error: a warning does not block the start, and each warning names its `fixes` (runbook.fix). " + Self.rules,
                    kind: .read, input: ActionSpec.args(["id": Self.id, "runbook": Self.runbook])),
         ActionSpec(id: "runbook.create", title: "New runbook", help: "Makes a runbook. It refuses a runbook with an error and saves nothing. "
                        + "A runbook with a warning is saved, and the summary names the warnings. " + Self.rules,
                    kind: .change, input: ActionSpec.args(["runbook": Self.runbook], required: ["runbook"])),
         ActionSpec(id: "runbook.update", title: "Change runbook",
                    help: "Changes a runbook. Give `runbook` (the full runbook) or `patch`: a list of {op: add, step, after?} (after: a step id, \"\" for the start; "
                        + "no after: the end), {op: remove, step: id}, {op: move, step: id, after}, {op: set, step: id, name?, agent?, prompt?, pauseBefore?, review?} "
                        + "(review null removes it), {op: rename, name}. It refuses a result with an error and saves nothing. "
                        + "A result with a warning is saved, and the summary names the warnings. " + Self.rules,
                    kind: .change, input: Self.updateInput),
         ActionSpec(id: "runbook.delete", title: "Delete runbook", help: "Deletes a runbook. The projects that use it go back to Ship. "
                        + "It refuses the last runbook, and a runbook of an open run. runbook.undo brings it back.",
                    kind: .outward, input: ActionSpec.args(["id": Self.id], required: ["id"])),
         ActionSpec(id: "runbook.setDefault", title: "Set default runbook", help: "Sets the runbook that a project ships with. `project.setRunbooks` sets the Plan runbook too.",
                    kind: .change, input: ActionSpec.args(["project": ItemActions.project, "id": Self.id], required: ["project", "id"])),
         ActionSpec(id: "runbook.undo", title: "Undo runbook change", help: "Reverts the last runbook change.", kind: .change),
         ActionSpec(id: "runbook.fix", title: "Fix runbook problem",
                    help: "Fixes a problem of a saved runbook in one step. With `step`: fix `pick` (default 0) of the problem of that step, "
                        + "for example Use claude-sonnet for a typo of an agent name, or Make claude-max (opus · max) for the strong agent. "
                        + "With `all`: the first fix of each problem that has one. runbook.validate lists the fixes. Returns {fixed, problems}.",
                    kind: .change, input: ActionSpec.args(["id": Self.id,
                                                           "step": ("string", "A step id. Fix `pick` of the problem of that step."),
                                                           "pick": ("integer", "The index of the fix, from 0. Default 0."),
                                                           "all": ("boolean", "Apply the first fix of each problem that has one.")], required: ["id"])),
         ActionSpec(id: "runbook.restore", title: "Restore default runbooks", help: "Puts back each default runbook that is not in the list.", kind: .change)]
    }

    // MARK: Runs

    private var runs: [ActionSpec] {
        func run(_ id: String, _ title: String, _ help: String, _ kind: ActionKind, _ more: [String: (String, String)] = [:]) -> ActionSpec {
            ActionSpec(id: "runbook.\(id)", title: title, help: help, kind: kind,
                       input: ActionSpec.args(more.merging(["key": ItemActions.key]) { a, _ in a }, required: ["key"]), capability: .runbooks)
        }
        let step = ["step": ("string", "A step id. Default: the current step.")]
        return [
            run("start", "Run runbook", "Starts a runbook run on the item, on the sessions machine. "
                    + "`id`: the runbook (default: the default of the project). `at`: the first step; the steps before are skipped.",
                .outward, ["id": Self.id, "at": ("string", "A step id."), "in": ("string", "tab or workspace. Empty: the project setting.")]),
            run("status", "Runbook run", "Reads the last runbook run of an item: its state, the current step, and each step with its rounds, verdict and note.", .read),
            run("approve", "Approve step", "Approves the gate of the run of the item: the step that waits starts.", .change),
            run("pause", "Pause runbook", "Pauses the run of the item. The live step goes on; the next step does not start.", .change),
            run("resume", "Resume runbook", "Resumes a paused run. After the round limit it runs one more fix and review round.", .change),
            run("stop", "Stop runbook", "Stops the run of the item for good. The session of the live step stops too.", .outward),
            run("retry", "Retry step", "Runs the step again in a new session. `step`: default the current step.", .change, step),
            run("skip", "Skip step", "Skips the step and goes on with the next one. `step`: default the current step.", .change, step),
            run("markDone", "Mark step done", "Ends the step for the agent, as `oversire step done` does. `verdict`: pass or gaps for a review, "
                    + "done for the other steps, blocked to pause the run. `note`: one line.", .change,
                step.merging(["verdict": ("string", "pass, gaps, done or blocked."), "note": ("string", "One line.")]) { a, _ in a }),
        ]
    }

    // MARK: Parts

    /// The patch ops are objects, not the string items of ActionSpec.args.
    private static var updateInput: JSONValue {
        var o = ActionSpec.args(["id": id, "runbook": runbook, "patch": ("array", "The changes, in order.")], required: ["id"]).object ?? [:]
        var props = o["properties"]?.object ?? [:]
        var patch = props["patch"]?.object ?? [:]
        patch["items"] = .object(["type": .string("object")])
        props["patch"] = .object(patch)
        o["properties"] = .object(props)
        return .object(o)
    }

    static func unknown(_ id: String?) -> ActionResult {
        .notAllowed("There is no runbook \(id ?? ""). The runbooks: \(PROJECTS_CFG.runtime.runbooks.map(\.id).joined(separator: ", ")).")
    }

    static func why(_ e: Error) -> String {
        switch e {
        case let r as RunbookRefusal: return ([r.message] + r.problems.map { "! \($0.text)" }).joined(separator: "\n")
        case let p as ProviderError: return p.message
        case let d as DecodingError:
            switch d {
            case .keyNotFound(let k, let c): return "The runbook has no \((c.codingPath.map(\.stringValue) + [k.stringValue]).joined(separator: "."))."
            case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
                return "The runbook JSON is not valid at \(c.codingPath.map(\.stringValue).joined(separator: "."))."
            @unknown default: return "The runbook JSON is not valid."
            }
        case let a as ActionError: return a.text
        default: return e.localizedDescription
        }
    }
}

extension RunbookActions {
    /// Why `b` cannot go: the last runbook, or a runbook of an open run or of a queue entry. The editor asks the same.
    static func deleteRefusal(_ b: Runbook, book: RunbookBook, queue: WorkQueue) -> String? {
        guard PROJECTS_CFG.runtime.runbooks.count > 1 else { return "\(b.name) is the last runbook." }
        if let r = book.open.first(where: { $0.runbook.id == b.id }) { return "\(r.item.key) has an open run of \(b.name). Stop the run first." }
        if let e = queue.lanes.flatMap(\.entries).first(where: { $0.runbook == b.id }) { return "\(e.key) waits in the queue with \(b.name)." }
        return nil
    }
}

/// A refusal with a reason for the user.
struct ActionError: Error, Sendable {
    let text: String
    init(_ text: String) { self.text = text }
}
