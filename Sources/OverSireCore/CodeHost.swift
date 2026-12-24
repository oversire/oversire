import Foundation

// ─── Code host model ─────────────────────────────────────────────────────────

/// A pull request or a merge request.
public struct ChangeRequest: Codable, Hashable, Sendable {
    public struct Author: Codable, Hashable, Sendable {
        public let login: String
        public init(login: String) { self.login = login }
    }

    public struct Label: Codable, Hashable, Sendable {
        public let name: String
        public let color: String?
        public init(name: String, color: String?) {
            self.name = name
            self.color = color
        }
    }

    public let number: Int
    public let title: String
    public let state: String
    public let author: Author
    public let headRefName: String
    public let baseRefName: String
    public let url: String
    public let createdAt: String
    public let updatedAt: String
    public let reviewDecision: String?
    public let additions: Int
    public let deletions: Int
    public let isDraft: Bool
    public let labels: [Label]
    public let body: String?
    public var mine = false          // authored by the user; else a review request
    /// The last commit of the head branch, when the adapter knows it.
    public var headSha: String? = nil
    /// The merge commit of a merged change.
    public var mergeSha: String? = nil

    enum CodingKeys: String, CodingKey {
        case number, title, state, author, headRefName, baseRefName, url, createdAt, updatedAt
        case reviewDecision, additions, deletions, isDraft, labels, body, headSha, mergeSha
    }

    public init(number: Int, title: String, state: String, author: Author, headRefName: String, baseRefName: String,
                url: String, createdAt: String, updatedAt: String, reviewDecision: String?, additions: Int,
                deletions: Int, isDraft: Bool, labels: [Label], body: String?, mine: Bool = false) {
        self.number = number
        self.title = title
        self.state = state
        self.author = author
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.url = url
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.reviewDecision = reviewDecision
        self.additions = additions
        self.deletions = deletions
        self.isDraft = isDraft
        self.labels = labels
        self.body = body
        self.mine = mine
    }
}

public enum MergeMethod: String, Codable, Sendable, CaseIterable {
    case merge, rebase, squash
}

public enum ChangeAction: Hashable, Sendable, CustomStringConvertible {
    case approve(String?)
    case requestChanges(String)
    case comment(String)
    case merge(MergeMethod, headSha: String? = nil)
    case close

    public var description: String {
        switch self {
        case .approve: return "approve"
        case .requestChanges: return "request-changes"
        case .comment: return "comment"
        case .merge(let m, _): return "merge(\(m.rawValue))"
        case .close: return "close"
        }
    }
}

// JSON: {"type": "merge", "method": "squash"}, {"type": "approve", "body": "LGTM"}.
extension ChangeAction: Codable {
    private enum CodingKeys: String, CodingKey { case type, body, method, headSha }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "approve": self = .approve(try c.decodeIfPresent(String.self, forKey: .body))
        case "request-changes": self = .requestChanges(try c.decode(String.self, forKey: .body))
        case "comment": self = .comment(try c.decode(String.self, forKey: .body))
        case "merge": self = .merge(try c.decode(MergeMethod.self, forKey: .method), headSha: try c.decodeIfPresent(String.self, forKey: .headSha))
        case "close": self = .close
        case let t: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown change action \(t)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .approve(let b):
            try c.encode("approve", forKey: .type)
            try c.encodeIfPresent(b, forKey: .body)
        case .requestChanges(let b):
            try c.encode("request-changes", forKey: .type)
            try c.encode(b, forKey: .body)
        case .comment(let b):
            try c.encode("comment", forKey: .type)
            try c.encode(b, forKey: .body)
        case .merge(let m, let sha):
            try c.encode("merge", forKey: .type)
            try c.encode(m, forKey: .method)
            try c.encodeIfPresent(sha, forKey: .headSha)
        case .close:
            try c.encode("close", forKey: .type)
        }
    }
}

