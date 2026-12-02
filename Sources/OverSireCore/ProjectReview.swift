import Foundation

/// The data of the app call project.review and the args of project.setReview (app-call.json ProjectReview, OVERSIRE-615).
public struct ProjectReview: Codable, Hashable, Sendable {
    /// The setting of the project.
    public enum Choice: String, Codable, Hashable, Sendable, CaseIterable { case auto, local, pr }

    /// What applies to the folder of the call. `unknown`: the app cannot tell.
    public enum Effective: String, Codable, Hashable, Sendable { case local, pr, unknown }

    public struct Repo: Codable, Hashable, Sendable {
        public var folder: String
        /// owner/name.
        public var repo: String?
        /// The base branch of the setting. Nil: the GitHub default.
        public var base: String?
        public var githubDefault: String?

        public init(folder: String, repo: String? = nil, base: String? = nil, githubDefault: String? = nil) {
            self.folder = folder
            self.repo = repo
            self.base = base
            self.githubDefault = githubDefault
        }
    }

    public var project: String
    public var mode: Choice
    public var effective: Effective
    /// Why auto chose `effective`.
    public var detected: String
    public var root: String?
    public var repos: [Repo]
    public var merge: MergeMethod
    /// An agent may merge the pull request when CI passes.
    public var landMerges: Bool
    /// Remove the worktree group after the merge.
    public var cleanup: Bool
    /// The text of "This session" in the ticket skill. The app renders it and the CLI prints it as it is.
    public var line: String

    public init(project: String, mode: Choice, effective: Effective, detected: String, root: String? = nil, repos: [Repo] = [],
                merge: MergeMethod = .squash, landMerges: Bool = true, cleanup: Bool = true, line: String) {
        self.project = project
        self.mode = mode
        self.effective = effective
        self.detected = detected
        self.root = root
        self.repos = repos
        self.merge = merge
        self.landMerges = landMerges
        self.cleanup = cleanup
        self.line = line
    }
}
