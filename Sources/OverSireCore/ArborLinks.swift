import Foundation

/// The Arbor addresses of a machine and the links that OverSire makes from a review (OVERSIRE-1063).
/// The app opens a URL only. It never calls the Arbor API.

/// The base address of the Arbor hub of a machine, and the name of that machine.
public struct ArborBase: Hashable, Sendable {
    public let machine: String
    public let url: URL

    public init(machine: String, url: URL) {
        self.machine = machine
        self.url = url
    }

    /// The address to use for a machine. Local is loopback, remote is the tailnet of its hub.
    public static func pick(_ info: ArborInfo?, machine: String, local: Bool) -> ArborBase? {
        guard let info, info.state == .running || info.state == .starting else { return nil }
        let raw = local ? info.loopback : info.tailnet
        guard let raw, !raw.isEmpty, let url = URL(string: raw) else { return nil }
        return ArborBase(machine: machine, url: url)
    }

    /// Why an Arbor control is off. Nil when a link can be made.
    public static func refusal(_ info: ArborInfo?, machine: String, local: Bool) -> String? {
        guard let info else { return "Update oversire on \(machine) to use Arbor." }
        switch info.state {
        case .off:
            return "Arbor is off on \(machine)."
        case .failed:
            return "Arbor does not run on \(machine)."
        case .unsupported:
            return "Arbor is not supported on \(machine)."
        case .old:
            return "Arbor on \(machine) is too old. Run arbor server restart there."
        case .running, .starting:
            if pick(info, machine: machine, local: local) == nil {
                return local ? "Arbor does not run on \(machine)." : "Arbor on \(machine) does not serve the tailnet."
            }
            return nil
        default:
            return "Arbor does not run on \(machine)."
        }
    }
}

/// A machine that gives the Arbor address of its hub.
public protocol ArborHosting: Sendable {
    func arbor() async -> (base: ArborBase?, refusal: String?)
}

/// The Arbor links of a review, a file, a merge and an epic. The Go builder in cli/arbor has the same rules.
public enum ArborLinks {
    public struct Link: Hashable, Sendable {
        public let title: String
        public let url: URL

        public init(title: String, url: URL) {
            self.title = title
            self.url = url
        }
    }

    /// One part of an epic: the summary and the key of a held sub-item, nil for all parts.
    public struct EpicPart: Hashable, Sendable {
        public let summary: ReviewSummary
        public let part: String?

        public init(summary: ReviewSummary, part: String? = nil) {
            self.summary = summary
            self.part = part
        }
    }

    // MARK: Changes

    /// The changes address of all parts of a review, or of one part. Empty for a plan or a merged review.
    public static func changes(_ s: ReviewSummary, base: ArborBase, part: String? = nil) -> [Link] {
        changeGroups(s, base: base, part: part).map { g in
            var query = [URLQueryItem(name: "base", value: g.baseQuery)]
            query += g.parts.map { URLQueryItem(name: "part", value: $0) }
            return Link(title: title(folder: g.folder, machine: base.machine),
                        url: address(base.url, folder: g.folder, view: "changes", query: query, fragment: nil) ?? base.url)
        }
    }

    /// The changes addresses of the parts of an epic, grouped by machine, folder and base.
    public static func epic(_ parts: [EpicPart], bases: [String: ArborBase]) -> [Link] {
        struct Key: Hashable { let machine: String; let folder: String; let base: String }
        struct Group { let folder: String; let base: ArborBase; let queryBase: String; var parts: [String] }
        var order: [Key] = []
        var groups: [Key: Group] = [:]
        for ep in parts {
            guard let base = bases[ep.summary.machine] else { continue }
            for g in changeGroups(ep.summary, base: base, part: ep.part) {
                let key = Key(machine: base.machine, folder: g.folder, base: g.baseQuery)
                if groups[key] == nil {
                    order.append(key)
                    groups[key] = Group(folder: g.folder, base: base, queryBase: g.baseQuery, parts: [])
                }
                for p in g.parts where !(groups[key]?.parts.contains(p) ?? false) {
                    groups[key]?.parts.append(p)
                }
            }
        }
        return order.compactMap { key -> Link? in
            guard let g = groups[key] else { return nil }
            var query = [URLQueryItem(name: "base", value: g.queryBase)]
            query += g.parts.map { URLQueryItem(name: "part", value: $0) }
            guard let url = address(g.base.url, folder: g.folder, view: "changes", query: query, fragment: nil) else { return nil }
            return Link(title: title(folder: g.folder, machine: g.base.machine), url: url)
        }
    }

