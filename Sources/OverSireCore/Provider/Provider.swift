import Foundation

/// The base of each adapter. Each layer protocol (Tracker, CodeHost, CIProvider, AgentRuntime) refines it.
public protocol Provider: Sendable {
    var id: ProviderID { get }
    var account: AccountID { get }
    var capabilities: Set<Capability> { get }
    var pollPolicy: PollPolicy { get }
    /// Checks the auth and returns the user of the token.
    func probe() async throws -> Identity
    /// Each adapter must poll. Webhooks are an option on top.
    func poll(since: Cursor?) async throws -> EventPage
}

/// An optional feature of an adapter. The UI reads it for labels and settings.
public struct Capability: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public static let intake: Capability = "intake"
    public static let intakeCreate: Capability = "intakeCreate"
    public static let attachments: Capability = "attachments"
    public static let attachmentsRead: Capability = "attachmentsRead"
    public static let timeline: Capability = "timeline"
    public static let labels: Capability = "labels"
    /// The tracker has a priority field. The UI hides the priority menu, chip and column without it.
    public static let priority: Capability = "priority"
    public static let links: Capability = "links"
    public static let relations: Capability = "relations"
    public static let subItems: Capability = "subItems"
    public static let assets: Capability = "assets"
    public static let webhooks: Capability = "webhooks"
    /// The adapter pushes change hints over a long-lived connection (`LiveFeeding`).
    public static let liveFeed: Capability = "liveFeed"
    public static let changeActions: Capability = "changeActions"
    public static let deleteBranch: Capability = "deleteBranch"
    /// The host opens and updates a change request (`ChangeOpening`).
    public static let openChange: Capability = "openChange"
    public static let rerun: Capability = "rerun"
    public static let rerunJob: Capability = "rerunJob"
    public static let cancel: Capability = "cancel"
    public static let logs: Capability = "logs"
    public static let annotations: Capability = "annotations"
    public static let sessionInput: Capability = "sessionInput"
    public static let sessionTail: Capability = "sessionTail"
    public static let sessionStream: Capability = "sessionStream"
    public static let reveal: Capability = "reveal"
    public static let hostFiles: Capability = "hostFiles"
    public static let removeWorkspace: Capability = "removeWorkspace"
    public static let sessionHistory: Capability = "sessionHistory"
    public static let questions: Capability = "questions"
    /// A start with a key gives the live session of the key (OVERSIRE-318). Enhance needs it.
    public static let sessionKey: Capability = "sessionKey"
    /// POST /v1/sessions/{id}/handover moves a session between chat and terminal (OVERSIRE-361).
    public static let sessionHandover: Capability = "sessionHandover"
    /// The runtime lists its agent kinds and starts them (`RuntimeAgentListing`).
    public static let agentKinds: Capability = "agentKinds"
    /// The daemon runs runbooks (OVERSIRE-349).
    public static let runbooks: Capability = "runbooks"
    public static let cloudDispatch: Capability = "cloudDispatch"
    public static let projectSettings: Capability = "projectSettings"
    public static let projectSettingsEdit: Capability = "projectSettingsEdit"
    public static let itemSearch: Capability = "itemSearch"
    /// The adapter finds one item of the workspace by its key (`ItemKeyResolving`).
    public static let itemKeys: Capability = "itemKeys"
    public static let changeSearch: Capability = "changeSearch"
    public static let collaborators: Capability = "collaborators"
    public static let commitChecks: Capability = "commitChecks"
    /// The adapter reads the files and the patches of a change (`ChangeFilesReading`).
    public static let changeFiles: Capability = "changeFiles"
    public static let dispatch: Capability = "dispatch"
    public static let gates: Capability = "gates"
    /// The adapter polls the runs of one commit (`CommitPolling`).
    public static let commitPolling: Capability = "commitPolling"
    public static let epics: Capability = "epics"
    /// The adapter posts epic updates with a health (`EpicUpdating`).
    public static let epicHealth: Capability = "epicHealth"
    /// The adapter writes the start and due dates of an item (`ItemPatch.startDate`, `dueDate`).
    public static let dates: Capability = "dates"
    /// The adapter writes the estimate of an item (`ItemPatch.estimate`).
    public static let estimate: Capability = "estimate"
}

/// The user of a token.
public struct Identity: Hashable, Sendable, Codable {
    public let person: PersonRef
    public let scopes: [String]

    public init(person: PersonRef, scopes: [String] = []) {
        self.person = person
        self.scopes = scopes
    }
}

/// An opaque poll position. Only the adapter reads it.
public struct Cursor: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init<T: Encodable>(encoding value: T) throws {
        rawValue = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// The JSON value in the cursor. Nil when the text is not JSON of `T`.
    public func decoded<T: Decodable>(as type: T.Type) -> T? {
        try? JSONDecoder().decode(T.self, from: Data(rawValue.utf8))
    }
}

public struct EventPage: Sendable {
    public let events: [ProviderEvent]
    public let cursor: Cursor
    public let retryAfter: Duration?
    /// The quota from the poll answers. It saves a call to RateReporting.
    public let budget: RateBudget?
    /// A subject is in progress (a running build). The account polls at the active interval.
    public let busy: Bool
    /// The adapter had no usable cursor and set a new start. The page has no events of the gap.
    /// A caller that had a cursor must read all data again.
    public let baseline: Bool

    public init(events: [ProviderEvent], cursor: Cursor, retryAfter: Duration? = nil, budget: RateBudget? = nil,
                busy: Bool = false, baseline: Bool = false) {
        self.events = events
        self.cursor = cursor
        self.retryAfter = retryAfter
        self.budget = budget
        self.busy = busy
        self.baseline = baseline
    }
}

/// How often the app may poll a vendor. Plane allows 3,600 requests an hour, GitHub 5,000.
public struct PollPolicy: Hashable, Sendable {
    public let minInterval: Duration
    public let requestsPerHour: Int

    public init(minInterval: Duration, requestsPerHour: Int) {
        self.minInterval = minInterval
        self.requestsPerHour = requestsPerHour
    }
}

public struct WebhookRegistration: Hashable, Sendable, Codable {
    public let id: String
    public let url: URL
    public let secret: String?   // only in the answer to register
    public let active: Bool

    public init(id: String, url: URL, secret: String? = nil, active: Bool = true) {
        self.id = id
        self.url = url
        self.secret = secret
        self.active = active
    }
}

public protocol WebhookManaging: Provider {
    func webhooks() async throws -> [WebhookRegistration]
    func register(url: URL) async throws -> WebhookRegistration
    func unregister(_ id: String) async throws
}

public struct RateBudget: Codable, Hashable, Sendable {
    public let limit: Int
    public let remaining: Int
    public let resetAt: Date

    public init(limit: Int, remaining: Int, resetAt: Date) {
        self.limit = limit
        self.remaining = remaining
        self.resetAt = resetAt
    }

    public var used: Double { limit > 0 ? Double(limit - remaining) / Double(limit) : 0 }
}

public protocol RateReporting: Provider {
    func budget() async throws -> RateBudget
}

extension Duration {
    public var timeInterval: TimeInterval {
        let c = components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1e18
    }
}
