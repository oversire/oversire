import OverSireCore

// The CI action of a notice. It has no body: the home daemon runs it.
enum CIActions {
    static let repo = ("string", "The repo, for example oversire/oversire.")
    private static let run = ("string", "The run id.")

    static let specs: [ActionSpec] = [
        ActionSpec(id: "ci.rerun", title: "Rerun CI run", help: "Runs a CI run again. `failedOnly` runs only the failed jobs. A run that runs now gives noop.", kind: .change,
                   input: ActionSpec.args(["repo": repo, "run": run, "failedOnly": ("boolean", "Only the failed jobs.")], required: ["repo", "run"]),
                   capability: .rerun),
    ]
}
