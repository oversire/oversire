import Foundation
import OverSireCore

/// The fix prompt of a finding, one template for each detector. Copy prompt, the Fix runbook (through the item body)
/// and Ask the assistant use the same text.
enum FindingPrompt {
    static let templates: [String: String] = [
        "passedInputs": "Make {workflow} in {repo} skip a run on a tree that already passed. Use a path filter or a check of the tree id. Evidence: {evidence}.",
        "doubleTrigger": "Make {workflow} in {repo} run one time for each PR push. Limit the push trigger to the main branch, or add a concurrency group. Evidence: {evidence}.",
        "staleRuns": "Add a concurrency group with `cancel-in-progress: true` to {workflow} in {repo}, by workflow and branch. Do not cancel runs on the main branch. Evidence: {evidence}.",
        "noTimeout": "Add `timeout-minutes` to each job of {workflow} in {repo}. Use 3x the p90 of the evidence, rounded up to 5 minutes. Do not change other steps. Evidence: {evidence}.",
        "coldBuild": "Add a cache step to the slow job of {workflow} in {repo}. Key the cache on the lock files of the build tool. Evidence: {evidence}.",
        "releaseTestsAgain": "Make the release of {workflow} in {repo} skip the tests when the same tree already passed in CI. Keep the build and the publish steps. Evidence: {evidence}.",
        "fanOut": "Make the runs in other repos that {repo} starts by repository_dispatch start only when they must. Add a path or event filter in {workflow}. Evidence: {evidence}.",
        "flaky": "Find the test or step of {workflow} in {repo} that fails and then passes on the same commit. Make it stable or mark it. Do not remove the test. Evidence: {evidence}.",
        "reruns": "Find why the runs of {workflow} in {repo} need a second attempt. Fix the cause in the workflow or the setup, not with an automatic retry. Evidence: {evidence}.",
        "pushBeforePass": "Add a local check before a push in {repo}: a pre-push hook or a step in the agent instructions that runs Verify first. Evidence: {evidence}.",
        "machineSetup": "Move the build folders of {repo} out of the synced or indexed folder, or add them to the ignore list of the sync tool. Change only the setup files. Evidence: {evidence}.",
        "mapError": "Correct the test map of {repo}, so that the change of the evidence selects the test that failed. Change only the map. Evidence: {evidence}.",
        "default": "Fix the CI waste \"{finding}\" in {repo} ({workflow}). Rule: {rule}. Evidence: {evidence}.",
    ]

    /// The lines after each template.
    static let tail = """
    Change only the CI or setup files of the finding. Make the smallest change.
    Run `oversire verify -- <the test command of the repo>` before you commit.
    """

    static func text(_ f: VerifyFinding, item: String?, review: ProjectReview?) -> String {
        var t = templates[f.detector] ?? templates["default"]!
        t += f.why == nil ? "" : "\nWhy: {why}"
        t += (f.diff ?? "").isEmpty ? "" : "\nA proposed change (proposed, not checked):\n```diff\n{diff}\n```"
        t += "\n" + tail
        if item != nil { t += "\nCommit with an \"Item: {key}\" line." }
        if review != nil { t += "\n{review}" }
        let values: [String: String] = [
            "finding": f.title, "repo": f.repo, "workflow": f.subject ?? f.workflow ?? "the workflow",
            "rule": f.rule ?? VerifyLook.detector(f.detector),
            "evidence": FindingText.evidence(f).joined(separator: "; "), "cost": FindingText.cost(f) ?? "unknown",
            "why": f.why ?? "", "diff": f.diff ?? "", "key": item ?? "", "review": review?.line ?? "",
        ]
        // One pass, so that a value with braces stays as it is.
        var out = "", rest = t[...]
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            if let close = rest[open...].firstIndex(of: "}"), let v = values[String(rest[rest.index(after: open)..<close])] {
                out += v
                rest = rest[rest.index(after: close)...]
            } else {
                out += "{"
                rest = rest[rest.index(after: open)...]
            }
        }
        return out + rest
    }
}
