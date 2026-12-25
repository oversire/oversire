import Foundation

// The review gate (review.json, OVERSIRE-365). The daemon of the session machine finds each review,
// keeps the pending comments and the rounds, sends a submitted batch to the session, and merges locally.

public enum ReviewKind: String, Codable, Hashable, Sendable, CaseIterable { case code, plan }

public enum ReviewState: String, Codable, Hashable, Sendable { case ready, waiting, conflict, merged }

public enum MergeMode: String, Codable, Hashable, Sendable { case fastForward, rebase, conflict }

/// How a review lands. `local`: the user reviews the diff in OverSire and ship merges locally. `pr`: a GitHub pull request.
public enum ReviewMode: String, Codable, Hashable, Sendable { case local, pr }

public enum ReviewPRState: String, Codable, Hashable, Sendable { case open, merged, closed }

/// One pull request of a review in pull request mode.
public struct ReviewPR: Codable, Hashable, Sendable {
    /// owner/name.
    public var repo: String
    /// The repo folder in the group.
    public var folder: String?
    public var number: Int
    public var url: String
    public var branch: String
    public var base: String
    public var headSha: String
    public var state: ReviewPRState

    public init(repo: String, folder: String? = nil, number: Int, url: String, branch: String, base: String, headSha: String,
                state: ReviewPRState = .open) {
        self.repo = repo
        self.folder = folder
        self.number = number
        self.url = url
        self.branch = branch
        self.base = base
        self.headSha = headSha
        self.state = state
    }
}

/// The body of PUT /v1/reviews/{key}/prs. The daemon of home tells the state of the pull requests.
public struct PRUpdate: Codable, Hashable, Sendable {
    public var prs: [ReviewPR]
    public var cleanup: Bool
    public var caller: MergeCaller?

    public init(prs: [ReviewPR], cleanup: Bool, caller: MergeCaller? = nil) {
        self.prs = prs
        self.cleanup = cleanup
        self.caller = caller
    }
}

public struct PRUpdateResult: Codable, Hashable, Sendable {
    public var key: String
    /// All pull requests of the review are merged.
    public var merged: Bool
    public var removed: Bool
    /// The reason the group stays: dirty, moved or working.
    public var kept: String?

    public init(key: String, merged: Bool, removed: Bool = false, kept: String? = nil) {
        self.key = key
        self.merged = merged
        self.removed = removed
        self.kept = kept
    }
}

public struct ReviewSession: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable { case idle, working, ended, none }

    public var id: String?
    public var state: State
    public var harness: String?
    public var profile: String?
    public var canSend: Bool

    public init(id: String? = nil, state: State, harness: String? = nil, profile: String? = nil, canSend: Bool) {
        self.id = id
        self.state = state
        self.harness = harness
        self.profile = profile
        self.canSend = canSend
    }
}

public struct ReviewCommit: Codable, Hashable, Sendable {
    public var sha: String
    public var subject: String
    public var items: [String]?

    public init(sha: String, subject: String, items: [String]? = nil) {
        self.sha = sha
        self.subject = subject
        self.items = items
    }
}

public struct ReviewRepo: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var branch: String
    public var base: String
    public var ahead: Int
    public var behind: Int
    public var added: Int
    public var removed: Int
    public var files: Int
    public var dirty: Bool
    public var merge: MergeMode
    public var conflictFiles: [String]?
    public var commits: [ReviewCommit]?
    /// The key of the group that owns the repo, in a folded summary.
    public var item: String?
    /// The worktree folder of the repo on the machine of the daemon.
    public var path: String?

    /// The same repo name occurs in many parts of a folded summary.
    public var id: String { item.map { "\($0)/\(name)" } ?? name }

    public init(name: String, branch: String, base: String, ahead: Int, behind: Int = 0, added: Int = 0, removed: Int = 0, files: Int = 0,
                dirty: Bool = false, merge: MergeMode = .fastForward, conflictFiles: [String]? = nil, commits: [ReviewCommit]? = nil,
                item: String? = nil, path: String? = nil) {
        self.name = name
        self.branch = branch
        self.base = base
        self.ahead = ahead
        self.behind = behind
        self.added = added
        self.removed = removed
        self.files = files
        self.dirty = dirty
        self.merge = merge
        self.conflictFiles = conflictFiles
        self.commits = commits
        self.item = item
        self.path = path
    }
}

