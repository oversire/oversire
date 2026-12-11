import Foundation

/// The reviews of one machine (OVERSIRE-371). The daemon of the session machine keeps them.
/// A wrong state throws `ProviderError.vendor(code: "409", ...)`; an unknown key throws `.notFound`.
public protocol ReviewSource: Sendable {
    /// The machine of the daemon. Each call of a row goes to this machine.
    var machine: String { get }
    /// `kind` nil: code and plan. `fold` puts the code groups of the sub-items into the row of their parent.
    /// `merged` adds the merged reviews of local merges.
    func reviews(kind: ReviewKind?, fold: ReviewFold, merged: Bool) async throws -> ReviewsPage
    /// A folded parent has the files and the rounds of each part. A sub-item key gives its own detail.
    func review(_ key: String, kind: ReviewKind, fold: ReviewFold) async throws -> ReviewDetail
    /// `full`: ask for the whole file. The reply sets `full` only when the daemon sent it.
    func diff(_ key: String, repo: String, path: String, full: Bool) async throws -> FileDiff
    func addComment(_ key: String, _ d: CommentDraft) async throws -> ReviewComment
    /// 409: the comment is not pending.
    func editComment(_ key: String, id: String, _ e: CommentEdit) async throws
    func deleteComment(_ key: String, id: String, kind: ReviewKind) async throws
    func markViewed(_ key: String, _ m: ViewedMark) async throws
    /// All pending comments become one round.
    func submit(_ key: String, _ s: SubmitReview) async throws -> ReviewRound
    /// Withdraws the approval of a code review. 404: no approval. 409: merged.
    func unapprove(_ key: String) async throws
    /// A conflict gives `merged` false. A failed check throws 409.
    func merge(_ key: String, _ r: MergeRequest) async throws -> MergeResult
    /// The owner app gives the state of the pull requests of a review in pull request mode. 404 for an unknown key.
    func updatePR(_ key: String, _ u: PRUpdate) async throws -> PRUpdateResult
    /// The agent rebases the group and fixes the conflict.
    func fix(_ key: String) async throws -> ReviewRound
}

extension ReviewSource {
    public func reviews(kind: ReviewKind?) async throws -> ReviewsPage { try await reviews(kind: kind, fold: .off, merged: false) }
    public func review(_ key: String, kind: ReviewKind) async throws -> ReviewDetail { try await review(key, kind: kind, fold: .off) }
}
