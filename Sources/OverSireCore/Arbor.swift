import Foundation

// The Arbor hub of a machine (arbor.json, OVERSIRE-1062). The daemon runs the hub when no hub runs,
// or uses the hub of the user. The app builds Arbor links from these addresses (OVERSIRE-1063).

/// The state of the Arbor hub on a machine. An open set.
public struct ArborStateName: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// The setting `arbor.enabled` is off, or a test daemon has no own home.
    public static let off: ArborStateName = "off"
    /// The daemon starts its own hub.
    public static let starting: ArborStateName = "starting"
    /// A hub answers.
    public static let running: ArborStateName = "running"
    /// The hub of another owner is older than `minVersion`.
    public static let old: ArborStateName = "old"
    /// The last pass failed.
    public static let failed: ArborStateName = "failed"
    /// The system has no Arbor hub (Windows).
    public static let unsupported: ArborStateName = "unsupported"
}

/// The Arbor hub of a machine, in the answer of GET /v1/whoami (DaemonInfo.arbor).
public struct ArborInfo: Codable, Hashable, Sendable {
    public var state: ArborStateName
    /// The version of the running Arbor hub, for example 0.3.0.
    public var version: String?
    /// The loopback base address, for example http://127.0.0.1:7691.
    public var loopback: String?
    /// The tailnet base address, for example http://mbp.tail1234.ts.net:7691.
    public var tailnet: String?

    public init(state: ArborStateName, version: String? = nil, loopback: String? = nil, tailnet: String? = nil) {
        self.state = state
        self.version = version
        self.loopback = loopback
        self.tailnet = tailnet
    }
}

/// The answer of GET /v1/arbor, PUT /v1/arbor/settings and POST /v1/arbor/sync.
public struct ArborState: Codable, Hashable, Sendable {
    public var state: ArborStateName
    public var version: String?
    public var loopback: String?
    public var tailnet: String?
    /// The setting `arbor.enabled`.
    public var enabled: Bool
    /// `oversire` for the hub of the daemon, else the owner in `server.json`.
    public var owner: String?
    public var pid: Int?
    /// The ARBOR_HOME of the hub. Nil: the shared hub of the user.
    public var home: String?
    /// The first Arbor version with the hub.
    public var minVersion: String
    /// The roots of the hub.
    public var workspaces: [String]
    /// The review folders of the daemon.
    public var folders: [String]
    public var error: String?
    public var checkedAt: Date?

    public init(state: ArborStateName, version: String? = nil, loopback: String? = nil, tailnet: String? = nil,
                enabled: Bool, owner: String? = nil, pid: Int? = nil, home: String? = nil, minVersion: String,
                workspaces: [String], folders: [String], error: String? = nil, checkedAt: Date? = nil) {
        self.state = state
        self.version = version
        self.loopback = loopback
        self.tailnet = tailnet
        self.enabled = enabled
        self.owner = owner
        self.pid = pid
        self.home = home
        self.minVersion = minVersion
        self.workspaces = workspaces
        self.folders = folders
        self.error = error
        self.checkedAt = checkedAt
    }
}

/// The body of PUT /v1/arbor/settings.
public struct ArborSettings: Codable, Hashable, Sendable {
    public var enabled: Bool
    /// The program that makes the change, for example cli or app@mbp.
    public var via: String?

    public init(enabled: Bool, via: String? = nil) {
        self.enabled = enabled
        self.via = via
    }
}
