import Foundation

// ─── Agent accounts ─────────────────────────────────────────────────────────
// The JSON form is in Contract/schema/agent-account.json.
// The names start with Agent: AgentBinder exports Limits, LimitWindow and WindowKey.

/// The agent-wire account id. Opaque and stable, never an email.
public struct AgentAccountID: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }
}

/// How the harness logs in. Open set.
public struct AgentLogin: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let subscription: AgentLogin = "subscription"
    /// A saved API key. It gets no limit numbers.
    public static let apiKey: AgentLogin = "api_key"
    public static let token: AgentLogin = "token"
    public static let unknown: AgentLogin = "unknown"
}

public enum AgentLimitLevel: String, Codable, Hashable, Sendable, CaseIterable {
    case ok, warn, high, reached, unknown

    /// The order is unknown, ok, warn, high, reached.
    public var rank: Int {
        switch self {
        case .unknown: 0
        case .ok: 1
        case .warn: 2
        case .high: 3
        case .reached: 4
        }
    }
}

public enum AgentAccountSource: String, Codable, Hashable, Sendable, CaseIterable { case session, probe, event }

/// Where the login is: a harness login on one machine, or an agent secret on home.
public struct AgentAccountOrigin: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable { case login, secret }

    public var kind: Kind
    public var machine: MachineName?
    /// user, or the name of a visor harness with its own login home.
    public var home: String?
    public var scope: String?
    public var agent: String?
    public var key: String?

    public init(kind: Kind, machine: MachineName? = nil, home: String? = nil, scope: String? = nil,
                agent: String? = nil, key: String? = nil) {
        self.kind = kind
        self.machine = machine
        self.home = home
        self.scope = scope
        self.agent = agent
        self.key = key
    }

    public static func login(machine: MachineName, home: String) -> AgentAccountOrigin {
        AgentAccountOrigin(kind: .login, machine: machine, home: home)
    }

    public static func secret(scope: String, agent: String, key: String) -> AgentAccountOrigin {
        AgentAccountOrigin(kind: .secret, scope: scope, agent: agent, key: key)
    }
}

/// The agent-wire window key. Open set.
public struct AgentLimitWindowKey: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let fiveHour: AgentLimitWindowKey = "five_hour"
    public static let daily: AgentLimitWindowKey = "daily"
    public static let weekly: AgentLimitWindowKey = "weekly"
    public static let monthly: AgentLimitWindowKey = "monthly"
    public static let custom: AgentLimitWindowKey = "custom"
}

/// The use of one plan limit window.
public struct AgentLimitWindow: Codable, Hashable, Sendable {
    public var key: AgentLimitWindowKey
    public var scope: String?
    public var minutes: Int                 // 0: not known
    public var usedPercent: Double
    /// An upper bound: the use is below this percent, and usedPercent is 0.
    public var below: Double?
    public var resetsAt: Date?
    public var level: AgentLimitLevel
    public var fullAt: Date?

    public init(key: AgentLimitWindowKey, scope: String? = nil, minutes: Int, usedPercent: Double, below: Double? = nil,
                resetsAt: Date? = nil, level: AgentLimitLevel, fullAt: Date? = nil) {
        self.key = key
        self.scope = scope
        self.minutes = minutes
        self.usedPercent = usedPercent
        self.below = below
        self.resetsAt = resetsAt
        self.level = level
        self.fullAt = fullAt
    }

    /// The WindowRef: key, or key/scope.
    public var ref: String { scope.map { "\(key.rawValue)/\($0)" } ?? key.rawValue }
}

public struct AgentLimits: Codable, Hashable, Sendable {
    /// The vendor refused the last call on a limit.
    public var rejected: Bool
    public var windows: [AgentLimitWindow]

    public init(rejected: Bool, windows: [AgentLimitWindow]) {
        self.rejected = rejected
        self.windows = windows
    }
}

/// Why the account has no numbers.
public struct AgentAccountError: Codable, Hashable, Sendable {
    public enum Code: String, Codable, Hashable, Sendable { case unsupported, unavailable, failed }

    public var code: Code
    public var message: String?

    public init(code: Code, message: String? = nil) {
        self.code = code
        self.message = message
    }
}

