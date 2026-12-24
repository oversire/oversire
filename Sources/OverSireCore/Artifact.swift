import Foundation

/// The state of a copy of an artifact on a target (artifact.json ArtifactCopyState).
public enum ArtifactCopyState: String, Codable, Hashable, Sendable {
    case published
    case waiting
    case refused
    case failed
}

/// The target of a copy (artifact.json ArtifactTarget): mac or claude:<name>.
public enum ArtifactTargetKind: Hashable, Sendable {
    case mac
    case claude(String)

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
        guard raw.hasPrefix("claude:") else { return nil }
        let name = String(raw.dropFirst("claude:".count))
        guard Self.validAccountName(name) else { return nil }
        self = .claude(name)
    }

    public var raw: String {
        switch self {
        case .mac: return "mac"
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

/// The draft of an artifact (artifact.json ArtifactDraft): the files that the agent wrote so far.
public struct ArtifactDraft: Codable, Hashable, Sendable {
    public var files: Int
    public var bytes: Int
    public var at: Date

    public init(files: Int, bytes: Int, at: Date) {
        self.files = files
        self.bytes = bytes
        self.at = at
    }
}

/// One artifact of one machine (artifact.json ArtifactRow). It has its own id; the tickets are links.
public struct ArtifactRow: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var title: String?
    public var tickets: [String]
    public var project: String?
    public var machine: String
    public var kind: String?
    public var tier: String?
    public var uses: [String]?
    public var latest: Int
    public var target: String
    public var copy: ArtifactCopy?
    public var local: String
    public var path: String?
    public var comments: Int
    public var updatedAt: Date
    public var draft: ArtifactDraft?
    public var live: String?
    public var systems: [String]?
    /// The link of the artifact to one agent session, with its state. Nil on a daemon before the link.
    public var session: ArtifactSessionLink?

    enum CodingKeys: String, CodingKey {
        case id, name, title, tickets, project, machine, kind, tier, uses, latest, target, copy, local, path, comments, updatedAt, draft, live, systems, session
        case key
    }

    public init(id: String, name: String, title: String? = nil, tickets: [String], project: String? = nil, machine: String,
                kind: String? = nil, tier: String? = nil, uses: [String]? = nil, latest: Int, target: String,
                copy: ArtifactCopy? = nil, local: String, path: String? = nil, comments: Int, updatedAt: Date,
                draft: ArtifactDraft? = nil, live: String? = nil, systems: [String]? = nil, session: ArtifactSessionLink? = nil) {
        self.id = id
        self.name = name
        self.title = title
        self.tickets = tickets
        self.project = project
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
        self.draft = draft
        self.live = live
        self.systems = systems
        self.session = session
    }

    /// Reads a row of the new daemon, or a row of an old daemon (schema 1 or 2) that still has a key.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        if let i = try c.decodeIfPresent(String.self, forKey: .id) {
            id = i
            tickets = try c.decodeIfPresent([String].self, forKey: .tickets) ?? []
        } else {
            let key = try c.decode(String.self, forKey: .key)
            id = key.lowercased() + "." + name
            tickets = [key]
        }
        title = try c.decodeIfPresent(String.self, forKey: .title)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        machine = try c.decode(String.self, forKey: .machine)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        tier = try c.decodeIfPresent(String.self, forKey: .tier)
        uses = try c.decodeIfPresent([String].self, forKey: .uses)
        latest = try c.decode(Int.self, forKey: .latest)
        target = try c.decode(String.self, forKey: .target)
        copy = try c.decodeIfPresent(ArtifactCopy.self, forKey: .copy)
        local = try c.decode(String.self, forKey: .local)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        comments = try c.decode(Int.self, forKey: .comments)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        draft = try c.decodeIfPresent(ArtifactDraft.self, forKey: .draft)
        live = try c.decodeIfPresent(String.self, forKey: .live)
        systems = try c.decodeIfPresent([String].self, forKey: .systems)
        session = try c.decodeIfPresent(ArtifactSessionLink.self, forKey: .session)
    }

    /// Writes the row of the new contract: no key.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encode(tickets, forKey: .tickets)
        try c.encodeIfPresent(project, forKey: .project)
        try c.encode(machine, forKey: .machine)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(tier, forKey: .tier)
        try c.encodeIfPresent(uses, forKey: .uses)
        try c.encode(latest, forKey: .latest)
        try c.encode(target, forKey: .target)
        try c.encodeIfPresent(copy, forKey: .copy)
        try c.encode(local, forKey: .local)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encode(comments, forKey: .comments)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(draft, forKey: .draft)
        try c.encodeIfPresent(live, forKey: .live)
        try c.encodeIfPresent(systems, forKey: .systems)
        try c.encodeIfPresent(session, forKey: .session)
    }
}