/// How the daemon knows the landed range: recorded at merge time, found in the reflog (exact), estimated from the commit count, or not known.
public enum LandedSource: String, Codable, Hashable, Sendable { case merge, reflog, count, none }

/// The commits that a local merge put into the base of one repo. The daemon keeps the range and a hidden ref at `to`.
public struct LandedRepo: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    /// The path of the primary checkout on the machine of the daemon.
    public var path: String
    public var base: String
    public var branch: String?
    /// The head of the base before the merge. Nil when the source is none.
    public var from: String?
    public var to: String
    public var commits: Int
    public var files: Int?
    public var added: Int?
    public var removed: Int?
    /// fastForward or rebase.
    public var mode: String?
    public var source: LandedSource
    public var ref: String?
    /// The https URL of the GitHub origin.
    public var web: String?
    /// The new head is on origin/<base>, as the last local check of the daemon saw it.
    public var pushed: Bool
    public var reason: String?

    public var id: String { name }

    public init(name: String, path: String, base: String, branch: String? = nil, from: String? = nil, to: String, commits: Int,
                files: Int? = nil, added: Int? = nil, removed: Int? = nil, mode: String? = nil, source: LandedSource, ref: String? = nil,
                web: String? = nil, pushed: Bool = false, reason: String? = nil) {
        self.name = name
        self.path = path
        self.base = base
        self.branch = branch
        self.from = from
        self.to = to
        self.commits = commits
        self.files = files
        self.added = added
        self.removed = removed
        self.mode = mode
        self.source = source
        self.ref = ref
        self.web = web
        self.pushed = pushed
        self.reason = reason
    }

    /// The range is a guess from the commit count.
    public var isEstimate: Bool { source == .count }

    /// The range as `from7..to7`. Nil when the range is not known.
    public var range: String? {
        guard let from, !from.isEmpty else { return nil }
        return "\(from.prefix(7))..\(to.prefix(7))"
    }
}

/// The body of POST /v1/reviews/backfill.
public struct BackfillRequest: Codable, Hashable, Sendable {
    public var key: String?
    public var dryRun: Bool

    public init(key: String? = nil, dryRun: Bool = false) {
        self.key = key
        self.dryRun = dryRun
    }
}

/// One merge that the backfill found, or one merged review with no merge found.
public struct BackfillRow: Codable, Hashable, Sendable {
    public var key: String
    public var repo: String?
    public var source: LandedSource
    public var from: String?
    public var to: String?
    public var commits: Int?
    public var reason: String?

    public init(key: String, repo: String? = nil, source: LandedSource, from: String? = nil, to: String? = nil, commits: Int? = nil,
                reason: String? = nil) {
        self.key = key
        self.repo = repo
        self.source = source
        self.from = from
        self.to = to
        self.commits = commits
        self.reason = reason
    }
}

/// The answer of POST /v1/reviews/backfill.
public struct BackfillResult: Codable, Hashable, Sendable {
    public var rows: [BackfillRow]
    public var checked: Int
    public var skipped: Int

    public init(rows: [BackfillRow] = [], checked: Int = 0, skipped: Int = 0) {
        self.rows = rows
        self.checked = checked
        self.skipped = skipped
    }
}

/// One group of a folded parent row.
public struct ReviewPart: Codable, Hashable, Sendable, Identifiable {
    public var key: String
    public var root: String
    public var group: String?
    public var state: ReviewState
    public var round: Int
    public var pending: Int
    public var unanswered: Int
    public var session: ReviewSession?
    public var note: String?
    public var readyAt: Date?
    public var mergedAt: Date?
    /// Code only. Nil when there is no approval.
    public var approval: ReviewApproval?

    public var id: String { key }

    public init(key: String, root: String, group: String? = nil, state: ReviewState, round: Int = 0, pending: Int = 0, unanswered: Int = 0,
                session: ReviewSession? = nil, note: String? = nil, readyAt: Date? = nil, mergedAt: Date? = nil, approval: ReviewApproval? = nil) {
        self.key = key
        self.root = root
        self.group = group
        self.state = state
        self.round = round
        self.pending = pending
        self.unanswered = unanswered
        self.session = session
        self.note = note
        self.readyAt = readyAt
        self.mergedAt = mergedAt
        self.approval = approval
    }
}

/// The tip of the branch of one repo at the time of an approval.
public struct ReviewHead: Codable, Hashable, Sendable {
    public var repo: String
    /// Empty when the branch has no commit ahead.
    public var sha: String
    public var dirty: Bool

