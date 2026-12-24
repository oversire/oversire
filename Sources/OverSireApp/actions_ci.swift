import OverSireCore

// The CI actions. They have no body: the home daemon runs them.
enum CIActions {
    static let repo = ("string", "The repo, for example oversire/oversire.")
    private static let run = ("string", "The run id.")

    static var specs: [ActionSpec] {
        [
            ActionSpec(id: "ci.log", title: "CI job log", help: "Reads the last lines of the log of a CI job.", kind: .read,
                       input: ActionSpec.args(["repo": repo, "jobId": ("string", "The job id."), "lines": ("integer", "How many last lines. 1 to 2000, default 200.")],
                                              required: ["repo", "jobId"]), capability: .logs),
            ActionSpec(id: "ci.jobs", title: "CI run jobs", help: "Gives the jobs, the failures and the log tails of a CI run. `fresh` fetches them again.", kind: .read,
                       input: ActionSpec.args(["repo": repo, "runId": run, "attempt": ("integer", "The attempt. Default the newest."),
                                               "fresh": ("boolean", "Fetch again from the vendor.")], required: ["repo", "runId"])),
            ActionSpec(id: "ci.workflows", title: "CI workflows", help: "Lists the workflows of a repo.", kind: .read,
                       input: ActionSpec.args(["repo": repo], required: ["repo"])),
            ActionSpec(id: "ci.refresh", title: "Refresh CI", help: "Fetches the runs of a repo once.", kind: .read,
                       input: ActionSpec.args(["repo": repo], required: ["repo"])),
            explainSpec(id: "ci.explain"),
            explainSpec(id: "run.explain"),
            ActionSpec(id: "ci.rerun", title: "Rerun CI run", help: "Runs a CI run again. `failedOnly` runs only the failed jobs. A run that runs now gives noop.", kind: .change,
                       input: ActionSpec.args(["repo": repo, "run": run, "failedOnly": ("boolean", "Only the failed jobs.")], required: ["repo", "run"]),
                       capability: .rerun),
            ActionSpec(id: "ci.rerunJob", title: "Rerun CI job", help: "Runs one job of a CI run again.", kind: .change,
                       input: ActionSpec.args(["repo": repo, "run": run, "job": ("string", "The job id.")], required: ["repo", "run", "job"]),
                       capability: .rerunJob),
            ActionSpec(id: "ci.cancel", title: "Cancel CI run", help: "Cancels a CI run that runs now.", kind: .change,
                       input: ActionSpec.args(["repo": repo, "run": run], required: ["repo", "run"]), capability: .cancel),
            ActionSpec(id: "ci.dispatch", title: "Start workflow", help: "Starts a workflow by hand on a ref. `workflow` is its id, name or file name.", kind: .outward,
                       input: ActionSpec.args(["repo": repo, "workflow": ("string", "The workflow id, name or file name."),
                                               "ref": ("string", "The branch or tag."), "inputs": ("object", "The inputs of the workflow, as strings.")],
                                              required: ["repo", "workflow", "ref"]), capability: .dispatch),
            ActionSpec(id: "ci.approve", title: "Approve deployment", help: "Approves the deployments that wait for a review on a run. `environments` limits it.", kind: .outward,
                       input: ActionSpec.args(["repo": repo, "run": run, "environments": ("array", "The environment names. Default all that wait."),
                                               "comment": ("string", "The review comment.")], required: ["repo", "run"]), capability: .gates),
        ]
    }

    private static func explainSpec(id: String) -> ActionSpec {
        ActionSpec(id: id, title: "Explain failure",
                   help: "Explains a failed run: cause, fix and confidence. It uses the AI engine of the user.", kind: .read,
                   input: ActionSpec.args(["repo": repo, "runId": run, "attempt": ("integer", "The attempt. Default the newest."),
                                           "job": ("string", "A job id. Default the first failed job."), "force": ("boolean", "Ask the AI engine again.")],
                                          required: ["repo", "runId"]))
    }
}