/// One agent account, as home merged it.
public struct AgentAccount: Codable, Hashable, Sendable, Identifiable {
    public var id: AgentAccountID
    public var harness: String
    public var login: AgentLogin
    public var plan: String?
    public var origins: [AgentAccountOrigin]
    public var machines: [MachineName]
    public var limits: AgentLimits?
    /// The worst level of the windows.
    public var level: AgentLimitLevel
    public var readAt: Date
    public var source: AgentAccountSource
    public var error: AgentAccountError?
    /// The id of the defined account (AgentAccountDef) that this account matches.
    public var defined: String?

    public init(id: AgentAccountID, harness: String, login: AgentLogin, plan: String? = nil, origins: [AgentAccountOrigin],
                machines: [MachineName], limits: AgentLimits? = nil, level: AgentLimitLevel, readAt: Date,
                source: AgentAccountSource, error: AgentAccountError? = nil, defined: String? = nil) {
        self.id = id
        self.harness = harness
        self.login = login
        self.plan = plan
        self.origins = origins
        self.machines = machines
        self.limits = limits
        self.level = level
        self.readAt = readAt
        self.source = source
        self.error = error
        self.defined = defined
    }
}

/// One acknowledge record on home.
public struct AgentAccountAck: Codable, Hashable, Sendable {
    public var account: AgentAccountID
    public var window: String               // WindowRef
    public var level: AgentLimitLevel
    public var resetsAt: Date?
    public var by: String
    public var at: Date

    public init(account: AgentAccountID, window: String, level: AgentLimitLevel, resetsAt: Date? = nil, by: String, at: Date) {
        self.account = account
        self.window = window
        self.level = level
        self.resetsAt = resetsAt
        self.by = by
        self.at = at
    }
}

/// The body of POST /v1/agent-accounts/ack. No account: all accounts. No window: each window at warn or higher.
public struct AgentAccountAckRequest: Codable, Hashable, Sendable {
    public var account: AgentAccountID?
    public var window: String?
    public var level: AgentLimitLevel?
    public var undo: Bool?
    public var via: String?
    public var agent: String?

    public init(account: AgentAccountID? = nil, window: String? = nil, level: AgentLimitLevel? = nil, undo: Bool? = nil,
                via: String? = nil, agent: String? = nil) {
        self.account = account
        self.window = window
        self.level = level
        self.undo = undo
        self.via = via
        self.agent = agent
    }
}

public struct AgentAccountAckResult: Codable, Hashable, Sendable {
    public var acks: [AgentAccountAck]

    public init(acks: [AgentAccountAck]) { self.acks = acks }
}

/// The level settings on home. via is set only in the PUT body.
public struct AgentLimitLevels: Codable, Hashable, Sendable {
    public var warnAt: Int
    public var highAt: Int
    public var via: String?

    public init(warnAt: Int, highAt: Int, via: String? = nil) {
        self.warnAt = warnAt
        self.highAt = highAt
        self.via = via
    }

    public static let defaults = AgentLimitLevels(warnAt: 70, highAt: 90)
}

/// The answer of GET /v1/agent-accounts on home.
public struct AgentAccountsPage: Codable, Hashable, Sendable {
    public var accounts: [AgentAccount]
    public var acks: [AgentAccountAck]
    public var levels: AgentLimitLevels
    public var home: MachineName?
    /// The defined accounts. nil: home has no feature agent-defs.
    public var defined: [AgentAccountView]?

    public init(accounts: [AgentAccount], acks: [AgentAccountAck], levels: AgentLimitLevels, home: MachineName? = nil,
                defined: [AgentAccountView]? = nil) {
        self.accounts = accounts
        self.acks = acks
        self.levels = levels
        self.home = home
        self.defined = defined
    }
}

/// The body of POST /v1/agent-accounts/report on home: the accounts that one daemon read.
public struct AgentAccountReport: Codable, Hashable, Sendable {
    public var machine: MachineName
    public var accounts: [AgentAccount]
    public var at: Date

    public init(machine: MachineName, accounts: [AgentAccount], at: Date) {
        self.machine = machine
        self.accounts = accounts
        self.at = at
    }
}