/// The body of POST /v1/artifacts (artifact.json ArtifactNew). The daemon makes the record, the
/// draft folder and the link token.
public struct ArtifactNew: Codable, Hashable, Sendable {
    public var name: String?
    public var title: String?
    public var tickets: [String]?
    public var project: String?
    /// The starter draft that the daemon writes: page, canvas, doc or design-system.
    public var kind: String?
    /// True makes a page or canvas with no default design system.
    public var noSystem: Bool?
    public var session: String?
    public var harness: String?
    public var agent: String?
    /// The agent session of the caller. The daemon links the artifact to it when the artifact has no link, or its link is broken.
    public var caller: MergeCaller?

    public init(name: String? = nil, title: String? = nil, tickets: [String]? = nil, project: String? = nil,
                kind: String? = nil, noSystem: Bool? = nil, session: String? = nil, harness: String? = nil, agent: String? = nil,
                caller: MergeCaller? = nil) {
        self.name = name
        self.title = title
        self.tickets = tickets
        self.project = project
        self.kind = kind
        self.noSystem = noSystem
        self.session = session
        self.harness = harness
        self.agent = agent
        self.caller = caller
    }
}

/// The body of POST /v1/artifacts/{id}/systems (artifact.json ArtifactInstall). The system is the id of a design
/// system on the same daemon; a client resolves a name to an id first.
public struct ArtifactInstall: Codable, Hashable, Sendable {
    public var system: String

    public init(system: String) { self.system = system }
}

/// The default design system of the daemon (artifact.json ArtifactSettings). No designSystem field means no default.
public struct ArtifactSettings: Codable, Hashable, Sendable {
    public var designSystem: String?

    public init(designSystem: String? = nil) { self.designSystem = designSystem }
}

/// The answer of POST /v1/artifacts (artifact.json ArtifactCreated).
public struct ArtifactCreated: Codable, Hashable, Sendable {
    public var artifact: ArtifactRow
    public var draft: String
    public var live: String
    /// What the call did to the link of the artifact.
    public var sessionLink: ArtifactLinkNote?

    public init(artifact: ArtifactRow, draft: String, live: String, sessionLink: ArtifactLinkNote? = nil) {
        self.artifact = artifact
        self.draft = draft
        self.live = live
        self.sessionLink = sessionLink
    }
}

/// The answer of GET /v1/artifacts (artifact.json ArtifactsPage).
public struct ArtifactsPage: Codable, Hashable, Sendable {
    public var artifacts: [ArtifactRow]
    public var machines: [ArtifactsMachine]?

    public init(artifacts: [ArtifactRow]) { self.artifacts = artifacts }
}

/// One machine of an all=1 list (artifact.json ArtifactsMachine).
public struct ArtifactsMachine: Codable, Hashable, Sendable {
    public var machine: String
    public var error: String?
}

/// One stored version of an artifact (artifact.json ArtifactVersion). label is how the version came:
/// "snapshot" when comment mode saved the newest state. A plain put has no label.
public struct ArtifactVersion: Codable, Hashable, Sendable {
    public var n: Int
    public var at: Date
    public var by: String
    public var files: Int
    public var bytes: Int64
    public var tier: String
    public var local: String?
    public var label: String?

    public init(n: Int, at: Date, by: String, files: Int, bytes: Int64, tier: String, local: String? = nil, label: String? = nil) {
        self.n = n
        self.at = at
        self.by = by
        self.files = files
        self.bytes = bytes
        self.tier = tier
        self.local = local
        self.label = label
    }
}

/// The answer of GET /v1/artifacts/{key}/{name} (artifact.json ArtifactDetail).
public struct ArtifactDetail: Codable, Hashable, Sendable {
    public var artifact: ArtifactRow
    public var versions: [ArtifactVersion]
    public var copies: [ArtifactCopy]
    public var exportFormats: [ArtifactExportFormat]?

