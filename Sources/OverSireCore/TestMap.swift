import Foundation

// The test map of a repo. Contract: test-map.json.

public enum TestMapKind: String, Codable, Hashable, Sendable, CaseIterable { case swiftpm, go, xcode, node, cargo, ai, manual }
public enum TestMapState: String, Codable, Hashable, Sendable, CaseIterable { case active, off }
/// What a changed path selects: every test, no test or the listed units.
public enum TestMapTarget: String, Codable, Hashable, Sendable, CaseIterable { case all, none, units }
public enum TestMapSource: String, Codable, Hashable, Sendable, CaseIterable { case `default`, user, ai }
public enum TestMapAction: String, Codable, Hashable, Sendable, CaseIterable {
    case created, edited, refreshed, proposed, approved, rejected, restored
}

public struct TestMapRule: Codable, Hashable, Sendable {
    public var glob: String
    public var target: TestMapTarget
    public var units: [String]?
    public var source: TestMapSource?
    public var note: String?

    public init(glob: String, target: TestMapTarget, units: [String]? = nil, source: TestMapSource? = nil, note: String? = nil) {
        self.glob = glob
        self.target = target
        self.units = units
        self.source = source
        self.note = note
    }
}

public struct TestMapUnit: Codable, Hashable, Sendable {
    public var name: String
    public var globs: [String]
    public var args: [String]?

    public init(name: String, globs: [String], args: [String]? = nil) {
        self.name = name
        self.globs = globs
        self.args = args
    }
}

public struct TestMapSuite: Codable, Hashable, Sendable {
    /// `<kind>:<root>`.
    public var id: String
    public var kind: TestMapKind
    public var root: String
    public var command: [String]?
    public var units: [TestMapUnit]?
    public var rules: [TestMapRule]?
    public var options: [String: String]?

    public init(id: String, kind: TestMapKind, root: String, command: [String]? = nil, units: [TestMapUnit]? = nil,
                rules: [TestMapRule]? = nil, options: [String: String]? = nil) {
        self.id = id
        self.kind = kind
        self.root = root
        self.command = command
        self.units = units
        self.rules = rules
        self.options = options
    }
}

/// A change that waits for approval.
public struct TestMapProposal: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, Hashable, Sendable { case draft, check }

    public var mode: Mode
    /// The revision that the proposal follows.
    public var base: Int
    public var suites: [TestMapSuite]
    public var notes: [String]?
    public var engine: String?
    public var at: Date

    public init(mode: Mode, base: Int, suites: [TestMapSuite], notes: [String]? = nil, engine: String? = nil, at: Date) {
        self.mode = mode
        self.base = base
        self.suites = suites
        self.notes = notes
        self.engine = engine
        self.at = at
    }
}

public struct TestMap: Codable, Hashable, Sendable {
    public var repo: String
    public var revision: Int
    public var state: TestMapState
    public var suites: [TestMapSuite]
    public var pending: TestMapProposal?
    public var updatedAt: Date
    public var updatedBy: String?

    public init(repo: String, revision: Int, state: TestMapState, suites: [TestMapSuite], pending: TestMapProposal? = nil,
                updatedAt: Date, updatedBy: String? = nil) {
        self.repo = repo
        self.revision = revision
        self.state = state
        self.suites = suites
        self.pending = pending
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
    }
}

/// One entry of the history of a test map.
public struct TestMapRevision: Codable, Hashable, Sendable {
    public var repo: String
    public var revision: Int
    public var at: Date
    public var actorType: ActorType
    public var actor: String
    public var via: String?
    public var action: TestMapAction
    public var summary: String?
    public var map: TestMap

    public init(repo: String, revision: Int, at: Date, actorType: ActorType, actor: String, via: String? = nil,
                action: TestMapAction, summary: String? = nil, map: TestMap) {
        self.repo = repo
        self.revision = revision
        self.at = at
        self.actorType = actorType
        self.actor = actor
        self.via = via
        self.action = action
        self.summary = summary
        self.map = map
    }
}
