import Foundation
import OverSireAssistant
import OverSireCore

/// What the review setting needs from the disk of this Mac. Tests give their own.
struct ReviewFiles {
    var exists: (String) -> Bool
    /// The names of the folders in a folder.
    var children: (String) -> [String]
    /// The owner/name of the origin remote of a git folder. Empty when it has none.
    var repo: (String) -> String

    static let live = ReviewFiles(
        exists: { FileManager.default.fileExists(atPath: $0) },
        children: { dir in
            ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        },
        repo: { dir in
            WorkstreamIndex.runGit(["-C", dir, "config", "--get", "remote.origin.url"]).map(WorkstreamIndex.repoName(remote:)) ?? ""
        })

    /// The git repos of a workspace folder: the folder itself, or its sibling folders that are git repos.
    func repos(root: String, defaults: [String: String], bases: [String: String]) -> [ProjectReview.Repo] {
        let path = (root as NSString).expandingTildeInPath
        func make(_ dir: String, _ folder: String) -> ProjectReview.Repo {
            let name = repo(dir)
            let base = bases[folder].flatMap { $0.isEmpty ? nil : $0 }
            return ProjectReview.Repo(folder: folder, repo: name.isEmpty ? nil : name, base: base, githubDefault: defaults[name])
        }
        guard exists(path) else { return [] }
        if exists((path as NSString).appendingPathComponent(".git")) { return [make(path, (path as NSString).lastPathComponent)] }
        return children(path).compactMap { c in
            let dir = (path as NSString).appendingPathComponent(c)
            return exists((dir as NSString).appendingPathComponent(".git")) ? make(dir, c) : nil
        }
    }
}

extension ProjectsConfig {
    /// The review setting of a project, as the `project.review` call gives it. `githubDefaults`: owner/name → default branch.
    func review(of p: ProjectSummary, githubDefaults: [String: String] = [:], files: ReviewFiles = .live) -> ProjectReview {
        let s = local(p.identifier).review
        let root = orcaRoot(p)
        let found = ReviewModeDetect.detect(root: root, exists: files.exists)
        let effective: ProjectReview.Effective
        switch s.mode {
        case .local: effective = .local
        case .pr: effective = .pr
        case .auto: effective = found.mode.map { $0 == .pr ? .pr : .local } ?? .unknown
        }
        let repos = root.map { files.repos(root: $0, defaults: githubDefaults, bases: s.bases) } ?? []
        var r = ProjectReview(project: p.identifier, mode: s.mode, effective: effective, detected: found.reason, root: root, repos: repos,
                              merge: s.merge, shipMerges: s.shipMerges, cleanup: s.cleanup, line: "")
        r.line = ReviewLine.render(r)
        return r
    }
}

/// GitHub default branches by owner/name. Read once for each repo, then kept.
enum ReviewDefaults {
    private static let lock = NSLock()
    private static var known: [String: String] = [:]

    static var cached: [String: String] { lock.lock(); defer { lock.unlock() }; return known }

    /// The default branches of the repos of `r`, from the cache or from the host.
    static func read(_ r: ProjectReview, host: (String) -> (host: any ChangeOpening, ref: RepoRef)? = { REPO_CLIENT.changeHost($0) }) async -> [String: String] {
        for name in r.repos.compactMap(\.repo) where cached[name] == nil {
            guard let h = host(name), let branch = try? await h.host.defaultBranch(h.ref) else { continue }
            lock.lock(); known[name] = branch; lock.unlock()
        }
        return cached
    }
}

/// The "This session" review line of the ticket skill. The app renders it. The CLI prints it as it is.
enum ReviewLine {
    static func render(_ r: ProjectReview) -> String {
        switch r.effective {
        case .unknown: return "- Review: unknown. \(ReviewModeDetect.noRoot)"
        case .local: return "- Review: in OverSire. Ship merges locally. No push."
        case .pr:
            return "- Review: pull request. Base: \(bases(r)). Merge: \(mergeWord(r.merge)). Ship merges: \(r.shipMerges ? "yes" : "no")."
        }
    }

    static func mergeWord(_ m: MergeMethod) -> String {
        switch m {
        case .squash: return "squash"
        case .merge: return "merge commit"
        case .rebase: return "rebase"
        }
    }

    /// The base of one repo, or "oversire main, cli dev" for many.
    static func bases(_ r: ProjectReview) -> String {
        guard r.repos.count > 1 else { return r.repos.first.map(base) ?? "GitHub default" }
        return r.repos.map { "\($0.folder) \(base($0))" }.joined(separator: ", ")
    }