    private struct ChangeGroup {
        let folder: String
        let baseQuery: String
        let parts: [String]
    }

    private static func changeGroups(_ s: ReviewSummary, base: ArborBase, part: String?) -> [ChangeGroup] {
        guard s.kind == .code, s.state != .merged else { return [] }
        struct Key: Hashable { let folder: String; let baseQuery: String }
        var order: [Key] = []
        var groups: [Key: (folder: String, baseQuery: String, parts: [String])] = [:]
        func add(root: String, group: String?, partKey: String?, baseQuery: String) {
            let (folder, partValue) = location(root: root, group: group)
            let key = Key(folder: folder, baseQuery: baseQuery)
            if groups[key] == nil {
                order.append(key)
                groups[key] = (folder, baseQuery, [])
            }
            if let partValue, !(groups[key]?.parts.contains(partValue) ?? false) {
                groups[key]?.parts.append(partValue)
            }
        }
        if let parts = s.parts, !parts.isEmpty {
            for p in parts {
                if let part, p.key != part { continue }
                let root = p.root.isEmpty ? s.root : p.root
                add(root: root, group: p.group, partKey: p.key, baseQuery: changesBase(s, item: p.key))
            }
        } else {
            if let part, part != s.key { return [] }
            add(root: s.root, group: s.group, partKey: nil, baseQuery: changesBase(s, item: nil))
        }
        return order.compactMap { key in
            groups[key].map { ChangeGroup(folder: $0.folder, baseQuery: $0.baseQuery, parts: $0.parts) }
        }
    }

    /// The address folder and the `part=` value of a group. A group outside the root is its own folder.
    private static func location(root: String, group: String?) -> (folder: String, part: String?) {
        guard let group, !group.isEmpty else { return (root, nil) }
        if group.hasPrefix("/") { return (group, nil) }
        return (root, group)
    }

    private static func changesBase(_ s: ReviewSummary, item: String?) -> String {
        guard s.mode == .pr else { return "checkout" }
        let repos = s.folded ? s.repos.filter { $0.item == item } : s.repos
        guard !repos.isEmpty else { return "checkout" }
        var branch: String?
        for r in repos {
            guard let pr = pullRequest(s, repo: r.name), !pr.base.isEmpty else { return "checkout" }
            if let branch, branch != pr.base { return "checkout" }
            branch = pr.base
        }
        return branch.map { "origin/\($0)" } ?? "checkout"
    }

    private static func fileBase(_ s: ReviewSummary, repo: String) -> String {
        guard s.mode == .pr, let pr = pullRequest(s, repo: repo), !pr.base.isEmpty else { return "checkout" }
        return "origin/\(pr.base)"
    }

    private static func pullRequest(_ s: ReviewSummary, repo: String) -> ReviewPR? {
        (s.prs ?? []).first { pr in
            if let folder = pr.folder, !folder.isEmpty { return folder == repo }
            let tail = pr.repo.split(separator: "/").last.map(String.init) ?? pr.repo
            return tail == repo
        }
    }

    // MARK: Files and merges

    /// The folder of the worktree of a file on the machine of the review.
    public static func worktree(of f: ReviewFile, in s: ReviewSummary) -> String {
        if let r = s.repos.first(where: { $0.name == f.repo && $0.item == f.item }), let path = r.path, !path.isEmpty {
            return path
        }
        let part = f.item.flatMap { s.part($0) }
        let root = part.map { $0.root.isEmpty ? s.root : $0.root } ?? s.root
        let group = part != nil ? part?.group : s.group
        let folder: String
        if let group, !group.isEmpty {
            folder = group.hasPrefix("/") ? group : join(root, group)
        } else {
            folder = root
        }
        return join(folder, f.repo)
    }

