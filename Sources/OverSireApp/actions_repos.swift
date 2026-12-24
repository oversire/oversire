import Foundation
import OverSireCore

// The CI and PR actions. The daemon runs them.
struct RepoActions {
    static let repo = ("string", "The repo, for example oversire/oversire.")
    static let runId = ("string", "The run id.")
    static let number = ("integer", "The PR number.")

    var specs: [ActionSpec] {
        [
            ActionSpec(id: "run.rerun", title: "Re-run", help: "Runs a workflow run again. `failedOnly` runs only the failed jobs.", kind: .change,
                       input: ActionSpec.args(["repo": Self.repo, "runId": Self.runId, "failedOnly": ("boolean", "Only the failed jobs.")], required: ["repo", "runId"]),
                       capability: .rerun),
            ActionSpec(id: "run.cancel", title: "Cancel run", help: "Cancels a running workflow run.", kind: .change,
                       input: ActionSpec.args(["repo": Self.repo, "runId": Self.runId], required: ["repo", "runId"]), capability: .cancel),
            ActionSpec(id: "run.rerunJob", title: "Re-run job", help: "Runs one job of a run again.", kind: .change,
                       input: ActionSpec.args(["repo": Self.repo, "runId": Self.runId, "jobId": ("string", "The job id.")], required: ["repo", "runId", "jobId"]),
                       capability: .rerunJob),
            ActionSpec(id: "run.ignore", title: "Ignore run", help: "Hides a failed or stuck run from the status light, or shows it again.", kind: .change,
                       input: ActionSpec.args(["repo": Self.repo, "runId": Self.runId, "on": ("boolean", "False shows the run again. Default true.")], required: ["repo", "runId"])),
            ActionSpec(id: "run.log", title: "Job log", help: "Reads the log of a job. Long logs give their last part.", kind: .read,
                       input: ActionSpec.args(["repo": Self.repo, "jobId": ("string", "The job id.")], required: ["repo", "jobId"]), capability: .logs),
            ActionSpec(id: "repo.catalogRefresh", title: "Refresh the repo list",
                       help: "Fetches the repos of a GitHub owner again. A client app uses it for the repo picker.", kind: .change,
                       input: ActionSpec.args(["owner": ("string", "The owner login. Leave out to fetch the owner list and all repos.")])),
            ActionSpec(id: "pr.approve", title: "Approve PR", help: "Approves a pull request, with an optional review comment.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number, "body": ("string", "A review comment.")], required: ["repo", "number"]),
                       capability: .changeActions),
            ActionSpec(id: "pr.merge", title: "Merge PR", help: "Merges a pull request: squash (default), merge or rebase.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number, "method": ("string", "squash, merge or rebase.")], required: ["repo", "number"]),
                       capability: .changeActions),
            ActionSpec(id: "pr.requestChanges", title: "Request changes", help: "Sends a review that asks for changes.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number, "body": ("string", "What to change.")], required: ["repo", "number", "body"]),
                       capability: .changeActions),
            ActionSpec(id: "pr.comment", title: "Comment on PR", help: "Adds a Markdown comment to a pull request.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number, "body": ("string", "The Markdown comment.")], required: ["repo", "number", "body"]),
                       capability: .changeActions),
            ActionSpec(id: "pr.close", title: "Close PR", help: "Closes a pull request without a merge.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number], required: ["repo", "number"]), capability: .changeActions),
            ActionSpec(id: "pr.deleteBranch", title: "Delete branch", help: "Deletes the head branch of a merged or closed pull request on the code host.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number], required: ["repo", "number"]), capability: .deleteBranch),
        ]
    }
}

extension ChangeAction {
    /// The catalog action of a PR action.
    func action(repo: String, number: Int) -> (id: String, args: [String: JSONValue]) {
        var args: [String: JSONValue] = ["repo": .string(repo), "number": .int(number)]
        switch self {
        case .approve(let body): if let body { args["body"] = .string(body) }; return ("pr.approve", args)
        case .requestChanges(let body): args["body"] = .string(body); return ("pr.requestChanges", args)
        case .comment(let body): args["body"] = .string(body); return ("pr.comment", args)
        case .merge(let m, _): args["method"] = .string(m.rawValue); return ("pr.merge", args)
        case .close: return ("pr.close", args)
        }
    }
}