    public init(repo: String, sha: String, dirty: Bool) {
        self.repo = repo
        self.sha = sha
        self.dirty = dirty
    }
}

/// The last approve round of a code review, while no later round came.
public struct ReviewApproval: Codable, Hashable, Sendable {
    public enum StaleCause: String, Codable, Sendable { case heads, worked }

    public var round: Int
    public var at: Date
    public var heads: [ReviewHead]
    /// The heads changed, or the agent worked after `at`.
    public var stale: Bool
    public var staleBy: StaleCause?

    public init(round: Int, at: Date, heads: [ReviewHead] = [], stale: Bool = false, staleBy: StaleCause? = nil) {
        self.round = round
        self.at = at
        self.heads = heads
        self.stale = stale
        self.staleBy = staleBy
    }
}

/// One row of Work › Review.
public struct ReviewSummary: Codable, Hashable, Sendable, Identifiable {
    public var key: String
    public var kind: ReviewKind
    public var title: String?
    public var machine: String
    public var state: ReviewState
    public var round: Int
    public var pending: Int
    public var unanswered: Int
    public var root: String
    public var group: String?
    public var repos: [ReviewRepo]
    public var subitems: [String]
    public var session: ReviewSession?
    public var note: String?
    public var readyAt: Date?
    public var updatedAt: Date
    /// The groups of a folded parent row. Nil when the row is not folded.
    public var parts: [ReviewPart]?
    /// Nil: local.
    public var mode: ReviewMode?
    /// The pull requests of a review in pull request mode.
    public var prs: [ReviewPR]?
    /// The time of the merge. Only a merged review has it.
    public var mergedAt: Date?
    /// The commits that a local merge put into each base.
    public var landed: [LandedRepo]?
    /// Code only. Nil when there is no approval. Nil on a folded row: each part has its own.
    public var approval: ReviewApproval?

    /// Unique across machines and kinds.
    public var id: String { "\(machine)/\(kind.rawValue)/\(key)" }

    public init(key: String, kind: ReviewKind, title: String? = nil, machine: String, state: ReviewState, round: Int = 0, pending: Int = 0,
                unanswered: Int = 0, root: String, group: String? = nil, repos: [ReviewRepo] = [], subitems: [String] = [],
                session: ReviewSession? = nil, note: String? = nil, readyAt: Date? = nil, updatedAt: Date, parts: [ReviewPart]? = nil,
                mode: ReviewMode? = nil, prs: [ReviewPR]? = nil, mergedAt: Date? = nil, landed: [LandedRepo]? = nil,
                approval: ReviewApproval? = nil) {
        self.key = key
        self.kind = kind
        self.title = title
        self.machine = machine
        self.state = state
        self.round = round
        self.pending = pending
        self.unanswered = unanswered
        self.root = root
        self.group = group
        self.repos = repos
        self.subitems = subitems
        self.session = session
        self.note = note
        self.readyAt = readyAt
        self.updatedAt = updatedAt
        self.parts = parts
        self.mode = mode
        self.prs = prs
        self.mergedAt = mergedAt
        self.landed = landed
        self.approval = approval
    }

    /// The row holds the groups of sub-items.
    public var folded: Bool { !(parts ?? []).isEmpty }
    public func part(_ key: String) -> ReviewPart? { parts?.first { $0.key == key } }
    /// The approval of a part, or of the row when part is nil.
    public func approval(of part: String?) -> ReviewApproval? { part.map { self.part($0)?.approval } ?? approval }

    /// A merged review counts its landed repos when each one knows its files: the daemon sends no repos when the group is gone.
    private var landedRepos: [LandedRepo]? {
        guard let l = landed, !l.isEmpty, l.allSatisfy({ $0.files != nil }) else { return nil }
        return l
    }
    public var added: Int { landedRepos?.reduce(0) { $0 + ($1.added ?? 0) } ?? repos.reduce(0) { $0 + $1.added } }
    public var removed: Int { landedRepos?.reduce(0) { $0 + ($1.removed ?? 0) } ?? repos.reduce(0) { $0 + $1.removed } }
    public var fileCount: Int { landedRepos?.reduce(0) { $0 + ($1.files ?? 0) } ?? repos.reduce(0) { $0 + $1.files } }
    public var commitCount: Int { landedRepos?.reduce(0) { $0 + $1.commits } ?? repos.reduce(0) { $0 + $1.ahead } }
    /// The worst merge mode of the repos.
    public var merge: MergeMode {
        if repos.contains(where: { $0.merge == .conflict }) { return .conflict }
        return repos.contains { $0.merge == .rebase } ? .rebase : .fastForward
    }
}

