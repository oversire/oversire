import Foundation
import GitHubKit
import OverSireCore

/// One GitHub owner (a user or an org). `repos` limits the poll. Empty polls nothing.
public final class GitHubCodeHost: ChangeOpening, ChangeSearching, ChangeFilesReading, CollaboratorListing, CommitChecking, RateReporting, @unchecked Sendable {
    public let id: ProviderID = .github
    public let account: AccountID
    public let repoPaths: [String]
    public var capabilities: Set<Capability> { [.changeActions, .deleteBranch, .openChange, .changeSearch, .collaborators, .commitChecks, .changeFiles] }
    public var pollPolicy: PollPolicy { PollPolicy(minInterval: .seconds(15), requestsPerHour: 5000) }

    let client: GitHubClient
    private let lock = NSLock()
    private var lastChanges: [String: (etag: String, filter: ChangeFilter, out: [ChangeRequest], at: Date)] = [:]
    private var viewer: String?
    private let now: @Sendable () -> Date

    public init(owner: String, repos: [String] = [], client: GitHubClient, now: @escaping @Sendable () -> Date = Date.init) {
        account = AccountID(provider: .github, id: owner)
        repoPaths = repos
        self.client = client
        self.now = now
    }

    public func repoRef(_ path: String) -> RepoRef {
        RepoRef(account: account, path: path, url: URL(string: "https://github.com/\(path)")!)
    }

    public func probe() async throws -> Identity { try await client.identity() }

    public func budget() async throws -> RateBudget { try await client.budget() }

    // MARK: CodeHost

    static let reposQuery = """
        query($login: String!, $after: String) { repositoryOwner(login: $login) {
          repositories(first: 100, after: $after, ownerAffiliations: OWNER, isArchived: false) {
            nodes { nameWithOwner isPrivate } pageInfo { hasNextPage endCursor } } } }
        """

    public func repos() async throws -> [Repo] {
        var out: [Repo] = []
        var after: String?
        for _ in 0..<20 {
            var vars: [String: Any] = ["login": account.id]
            if let after { vars["after"] = after }
            let data = try await client.graphQL(Self.reposQuery, vars)
            guard let page = (data["repositoryOwner"] as? [String: Any])?["repositories"] as? [String: Any] else {
                throw ProviderError.notFound
            }
            for n in page["nodes"] as? [[String: Any]] ?? [] {
                guard let path = n["nameWithOwner"] as? String else { continue }
                out.append(Repo(ref: repoRef(path), isPrivate: n["isPrivate"] as? Bool ?? false))
            }
            let info = page["pageInfo"] as? [String: Any]
            guard info?["hasNextPage"] as? Bool == true, let next = info?["endCursor"] as? String else { break }
            after = next
        }
        return out.sorted { $0.ref.path.localizedCaseInsensitiveCompare($1.ref.path) == .orderedAscending }
    }

    static let changesQuery = """
        query($q: String!, $n: Int!) { viewer { login } search(query: $q, type: ISSUE, first: $n) { nodes { ... on PullRequest {
          number title state author { login } headRefName headRefOid baseRefName url createdAt updatedAt reviewDecision
          additions deletions isDraft labels(first: 20) { nodes { name color } } body } } } }
        """

    /// The search index lags behind the REST list. A PR younger than this can be missing from the search.
    static let searchLag: TimeInterval = 600

