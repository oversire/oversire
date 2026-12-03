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

/// A folder or a file that a unit reads. `deep`: the folder and all its subfolders.
public struct TestRead: Codable, Hashable, Sendable {
    public var path: String
    public var deep: Bool?

    public init(path: String, deep: Bool? = nil) {
        self.path = path
        self.deep = deep
    }
}

public struct TestGraphUnit: Codable, Hashable, Sendable {
    public var name: String
    public var label: String?
    public var reads: [TestRead]
    public var deps: [String]?
    public var args: [String]?

    public init(name: String, label: String? = nil, reads: [TestRead], deps: [String]? = nil, args: [String]? = nil) {
        self.name = name
        self.label = label
        self.reads = reads
        self.deps = deps
        self.args = args
    }
}

/// The units of one suite that an adapter reads from the build manifests. Derived data, not a part of the map.
public struct TestGraph: Codable, Hashable, Sendable {
    public var repo: String
    public var suite: String
    public var kind: TestMapKind
    public var version: Int
    public var base: String?
    public var branch: String?
    public var manifest: String
    public var units: [TestGraphUnit]
    public var imports: [String: [String]]?
    public var builtAt: Date
    public var machine: String?

    public init(repo: String, suite: String, kind: TestMapKind, version: Int, base: String? = nil, branch: String? = nil,
                manifest: String, units: [TestGraphUnit], imports: [String: [String]]? = nil, builtAt: Date, machine: String? = nil) {
        self.repo = repo
        self.suite = suite
        self.kind = kind
        self.version = version
        self.base = base
        self.branch = branch
        self.manifest = manifest
        self.units = units
        self.imports = imports
        self.builtAt = builtAt
        self.machine = machine
    }
}

public struct TestDirCount: Codable, Hashable, Sendable {
    public var dir: String
    public var files: Int

    public init(dir: String, files: Int) {
        self.dir = dir
        self.files = files
    }
}

/// The files that no unit reads and no rule matches. A change to one runs all units.
public struct TestUnmapped: Codable, Hashable, Sendable {
    public var files: Int
    public var dirs: [TestDirCount]
    public var base: String?

    public init(files: Int, dirs: [TestDirCount], base: String? = nil) {
        self.files = files
        self.dirs = dirs
        self.base = base
    }
}

/// A unit that failed in a full run while the ledger had a pass for its key: a possible map error.
public struct TestSuspect: Codable, Hashable, Sendable {
    public var suite: String
    public var unit: String
    public var run: String
    public var at: Date

    public init(suite: String, unit: String, run: String, at: Date) {
        self.suite = suite
        self.unit = unit
        self.run = run
        self.at = at
    }
}

/// A test map with its graphs, the unmapped files and the suspects. The JSON has the map fields at the top level.
public struct TestMapView: Codable, Hashable, Sendable {
    public var map: TestMap
    public var graphs: [TestGraph]?
    public var unmapped: TestUnmapped?
    public var suspects: [TestSuspect]?

    public init(map: TestMap, graphs: [TestGraph]? = nil, unmapped: TestUnmapped? = nil, suspects: [TestSuspect]? = nil) {
        self.map = map
        self.graphs = graphs
        self.unmapped = unmapped
        self.suspects = suspects
    }

    private enum CodingKeys: String, CodingKey { case graphs, unmapped, suspects }

    public init(from decoder: Decoder) throws {
        map = try TestMap(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        graphs = try c.decodeIfPresent([TestGraph].self, forKey: .graphs)
        unmapped = try c.decodeIfPresent(TestUnmapped.self, forKey: .unmapped)
        suspects = try c.decodeIfPresent([TestSuspect].self, forKey: .suspects)
    }

    public func encode(to encoder: Encoder) throws {
        try map.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(graphs, forKey: .graphs)
        try c.encodeIfPresent(unmapped, forKey: .unmapped)
        try c.encodeIfPresent(suspects, forKey: .suspects)
    }
}

/// The answer of GET /v1/test-maps.
public struct TestMapsPage: Codable, Hashable, Sendable {
    public var maps: [TestMapView]
    public init(maps: [TestMapView]) { self.maps = maps }
}

/// The answer of GET /v1/test-maps/history. Newest first.
public struct TestMapHistory: Codable, Hashable, Sendable {
    public var revisions: [TestMapRevision]
    public init(revisions: [TestMapRevision]) { self.revisions = revisions }
}

/// The paths of a checkout for an AI draft. Paths only, never file text.
public struct TestMapOutline: Codable, Hashable, Sendable {
    public var repo: String
    public var head: String?
    public var paths: [String]
    public var dirs: [TestDirCount]
    public var manifests: [String]
    public var ciCommands: [String]?
    public var truncated: Bool?

