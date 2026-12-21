import Foundation

// ─── Pace ────────────────────────────────────────────────────────────────────
// The JSON form is in Contract/schema/pace.json. The home daemon computes the pace of each agent account;
// the app and the CLI read GET /v1/pace.

/// The state of a window or an account. Open set.
public struct PaceLevel: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let onPace: PaceLevel = "on_pace"
    public static let ahead: PaceLevel = "ahead"
    public static let atReserve: PaceLevel = "at_reserve"
    public static let off: PaceLevel = "off"
    public static let unread: PaceLevel = "unread"
    public static let failed: PaceLevel = "failed"

    /// New automatic starts wait on ahead, at_reserve and failed.
    public var holdsStarts: Bool { self == .ahead || self == .atReserve || self == .failed }

    /// The order is off, unread, on_pace, failed, ahead, at_reserve.
    public var rank: Int {
        switch self {
        case .off: 0
        case .unread: 1
        case .onPace: 2
        case .failed: 3
        case .ahead: 4
        case .atReserve: 5
        default: 0
        }
    }
}

/// The part of a window, in percent, that automatic work keeps for the user.
public struct PaceReserve: Codable, Hashable, Sendable {
    public var fiveHour: Int
    public var week: Int
    public var month: Int

    public init(fiveHour: Int, week: Int, month: Int) {
        self.fiveHour = fiveHour
        self.week = week
        self.month = month
    }
}

/// A kind of automatic work.
public enum PaceWork: String, Codable, Hashable, Sendable, CaseIterable { case run, autopilot, delegated }

/// The kinds of automatic work that the states ahead, at_reserve and failed hold.
public struct PaceApplies: Codable, Hashable, Sendable {
    public var runs: Bool
    public var autopilot: Bool
    public var delegated: Bool

    public init(runs: Bool, autopilot: Bool, delegated: Bool) {
        self.runs = runs
        self.autopilot = autopilot
        self.delegated = delegated
    }
}

/// What an account does with the settings.
public enum PaceOverride: String, Codable, Hashable, Sendable, CaseIterable { case follow, off, custom }

/// What happens to the workers of an account at the reserve.
public enum PaceAtReserve: String, Codable, Hashable, Sendable, CaseIterable { case park, hold }

/// How parked workers wake.
public enum PaceWake: String, Codable, Hashable, Sendable, CaseIterable { case pace, reset }

/// The setting of one account. An account that is not in the list follows the settings.
public struct PaceAccountSetting: Codable, Hashable, Sendable {
    public var account: AgentAccountID
    public var off: Bool?
    public var reserve: PaceReserve?

    public init(account: AgentAccountID, off: Bool? = nil, reserve: PaceReserve? = nil) {
        self.account = account
        self.off = off
        self.reserve = reserve
    }
}

/// The pace settings on home, and the body of PUT /v1/pace/settings. via is set only in the PUT body.
public struct PaceSettings: Codable, Hashable, Sendable {
    /// The daemon sets the revision. A PUT sends the revision that it read.
    public var revision: Int
    public var updatedAt: Date?
    public var updatedBy: String?
    public var on: Bool
    public var reserve: PaceReserve
    public var margin: Int
    public var atReserve: PaceAtReserve
    public var wake: PaceWake
    public var applies: PaceApplies
    public var accounts: [PaceAccountSetting]?
    public var via: String?

    public init(revision: Int, updatedAt: Date? = nil, updatedBy: String? = nil, on: Bool, reserve: PaceReserve, margin: Int,
                atReserve: PaceAtReserve, wake: PaceWake, applies: PaceApplies, accounts: [PaceAccountSetting]? = nil, via: String? = nil) {
        self.revision = revision
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
        self.on = on
        self.reserve = reserve
        self.margin = margin
        self.atReserve = atReserve
        self.wake = wake
        self.applies = applies
        self.accounts = accounts
        self.via = via
    }

