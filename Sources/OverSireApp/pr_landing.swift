import Foundation
import OverSireCore

// A merged pull request of a review in pull request mode (OVERSIRE-615). Only the owner app acts: it sets the item to Done
// and tells the daemon of the review, which removes the worktree group.

struct PRLandingResult: Codable, Equatable {
    var key: String
    /// All pull requests of the review are merged.
    var merged: Bool
    /// The item is Done.
    var done: Bool
    var removed: Bool
    /// Why the group stays.
    var kept: String?
}

@MainActor
final class PRLanding {
    /// The pull requests of one key, and what is left to do for them.
    private struct Landing {
        var prs: [ReviewPR]
        var machine: String?
        var caller: MergeCaller?
        var done = false
        var synced = false
        var update: PRUpdateResult?

        var allMerged: Bool { !prs.isEmpty && prs.allSatisfy { $0.state == .merged } }
        var finished: Bool { (!allMerged || done) && (machine == nil || synced) }
    }

    private let store: ProjectStore
    private let events: EventDesk
    private var landings: [String: Landing] = [:]
    private var busy = Set<String>()
    private var again = Set<String>()

    /// False for an app that is not the owner.
    var mayAct: () -> Bool = { false }
    var reviews: () -> [ReviewSummary] = { REVIEWS.rows }
    var source: (String) -> (any ReviewSource)? = { REVIEWS.source($0) }
    var host: (String) -> (host: any BranchDeleting, ref: RepoRef)? = { REPO_CLIENT.branchHost($0) }
    /// The item of a change that no review lists.
    var itemKey: (String, ChangeRequest) -> String?

    init(store: ProjectStore, events: EventDesk) {
        self.store = store
        self.events = events
        itemKey = { [events] repo, c in events.changeItem(repo, c) }
    }

    /// True while a landing is not finished. `reconcile` tries it again.
    var hasOpen: Bool { landings.values.contains { !$0.finished } }

    /// The changes of `repo` that left the open list as merged.
    func ended(_ changes: [ChangeRequest], repo: String) async {
        guard mayAct() else { return }
        for c in changes where c.state.uppercased() == "MERGED" {
            let listed = reviews().first { $0.kind == .code && ($0.prs ?? []).contains { $0.repo == repo && $0.number == c.number } }
            guard let key = listed?.key ?? fallbackKey(repo, c) else { continue }
            let pr = ReviewPR(repo: repo, number: c.number, url: c.url, branch: c.headRefName, base: c.baseRefName, headSha: c.headSha ?? "", state: .merged)
            _ = await landed(key: key, pr: pr, caller: nil)
        }
    }

    /// Reads each open pull request of a review in pull request mode again. This closes the gap after a restart.
    func reconcile() async {
        guard mayAct() else { return }
        for key in landings.filter({ !$0.value.finished }).keys.sorted() { _ = await settle(key) }
        for s in reviews() where s.kind == .code && s.mode == .pr {
            for pr in s.prs ?? [] where pr.state == .open {
                guard let h = host(pr.repo), let found = try? await h.host.changes(h.ref, head: pr.branch).first(where: { $0.number == pr.number }),
                      found.state.uppercased() == "MERGED" else { continue }
                var merged = pr
                merged.state = .merged
                _ = await landed(key: s.key, pr: merged, caller: nil)
            }
        }
    }

    /// `pr` merged. When all pull requests of `key` are merged, the item gets Done and the daemon removes the group.
    func landed(key: String, pr: ReviewPR, caller: MergeCaller?) async -> PRLandingResult {
        guard mayAct() else { return PRLandingResult(key: key, merged: false, done: false, removed: false) }
        var l = landings[key] ?? start(key)
        var pr = pr
        pr.state = .merged
        if let i = l.prs.firstIndex(where: { $0.repo == pr.repo && $0.number == pr.number }) {
            guard l.prs[i].state != .merged else { return await settle(key) }
            l.prs[i].state = .merged
        } else {
            l.prs.append(pr)
        }
        l.caller = caller ?? l.caller
        l.synced = false
        landings[key] = l
        return await settle(key)
    }

    private func start(_ key: String) -> Landing {
        let s = reviews().first { $0.key == key && $0.kind == .code }
        return Landing(prs: s?.prs ?? [], machine: s?.machine)
    }

    /// One run for each key at a time. A call during a run makes the run go again.
    private func settle(_ key: String) async -> PRLandingResult {
        guard !busy.contains(key) else { again.insert(key); return result(key) }
        busy.insert(key)
        defer { busy.remove(key) }
        repeat {
            again.remove(key)
            await finish(key)
        } while again.contains(key)
        return result(key)
    }

    private func finish(_ key: String) async {
        guard let l = landings[key] else { return }
        if l.allMerged, !l.done, let pr = l.prs.last(where: { $0.state == .merged }) { landings[key]?.done = await setDone(key, pr) }
        guard let l = landings[key], let machine = l.machine, !l.synced, let src = source(machine) else { return }
        let u = PRUpdate(prs: l.prs, cleanup: cleanup(key), caller: l.caller)
        do {
            let r = try await src.updatePR(key, u)
            landings[key]?.update = r
            // A PR that merged during the call needs a new update.
            if landings[key]?.prs == u.prs { landings[key]?.synced = true } else { again.insert(key) }
        } catch {
            log.warning("PR update of \(key, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func result(_ key: String) -> PRLandingResult {
        let l = landings[key]
        return PRLandingResult(key: key, merged: l?.allMerged ?? false, done: l?.done ?? false, removed: l?.update?.removed ?? false, kept: l?.update?.kept)
    }

    private func cleanup(_ key: String) -> Bool {
        store.item(key: key).map { PROJECTS_CFG.local($0.snap.summary.identifier).review.cleanup } ?? true
    }

    /// A change that no review lists counts only in a project with review in pull request mode.
    private func fallbackKey(_ repo: String, _ c: ChangeRequest) -> String? {
        guard let key = itemKey(repo, c), let f = store.item(key: key), PROJECTS_CFG.effectiveReview(f.snap.summary) == .pr else { return nil }
        return key
    }

    /// Writes the note and the status. The row `item.state_changed` has the actor system and the reason pr-merged.
    private func setDone(_ key: String, _ pr: ReviewPR) async -> Bool {
        guard let f = store.item(key: key), let done = f.snap.status(named: "done") else { return false }
        if f.snap.option(f.item.statusOptionId)?.category == .done { return true }
        let actor = EventActor(type: .system, name: "pr-landing")
        let store = store, events = events
        return await withCheckedContinuation { c in
            store.comment(itemId: f.item.id, body: "PR #\(pr.number) merged on GitHub.", by: actor) { _ in
                store.setStatusWithSubItems(itemId: f.item.id, optionId: done.id, by: actor, row: false) { ok in
                    if ok { events.prLanded(f.item, in: f.snap, to: done.id, repo: pr.repo, number: pr.number) }
                    c.resume(returning: ok)
                }
            }
        }
    }
}