    public init(repo: String, head: String? = nil, paths: [String], dirs: [TestDirCount], manifests: [String],
                ciCommands: [String]? = nil, truncated: Bool? = nil) {
        self.repo = repo
        self.head = head
        self.paths = paths
        self.dirs = dirs
        self.manifests = manifests
        self.ciCommands = ciCommands
        self.truncated = truncated
    }
}

/// The body of PUT /v1/test-maps.
public struct TestMapPut: Codable, Hashable, Sendable {
    public var base: Int
    public var state: TestMapState
    public var suites: [TestMapSuite]
    public var project: String?

    public init(base: Int, state: TestMapState, suites: [TestMapSuite], project: String? = nil) {
        self.base = base
        self.state = state
        self.suites = suites
        self.project = project
    }
}

/// The body of POST /v1/test-maps/restore.
public struct TestMapRestore: Codable, Hashable, Sendable {
    public var revision: Int
    public var base: Int
    public var project: String?

    public init(revision: Int, base: Int, project: String? = nil) {
        self.revision = revision
        self.base = base
        self.project = project
    }
}

/// The body of POST /v1/test-maps/decide. `suites` holds an edit of the proposal.
public struct TestMapDecide: Codable, Hashable, Sendable {
    public var approve: Bool
    public var base: Int
    public var suites: [TestMapSuite]?
    public var project: String?

    public init(approve: Bool, base: Int, suites: [TestMapSuite]? = nil, project: String? = nil) {
        self.approve = approve
        self.base = base
        self.suites = suites
        self.project = project
    }
}

/// The body of POST /v1/test-maps/explain.
public struct TestMapExplain: Codable, Hashable, Sendable {
    public var dir: String
    public var argv: [String]

    public init(dir: String, argv: [String]) {
        self.dir = dir
        self.argv = argv
    }
}

/// A frame of GET /v1/connect: a test map changed on home.
public struct TestMapFrame: Codable, Hashable, Sendable {
    public var type: String
    public var repo: String
    public var revision: Int

    public init(type: String = "testMap", repo: String, revision: Int) {
        self.type = type
        self.repo = repo
        self.revision = revision
    }
}

/// The answer of GET /v1/test-maps/export, for a new home.
public struct TestMapExport: Codable, Hashable, Sendable {
    public var maps: [TestMap]
    public var revisions: [TestMapRevision]
    public var settings: [VerifyRepoSettings]

    public init(maps: [TestMap], revisions: [TestMapRevision], settings: [VerifyRepoSettings]) {
        self.maps = maps
        self.revisions = revisions
        self.settings = settings
    }
}

/// A pass of one test unit, by unit key.
public struct UnitPass: Codable, Hashable, Sendable {
    public var key: String
    public var repo: String
    public var suite: String
    public var unit: String
    public var run: String
    public var machine: String
    public var at: Date

    public init(key: String, repo: String, suite: String, unit: String, run: String, machine: String, at: Date) {
        self.key = key
        self.repo = repo
        self.suite = suite
        self.unit = unit
        self.run = run
        self.machine = machine
        self.at = at
    }
}

public struct UnitPassQuery: Codable, Hashable, Sendable {
    public var keys: [String]
    public init(keys: [String]) { self.keys = keys }
}

public struct UnitPassesPage: Codable, Hashable, Sendable {
    public var passes: [UnitPass]
    public init(passes: [UnitPass]) { self.passes = passes }
}