    /// Review requests first, then own PRs. Own PRs link runs to items.
    /// GraphQL has no ETag. A free 304 on the open PR list keeps the last result for up to 10 minutes.
    /// Reviews and checks do not change that list, so the age limit catches them.
    /// The search lags, so the REST list adds the new PRs that it lacks. A result with such a PR is not kept.
    public func changes(_ r: RepoRef, _ f: ChangeFilter) async throws -> [ChangeRequest] {
        let last = lock.withLock { lastChanges[r.path] }
        let gate = try? await client.api("GET", "repos/\(r.path)/pulls?state=open&per_page=100", etag: last?.etag)
        if gate?.status == 304, let last, last.filter == f, now().timeIntervalSince(last.at) < Self.searchLag { return last.out }
        var out: [ChangeRequest] = []
        if f.reviewRequested { out += try await search(r, "review-requested:@me", f) }
        if f.mine {
            for var p in try await search(r, "author:@me", f) where !out.contains(where: { $0.number == p.number }) {
                p.mine = true
                out.append(p)
            }
        }
        var young = false
        if let gate, gate.status != 304, f.mine || f.reviewRequested,
           let rows = (try? JSONSerialization.jsonObject(with: gate.body)) as? [[String: Any]] {
            if let login = lock.withLock({ viewer }) {
                let add = Self.unseen(rows, in: out, login: login, f)
                out += add
                young = add.contains(where: isYoung)
            } else {
                young = rows.compactMap(Self.restChange).contains { p in
                    !out.contains(where: { $0.number == p.number }) && (f.includeDrafts || !p.isDraft) && isYoung(p)
                }
            }
        }
        if young {
            lock.withLock { lastChanges[r.path] = nil }
        } else if let gate, let etag = gate.etag ?? (gate.status == 304 ? last?.etag : nil) {
            let at = now()
            lock.withLock { lastChanges[r.path] = (etag, f, out, at) }
        }
        return out
    }

    private func isYoung(_ c: ChangeRequest) -> Bool {
        guard let created = parseISO(c.createdAt) else { return false }
        return now().timeIntervalSince(created) < Self.searchLag
    }

    /// The open PRs of the REST list that `out` lacks and that the filter wants.
    static func unseen(_ rows: [[String: Any]], in out: [ChangeRequest], login: String, _ f: ChangeFilter) -> [ChangeRequest] {
        rows.compactMap { row -> ChangeRequest? in
            guard var p = restChange(row), p.state == "OPEN", !out.contains(where: { $0.number == p.number }),
                  f.includeDrafts || !p.isDraft else { return nil }
            let own = (row["user"] as? [String: Any])?["login"] as? String == login
            let requested = (row["requested_reviewers"] as? [[String: Any]] ?? []).contains { $0["login"] as? String == login }
            guard (f.mine && own) || (f.reviewRequested && requested) else { return nil }
            p.mine = own
            return p
        }
    }