/// A base branch with local commits that its upstream does not have.
public struct NotPushed: Codable, Hashable, Sendable {
    public var root: String
    public var repo: String
    public var base: String
    public var ahead: Int
    /// The item keys that the commits name. Nil from an older daemon.
    public var items: [String]?
    public var machine: String?

    public init(root: String, repo: String, base: String, ahead: Int, items: [String]? = nil) {
        self.root = root
        self.repo = repo
        self.base = base
        self.ahead = ahead
        self.items = items
    }
}

public struct ReviewMachine: Codable, Hashable, Sendable {
    public var machine: String
    public var error: String?
}

/// The answer of GET /v1/reviews.
public struct ReviewsPage: Codable, Hashable, Sendable {
    public var reviews: [ReviewSummary]
    public var notPushed: [NotPushed]
    public var machines: [ReviewMachine]?

    public init(reviews: [ReviewSummary] = [], notPushed: [NotPushed] = []) {
        self.reviews = reviews
        self.notPushed = notPushed
    }
}

public enum FileStatus: String, Codable, Hashable, Sendable { case added = "A", modified = "M", deleted = "D", renamed = "R" }

public struct ReviewFile: Codable, Hashable, Sendable, Identifiable {
    public var repo: String
    public var path: String
    public var oldPath: String?
    public var status: FileStatus
    public var added: Int
    public var removed: Int
    public var binary: Bool
    public var untracked: Bool?
    public var viewed: Bool
    /// The file changed after the reviewer marked it viewed.
    public var viewedStale: Bool?
    /// The key of the group of the file, in a folded detail.
    public var item: String?

    public var id: String { (item.map { $0 + "/" } ?? "") + repo + "/" + path }
    public var isStale: Bool { viewedStale == true }

    public init(repo: String, path: String, oldPath: String? = nil, status: FileStatus, added: Int, removed: Int, binary: Bool = false,
                untracked: Bool? = nil, viewed: Bool = false, viewedStale: Bool? = nil, item: String? = nil) {
        self.repo = repo
        self.path = path
        self.oldPath = oldPath
        self.status = status
        self.added = added
        self.removed = removed
        self.binary = binary
        self.untracked = untracked
        self.viewed = viewed
        self.viewedStale = viewedStale
        self.item = item
    }
}

public struct DiffLine: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable { case ctx, add, del }

    public var kind: Kind
    public var old: Int?
    public var new: Int?
    public var text: String

    public init(kind: Kind, old: Int? = nil, new: Int? = nil, text: String) {
        self.kind = kind
        self.old = old
        self.new = new
        self.text = text
    }
}

public struct DiffHunk: Codable, Hashable, Sendable {
    public var oldStart: Int
    public var oldLines: Int
    public var newStart: Int
    public var newLines: Int
    public var header: String
    public var lines: [DiffLine]

    public init(oldStart: Int, oldLines: Int, newStart: Int, newLines: Int, header: String = "", lines: [DiffLine]) {
        self.oldStart = oldStart
        self.oldLines = oldLines
        self.newStart = newStart
        self.newLines = newLines
        self.header = header
        self.lines = lines
    }
}

/// The answer of GET /v1/reviews/{key}/diff.
public struct FileDiff: Codable, Hashable, Sendable {
    public var repo: String
    public var path: String
    public var oldPath: String?
    public var status: FileStatus
    public var binary: Bool
    public var truncated: Bool
    /// The whole file as one hunk. nil or false: a `-U3` diff (older daemon).
    public var full: Bool?
    public var hunks: [DiffHunk]

    public init(repo: String, path: String, oldPath: String? = nil, status: FileStatus, binary: Bool = false, truncated: Bool = false, full: Bool? = nil, hunks: [DiffHunk]) {
        self.repo = repo
        self.path = path
        self.oldPath = oldPath
        self.status = status
        self.binary = binary
        self.truncated = truncated
        self.full = full
        self.hunks = hunks
    }

