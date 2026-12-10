import Foundation
import OverSireCore
import GitHubKit
import OverSireAI
import OverSireAssistant

// The CI and PR actions. The run writes go through CIOps. The PR actions go through REPO_CLIENT, then reload the repos.
struct RepoActions {
    let link: ActionLink
    let ci: CIOps
    var rights: @Sendable () -> AgentPRRights = { AGENTS.pr }
    /// The PR write. Nil is success, else the error text.
    var perform: @Sendable (ChangeAction, String, Int) async -> String? = { await REPO_CLIENT.perform($0, repo: $1, number: $2) }

    static let repo = ("string", "The repo, for example oversire/oversire.")
    static let runId = ("string", "The run id.")
    static let number = ("integer", "The PR number.")
    /// A job log result keeps its last part.
    static let maxLog = 24_000

    var specs: [ActionSpec] {
        let link = link
        let refresh: () async -> Void = { _ = await link.main(()) { d, done in d.refresh(force: true) { }; done(()) } }
        let after: (String?, String) async -> ActionResult = { err, ok in
            await refresh()
            return err.map { .failed($0) } ?? .ok(summary: ok)
        }
        let ci = ci
        // The summary of a run write, and a refusal as notAllowed.
        let write: (() async throws -> CIActionResult) async -> ActionResult = { body in
            do { return .ok(summary: try await body().summary) } catch CIOpError.vendor(let m) { return .failed(m) } catch let e as CIOpError { return .notAllowed(e.text) } catch { return .failed(error.localizedDescription) }
        }
        return [
            ActionSpec(id: "run.rerun", title: "Re-run", help: "Runs a workflow run again. `failedOnly` runs only the failed jobs.", kind: .change,
                       input: ActionSpec.args(["repo": Self.repo, "runId": Self.runId, "failedOnly": ("boolean", "Only the failed jobs.")], required: ["repo", "runId"]),
                       capability: .rerun) { a in
                guard let repo = a.string("repo"), let id = a.string("runId") else { return .notAllowed("Give the repo and the run id.") }
                return await write { try await ci.rerun(repo: repo, run: id, failedOnly: a.bool("failedOnly") == true, by: a.caller.actor) }
            },
            ActionSpec(id: "run.cancel", title: "Cancel run", help: "Cancels a running workflow run.", kind: .change,
                       input: ActionSpec.args(["repo": Self.repo, "runId": Self.runId], required: ["repo", "runId"]), capability: .cancel) { a in
                guard let repo = a.string("repo"), let id = a.string("runId") else { return .notAllowed("Give the repo and the run id.") }
                return await write { try await ci.cancel(repo: repo, run: id, by: a.caller.actor) }
            },
            ActionSpec(id: "run.rerunJob", title: "Re-run job", help: "Runs one job of a run again.", kind: .change,
                       input: ActionSpec.args(["repo": Self.repo, "runId": Self.runId, "jobId": ("string", "The job id.")], required: ["repo", "runId", "jobId"]),
                       capability: .rerunJob) { a in
                guard let repo = a.string("repo"), let id = a.string("runId"), let job = a.string("jobId") else { return .notAllowed("Give the repo, the run id and the job id.") }
                return await write { try await ci.rerunJob(repo: repo, run: id, job: job, by: a.caller.actor) }
            },
            ActionSpec(id: "run.ignore", title: "Ignore run", help: "Hides a failed or stuck run from the status light, or shows it again.", kind: .change,
                       input: ActionSpec.args(["repo": Self.repo, "runId": Self.runId, "on": ("boolean", "False shows the run again. Default true.")], required: ["repo", "runId"])) { a in
                await link.run { d, done in
                    guard let repo = a.string("repo"), let r = d.grouped.first(where: { $0.0 == repo })?.1.first(where: { $0.id == a.string("runId") }) else {
                        done(.notAllowed("OverSire has no loaded run \(a.string("runId") ?? "") in \(a.string("repo") ?? "").")); return
                    }
                    let on = a.bool("on") ?? true
                    d.setIgnored([r], ignored: on)
                    let what = r.status == "completed" ? "the failure of run" : "the stuck run"
                    done(.ok(summary: on ? "OverSire ignores \(what) \(r.id)." : "Run \(r.id) counts again."))
                }
            },
            ActionSpec(id: "run.log", title: "Job log", help: "Reads the log of a job. Long logs give their last part.", kind: .read,
                       input: ActionSpec.args(["repo": Self.repo, "jobId": ("string", "The job id.")], required: ["repo", "jobId"]), capability: .logs) { a in
                guard let repo = a.string("repo"), let job = a.string("jobId") else { return .notAllowed("Give the repo and the job id.") }
                guard let log = await REPO_CLIENT.rawLog(repo, jobId: job) else { return .failed("The log of job \(job) is not available.") }
                let tail = log.count > Self.maxLog ? "…\n" + String(log.suffix(Self.maxLog)) : log
                return .ok(summary: tail)
            },
            ActionSpec(id: "repo.catalogRefresh", title: "Refresh the repo list",
                       help: "Fetches the repos of a GitHub owner again. A client app uses it for the repo picker.", kind: .change,
                       input: ActionSpec.args(["owner": ("string", "The owner login. Leave out to fetch the owner list and all repos.")])) { a in
                await link.run { d, done in
                    let catalog = d.repoCatalog
                    let owner = a.string("owner")
                    if let owner, !catalog.owners.contains(where: { $0.login == owner }) { done(.notAllowed("No owner \(owner).")); return }
                    final class Token { var observer: Any? }
                    let token = Token()
                    token.observer = NotificationCenter.default.addObserver(forName: RepoCatalog.changed, object: catalog, queue: .main) { _ in
                        guard !catalog.refreshing else { return }
                        token.observer.map(NotificationCenter.default.removeObserver)
                        token.observer = nil
                        let failed = catalog.owners.lazy.compactMap { o -> String? in
                            guard owner == nil || o.login == owner, case .failed(let m) = catalog.fetch(o.login) else { return nil }
                            return m
                        }.first
                        if owner == nil, catalog.authChecked, catalog.user == nil { done(.failed(lastFetchError ?? "The home has no GitHub login.")); return }
                        done(failed.map(ActionResult.failed) ?? .ok(summary: "Fetched the repos of \(owner ?? "all owners")."))
                    }
                    if let owner { catalog.refresh(owner: owner) } else { catalog.refreshAll() }
                }
            },
            ActionSpec(id: "pr.approve", title: "Approve PR", help: "Approves a pull request, with an optional review comment.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number, "body": ("string", "A review comment.")], required: ["repo", "number"]),
                       capability: .changeActions) { a in
                guard let repo = a.string("repo"), let n = a.int("number") else { return .notAllowed("Give the repo and the PR number.") }
                if let no = refuses(a, \.review, "review pull requests") { return no }
                return await after(await perform(.approve(a.string("body")), repo, n), "\(repo)#\(n) is approved.")
            },
            ActionSpec(id: "pr.merge", title: "Merge PR", help: "Merges a pull request: squash (default), merge or rebase.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number, "method": ("string", "squash, merge or rebase.")], required: ["repo", "number"]),
                       capability: .changeActions) { a in
                guard let repo = a.string("repo"), let n = a.int("number") else { return .notAllowed("Give the repo and the PR number.") }
                guard let m = MergeMethod(rawValue: a.string("method") ?? "squash") else { return .notAllowed("The method is squash, merge or rebase.") }
                if let no = refuses(a, \.merge, "merge pull requests") { return no }
                let loaded = await loaded(repo, n)
                if a.caller.actor.type == .agent, let key = loaded?.key, !PROJECTS_CFG.local(Self.identifier(key)).review.shipMerges {
                    return .notAllowed("This project does not let an agent merge. A person merges \(repo)#\(n) on GitHub.")
                }
                let err = await perform(.merge(m), repo, n)
                if err == nil { await record(.prMerged, loaded, repo: repo, by: a.caller.actor) }
                return await after(err, "\(repo)#\(n) is merged (\(m.rawValue)).")
            },
            ActionSpec(id: "pr.requestChanges", title: "Request changes", help: "Sends a review that asks for changes.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number, "body": ("string", "What to change.")], required: ["repo", "number", "body"]),
                       capability: .changeActions) { a in
                guard let repo = a.string("repo"), let n = a.int("number"), let body = a.string("body"), !body.isEmpty else { return .notAllowed("Give the repo, the PR number and the text.") }
                if let no = refuses(a, \.review, "review pull requests") { return no }
                return await after(await perform(.requestChanges(body), repo, n), "Changes are requested on \(repo)#\(n).")
            },
            ActionSpec(id: "pr.comment", title: "Comment on PR", help: "Adds a Markdown comment to a pull request.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number, "body": ("string", "The Markdown comment.")], required: ["repo", "number", "body"]),
                       capability: .changeActions) { a in
                guard let repo = a.string("repo"), let n = a.int("number"), let body = a.string("body"), !body.isEmpty else { return .notAllowed("Give the repo, the PR number and the text.") }
                if let no = refuses(a, \.comment, "comment on pull requests") { return no }
                return await after(await perform(.comment(body), repo, n), "Comment added to \(repo)#\(n).")
            },
            ActionSpec(id: "pr.close", title: "Close PR", help: "Closes a pull request without a merge.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number], required: ["repo", "number"]), capability: .changeActions) { a in
                guard let repo = a.string("repo"), let n = a.int("number") else { return .notAllowed("Give the repo and the PR number.") }
                if let no = refuses(a, \.close, "close pull requests") { return no }
                let loaded = await loaded(repo, n)
                let err = await perform(.close, repo, n)
                if err == nil { await record(.prClosed, loaded, repo: repo, by: a.caller.actor) }
                return await after(err, "\(repo)#\(n) is closed.")
            },
            ActionSpec(id: "pr.deleteBranch", title: "Delete branch", help: "Deletes the head branch of a merged or closed pull request on the code host.", kind: .outward,
                       input: ActionSpec.args(["repo": Self.repo, "number": Self.number], required: ["repo", "number"]), capability: .deleteBranch) { a in
                guard let repo = a.string("repo"), let n = a.int("number") else { return .notAllowed("Give the repo and the PR number.") }
                if let no = refuses(a, \.deleteBranch, "delete branches of pull requests") { return no }
                let pr = await link.main(nil) { d, done in done(d.prGrouped.first { $0.0 == repo }?.1.first { $0.number == n }) }
                guard let pr else { return .notAllowed("OverSire has no loaded PR \(repo)#\(n).") }
                guard pr.state.lowercased() != "open" else { return .notAllowed("\(repo)#\(n) is open. Merge or close it first.") }
                guard let h = REPO_CLIENT.branchHost(repo) else { return .notAllowed("The code host of \(repo) cannot delete branches.") }
                do { try await h.host.deleteBranch(h.ref, name: pr.headRefName) } catch { return .failed((error as? ProviderError).map(GitHubClient.hint) ?? error.localizedDescription) }
                return await after(nil, "Branch \(pr.headRefName) is deleted.")
            },
        ]
    }
}