    /// The diff view of a file in its worktree, or the compare view in a merged local review.
    /// A deleted file uses the old side of the hash, and a binary file has no hash.
    public static func file(_ f: ReviewFile, in s: ReviewSummary, base: ArborBase, line: Int? = nil, side: ReviewAnchor.Side = .new) -> URL? {
        guard s.kind == .code else { return nil }
        if s.state == .merged {
            guard let l = landedRepo(f, in: s), let from = l.from, !from.isEmpty else { return nil }
            return address(base.url, folder: l.path, view: "compare/\(from)...\(l.to)/\(f.path)", query: [], fragment: nil)
        }
        let wt = worktree(of: f, in: s)
        var fragment: String?
        if let line, line > 0, !f.binary {
            let old = side == .old || f.status == .deleted
            fragment = (old ? "#O" : "#L") + String(line)
        }
        return address(base.url, folder: wt, view: "diff/\(f.path)",
                       query: [URLQueryItem(name: "base", value: fileBase(s, repo: f.repo))], fragment: fragment)
    }

    /// The compare view of the landed range of a merged local review.
    public static func landed(_ l: LandedRepo, base: ArborBase) -> URL? {
        guard let from = l.from, !from.isEmpty else { return nil }
        return address(base.url, folder: l.path, view: "compare/\(from)...\(l.to)", query: [], fragment: nil)
    }

    private static func landedRepo(_ f: ReviewFile, in s: ReviewSummary) -> LandedRepo? {
        guard s.state == .merged, s.mode != .pr else { return nil }
        return s.landed?.first { $0.name == f.repo }
    }

    // MARK: Address

    /// The address of a folder, a view, a query and a fragment. It escapes each path segment as Go url.PathEscape does.
    static func address(_ base: URL, folder: String, view: String?, query: [URLQueryItem], fragment: String?) -> URL? {
        var segments = pathSegments(folder)
        if let view {
            segments.append("-")
            segments += slashSegments(view)
        }
        var out = base.absoluteString
        while out.hasSuffix("/") { out.removeLast() }
        out += "/" + segments.joined(separator: "/")
        if !query.isEmpty {
            out += "?" + query.map { queryEscape($0.name) + "=" + queryEscape($0.value ?? "") }.joined(separator: "&")
        }
        if let fragment, !fragment.isEmpty { out += fragment }
        return URL(string: out)
    }

    private static func title(folder: String, machine: String) -> String {
        let name = (folder as NSString).lastPathComponent
        return "\(name.isEmpty ? folder : name) on \(machine)"
    }

    private static func pathSegments(_ path: String) -> [String] {
        var raw = path
        while raw.hasPrefix("/") { raw.removeFirst() }
        return raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter { $0 != "." }.map(escapeSeg)
    }

    private static func slashSegments(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter { $0 != "." }.map(escapeSeg)
    }

    private static func escapeSeg(_ segment: String) -> String {
        if segment == "-" { return "%2D" }
        return pathEscape(segment)
    }

    private static func join(_ base: String, _ component: String) -> String {
        if component.isEmpty { return base }
        if base.isEmpty { return component }
        return base.hasSuffix("/") ? base + component : base + "/" + component
    }

    // Go url.PathEscape: letters, digits, - _ . ~ and $ & + : = @ stay. The rest is %XX.
    private static func pathEscape(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            if isAlphaNum(b) || [45, 46, 95, 126, 36, 38, 43, 58, 61, 64].contains(Int(b)) {
                out.append(Character(UnicodeScalar(b)))
            } else {
                out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    // Go url.QueryEscape: letters, digits, - _ . ~ stay, a space is +. The rest is %XX.
    private static func queryEscape(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            if isAlphaNum(b) || [45, 46, 95, 126].contains(Int(b)) {
                out.append(Character(UnicodeScalar(b)))
            } else if b == 32 {
                out.append("+")
            } else {
                out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    private static func isAlphaNum(_ b: UInt8) -> Bool {
        (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
    }
}