    private func search(_ r: RepoRef, _ who: String, _ f: ChangeFilter) async throws -> [ChangeRequest] {
        let q = "repo:\(r.path) is:pr is:open \(who)" + (f.includeDrafts ? "" : " draft:false")
        let data = try await client.graphQL(Self.changesQuery, ["q": q, "n": min(100, max(1, f.limit))])
        if let login = (data["viewer"] as? [String: Any])?["login"] as? String { lock.withLock { viewer = login } }
        let nodes = (data["search"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? []
        return nodes.compactMap(Self.change)
    }

    static func change(_ n: [String: Any]) -> ChangeRequest? {
        guard let number = n["number"] as? Int, let title = n["title"] as? String else { return nil }
        let labels = ((n["labels"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? []).compactMap { l in
            (l["name"] as? String).map { ChangeRequest.Label(name: $0, color: l["color"] as? String) }
        }
        var c = ChangeRequest(number: number, title: title, state: n["state"] as? String ?? "OPEN",
                             author: .init(login: (n["author"] as? [String: Any])?["login"] as? String ?? "ghost"),
                             headRefName: n["headRefName"] as? String ?? "", baseRefName: n["baseRefName"] as? String ?? "",
                             url: n["url"] as? String ?? "", createdAt: n["createdAt"] as? String ?? "",
                             updatedAt: n["updatedAt"] as? String ?? "", reviewDecision: n["reviewDecision"] as? String,
                             additions: n["additions"] as? Int ?? 0, deletions: n["deletions"] as? Int ?? 0,
                             isDraft: n["isDraft"] as? Bool ?? false, labels: labels, body: n["body"] as? String)
        c.headSha = n["headRefOid"] as? String
        return c
    }

    // MARK: CommitChecking

    /// The check runs of other apps and the commit statuses. The runs of GitHub Actions are in the CI runs.
    public func checks(_ r: RepoRef, sha: String) async throws -> [CICheck] {
        guard let runs = try await client.json("GET", "repos/\(r.path)/commits/\(sha)/check-runs?per_page=100") as? [String: Any],
              let statuses = try await client.json("GET", "repos/\(r.path)/commits/\(sha)/status") as? [String: Any] else {
            throw ProviderError.decoding("no checks in the answer")
        }
        let fromRuns = (runs["check_runs"] as? [[String: Any]] ?? []).compactMap(Self.checkRun)
        let fromStatuses = (statuses["statuses"] as? [[String: Any]] ?? []).compactMap(Self.status)
        return fromRuns + fromStatuses
    }

    static func checkRun(_ c: [String: Any]) -> CICheck? {
        guard let name = c["name"] as? String else { return nil }
        let app = (c["app"] as? [String: Any])?["slug"] as? String
        if app == "github-actions" { return nil }
        let conclusion = c["conclusion"] as? String
        let state: CICheckState
        switch c["status"] as? String {
        case "completed":
            switch conclusion {
            case "success": state = .success
            case "failure", "timed_out", "action_required", "startup_failure": state = .failure
            case "cancelled": state = .cancelled
            case "skipped": state = .skipped
            default: state = .neutral
            }
        case "in_progress": state = .running
        default: state = .pending
        }
        return CICheck(name: name, app: app, kind: .checkRun, state: state, conclusion: conclusion, url: c["html_url"] as? String,
                       startedAt: c["started_at"] as? String, completedAt: c["completed_at"] as? String)
    }

    static func status(_ c: [String: Any]) -> CICheck? {
        guard let name = c["context"] as? String else { return nil }
        let raw = c["state"] as? String
        let state: CICheckState
        switch raw {
        case "success": state = .success
        case "failure", "error": state = .failure
        default: state = .pending
        }
        let done = state != .pending
        return CICheck(name: name, kind: .status, state: state, conclusion: done ? raw : nil, url: c["target_url"] as? String,
                       startedAt: c["created_at"] as? String, completedAt: done ? c["updated_at"] as? String : nil)
    }

    public func changes(_ r: RepoRef, head branch: String) async throws -> [ChangeRequest] {
        let owner = r.path.split(separator: "/").first.map(String.init) ?? ""
        let q = "head=" + (owner + ":" + branch).addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~")))!
        let list = try await client.json("GET", "repos/\(r.path)/pulls?state=all&per_page=20&\(q)") as? [[String: Any]] ?? []
        return list.compactMap(Self.restChange)
    }

    /// A pull of the REST API. State is OPEN, MERGED or CLOSED, as in GraphQL.
    static func restChange(_ p: [String: Any]) -> ChangeRequest? {
        guard let number = p["number"] as? Int, let title = p["title"] as? String else { return nil }
        let state = p["merged_at"] is String ? "MERGED" : (p["state"] as? String == "open" ? "OPEN" : "CLOSED")
        var c = ChangeRequest(number: number, title: title, state: state,
                             author: .init(login: (p["user"] as? [String: Any])?["login"] as? String ?? "ghost"),
                             headRefName: (p["head"] as? [String: Any])?["ref"] as? String ?? "",
                             baseRefName: (p["base"] as? [String: Any])?["ref"] as? String ?? "",
                             url: p["html_url"] as? String ?? "", createdAt: p["created_at"] as? String ?? "",
                             updatedAt: p["updated_at"] as? String ?? "", reviewDecision: nil, additions: 0, deletions: 0,
                             isDraft: p["draft"] as? Bool ?? false, labels: [], body: p["body"] as? String)
        c.headSha = (p["head"] as? [String: Any])?["sha"] as? String
        if state == "MERGED" { c.mergeSha = p["merge_commit_sha"] as? String }
        return c
    }

    public func deleteBranch(_ r: RepoRef, name: String) async throws {
        do {
            _ = try await client.json("DELETE", "repos/\(r.path)/git/refs/heads/\(name)")
        } catch ProviderError.notFound {
        } catch ProviderError.vendor(let code, let message) where code == "422" || message.contains("Reference does not exist") {
        }
    }

    // MARK: ChangeOpening

    /// Opens a ready PR. If one is open for the head already, GitHub answers 422 and this updates that PR.
    public func open(_ r: RepoRef, _ d: ChangeDraft) async throws -> ChangeRequest {
        let base: String
        if let b = d.base { base = b } else { base = try await defaultBranch(r) }
        do {
            let o = try await client.json("POST", "repos/\(r.path)/pulls",
                                          body: ["head": d.head, "base": base, "title": d.title, "body": d.body, "draft": false])
            guard let p = o as? [String: Any], let c = Self.restChange(p) else { throw ProviderError.decoding("no pull request in the answer") }
            return c
        } catch ProviderError.vendor(let code, let message) where code == "422" && message.contains("already exists") {
            guard let open = try await changes(r, head: d.head).first(where: { $0.state == "OPEN" }) else {
                throw ProviderError.vendor(code: code, message: message)
            }
            return try await update(r, number: open.number, d)
        }
    }

    public func update(_ r: RepoRef, number: Int, _ d: ChangeDraft) async throws -> ChangeRequest {
        var body: [String: Any] = ["title": d.title, "body": d.body]
        if let base = d.base { body["base"] = base }
        let o = try await client.json("PATCH", "repos/\(r.path)/pulls/\(number)", body: body)
        guard let p = o as? [String: Any], let c = Self.restChange(p) else { throw ProviderError.decoding("no pull request in the answer") }
        guard c.isDraft else { return c }
        guard let node = p["node_id"] as? String else { throw ProviderError.decoding("no node id in the answer") }
        _ = try await client.graphQL(Self.readyMutation, ["id": node])
        var ready = ChangeRequest(number: c.number, title: c.title, state: c.state, author: c.author, headRefName: c.headRefName,
                                  baseRefName: c.baseRefName, url: c.url, createdAt: c.createdAt, updatedAt: c.updatedAt,
                                  reviewDecision: c.reviewDecision, additions: c.additions, deletions: c.deletions, isDraft: false,
                                  labels: c.labels, body: c.body)
        ready.headSha = c.headSha
        return ready
    }

    static let readyMutation = """
        mutation($id: ID!) { markPullRequestReadyForReview(input: { pullRequestId: $id }) { pullRequest { number } } }
        """

    public func defaultBranch(_ r: RepoRef) async throws -> String {
        guard let o = try await client.json("GET", "repos/\(r.path)") as? [String: Any], let b = o["default_branch"] as? String, !b.isEmpty else {
            throw ProviderError.decoding("no default branch in the answer")
        }
        return b
    }

    public func perform(_ a: ChangeAction, on c: ChangeRef) async throws {
        let (method, path, body) = Self.request(a, on: c)
        _ = try await client.json(method, path, body: body)
    }

    /// The REST call for one action.
    static func request(_ a: ChangeAction, on c: ChangeRef) -> (method: String, path: String, body: [String: Any]) {
        let pr = "repos/\(c.repo.path)/pulls/\(c.number)"
        switch a {
        case .approve(let b):
            var body: [String: Any] = ["event": "APPROVE"]
            if let b, !b.isEmpty { body["body"] = b }
            return ("POST", pr + "/reviews", body)
        case .requestChanges(let b): return ("POST", pr + "/reviews", ["event": "REQUEST_CHANGES", "body": b])
        case .comment(let b): return ("POST", "repos/\(c.repo.path)/issues/\(c.number)/comments", ["body": b])
        case .merge(let m, _): return ("PUT", pr + "/merge", ["merge_method": m.rawValue])
        case .close: return ("PATCH", pr, ["state": "closed"])
        }
    }

    // MARK: ChangeFilesReading

    static let filesPerPage = 100
    /// GitHub gives at most 3000 files for a pull request.
    static let filesMaxPages = 30

    public func files(_ c: ChangeRef) async throws -> [ChangeFile] {
        var out: [ChangeFile] = []
        for page in 1...Self.filesMaxPages {
            let path = "repos/\(c.repo.path)/pulls/\(c.number)/files?per_page=\(Self.filesPerPage)&page=\(page)"
            guard let rows = try await client.json("GET", path) as? [[String: Any]] else { throw ProviderError.decoding("no files in the answer") }
            out += rows.compactMap(Self.changeFile)
            if rows.count < Self.filesPerPage { break }
        }
        return out
    }

    static func changeFile(_ row: [String: Any]) -> ChangeFile? {
        guard let path = row["filename"] as? String, !path.isEmpty else { return nil }
        let added = row["additions"] as? Int ?? 0, removed = row["deletions"] as? Int ?? 0
        let patch = row["patch"] as? String
        let status: FileStatus
        switch row["status"] as? String {
        case "added", "copied": status = .added
        case "removed": status = .deleted
        case "renamed": status = .renamed
        default: status = .modified
        }
        return ChangeFile(path: path, oldPath: status == .renamed ? row["previous_filename"] as? String : nil, status: status,
                          added: added, removed: removed, binary: patch == nil && added + removed == 0, patch: patch)
    }

    // MARK: Search and people

    static let searchFields = "number,title,state,author,url,createdAt,updatedAt,isDraft,labels,body"

    /// The pull requests of the owner. Each word must match. The search has no branches, no review state and no line counts.
    public func search(_ query: String, limit: Int) async throws -> [ChangeRequest] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty, limit > 0 else { return [] }
        let args = ["search", "prs", "--owner", account.id, "--limit", String(min(100, limit)), "--json", Self.searchFields, "--"] + words
        let rows = try JSONSerialization.jsonObject(with: try await client.cli(args)) as? [[String: Any]] ?? []
        return rows.compactMap(Self.searchChange)
    }

    /// A row of `gh search prs`. State is OPEN, MERGED or CLOSED, as in GraphQL.
    static func searchChange(_ p: [String: Any]) -> ChangeRequest? {
        guard let number = p["number"] as? Int, let title = p["title"] as? String else { return nil }
        let labels = (p["labels"] as? [[String: Any]] ?? []).compactMap { l in
            (l["name"] as? String).map { ChangeRequest.Label(name: $0, color: l["color"] as? String) }
        }
        return ChangeRequest(number: number, title: title, state: (p["state"] as? String ?? "open").uppercased(),
                             author: .init(login: (p["author"] as? [String: Any])?["login"] as? String ?? "ghost"),
                             headRefName: "", baseRefName: "", url: p["url"] as? String ?? "",
                             createdAt: p["createdAt"] as? String ?? "", updatedAt: p["updatedAt"] as? String ?? "",
                             reviewDecision: nil, additions: 0, deletions: 0, isDraft: p["isDraft"] as? Bool ?? false,
                             labels: labels, body: p["body"] as? String)
    }

    /// The users with access to the repo, first 100, without bots. GitHub gives no email here.
    public func collaborators(_ repo: RepoRef) async throws -> [PersonRef] {
        let rows = try await client.json("GET", "repos/\(repo.path)/collaborators?per_page=100") as? [[String: Any]] ?? []
        return rows.compactMap { u in
            guard let login = u["login"] as? String, u["type"] as? String != "Bot" else { return nil }
            return PersonRef(id: (u["id"] as? NSNumber)?.stringValue ?? login, name: login, login: login)
        }
    }

    public func commitMessage(_ r: RepoRef, sha: String) async throws -> String {
        let o = try await client.json("GET", "repos/\(r.path)/commits/\(sha)") as? [String: Any]
        guard let m = (o?["commit"] as? [String: Any])?["message"] as? String else { throw ProviderError.decoding("no commit message") }
        return m.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