    /// The diff as a unified patch, as `git diff` writes it.
    public var patch: String {
        let from = status == .added ? "/dev/null" : "a/" + (oldPath ?? path)
        let to = status == .deleted ? "/dev/null" : "b/" + path
        var out = "--- \(from)\n+++ \(to)\n"
        for h in hunks {
            out += "@@ -\(h.oldStart),\(h.oldLines) +\(h.newStart),\(h.newLines) @@" + (h.header.isEmpty ? "" : " " + h.header) + "\n"
            for l in h.lines { out += (l.kind == .add ? "+" : l.kind == .del ? "-" : " ") + l.text + "\n" }
        }
        return out
    }

    /// Reads a unified patch, with or without the `---` and `+++` head. It is the inverse of `patch`.
    /// A nil patch gives `binary`, or `truncated` for a text file.
    public static func parse(patch: String?, repo: String, path: String, oldPath: String? = nil, status: FileStatus, binary: Bool = false) -> FileDiff {
        var d = FileDiff(repo: repo, path: path, oldPath: oldPath, status: status, binary: binary, hunks: [])
        guard let patch else {
            d.truncated = !binary
            return d
        }
        var hunk: DiffHunk?
        var old = 0, new = 0
        func close() {
            if let h = hunk { d.hunks.append(h) }
            hunk = nil
        }
        for raw in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasSuffix("\r") { line.removeLast() }
            if line.hasPrefix("@@"), let h = Self.hunkHead(line) {
                close()
                hunk = h
                old = h.oldStart
                new = h.newStart
                continue
            }
            guard var h = hunk else { continue }
            let open = old < h.oldStart + h.oldLines || new < h.newStart + h.newLines
            switch line.first {
            case "+": h.lines.append(DiffLine(kind: .add, new: new, text: String(line.dropFirst()))); new += 1
            case "-": h.lines.append(DiffLine(kind: .del, old: old, text: String(line.dropFirst()))); old += 1
            case " ": h.lines.append(DiffLine(kind: .ctx, old: old, new: new, text: String(line.dropFirst()))); old += 1; new += 1
            case nil where open: h.lines.append(DiffLine(kind: .ctx, old: old, new: new, text: "")); old += 1; new += 1
            default: break   // "\ No newline at end of file", or the empty end of the text
            }
            hunk = h
        }
        close()
        return d
    }

    /// `@@ -a,b +c,d @@ header`. A count that is not there is 1.
    private static func hunkHead(_ line: String) -> DiffHunk? {
        let parts = line.dropFirst(2).split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[0].hasPrefix("-"), parts[1].hasPrefix("+"), parts[2] == "@@" else { return nil }
        func range(_ s: Substring) -> (Int, Int)? {
            let n = s.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let start = n.first.flatMap({ Int($0) }) else { return nil }
            if n.count == 1 { return (start, 1) }
            return n.count == 2 ? Int(n[1]).map { (start, $0) } : nil
        }
        guard let o = range(parts[0]), let n = range(parts[1]) else { return nil }
        return DiffHunk(oldStart: o.0, oldLines: o.1, newStart: n.0, newLines: n.1, header: parts.count > 3 ? String(parts[3]) : "", lines: [])
    }
}

/// A line or the lines from...line of a file, or one block of a plan.
public enum ReviewAnchor: Codable, Hashable, Sendable {
    public enum Side: String, Codable, Hashable, Sendable { case old, new }

    case code(repo: String, path: String, line: Int, from: Int? = nil, side: Side? = nil)
    case plan(block: String)

    private enum CodingKeys: String, CodingKey { case repo, path, line, from, side, block }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let block = try c.decodeIfPresent(String.self, forKey: .block) {
            self = .plan(block: block)
            return
        }
        self = .code(repo: try c.decode(String.self, forKey: .repo), path: try c.decode(String.self, forKey: .path),
                     line: try c.decode(Int.self, forKey: .line), from: try c.decodeIfPresent(Int.self, forKey: .from),
                     side: try c.decodeIfPresent(Side.self, forKey: .side))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .plan(let block):
            try c.encode(block, forKey: .block)
        case .code(let repo, let path, let line, let from, let side):
            try c.encode(repo, forKey: .repo)
            try c.encode(path, forKey: .path)
            try c.encode(line, forKey: .line)
            try c.encodeIfPresent(from, forKey: .from)
            try c.encodeIfPresent(side, forKey: .side)
        }
    }

    /// cli/review/merge.go:40-42, or the block id.
    public var label: String {
        switch self {
        case .plan(let block): return block
        case .code(let repo, let path, let line, let from, _):
            let lines = from.map { $0 == line ? "\(line)" : "\($0)-\(line)" } ?? "\(line)"
            return "\(repo)/\(path):\(lines)"
        }
    }
}