    public init(artifact: ArtifactRow, versions: [ArtifactVersion], copies: [ArtifactCopy], exportFormats: [ArtifactExportFormat]? = nil) {
        self.artifact = artifact
        self.versions = versions
        self.copies = copies
        self.exportFormats = exportFormats
    }
}

/// A format of an export of an artifact (artifact.json ArtifactExportFormat). Open set.
public struct ArtifactExportFormat: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let pdf: ArtifactExportFormat = "pdf"
    public static let png: ArtifactExportFormat = "png"
    public static let html: ArtifactExportFormat = "html"
    public static let md: ArtifactExportFormat = "md"
    public static let docx: ArtifactExportFormat = "docx"
}

/// The scope of a share link (artifact.json ArtifactShareScope). Open set.
public struct ArtifactShareScope: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let tailnet: ArtifactShareScope = "tailnet"
    public static let `public`: ArtifactShareScope = "public"
}

/// One scope of a share in the answer of the daemon (artifact.json ArtifactShareScopeInfo).
public struct ArtifactShareScopeInfo: Codable, Equatable, Sendable {
    public var scope: ArtifactShareScope
    public var label: String
    public var detail: String?
    public var available: Bool
    public var reason: String?

    public init(scope: ArtifactShareScope, label: String, detail: String? = nil, available: Bool, reason: String? = nil) {
        self.scope = scope
        self.label = label
        self.detail = detail
        self.available = available
        self.reason = reason
    }
}

/// A share link of an artifact (artifact.json ArtifactShare).
public struct ArtifactShare: Codable, Equatable, Sendable {
    public var id: String
    public var artifact: String
    public var scope: ArtifactShareScope
    public var url: String
    public var version: Int?
    public var label: String?
    public var by: String
    public var createdAt: Date
    public var revokedAt: Date?

    public init(id: String, artifact: String, scope: ArtifactShareScope, url: String, version: Int? = nil, label: String? = nil,
                by: String, createdAt: Date, revokedAt: Date? = nil) {
        self.id = id
        self.artifact = artifact
        self.scope = scope
        self.url = url
        self.version = version
        self.label = label
        self.by = by
        self.createdAt = createdAt
        self.revokedAt = revokedAt
    }
}

/// The body of POST /v1/artifacts/{token}/shares (artifact.json ArtifactShareNew).
public struct ArtifactShareNew: Codable, Equatable, Sendable {
    public var scope: ArtifactShareScope?
    public var version: Int?
    public var label: String?
    public var reuse: Bool?

    public init(scope: ArtifactShareScope? = nil, version: Int? = nil, label: String? = nil, reuse: Bool? = nil) {
        self.scope = scope
        self.version = version
        self.label = label
        self.reuse = reuse
    }
}

/// The answer of GET /v1/artifacts/{token}/shares (artifact.json ArtifactSharesPage).
public struct ArtifactSharesPage: Codable, Equatable, Sendable {
    public var shares: [ArtifactShare]
    public var scopes: [ArtifactShareScopeInfo]

    public init(shares: [ArtifactShare], scopes: [ArtifactShareScopeInfo]) {
        self.shares = shares
        self.scopes = scopes
    }
}

/// The body of an export of an artifact (artifact.json ArtifactExport).
public struct ArtifactExport: Codable, Equatable, Sendable {
    public var format: ArtifactExportFormat
    public var version: Int?
    public var draft: Bool?
    public var board: String?
    public var paper: String?

    public init(format: ArtifactExportFormat, version: Int? = nil, draft: Bool? = nil, board: String? = nil, paper: String? = nil) {
        self.format = format
        self.version = version
        self.draft = draft
        self.board = board
        self.paper = paper
    }
}

/// The body of POST /v1/artifacts/put (artifact.json ArtifactPut).
public struct ArtifactPut: Codable, Hashable, Sendable {
    public var id: String?
    public var dir: String?
    public var name: String?
    public var title: String?
    public var tickets: [String]?
    public var project: String?
    public var to: String?
    public var session: String?
    public var harness: String?
    public var agent: String?
    /// The agent session of the caller. The daemon links the artifact to it when the artifact has no link, or its link is broken.
    public var caller: MergeCaller?