extension RepoActions {
    /// A refusal when an agent has no right for the action. A person is not limited.
    func refuses(_ a: ActionArgs, _ right: KeyPath<AgentPRRights, Bool>, _ what: String) -> ActionResult? {
        guard a.caller.actor.type == .agent, !rights()[keyPath: right] else { return nil }
        return .notAllowed("Agents may not \(what). Turn it on in Settings › Agents › Pull requests.")
    }

    /// The project identifier of an item key: OVERSIRE-12 gives OVERSIRE.
    static func identifier(_ key: String) -> String { key.lastIndex(of: "-").map { String(key[..<$0]) } ?? key }

    /// A loaded PR and its item key.
    func loaded(_ repo: String, _ n: Int) async -> (pr: ChangeRequest, key: String?)? {
        await link.main(nil) { d, done in
            guard let p = d.prGrouped.first(where: { $0.0.caseInsensitiveCompare(repo) == .orderedSame })?.1.first(where: { $0.number == n }) else { done(nil); return }
            done((p, WorkstreamIndex.key(forPR: p, known: [], checkouts: d.workstreams.checkouts, repo: repo)))
        }
    }

    /// The event row of a PR write. The poll gives the same row later, so it is a repeat.
    func record(_ kind: Event.Kind, _ loaded: (pr: ChangeRequest, key: String?)?, repo: String, by: EventActor) async {
        guard let loaded else { return }
        await link.main(()) { d, done in
            d.projectStore.events.prActed(kind, repo: repo, loaded.pr, actor: by, item: loaded.key)
            done(())
        }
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
        case .merge(let m): args["method"] = .string(m.rawValue); return ("pr.merge", args)
        case .close: return ("pr.close", args)
        }
    }
}
