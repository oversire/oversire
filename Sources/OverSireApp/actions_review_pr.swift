import Foundation
import OverSireCore
import OverSireAssistant

// The pull request actions of review in pull request mode (OVERSIRE-615). The CLI pushes the branch.
// The source app opens, updates and merges the pull request through the code host.
struct ReviewPRActions {
    let link: ActionLink
    /// The code host of a repo (owner/name) that opens and updates pull requests.
    let host: @Sendable (String) -> (host: any ChangeOpening, ref: RepoRef)?
    /// The pull requests that a review lists.
    let prs: @Sendable (String) async -> [ReviewPR]

    init(link: ActionLink,
         host: @escaping @Sendable (String) -> (host: any ChangeOpening, ref: RepoRef)? = { REPO_CLIENT.changeHost($0) },
         prs: @escaping @Sendable (String) async -> [ReviewPR] = { key in
             await MainActor.run { REVIEWS.review(key, kind: .code)?.prs ?? [] }
         }) {
        self.link = link
        self.host = host
        self.prs = prs
    }

    private struct Context {
        var project: String
        var itemId: String
        var base: String?
        var tracked: Bool
        var reviewOption: String?
        var inReview: Bool
        var review: ProjectReviewSettings
    }

    var specs: [ActionSpec] {
        [open, merge]
    }

    /// Two commits are the same when one is a prefix of the other: a short sha matches its full sha.
    static func same(_ a: String?, _ b: String) -> Bool {
        guard let a, !a.isEmpty, !b.isEmpty else { return false }
        return a.hasPrefix(b) || b.hasPrefix(a)
    }

    private var open: ActionSpec {
        let link = link, host = host
        return ActionSpec(
            id: "review.openPR", title: "Open pull request",
            help: "Opens a ready pull request for a pushed branch, or updates the open one. Links the pull request to the item and sets the item to In review. "
                + "When the branch has no open PR but a merged one at headSha, returns that PR with the state merged and changes nothing. "
                + "Returns {repo, folder, number, url, branch, base, headSha, state}.",
            kind: .change,
            input: ActionSpec.args(["key": ("string", "The item key, for example OVERSIRE-12."), "remote": ("string", "The URL of the git remote."),
                                    "folder": ("string", "The repo folder in the group."), "branch": ("string", "The pushed head branch."),
                                    "base": ("string", "The base branch. Default: the base of the project setting, else the GitHub default."),
                                    "title": ("string", "The pull request title."), "body": ("string", "The pull request body in Markdown."),
                                    "headSha": ("string", "The commit at the tip of the branch.")],
                                   required: ["key", "remote", "branch", "title", "body", "headSha"])) { a in
                guard let key = a.string("key")?.uppercased(), let remote = a.string("remote"), let branch = a.string("branch"),
                      let title = a.string("title"), let body = a.string("body"), let sha = a.string("headSha") else {
                    return .notAllowed("Give the key, the remote, the branch, the title, the body and the head commit.")
                }
                let repo = WorkstreamIndex.repoName(remote: remote)
                guard !repo.isEmpty else { return .notAllowed("The remote \(remote) is not on GitHub.") }
                let folder = a.string("folder")
                let ctx: Context? = await link.main(nil) { d, done in
                    guard let f = d.projectStore.item(key: key) else { done(nil); return }
                    let ident = f.snap.summary.identifier
                    let local = PROJECTS_CFG.local(ident)
                    let review = f.snap.status(named: "review")
                    let own = repo.split(separator: "/").first.map(String.init) ?? ""
                    let tracked = local.github.contains { $0.caseInsensitiveCompare(repo) == .orderedSame || $0.caseInsensitiveCompare(own) == .orderedSame }
                    done(Context(project: ident, itemId: f.item.id, base: folder.flatMap { local.review.bases[$0] }.flatMap { $0.isEmpty ? nil : $0 },
                                 tracked: tracked, reviewOption: review?.id, inReview: review != nil && f.item.statusOptionId == review?.id, review: local.review))
                }
                guard let ctx else { return .notAllowed("OverSire has no loaded item \(key).") }
                guard ctx.tracked else { return .notAllowed("Add \(repo) in Project settings › Links › GitHub.") }
                guard let h = host(repo) else { return .notAllowed("The code host of \(repo) cannot open pull requests.") }
                let draft = ChangeDraft(head: branch, base: a.string("base") ?? ctx.base, title: title, body: body)
                let made: ChangeRequest, fresh: Bool
                do {
                    let all = try await h.host.changes(h.ref, head: branch)
                    if let found = all.first(where: { $0.state.uppercased() == "OPEN" }) {
                        made = try await h.host.update(h.ref, number: found.number, draft)
                        fresh = false
                    } else if let done = all.first(where: { $0.state.uppercased() == "MERGED" && Self.same($0.headSha, sha) }) {
                        // A merge stopped part way: this repo is merged at the pushed commit. A new PR would fail with "Validation Failed".
                        let pr = ReviewPR(repo: repo, folder: folder, number: done.number, url: done.url, branch: branch, base: done.baseRefName,
                                          headSha: sha, state: .merged)
                        guard let data = try? JSONValue.encoded(pr) else { return .failed("The pull request did not encode.") }
                        return .ok(summary: "PR #\(done.number) of \(repo) is merged already.", data: data)
                    } else {
                        made = try await h.host.open(h.ref, draft)
                        fresh = true
                    }
                } catch ProviderError.vendor(let code, let m) where code == "422" && m.localizedCaseInsensitiveContains("head") {
                    return .failed("Push \(branch) first.")
                } catch {
                    return .failed((error as? ProviderError).map { $0.message } ?? error.localizedDescription)
                }
                let pr = ReviewPR(repo: repo, folder: folder, number: made.number, url: made.url, branch: branch, base: made.baseRefName,
                                  headSha: sha, state: .open) // GitHub sets the head some seconds after the push: its answer can have the old one.
                return await link.run { d, done in
                    let store = d.projectStore
                    let actor = a.caller.actor
                    store.events.prActed(fresh ? .prOpened : .prUpdated, repo: repo, made, actor: actor, item: key)
                    let finish = {
                        guard let data = try? JSONValue.encoded(pr) else { done(.failed("The pull request did not encode.")); return }
                        done(.ok(summary: "PR #\(made.number) is open: \(made.url)", data: data))
                    }
                    let status = { [reviewOption = ctx.reviewOption] in
                        guard let o = reviewOption, !ctx.inReview else { finish(); return }
                        store.setStatus(itemId: ctx.itemId, optionId: o, by: actor) { _ in finish() }
                    }
                    guard fresh, let url = URL(string: made.url) else { status(); return }
                    store.addLink(itemId: ctx.itemId, url: url, title: "PR #\(made.number)", by: actor) { ok in
                        if ok {
                            store.events.action(.itemLinkAdded, item: key, project: ctx.project, verb: "link", "PR #\(made.number)",
                                                payload: ["url": .string(made.url), "title": .string("PR #\(made.number)")],
                                                actorType: actor.type, actor: actor.name, via: actor.via)
                        }
                        status()
                    }
                }
        }
    }