    public init(id: String? = nil, dir: String? = nil, name: String? = nil, title: String? = nil, tickets: [String]? = nil,
                project: String? = nil, to: String? = nil, session: String? = nil, harness: String? = nil, agent: String? = nil,
                caller: MergeCaller? = nil) {
        self.id = id
        self.dir = dir
        self.name = name
        self.title = title
        self.tickets = tickets
        self.project = project
        self.to = to
        self.session = session
        self.harness = harness
        self.agent = agent
        self.caller = caller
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

/// One step of a read that takes more than one MCP call, such as a Claude Design canvas (artifact.json ArtifactReadStep).
public struct ArtifactReadStep: Codable, Hashable, Sendable {
    public var tool: String
    public var forEach: String?
    public var saveAs: String?
    public var note: String?

    enum CodingKeys: String, CodingKey {
        case tool
        case forEach = "for"
        case saveAs = "save_as"
        case note
    }

    public init(tool: String, forEach: String? = nil, saveAs: String? = nil, note: String? = nil) {
        self.tool = tool
        self.forEach = forEach
        self.saveAs = saveAs
        self.note = note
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
    public var steps: [ArtifactReadStep]?
    public var slug: String?
    public var baseVersion: String?
    public var then: String?
    public var saveTo: String?
    public var session: String?
    public var project: String?
    public var stored: String?
    public var isUnchecked: Bool?
    public var id: String?

    enum CodingKeys: String, CodingKey {
        case next, link, reason, account, tool, files, steps, slug, then, session, project, stored, id
        case saveTo = "save_to"
        case baseVersion = "base_version"
        case isUnchecked = "unchecked"
    }

    public init(next: String, link: String? = nil, reason: String? = nil, account: String? = nil, tool: String? = nil,
                files: [ArtifactFile]? = nil, steps: [ArtifactReadStep]? = nil, slug: String? = nil, baseVersion: String? = nil, then: String? = nil,
                saveTo: String? = nil, session: String? = nil, project: String? = nil, stored: String? = nil, isUnchecked: Bool? = nil,
                id: String? = nil) {
        self.next = next
        self.link = link
        self.reason = reason
        self.account = account
        self.tool = tool
        self.files = files
        self.steps = steps
        self.slug = slug
        self.baseVersion = baseVersion
        self.then = then
        self.saveTo = saveTo
        self.session = session
        self.project = project
        self.stored = stored
        self.isUnchecked = isUnchecked
        self.id = id
    }
}

/// The answer of POST /v1/artifacts/put and of the publish route (artifact.json ArtifactAnswer).
public struct ArtifactAnswer: Codable, Hashable, Sendable {
    public var artifact: ArtifactRow
    public var version: Int
    public var next: ArtifactNext
    /// The notes of the check of the bundle. They do not refuse the put.
    public var warnings: [String]?
    /// True when the files had no change. No version was made, and `version` is the newest version.
    public var unchanged: Bool?
    /// What the call did to the link of the artifact. Nil when the call did not try to link.
    public var sessionLink: ArtifactLinkNote?

    public init(artifact: ArtifactRow, version: Int, next: ArtifactNext, warnings: [String]? = nil, unchanged: Bool? = nil,
                sessionLink: ArtifactLinkNote? = nil) {
        self.artifact = artifact
        self.version = version
        self.next = next
        self.warnings = warnings
        self.unchanged = unchanged
        self.sessionLink = sessionLink
    }
}

/// The frame of the daemon after each change of an artifact (artifact.json ArtifactFrame).
public struct ArtifactFrame: Codable, Hashable, Sendable {
    public var type: String
    public var id: String
    public var tickets: [String]
    public var draft: Bool?

    public init(id: String, tickets: [String], draft: Bool? = nil) {
        self.type = "artifact"
        self.id = id
        self.tickets = tickets
        self.draft = draft
    }
}

/// The project targets that the app pushes to each daemon (artifact.json ArtifactTargets).
public struct ArtifactTargets: Codable, Hashable, Sendable {
    public var projects: [String: String]

    public init(projects: [String: String]) {
        self.projects = projects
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
    public var id: String?

    public init(to: String, project: String? = nil, id: String? = nil) {
        self.to = to
        self.project = project
        self.id = id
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
    public var id: String?
    public var tickets: [String]?
    public var name: String?
    public var dir: String?
    public var session: String?
    public var harness: String?
    /// The agent session of the caller. The daemon links the artifact to it when the artifact has no link, or its link is broken.
    public var caller: MergeCaller?

    public init(link: String, id: String? = nil, tickets: [String]? = nil, name: String? = nil, dir: String? = nil,
                session: String? = nil, harness: String? = nil, caller: MergeCaller? = nil) {
        self.link = link
        self.id = id
        self.tickets = tickets
        self.name = name
        self.dir = dir
        self.session = session
        self.harness = harness
        self.caller = caller
    }
}

/// The body of POST /v1/artifacts/{id}/tickets (artifact.json ArtifactTickets).
public struct ArtifactTickets: Codable, Hashable, Sendable {
    public var add: [String]?
    public var remove: [String]?

    public init(add: [String]? = nil, remove: [String]? = nil) {
        self.add = add
        self.remove = remove
    }
}

/// The state of the link of an artifact to one agent session (artifact.json ArtifactSessionState). Open set.
public struct ArtifactSessionState: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// The session is at rest, and the daemon can type into it.
    public static let live: ArtifactSessionState = "live"
    /// The session works, waits or is limited, or the daemon cannot type into it.
    public static let queued: ArtifactSessionState = "queued"
    /// The session ended or failed, or the daemon does not see it.
    public static let broken: ArtifactSessionState = "broken"
    public static let none: ArtifactSessionState = "none"
}

/// An agent session of the daemon: the linked session of an artifact, or one that a person can pick (artifact.json ArtifactSession).
public struct ArtifactSession: Codable, Hashable, Sendable {
    public var id: String
    public var machine: String?
    public var harness: String?
    public var runtime: String?
    public var harnessSession: String?
    public var title: String?
    public var folder: String?
    public var lastTurn: Date?

    public init(id: String, machine: String? = nil, harness: String? = nil, runtime: String? = nil, harnessSession: String? = nil,
                title: String? = nil, folder: String? = nil, lastTurn: Date? = nil) {
        self.id = id
        self.machine = machine
        self.harness = harness
        self.runtime = runtime
        self.harnessSession = harnessSession
        self.title = title
        self.folder = folder
        self.lastTurn = lastTurn
    }
}

/// The link of an artifact to one agent session, as the daemon reads it now (artifact.json ArtifactSessionLink).
public struct ArtifactSessionLink: Codable, Hashable, Sendable {
    public var state: ArtifactSessionState
    public var session: ArtifactSession?
    /// One line for a person.
    public var reason: String?
    public var linkedAt: Date?
    public var by: String?
    public var cause: String?

    public init(state: ArtifactSessionState, session: ArtifactSession? = nil, reason: String? = nil, linkedAt: Date? = nil,
                by: String? = nil, cause: String? = nil) {
        self.state = state
        self.session = session
        self.reason = reason
        self.linkedAt = linkedAt
        self.by = by
        self.cause = cause
    }
}

/// One link in the history of an artifact (artifact.json ArtifactSessionLinkEntry). until is set when a new link or a clear closed it.
public struct ArtifactSessionLinkEntry: Codable, Hashable, Sendable {
    public var session: ArtifactSession
    public var linkedAt: Date
    public var until: Date?
    public var by: String?
    public var cause: String?
    /// The latest version of the artifact at the link.
    public var version: Int

    public init(session: ArtifactSession, linkedAt: Date, until: Date? = nil, by: String? = nil, cause: String? = nil, version: Int) {
        self.session = session
        self.linkedAt = linkedAt
        self.until = until
        self.by = by
        self.cause = cause
        self.version = version
    }
}

/// The answer of GET and POST /v1/artifacts/{id}/session (artifact.json ArtifactSessionPage).
public struct ArtifactSessionPage: Codable, Hashable, Sendable {
    public var artifact: String
    public var link: ArtifactSessionLink
    public var history: [ArtifactSessionLinkEntry]
    /// The running sessions that a person can pick, the newest first.
    public var sessions: [ArtifactSession]

    public init(artifact: String, link: ArtifactSessionLink, history: [ArtifactSessionLinkEntry] = [], sessions: [ArtifactSession] = []) {
        self.artifact = artifact
        self.link = link
        self.history = history
        self.sessions = sessions
    }
}

/// The body of POST /v1/artifacts/{id}/session (artifact.json ArtifactSessionSet). Send one of the three.
public struct ArtifactSessionSet: Codable, Hashable, Sendable {
    public var session: String?
    public var here: MergeCaller?
    public var clear: Bool?

    public init(session: String? = nil, here: MergeCaller? = nil, clear: Bool? = nil) {
        self.session = session
        self.here = here
        self.clear = clear
    }
}

/// What a new, a put or a pull did to the link of an artifact (artifact.json ArtifactLinkNote).
/// result is linked, same, other or none.
public struct ArtifactLinkNote: Codable, Hashable, Sendable {
    public var result: String
    public var link: ArtifactSessionLink

    public init(result: String, link: ArtifactSessionLink) {
        self.result = result
        self.link = link
    }
}

/// The state of the delivery of a batch of comments (artifact.json ArtifactDelivery.state). Open set.
public struct ArtifactDeliveryState: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let queued: ArtifactDeliveryState = "queued"
    /// A feedback wait will take the batch.
    public static let reserved: ArtifactDeliveryState = "reserved"
    public static let sending: ArtifactDeliveryState = "sending"
    public static let delivered: ArtifactDeliveryState = "delivered"
}

/// How the agent got a batch of comments (artifact.json ArtifactDelivery.path). Open set.
public struct ArtifactDeliveryPath: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let wait: ArtifactDeliveryPath = "wait"
    public static let runtime: ArtifactDeliveryPath = "runtime"
    public static let plugin: ArtifactDeliveryPath = "plugin"
    /// A Claude hook gave the batch at the end of a turn.
    public static let stop: ArtifactDeliveryPath = "stop"
    /// A Claude hook added the batch to the next prompt.
    public static let prompt: ArtifactDeliveryPath = "prompt"
}

/// Where a batch of comments is on its way to the agent (artifact.json ArtifactDelivery).
public struct ArtifactDelivery: Codable, Hashable, Sendable {
    public var state: ArtifactDeliveryState
    public var path: ArtifactDeliveryPath?
    /// The id in the session book of the session that got the batch.
    public var session: String?
    public var at: Date?
    /// Why the last try failed.
    public var error: String?
    /// One line for a person.
    public var label: String

    public init(state: ArtifactDeliveryState, path: ArtifactDeliveryPath? = nil, session: String? = nil, at: Date? = nil,
                error: String? = nil, label: String) {
        self.state = state
        self.path = path
        self.session = session
        self.at = at
        self.error = error
        self.label = label
    }
}

/// One batch of comments on an artifact, with its delivery (artifact.json ArtifactFeedback). message holds the text of the comments, so it is private.
public struct ArtifactFeedback: Codable, Hashable, Sendable {
    public var batch: String
    public var artifact: String
    public var name: String
    public var version: Int
    public var count: Int
    /// The ids of the comments that `message` holds, in the order of the message. Absent when the daemon is older.
    public var comments: [String]?
    public var message: String
    public var delivery: ArtifactDelivery

    public init(batch: String, artifact: String, name: String, version: Int, count: Int, comments: [String]? = nil, message: String,
                delivery: ArtifactDelivery) {
        self.batch = batch
        self.artifact = artifact
        self.name = name
        self.version = version
        self.count = count
        self.comments = comments
        self.message = message
        self.delivery = delivery
    }
}

/// The answer of the feedback routes (artifact.json ArtifactFeedbackPage): zero or more batches.
public struct ArtifactFeedbackPage: Codable, Hashable, Sendable {
    public var batches: [ArtifactFeedback]

    public init(batches: [ArtifactFeedback]) { self.batches = batches }
}

/// The body of POST /v1/artifacts/{id}/feedback/wait (artifact.json ArtifactFeedbackWait).
public struct ArtifactFeedbackWait: Codable, Hashable, Sendable {
    public var session: String?
    public var harness: String?
    /// A Go duration, for example "25s".
    public var max: String?

    public init(session: String? = nil, harness: String? = nil, max: String? = nil) {
        self.session = session
        self.harness = harness
        self.max = max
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
