import Foundation

/// The state of a copy of an artifact on a target (artifact.json ArtifactCopyState).
public enum ArtifactCopyState: String, Codable, Hashable, Sendable {
    case published
    case waiting
    case refused
    case failed
}

/// The target of a copy (artifact.json ArtifactTarget): mac, trebi, or claude:<name>.
public enum ArtifactTargetKind: Hashable, Sendable {
    case mac
    case claude(String)
    case trebi

    /// The same rule as wire.CheckAccountName: 1 to 48 lower-case letters, digits or hyphens, and not "login".
    public static func validAccountName(_ name: String) -> Bool {
        guard (1...48).contains(name.count), name != AgentAccountDef.loginName else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        guard name.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        guard let first = name.unicodeScalars.first else { return false }
        return CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789").contains(first)
    }

    public init?(_ raw: String) {
        if raw == "mac" { self = .mac; return }
        if raw == "trebi" { self = .trebi; return }
        guard raw.hasPrefix("claude:") else { return nil }
        let name = String(raw.dropFirst("claude:".count))
        guard Self.validAccountName(name) else { return nil }
        self = .claude(name)
    }

    public var raw: String {
        switch self {
        case .mac: return "mac"
        case .trebi: return "trebi"
        case .claude(let name): return "claude:" + name
        }
    }
}

/// One copy of an artifact on one target (artifact.json ArtifactCopy).
public struct ArtifactCopy: Codable, Hashable, Sendable {
    public var target: String
    public var state: ArtifactCopyState
    public var version: Int
    public var url: String?
    public var isStatic: Bool?
    public var isPrivate: Bool?
    public var isUnchecked: Bool?
    public var reason: String?
    public var at: Date

    enum CodingKeys: String, CodingKey {
        case target, state, version, url, reason, at
        case isStatic = "static"
        case isPrivate = "private"
        case isUnchecked = "unchecked"
    }

    public init(target: String, state: ArtifactCopyState, version: Int, url: String? = nil, isStatic: Bool? = nil,
                isPrivate: Bool? = nil, isUnchecked: Bool? = nil, reason: String? = nil, at: Date) {
        self.target = target
        self.state = state
        self.version = version
        self.url = url
        self.isStatic = isStatic
        self.isPrivate = isPrivate
        self.isUnchecked = isUnchecked
        self.reason = reason
        self.at = at
    }
}

/// One artifact of one machine (artifact.json ArtifactRow).
public struct ArtifactRow: Codable, Hashable, Sendable {
    public var key: String
    public var name: String
    public var machine: String
    public var kind: String
    public var tier: String
    public var uses: [String]?
    public var latest: Int
    public var target: String
    public var copy: ArtifactCopy
    public var local: String
    public var path: String
    public var comments: Int
    public var updatedAt: Date

    public init(key: String, name: String, machine: String, kind: String, tier: String, uses: [String]? = nil,
                latest: Int, target: String, copy: ArtifactCopy, local: String, path: String, comments: Int, updatedAt: Date) {
        self.key = key
        self.name = name
        self.machine = machine
        self.kind = kind
        self.tier = tier
        self.uses = uses
        self.latest = latest
        self.target = target
        self.copy = copy
        self.local = local
        self.path = path
        self.comments = comments
        self.updatedAt = updatedAt
    }
}

/// The answer of GET /v1/artifacts (artifact.json ArtifactsPage).
public struct ArtifactsPage: Codable, Hashable, Sendable {
    public var artifacts: [ArtifactRow]

    public init(artifacts: [ArtifactRow]) { self.artifacts = artifacts }
}

/// One stored version of an artifact (artifact.json ArtifactVersion).
public struct ArtifactVersion: Codable, Hashable, Sendable {
    public var n: Int
    public var at: Date
    public var by: String
    public var files: Int
    public var bytes: Int64
    public var tier: String
    public var local: String?

    public init(n: Int, at: Date, by: String, files: Int, bytes: Int64, tier: String, local: String? = nil) {
        self.n = n
        self.at = at
        self.by = by
        self.files = files
        self.bytes = bytes
        self.tier = tier
        self.local = local
    }
}

/// The answer of GET /v1/artifacts/{key}/{name} (artifact.json ArtifactDetail).
public struct ArtifactDetail: Codable, Hashable, Sendable {
    public var artifact: ArtifactRow
    public var versions: [ArtifactVersion]
    public var copies: [ArtifactCopy]

    public init(artifact: ArtifactRow, versions: [ArtifactVersion], copies: [ArtifactCopy]) {
        self.artifact = artifact
        self.versions = versions
        self.copies = copies
    }
}

/// The body of POST /v1/artifacts/put (artifact.json ArtifactPut).
public struct ArtifactPut: Codable, Hashable, Sendable {
    public var key: String
    public var dir: String
    public var name: String?
    public var to: String?
    public var session: String?
    public var harness: String?
    public var agent: String?

    public init(key: String, dir: String, name: String? = nil, to: String? = nil, session: String? = nil,
                harness: String? = nil, agent: String? = nil) {
        self.key = key
        self.dir = dir
        self.name = name
        self.to = to
        self.session = session
        self.harness = harness
        self.agent = agent
    }
}

/// One file of the MCP publish that the agent makes on claude.ai (artifact.json ArtifactFile).
public struct ArtifactFile: Codable, Hashable, Sendable {
    public var publishedAs: String
    public var path: String

    enum CodingKeys: String, CodingKey {
        case publishedAs = "as"
        case path
    }

    public init(publishedAs: String, path: String) {
        self.publishedAs = publishedAs
        self.path = path
    }
}