    static func base(_ r: ProjectReview.Repo) -> String { r.base ?? r.githubDefault ?? "GitHub default" }
}

/// The three steps of the card "What agents get".
enum ReviewFlow {
    static func steps(_ r: ProjectReview) -> [(title: String, text: String)] {
        guard r.effective == .pr else {
            return [("oversire review ready", "shows the diff in Work › Review. Nothing is pushed."),
                    ("ship", "runs oversire review merge after review. The bases stay local until you push."),
                    ("after the merge", "OverSire removes the worktree group.")]
        }
        let base = ReviewLine.bases(r), word = ReviewLine.mergeWord(r.merge)
        return [("oversire review ready", "pushes the branch, opens a ready PR into \(base), links the PR and the item, and sets the item to In review."),
                ("ship", r.shipMerges ? "runs review ready, waits for CI, fixes failed runs, then merges the PR with \(word)."
                                      : "runs review ready, waits for CI, fixes failed runs, then stops. A person merges."),
                ("after the merge", r.cleanup ? "OverSire sets the item to Done and removes the worktree." : "OverSire sets the item to Done.")]
    }
}

/// What a client page knows about the review setting of the home.
enum HomeReview: Equatable {
    case loading
    case loaded(ProjectReview)
    case failed(String)

    /// The state that an answer of `project.review` or `project.setReview` gives.
    static func from(_ r: ActionResult, home: String) -> HomeReview {
        switch r {
        case .ok(_, let data?, _):
            if let review = ProjectActions.review(from: data) { return .loaded(review) }
        case .failed(let m), .notAllowed(let m): return .failed(m)
        case .ok: break
        }
        return .failed("Update OverSire on \(home) to use this.")
    }
}

/// A change of the review setting. The `project.setReview` call and the settings page use it.
struct ReviewChange {
    var mode: ReviewModeChoice?
    /// Repo folder → base branch. An empty value clears the base.
    var bases: [String: String]?
    var merge: MergeMethod?
    var shipMerges: Bool?
    var cleanup: Bool?

    /// The args of `project.setReview`. Only the set keys.
    func args(project: String) -> [String: JSONValue] {
        var out: [String: JSONValue] = ["project": .string(project)]
        if let mode { out["mode"] = .string(mode.rawValue) }
        if let bases { out["bases"] = .object(bases.mapValues { JSONValue.string($0) }) }
        if let merge { out["merge"] = .string(merge.rawValue) }
        if let shipMerges { out["shipMerges"] = .bool(shipMerges) }
        if let cleanup { out["cleanup"] = .bool(cleanup) }
        return out
    }

    var isEmpty: Bool { mode == nil && bases == nil && merge == nil && shipMerges == nil && cleanup == nil }

    /// Applies the change. Gives the names of the fields that changed, for the event row.
    func apply(to s: inout ProjectReviewSettings) -> [String] {
        var out: [String] = []
        if let mode, mode != s.mode { s.mode = mode; out.append("reviewMode") }
        if let bases {
            var next = s.bases
            for (folder, base) in bases {
                let v = base.trimmingCharacters(in: .whitespacesAndNewlines)
                if v.isEmpty { next[folder] = nil } else { next[folder] = v }
            }
            if next != s.bases { s.bases = next; out.append("reviewBases") }
        }
        if let merge, merge != s.merge { s.merge = merge; out.append("reviewMerge") }
        if let shipMerges, shipMerges != s.shipMerges { s.shipMerges = shipMerges; out.append("reviewShipMerges") }
        if let cleanup, cleanup != s.cleanup { s.cleanup = cleanup; out.append("reviewCleanup") }
        return out
    }

    /// Saves the change in the config and writes the `project.settings_changed` row. Gives the changed fields.
    @discardableResult
    func save(project p: ProjectSummary, events: EventDesk, actor: EventActor) -> [String] {
        var l = PROJECTS_CFG.local(p.identifier)
        let fields = apply(to: &l.review)
        guard !fields.isEmpty else { return [] }
        PROJECTS_CFG.setLocal(p.identifier, l)
        saveConfig()
        ChangeBus.shared.post(.config())
        events.action(.projectSettingsChanged, item: nil, project: p.identifier, verb: "settings",
                      "Settings of \(p.identifier) changed: \(fields.joined(separator: ", "))",
                      payload: ["project": .string(p.identifier), "fields": .array(fields.map(JSONValue.string))],
                      actorType: actor.type, actor: actor.name, via: actor.via)
        return fields
    }
}