    /// On, with a reserve of 20 % for 5 h windows and 10 % for week and month windows, margin 5, park and wake on pace.
    public static let defaults = PaceSettings(revision: 0, on: true, reserve: PaceReserve(fiveHour: 20, week: 10, month: 10), margin: 5,
                                              atReserve: .park, wake: .pace, applies: PaceApplies(runs: true, autopilot: true, delegated: true))
}

/// One plan limit window with its pace. line, used and headroom are in percent.
public struct PaceWindow: Codable, Hashable, Sendable {
    /// The WindowRef: the key, or key/scope.
    public var ref: String
    /// 0: not known.
    public var minutes: Int
    public var used: Double
    /// The part of the window that automatic work may use by now. 0 when the window is unread.
    public var line: Double
    public var reserve: Int
    /// 100 − reserve − used.
    public var headroom: Double
    public var state: PaceLevel
    public var resetsAt: Date?
    /// When new automatic starts go again.
    public var until: Date?
    /// When the use reaches the reserve at the rate of the last hour.
    public var reserveAt: Date?

    public init(ref: String, minutes: Int, used: Double, line: Double, reserve: Int, headroom: Double, state: PaceLevel,
                resetsAt: Date? = nil, until: Date? = nil, reserveAt: Date? = nil) {
        self.ref = ref
        self.minutes = minutes
        self.used = used
        self.line = line
        self.reserve = reserve
        self.headroom = headroom
        self.state = state
        self.resetsAt = resetsAt
        self.until = until
        self.reserveAt = reserveAt
    }
}

/// The pace of one account. The worst window sets the state.
public struct PaceState: Codable, Hashable, Sendable, Identifiable {
    public var id: AgentAccountID { account }
    public var account: AgentAccountID
    public var harness: String
    public var plan: String?
    /// The id of the defined account (AgentAccountDef) that this account matches.
    public var defined: String?
    public var machines: [MachineName]
    public var state: PaceLevel
    /// The WindowRef of the window that sets the state.
    public var worst: String?
    /// Those of the worst window, or 0 when there is none.
    public var line: Double
    public var used: Double
    public var headroom: Double
    /// The until of the worst window.
    public var until: Date?
    /// When parked workers wake.
    public var wakeAt: Date?
    /// When the state began.
    public var since: Date?
    public var override: PaceOverride
    /// That of the settings, or the reserve of the account.
    public var reserve: PaceReserve
    public var windows: [PaceWindow]

    public init(account: AgentAccountID, harness: String, plan: String? = nil, defined: String? = nil, machines: [MachineName],
                state: PaceLevel, worst: String? = nil, line: Double = 0, used: Double = 0, headroom: Double = 0, until: Date? = nil,
                wakeAt: Date? = nil, since: Date? = nil, override: PaceOverride = .follow, reserve: PaceReserve, windows: [PaceWindow]) {
        self.account = account
        self.harness = harness
        self.plan = plan
        self.defined = defined
        self.machines = machines
        self.state = state
        self.worst = worst
        self.line = line
        self.used = used
        self.headroom = headroom
        self.until = until
        self.wakeAt = wakeAt
        self.since = since
        self.override = override
        self.reserve = reserve
        self.windows = windows
    }
}

/// The answer of GET /v1/pace on home. The accounts are in the order of their state, the worst first.
public struct PacePage: Codable, Hashable, Sendable {
    public var settings: PaceSettings
    public var accounts: [PaceState]
    /// The machine that computed the pace.
    public var home: MachineName?
    public var at: Date

    public init(settings: PaceSettings, accounts: [PaceState], home: MachineName? = nil, at: Date) {
        self.settings = settings
        self.accounts = accounts
        self.home = home
        self.at = at
    }
}

/// Why the new automatic starts of an account wait.
public struct PaceHold: Codable, Hashable, Sendable {
    public var account: AgentAccountID
    public var harness: String?
    public var state: PaceLevel
    public var window: String?
    public var until: Date?
    public var text: String

    public init(account: AgentAccountID, harness: String? = nil, state: PaceLevel, window: String? = nil, until: Date? = nil, text: String) {
        self.account = account
        self.harness = harness
        self.state = state
        self.window = window
        self.until = until
        self.text = text
    }
}
