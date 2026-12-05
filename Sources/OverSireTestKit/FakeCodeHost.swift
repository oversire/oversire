import Foundation
import OverSireCore

/// An in-memory code host with one repo "fake/app" and one open change.
public final class FakeCodeHost: ChangeOpening, ChangeFilesReading, @unchecked Sendable {
    public let base: FakeProvider
    public var id: ProviderID { base.id }
    public var account: AccountID { base.account }
    public var capabilities: Set<Capability> { base.capabilities }
    public var pollPolicy: PollPolicy { base.pollPolicy }

    private var repoList: [Repo] = []
    private var changeList: [RepoRef: [ChangeRequest]] = [:]
    private var done: [(ChangeAction, ChangeRef)] = []
    private var gone: [String] = []
    private var openedDrafts: [ChangeDraft] = []
    private var updatedDrafts: [(number: Int, draft: ChangeDraft)] = []

    public init(account: String = "fake", capabilities: Set<Capability> = [.changeActions, .deleteBranch, .openChange, .changeFiles]) {
        base = FakeProvider(id: "fake-code", account: account, capabilities: capabilities)
        let repo = RepoRef(account: base.account, path: "fake/app", url: URL(string: "https://code.fake/fake/app")!)
        repoList = [Repo(ref: repo, isPrivate: false)]
        changeList[repo] = [ChangeRequest(number: 1, title: "Add the fake", state: "OPEN", author: .init(login: "me"), headRefName: "FAKE-1",
                                          baseRefName: "main", url: "https://code.fake/fake/app/pull/1", createdAt: "2026-10-01T10:00:00Z",
                                          updatedAt: "2026-10-01T10:00:00Z", reviewDecision: nil, additions: 3, deletions: 1,
                                          isDraft: false, labels: [], body: nil, mine: true)]
    }

    public var repo: RepoRef { repoList[0].ref }
    public var performed: [(ChangeAction, ChangeRef)] { (try? base.locked { done }) ?? [] }
    /// The deleted branches, as "owner/name:branch".
    public var deletedBranches: [String] { base.lockedValue { gone } }

    /// The drafts that `open` got, in order.
    public var opened: [ChangeDraft] { base.lockedValue { openedDrafts } }
    /// The calls of `update`, in order.
    public var updated: [(number: Int, draft: ChangeDraft)] { base.lockedValue { updatedDrafts } }
    /// The default branch that `defaultBranch` gives.
    public var defaultBranchName = "main"
    /// The files that `files` gives, by change number.
    public var changeFiles: [Int: [ChangeFile]] = [
        1: [ChangeFile(path: "Sources/Fake.swift", status: .modified, added: 3, removed: 1,
                       patch: "@@ -1,2 +1,4 @@\n let a = 1\n-let b = 2\n+let b = 3\n+let c = 4\n")],
    ]

    public func probe() async throws -> Identity { try await base.probe() }
    public func poll(since: Cursor?) async throws -> EventPage { try await base.poll(since: since) }

    public func repos() async throws -> [Repo] { try base.locked { repoList } }

    public func changes(_ r: RepoRef, _ f: ChangeFilter) async throws -> [ChangeRequest] {
        try base.locked {
            Array((changeList[r] ?? []).filter { (f.includeDrafts || !$0.isDraft) && $0.state == "OPEN" }.prefix(f.limit))
        }
    }

    public func changes(_ r: RepoRef, head branch: String) async throws -> [ChangeRequest] {
        try base.locked { (changeList[r] ?? []).filter { $0.headRefName == branch }.reversed() }
    }

    public func deleteBranch(_ r: RepoRef, name: String) async throws {
        guard capabilities.contains(.deleteBranch) else { throw ProviderError.unsupported(.deleteBranch) }
        try base.locked { gone.append(r.path + ":" + name) }
    }

    public func open(_ r: RepoRef, _ d: ChangeDraft) async throws -> ChangeRequest {
        guard capabilities.contains(.openChange) else { throw ProviderError.unsupported(.openChange) }
        return try base.locked {
            guard changeList[r] != nil else { throw ProviderError.notFound }
            openedDrafts.append(d)
            let n = (changeList[r] ?? []).map(\.number).max().map { $0 + 1 } ?? 1
            var c = ChangeRequest(number: n, title: d.title, state: "OPEN", author: .init(login: "me"), headRefName: d.head,
                                  baseRefName: d.base ?? defaultBranchName, url: "\(r.url.absoluteString)/pull/\(n)",
                                  createdAt: "2026-10-01T10:00:00Z", updatedAt: "2026-10-01T10:00:00Z", reviewDecision: nil, additions: 0,
                                  deletions: 0, isDraft: false, labels: [], body: d.body, mine: true)
            c.headSha = "fake\(n)"
            changeList[r, default: []].append(c)
            return c
        }
    }

    public func update(_ r: RepoRef, number: Int, _ d: ChangeDraft) async throws -> ChangeRequest {
        guard capabilities.contains(.openChange) else { throw ProviderError.unsupported(.openChange) }
        return try base.locked {
            guard let at = changeList[r]?.firstIndex(where: { $0.number == number }) else { throw ProviderError.notFound }
            updatedDrafts.append((number, d))
            let o = changeList[r]![at]
            var c = ChangeRequest(number: o.number, title: d.title, state: o.state, author: o.author, headRefName: o.headRefName,
                                  baseRefName: d.base ?? o.baseRefName, url: o.url, createdAt: o.createdAt, updatedAt: o.updatedAt,
                                  reviewDecision: o.reviewDecision, additions: o.additions, deletions: o.deletions, isDraft: false,
                                  labels: o.labels, body: d.body, mine: o.mine)
            c.headSha = o.headSha
            changeList[r]![at] = c
            return c
        }
    }

    public func defaultBranch(_ r: RepoRef) async throws -> String { try base.locked { defaultBranchName } }

    public func perform(_ a: ChangeAction, on c: ChangeRef) async throws {
        guard capabilities.contains(.changeActions) else { throw ProviderError.unsupported(.changeActions) }
        try base.locked {
            guard let at = changeList[c.repo]?.firstIndex(where: { $0.number == c.number }) else { throw ProviderError.notFound }
            done.append((a, c))
            let o = changeList[c.repo]![at]
            let state: String
            switch a {
            case .merge: state = "MERGED"
            case .close: state = "CLOSED"
            default: state = o.state
            }
            var n = ChangeRequest(number: o.number, title: o.title, state: state, author: o.author, headRefName: o.headRefName,
                                  baseRefName: o.baseRefName, url: o.url, createdAt: o.createdAt, updatedAt: o.updatedAt,
                                  reviewDecision: a == .approve(nil) ? "APPROVED" : o.reviewDecision, additions: o.additions,
                                  deletions: o.deletions, isDraft: o.isDraft, labels: o.labels, body: o.body, mine: o.mine)
            n.headSha = o.headSha
            changeList[c.repo]![at] = n
            base.emit(.change, a.description, .change(c), title: o.title)
        }
    }

    public func files(_ c: ChangeRef) async throws -> [ChangeFile] {
        guard capabilities.contains(.changeFiles) else { throw ProviderError.unsupported(.changeFiles) }
        return try base.locked {
            guard changeList[c.repo]?.contains(where: { $0.number == c.number }) == true else { throw ProviderError.notFound }
            return changeFiles[c.number] ?? []
        }
    }

    public func commitMessage(_ r: RepoRef, sha: String) async throws -> String {
        try base.locked {
            guard repoList.contains(where: { $0.ref.path == r.path }) else { throw ProviderError.notFound }
            return "Commit \(sha.prefix(7))"
        }
    }
}