/// What the agent does next (artifact.json ArtifactNext).
public struct ArtifactNext: Codable, Hashable, Sendable {
    public var next: String
    public var link: String?
    public var reason: String?
    public var account: String?
    public var tool: String?
    public var files: [ArtifactFile]?
    public var slug: String?
    public var baseVersion: String?
    public var then: String?
    public var saveTo: String?
    public var session: String?
    public var project: String?
    public var stored: String?
    public var isUnchecked: Bool?
    public var key: String?
    public var name: String?

    enum CodingKeys: String, CodingKey {
        case next, link, reason, account, tool, files, slug, then, session, project, stored, key, name
        case saveTo = "save_to"
        case baseVersion = "base_version"
        case isUnchecked = "unchecked"
    }

    public init(next: String, link: String? = nil, reason: String? = nil, account: String? = nil, tool: String? = nil,
                files: [ArtifactFile]? = nil, slug: String? = nil, baseVersion: String? = nil, then: String? = nil,
                saveTo: String? = nil, session: String? = nil, project: String? = nil, stored: String? = nil, isUnchecked: Bool? = nil,
                key: String? = nil, name: String? = nil) {
        self.next = next
        self.link = link
        self.reason = reason
        self.account = account
        self.tool = tool
        self.files = files
        self.slug = slug
        self.baseVersion = baseVersion
        self.then = then
        self.saveTo = saveTo
        self.session = session
        self.project = project
        self.stored = stored
        self.isUnchecked = isUnchecked
        self.key = key
        self.name = name
    }
}

/// The answer of POST /v1/artifacts/put and of the publish route (artifact.json ArtifactAnswer).
public struct ArtifactAnswer: Codable, Hashable, Sendable {
    public var artifact: ArtifactRow
    public var version: Int
    public var next: ArtifactNext

    public init(artifact: ArtifactRow, version: Int, next: ArtifactNext) {
        self.artifact = artifact
        self.version = version
        self.next = next
    }
}

/// The frame of the daemon after each change of an artifact (artifact.json ArtifactFrame).
public struct ArtifactFrame: Codable, Hashable, Sendable {
    public var type: String
    public var key: String
    public var name: String

    public init(key: String, name: String) {
        self.type = "artifact"
        self.key = key
        self.name = name
    }
}

/// The project targets that the app pushes to each daemon (artifact.json ArtifactTargets).
public struct ArtifactTargets: Codable, Hashable, Sendable {
    public var projects: [String: String]
    public var trebi: Bool

    public init(projects: [String: String], trebi: Bool) {
        self.projects = projects
        self.trebi = trebi
    }
}

/// The body of POST /v1/artifacts/{key}/{name}/link (artifact.json ArtifactLink).
public struct ArtifactLink: Codable, Hashable, Sendable {
    public var claude: String
    public var version: Int
    public var account: String?
    public var isBundle: Bool?
    public var session: String?
    public var harness: String?

    enum CodingKeys: String, CodingKey {
        case claude, version, account, session, harness
        case isBundle = "bundle"
    }

    public init(claude: String, version: Int, account: String? = nil, isBundle: Bool? = nil,
                session: String? = nil, harness: String? = nil) {
        self.claude = claude
        self.version = version
        self.account = account
        self.isBundle = isBundle
        self.session = session
        self.harness = harness
    }
}

/// The answer of GET /v1/artifacts/pending (artifact.json ArtifactPending).
public struct ArtifactPending: Codable, Hashable, Sendable {
    public var items: [ArtifactNext]

    public init(items: [ArtifactNext]) { self.items = items }
}

/// The body of a move (artifact.json ArtifactMove): to is the new target. project moves each
/// artifact of a project; key and name move one artifact.
public struct ArtifactMove: Codable, Hashable, Sendable {
    public var to: String
    public var project: String?
    public var key: String?
    public var name: String?

    public init(to: String, project: String? = nil, key: String? = nil, name: String? = nil) {
        self.to = to
        self.project = project
        self.key = key
        self.name = name
    }
}

/// The answer of a move (artifact.json ArtifactMoveResult): moved is the artifacts that now live
/// on the new target; kept is the artifacts that stay on their old target, with the reason.
public struct ArtifactMoveResult: Codable, Hashable, Sendable {
    public var moved: [ArtifactAnswer]
    public var kept: [ArtifactAnswer]

    public init(moved: [ArtifactAnswer], kept: [ArtifactAnswer]) {
        self.moved = moved
        self.kept = kept
    }
}

/// The body of a pull (artifact.json ArtifactPull): link is the claude.ai page, key the ticket,
/// name the artifact, dir the folder where the agent saved the files.
public struct ArtifactPull: Codable, Hashable, Sendable {
    public var link: String
    public var key: String
    public var name: String?
    public var dir: String?
    public var session: String?
    public var harness: String?

    public init(link: String, key: String, name: String? = nil, dir: String? = nil,
                session: String? = nil, harness: String? = nil) {
        self.link = link
        self.key = key
        self.name = name
        self.dir = dir
        self.session = session
        self.harness = harness
    }
}

/// Where the Claude account of a Claude session comes from (artifact.json SessionAccount).
public enum SessionAccountSource: String, Codable, Hashable, Sendable {
    case cli
    case defined
}

/// The Claude account of a Claude session (artifact.json SessionAccount).
public struct SessionAccount: Codable, Hashable, Sendable {
    public var session: String
    public var account: String
    public var source: SessionAccountSource
    public var at: Date

    public init(session: String, account: String, source: SessionAccountSource, at: Date) {
        self.session = session
        self.account = account
        self.source = source
        self.at = at
    }
}