    private var merge: ActionSpec {
        let link = link, host = host, prs = prs
        return ActionSpec(
            id: "review.mergePR", title: "Merge pull request",
            help: "Merges the pull request of a review with the merge method of the project. The head commit must match `headSha`. "
                + "An agent merges only when the project lets land merge. Returns {key, merged, done, removed, kept}.",
            kind: .change,
            input: ActionSpec.args(["key": ("string", "The item key."), "repo": ("string", "The repo, owner/name."), "number": ("integer", "The PR number."),
                                    "method": ("string", "squash, merge or rebase. Default: the method of the project."),
                                    "headSha": ("string", "The commit that the review checked."), "branch": ("string", "The head branch. Default: the branch of the review."),
                                    "caller": ("object", "The session that merges: {session, paneKey, harnessSession}.")],
                                   required: ["key", "repo", "number", "headSha"])) { a in
                guard let key = a.string("key")?.uppercased(), let repo = a.string("repo"), let number = a.int("number"), let sha = a.string("headSha") else {
                    return .notAllowed("Give the key, the repo, the PR number and the head commit.")
                }
                if let m = a.string("method"), MergeMethod(rawValue: m) == nil { return .notAllowed("The method is squash, merge or rebase.") }
                let settings: ProjectReviewSettings? = await link.main(nil) { d, done in
                    done(d.projectStore.item(key: key).map { PROJECTS_CFG.local($0.snap.summary.identifier).review })
                }
                guard let settings else { return .notAllowed("OverSire has no loaded item \(key).") }
                if a.caller.actor.type == .agent, !settings.landMerges {
                    return .notAllowed("This project does not let an agent merge. A person merges PR #\(number) on GitHub.")
                }
                let method = a.string("method").flatMap(MergeMethod.init(rawValue:)) ?? settings.merge
                let listed = await prs(key).first { $0.repo == repo && $0.number == number }
                guard let branch = a.string("branch") ?? listed?.branch else { return .failed("OverSire does not know PR #\(number). Run oversire review ready first.") }
                guard let h = host(repo) else { return .notAllowed("The code host of \(repo) cannot merge pull requests.") }
                let current: ChangeRequest
                do {
                    guard let c = try await h.host.changes(h.ref, head: branch).first(where: { $0.number == number }) else {
                        return .failed("GitHub has no PR #\(number) in \(repo).")
                    }
                    current = c
                } catch {
                    return .failed((error as? ProviderError).map { $0.message } ?? error.localizedDescription)
                }
                guard current.state.uppercased() != "MERGED" else { return .failed("PR #\(number) of \(repo) is merged already.") }
                guard current.state.uppercased() == "OPEN" else { return .failed("PR #\(number) of \(repo) is \(current.state.lowercased()).") }
                guard let head = current.headSha, Self.same(head, sha) else {
                    let has = current.headSha.map { String($0.prefix(7)) } ?? "no commit"
                    return .failed("The PR head moved: GitHub has \(has), the review has \(sha.prefix(7)). Run oversire review ready again.")
                }
                do {
                    try await h.host.perform(.merge(method), on: ChangeRef(repo: h.ref, number: number, url: URL(string: current.url) ?? h.ref.url))
                } catch ProviderError.vendor(let code, let m) where ["405", "409", "422"].contains(code) {
                    return .failed("Refused: \(m)")
                } catch {
                    return .failed((error as? ProviderError).map { $0.message } ?? error.localizedDescription)
                }
                let caller = a["caller"].flatMap { try? MirrorCodec.value(MergeCaller.self, from: $0) }
                let pr = ReviewPR(repo: repo, folder: listed?.folder, number: number, url: current.url, branch: branch, base: current.baseRefName,
                                  headSha: head, state: .merged)
                let result: PRLandingResult? = await link.main(nil) { d, done in
                    d.projectStore.events.prActed(.prMerged, repo: repo, current, actor: a.caller.actor, item: key)
                    Task { @MainActor in done(await d.prLanding.landed(key: key, pr: pr, caller: caller)) }
                }
                let summary = "PR #\(number) of \(repo) is merged (\(method.rawValue))."
                guard let result, let data = try? JSONValue.encoded(result) else { return .ok(summary: summary) }
                return .ok(summary: summary, data: data)
        }
    }
}