/// Which change requests to list.
public struct ChangeFilter: Hashable, Sendable {
    public var mine: Bool
    public var reviewRequested: Bool
    public var includeDrafts: Bool
    public var limit: Int

    public init(mine: Bool = true, reviewRequested: Bool = true, includeDrafts: Bool = true, limit: Int = 50) {
        self.mine = mine
        self.reviewRequested = reviewRequested
        self.includeDrafts = includeDrafts
        self.limit = limit
    }
}

public struct Repo: Codable, Hashable, Sendable {
    public let ref: RepoRef
    public let isPrivate: Bool

    public init(ref: RepoRef, isPrivate: Bool) {
        self.ref = ref
        self.isPrivate = isPrivate
    }
}

/// A code host account: one GitHub owner, one GitLab group.
public protocol CodeHost: Provider {
    /// The repos that the account owns, without archived repos.
    func repos() async throws -> [Repo]
    func changes(_ r: RepoRef, _ f: ChangeFilter) async throws -> [ChangeRequest]
    func perform(_ a: ChangeAction, on c: ChangeRef) async throws
    func commitMessage(_ r: RepoRef, sha: String) async throws -> String
}

/// Cleans up the branches of finished work.
public protocol BranchDeleting: CodeHost {
    /// All changes with the head `branch` in the repo: open, merged and closed, newest first.
    func changes(_ r: RepoRef, head branch: String) async throws -> [ChangeRequest]
    /// Deletes a branch. A branch that is not there is no error.
    func deleteBranch(_ r: RepoRef, name: String) async throws
}

/// What a new change request needs.
public struct ChangeDraft: Codable, Sendable, Equatable {
    public var head: String
    /// Nil: the default branch of the repo.
    public var base: String?
    public var title: String
    public var body: String

    public init(head: String, base: String? = nil, title: String, body: String) {
        self.head = head
        self.base = base
        self.title = title
        self.body = body
    }
}

/// Opens and updates change requests. A change opens ready, never as a draft.
public protocol ChangeOpening: BranchDeleting {
    func open(_ r: RepoRef, _ d: ChangeDraft) async throws -> ChangeRequest
    /// Sets the title, the body and the base (when set). A draft becomes ready.
    func update(_ r: RepoRef, number: Int, _ d: ChangeDraft) async throws -> ChangeRequest
    func defaultBranch(_ r: RepoRef) async throws -> String
}

/// Finds change requests of the account by text.
public protocol ChangeSearching: CodeHost {
    /// Best match first, up to limit. Open, merged and closed changes. An empty query gives no changes.
    func search(_ query: String, limit: Int) async throws -> [ChangeRequest]
}

/// Lists the people with access to a repo.
public protocol CollaboratorListing: CodeHost {
    func collaborators(_ repo: RepoRef) async throws -> [PersonRef]
}

/// The status checks of a commit that are not CI runs of this host, for example Vercel. Read only.
public protocol CommitChecking: CodeHost {
    func checks(_ r: RepoRef, sha: String) async throws -> [CICheck]
}

/// One file of a change request, with the unified patch of the file.
public struct ChangeFile: Codable, Hashable, Sendable {
    public var path: String
    public var oldPath: String?
    public var status: FileStatus
    public var added: Int
    public var removed: Int
    public var binary: Bool
    /// Nil: the host left out the patch (a binary file or a large file).
    public var patch: String?

    public init(path: String, oldPath: String? = nil, status: FileStatus, added: Int, removed: Int, binary: Bool = false, patch: String? = nil) {
        self.path = path
        self.oldPath = oldPath
        self.status = status
        self.added = added
        self.removed = removed
        self.binary = binary
        self.patch = patch
    }
}

/// Reads the files and the patches of a change request, also after the merge.
public protocol ChangeFilesReading: CodeHost {
    /// All files of the change. Throws `ProviderError.notFound`, `.unauthorized`, `.rateLimited` or `.vendor`.
    func files(_ c: ChangeRef) async throws -> [ChangeFile]
}