public struct ReviewComment: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Hashable, Sendable { case pending, submitted, answered }

    public var id: String
    public var key: String
    public var round: Int
    public var state: State
    public var anchor: ReviewAnchor
    public var excerpt: String?
    public var text: String
    public var reply: String?
    public var createdAt: Date
    public var updatedAt: Date?
    public var answeredAt: Date?

    public init(id: String, key: String, round: Int, state: State, anchor: ReviewAnchor, excerpt: String? = nil, text: String,
                reply: String? = nil, createdAt: Date, updatedAt: Date? = nil, answeredAt: Date? = nil) {
        self.id = id
        self.key = key
        self.round = round
        self.state = state
        self.anchor = anchor
        self.excerpt = excerpt
        self.text = text
        self.reply = reply
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.answeredAt = answeredAt
    }
}

public enum ReviewVerdict: String, Codable, Hashable, Sendable { case requestChanges, approve }

public struct ReviewRound: Codable, Hashable, Sendable, Identifiable {
    public enum Delivery: String, Codable, Hashable, Sendable { case sent, queued, newSession, none }

    public var n: Int
    public var verdict: ReviewVerdict
    public var summary: String?
    public var count: Int
    public var submittedAt: Date
    public var delivery: Delivery
    public var session: String?
    public var deliveredAt: Date?
    public var error: String?
    public var answeredAt: Date?
    /// The key of the group of the round, in a folded detail.
    public var item: String?
    public var trackerError: String?

    /// The rounds of the parts of a folded detail share numbers.
    public var id: String { (item.map { $0 + "#" } ?? "#") + String(n) }

    public init(n: Int, verdict: ReviewVerdict, summary: String? = nil, count: Int, submittedAt: Date, delivery: Delivery, session: String? = nil,
                deliveredAt: Date? = nil, error: String? = nil, answeredAt: Date? = nil, item: String? = nil) {
        self.n = n
        self.verdict = verdict
        self.summary = summary
        self.count = count
        self.submittedAt = submittedAt
        self.delivery = delivery
        self.session = session
        self.deliveredAt = deliveredAt
        self.error = error
        self.answeredAt = answeredAt
        self.item = item
    }
}

public struct PlanBlock: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var heading: String
    public var markdown: String

    public init(id: String, heading: String, markdown: String) {
        self.id = id
        self.heading = heading
        self.markdown = markdown
    }
}

public struct PlanSubitem: Codable, Hashable, Sendable {
    public var key: String?
    public var title: String

    public init(key: String? = nil, title: String) {
        self.key = key
        self.title = title
    }
}

/// The plan of a Plan session, split at each ## heading.
public struct PlanDoc: Codable, Hashable, Sendable {
    public var key: String
    public var version: Int
    public var title: String?
    public var root: String?
    public var blocks: [PlanBlock]
    public var subitems: [PlanSubitem]?

    public init(key: String, version: Int, title: String? = nil, root: String? = nil, blocks: [PlanBlock], subitems: [PlanSubitem]? = nil) {
        self.key = key
        self.version = version
        self.title = title
        self.root = root
        self.blocks = blocks
        self.subitems = subitems
    }
}

/// The answer of GET /v1/reviews/{key}.
public struct ReviewDetail: Codable, Hashable, Sendable {
    public var summary: ReviewSummary
    public var files: [ReviewFile]
    public var comments: [ReviewComment]
    public var rounds: [ReviewRound]
    public var plan: PlanDoc?

    public init(summary: ReviewSummary, files: [ReviewFile] = [], comments: [ReviewComment] = [], rounds: [ReviewRound] = [], plan: PlanDoc? = nil) {
        self.summary = summary
        self.files = files
        self.comments = comments
        self.rounds = rounds
        self.plan = plan
    }

    public var pending: [ReviewComment] { comments.filter { $0.state == .pending } }
}

public struct CommentDraft: Codable, Hashable, Sendable {
    public var kind: ReviewKind?
    public var anchor: ReviewAnchor
    public var text: String

    public init(kind: ReviewKind? = nil, anchor: ReviewAnchor, text: String) {
        self.kind = kind
        self.anchor = anchor
        self.text = text
    }
}

public struct CommentEdit: Codable, Hashable, Sendable {
    public var text: String
    public init(text: String) { self.text = text }
}

public struct CommentReply: Codable, Hashable, Sendable {
    public var text: String
    public init(text: String) { self.text = text }
}

public struct ViewedMark: Codable, Hashable, Sendable {
    public var repo: String
    public var path: String
    public var viewed: Bool

    public init(repo: String, path: String, viewed: Bool) {
        self.repo = repo
        self.path = path
        self.viewed = viewed
    }
}

public struct SubmitReview: Codable, Hashable, Sendable {
    public var kind: ReviewKind?
    public var verdict: ReviewVerdict
    public var summary: String?
    public var postToTracker: Bool
    public var writeTracker: Bool?
    public var launch: AgentLaunchSpec?

    public init(kind: ReviewKind? = nil, verdict: ReviewVerdict, summary: String? = nil, postToTracker: Bool, launch: AgentLaunchSpec? = nil) {
        self.kind = kind
        self.verdict = verdict
        self.summary = summary
        self.postToTracker = postToTracker
        self.launch = launch
    }
}

public struct ReviewReady: Codable, Hashable, Sendable {
    public var kind: ReviewKind?
    public var root: String?
    public var note: String?
    /// Nil: local.
    public var mode: ReviewMode?
    /// The pull requests that the agent opened or updated.
    public var prs: [ReviewPR]?

    public init(kind: ReviewKind? = nil, root: String? = nil, note: String? = nil, mode: ReviewMode? = nil, prs: [ReviewPR]? = nil) {
        self.kind = kind
        self.root = root
        self.note = note
        self.mode = mode
        self.prs = prs
    }
}

public struct MergeRequest: Codable, Hashable, Sendable {
    public var removeGroup: Bool
    /// The groups to merge as all or none. Nil: the key of the path only.
    public var items: [String]?
    /// The agent session that asks for the merge. The app never sets it.
    public var caller: MergeCaller?
    public var setDone: Bool?
    public init(removeGroup: Bool, items: [String]? = nil, caller: MergeCaller? = nil) {
        self.removeGroup = removeGroup
        self.items = items
        self.caller = caller
    }
}

public struct MergeCaller: Codable, Hashable, Sendable {
    public var session: String?
    public var paneKey: String?
    public var harnessSession: String?
    /// The harness of harnessSession. The artifact link reads it when the session book does not know the session.
    public var harness: String?
    public init(session: String? = nil, paneKey: String? = nil, harnessSession: String? = nil, harness: String? = nil) {
        self.session = session
        self.paneKey = paneKey
        self.harnessSession = harnessSession
        self.harness = harness
    }
}

public struct RepoMerge: Codable, Hashable, Sendable {
    public enum Result: String, Codable, Hashable, Sendable { case merged, rebased, conflict, skipped }

    public var name: String
    public var result: Result
    public var head: String?
    public var conflictFiles: [String]?
    public var item: String?

    public init(name: String, result: Result, head: String? = nil, conflictFiles: [String]? = nil, item: String? = nil) {
        self.name = name
        self.result = result
        self.head = head
        self.conflictFiles = conflictFiles
        self.item = item
    }
}

public struct MergeResult: Codable, Hashable, Sendable {
    public var merged: Bool
    public var repos: [RepoMerge]
    public var removed: Bool
    public var error: String?
    public var notPushed: [NotPushed]
    public var trackerError: String?

    public init(merged: Bool, repos: [RepoMerge], removed: Bool = false, error: String? = nil, notPushed: [NotPushed] = []) {
        self.merged = merged
        self.repos = repos
        self.removed = removed
        self.error = error
        self.notPushed = notPushed
    }
}

/// The WebSocket frame {type: review}. A hint: the app gets the data with GET.
public struct ReviewEvent: Codable, Hashable, Sendable {
    public enum Name: String, Codable, Hashable, Sendable {
        case ready = "review.ready", changed = "review.changed", merged = "review.merged", conflict = "review.conflict"
    }

    public var type: String
    public var event: Name
    public var key: String
    public var kind: ReviewKind
    public var machine: String?

    public init(event: Name, key: String, kind: ReviewKind, machine: String? = nil) {
        self.type = "review"
        self.event = event
        self.key = key
        self.kind = kind
        self.machine = machine
    }
}
