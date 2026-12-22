import Foundation

// ─── Cloud alerts ───────────────────────────────────────────────────────────
// The JSON form is in Contract/schema/alerts.json.

/// The kind of request that a wait shows. Open set.
public struct AlertRequest: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    public static let permission: AlertRequest = "permission"
    public static let question: AlertRequest = "question"
    public static let plan: AlertRequest = "plan"
    /// A question at the end of a turn.
    public static let turnQuestion: AlertRequest = "turnQuestion"
    public static let verifyQueue: AlertRequest = "verifyQueue"
}

public enum AlertAgent: String, Codable, Hashable, Sendable, CaseIterable { case main, helper }

/// What ended a wait.
public enum WaitEnd: String, Codable, Hashable, Sendable, CaseIterable {
    case answer, prompt, agent, sessionEnd, gone
}

/// Why the cloud sent no alert.
public enum SkipReason: String, Codable, Hashable, Sendable, CaseIterable {
    case answered, newPrompt, agentContinued, sessionEnded, sessionGone, alertsOff, requestOff, notPaid, noChannel, beforeOn, failed
}

public struct AlertSettings: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var delayMin: Int
    public var requests: [AlertRequest]
    public var includeText: Bool
    /// When the alerts went on the last time. The cloud sets it.
    public var onAt: Date?

    public init(enabled: Bool, delayMin: Int, requests: [AlertRequest], includeText: Bool, onAt: Date? = nil) {
        self.enabled = enabled
        self.delayMin = delayMin
        self.requests = requests
        self.includeText = includeText
        self.onAt = onAt
    }
}

public extension AlertSettings {
    static let defaults = AlertSettings(enabled: false, delayMin: 10, requests: [.permission, .question, .plan, .verifyQueue], includeText: false)
}

/// The body of PUT /v1/alerts/settings. A nil field does not change.
public struct AlertSettingsPatch: Codable, Hashable, Sendable {
    public var enabled: Bool?
    public var delayMin: Int?
    public var requests: [AlertRequest]?
    public var includeText: Bool?

    public init(enabled: Bool? = nil, delayMin: Int? = nil, requests: [AlertRequest]? = nil, includeText: Bool? = nil) {
        self.enabled = enabled
        self.delayMin = delayMin
        self.requests = requests
        self.includeText = includeText
    }
}

/// One kind of channel that the cloud knows.
public struct NotifierKind: Codable, Hashable, Sendable {
    public var kind: String
    public var title: String
    public var available: Bool
    public var help: String?

    public init(kind: String, title: String, available: Bool, help: String? = nil) {
        self.kind = kind
        self.title = title
        self.available = available
        self.help = help
    }
}

public struct AlertChannel: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable { case active, paused }

    public var id: String
    public var kind: String
    public var name: String
    /// The URL with the secret part masked.
    public var target: String
    public var state: State
    public var pausedAt: Date?
    public var pausedStatus: Int?
    public var lastSentAt: Date?
    public var createdAt: Date

    public init(id: String, kind: String, name: String, target: String, state: State, pausedAt: Date? = nil,
                pausedStatus: Int? = nil, lastSentAt: Date? = nil, createdAt: Date) {
        self.id = id
        self.kind = kind
        self.name = name
        self.target = target
        self.state = state
        self.pausedAt = pausedAt
        self.pausedStatus = pausedStatus
        self.lastSentAt = lastSentAt
        self.createdAt = createdAt
    }
}

/// The body of a channel add. `url` is a secret.
public struct AlertChannelAdd: Codable, Hashable, Sendable {
    public var kind: String
    public var name: String
    public var url: String

    public init(kind: String, name: String, url: String) {
        self.kind = kind
        self.name = name
        self.url = url
    }
}

/// The body of a test of a URL. `url` is a secret.
public struct AlertChannelTest: Codable, Hashable, Sendable {
    public var kind: String
    public var url: String

    public init(kind: String, url: String) {
        self.kind = kind
        self.url = url
    }
}

public struct AlertTestResult: Codable, Hashable, Sendable {
    public var ok: Bool
    public var status: Int?
    public var message: String

    public init(ok: Bool, status: Int? = nil, message: String) {
        self.ok = ok
        self.status = status
        self.message = message
    }
}

public struct ReportedMachine: Codable, Hashable, Sendable {
    public var machine: MachineName
    public var checkedAt: Date
    public var reachable: Bool

    public init(machine: MachineName, checkedAt: Date, reachable: Bool) {
        self.machine = machine
        self.checkedAt = checkedAt
        self.reachable = reachable
    }
}

/// The daemon that reports the waits, as the cloud knows it.
public struct AlertReporterState: Codable, Hashable, Sendable {
    public var machine: MachineName
    public var device: String
    public var lastReportAt: Date
    public var machines: [ReportedMachine]

    public init(machine: MachineName, device: String, lastReportAt: Date, machines: [ReportedMachine]) {
        self.machine = machine
        self.device = device
        self.lastReportAt = lastReportAt
        self.machines = machines
    }
}

/// The answer of GET /v1/alerts. The cloud computes `access`.
public struct AlertsState: Codable, Hashable, Sendable {
    public enum Access: String, Codable, Hashable, Sendable { case ok, plan }

    public var access: Access
    public var plan: String
    public var settings: AlertSettings
    public var kinds: [NotifierKind]
    public var channels: [AlertChannel]
    public var reporter: AlertReporterState?

    public init(access: Access, plan: String, settings: AlertSettings, kinds: [NotifierKind], channels: [AlertChannel],
                reporter: AlertReporterState? = nil) {
        self.access = access
        self.plan = plan
        self.settings = settings
        self.kinds = kinds
        self.channels = channels
        self.reporter = reporter
    }
}

public struct AlertAttempt: Codable, Hashable, Sendable {
    public var channel: String
    public var status: Int
    public var at: Date

    public init(channel: String, status: Int, at: Date) {
        self.channel = channel
        self.status = status
        self.at = at
    }
}

public struct AlertHistoryRow: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable { case waiting, held, sent, skipped }

    public var wait: String
    public var request: AlertRequest
    public var machine: MachineName
    public var startedAt: Date
    public var state: State
    public var session: String?
    public var repo: String?
    public var project: String?
    public var item: String?
    public var agent: AlertAgent?
    public var reason: SkipReason?
    public var sentAt: Date?
    public var endedAt: Date?
    public var endCause: WaitEnd?
    public var waitedSec: Int?
    public var attempts: [AlertAttempt]?

    public init(wait: String, request: AlertRequest, machine: MachineName, startedAt: Date, state: State,
                session: String? = nil, repo: String? = nil, project: String? = nil, item: String? = nil,
                agent: AlertAgent? = nil, reason: SkipReason? = nil, sentAt: Date? = nil, endedAt: Date? = nil,
                endCause: WaitEnd? = nil, waitedSec: Int? = nil, attempts: [AlertAttempt]? = nil) {
        self.wait = wait
        self.request = request
        self.machine = machine
        self.startedAt = startedAt
        self.state = state
        self.session = session
        self.repo = repo
        self.project = project
        self.item = item
        self.agent = agent
        self.reason = reason
        self.sentAt = sentAt
        self.endedAt = endedAt
        self.endCause = endCause
        self.waitedSec = waitedSec
        self.attempts = attempts
    }
}

public struct AlertHistoryPage: Codable, Hashable, Sendable {
    public var from: Date
    public var rows: [AlertHistoryRow]

    public init(from: Date, rows: [AlertHistoryRow]) {
        self.from = from
        self.rows = rows
    }
}

/// One open wait in a report. `text` is set only when includeText is on.
public struct ReportedWait: Codable, Hashable, Sendable {
    public var id: String
    public var session: String
    public var machine: MachineName
    public var request: AlertRequest
    public var startedAt: Date
    public var repo: String?
    public var project: String?
    public var item: String?
    public var agent: AlertAgent?
    public var text: String?
    public var link: String?

    public init(id: String, session: String, machine: MachineName, request: AlertRequest, startedAt: Date,
                repo: String? = nil, project: String? = nil, item: String? = nil, agent: AlertAgent? = nil,
                text: String? = nil, link: String? = nil) {
        self.id = id
        self.session = session
        self.machine = machine
        self.request = request
        self.startedAt = startedAt
        self.repo = repo
        self.project = project
        self.item = item
        self.agent = agent
        self.text = text
        self.link = link
    }
}

public struct EndedWait: Codable, Hashable, Sendable {
    public var id: String
    public var end: WaitEnd
    public var at: Date

    public init(id: String, end: WaitEnd, at: Date) {
        self.id = id
        self.end = end
        self.at = at
    }
}

/// The body of POST /v1/alerts/report: a full snapshot of the open waits.
public struct WaitReport: Codable, Hashable, Sendable {
    public var machine: MachineName
    public var at: Date
    public var waits: [ReportedWait]
    public var ended: [EndedWait]
    public var machines: [ReportedMachine]
    public var ack: Int?

    public init(machine: MachineName, at: Date, waits: [ReportedWait], ended: [EndedWait], machines: [ReportedMachine], ack: Int? = nil) {
        self.machine = machine
        self.at = at
        self.waits = waits
        self.ended = ended
        self.machines = machines
        self.ack = ack
    }
}

public struct ReporterSettings: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var requests: [AlertRequest]
    public var includeText: Bool

    public init(enabled: Bool, requests: [AlertRequest], includeText: Bool) {
        self.enabled = enabled
        self.requests = requests
        self.includeText = includeText
    }
}

/// One result of the cloud. The home daemon writes one event row for each.
public struct AlertOutcome: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable { case sent, skipped, channelPaused }

    public var seq: Int
    public var at: Date
    public var kind: Kind
    public var wait: String?
    public var request: AlertRequest?
    public var machine: MachineName?
    public var session: String?
    public var repo: String?
    public var item: String?
    public var reason: SkipReason?
    public var waitedSec: Int?
    public var delayMin: Int?
    public var channels: Int?
    public var channel: String?
    public var channelKind: String?
    public var channelName: String?
    public var status: Int?

    public init(seq: Int, at: Date, kind: Kind, wait: String? = nil, request: AlertRequest? = nil, machine: MachineName? = nil,
                session: String? = nil, repo: String? = nil, item: String? = nil, reason: SkipReason? = nil,
                waitedSec: Int? = nil, delayMin: Int? = nil, channels: Int? = nil, channel: String? = nil,
                channelKind: String? = nil, channelName: String? = nil, status: Int? = nil) {
        self.seq = seq
        self.at = at
        self.kind = kind
        self.wait = wait
        self.request = request
        self.machine = machine
        self.session = session
        self.repo = repo
        self.item = item
        self.reason = reason
        self.waitedSec = waitedSec
        self.delayMin = delayMin
        self.channels = channels
        self.channel = channel
        self.channelKind = channelKind
        self.channelName = channelName
        self.status = status
    }
}

/// The answer of POST /v1/alerts/report.
public struct WaitReportAnswer: Codable, Hashable, Sendable {
    public var settings: ReporterSettings
    public var everySec: Int
    public var outcomes: [AlertOutcome]
    public var cursor: Int

    public init(settings: ReporterSettings, everySec: Int, outcomes: [AlertOutcome], cursor: Int) {
        self.settings = settings
        self.everySec = everySec
        self.outcomes = outcomes
        self.cursor = cursor
    }
}

/// The body of the daemon route POST /v1/alerts/link.
public struct AlertsLink: Codable, Hashable, Sendable {
    public var hub: String
    public var code: String
    public var name: String

    public init(hub: String, code: String, name: String) {
        self.hub = hub
        self.code = code
        self.name = name
    }
}

/// The alert state of a daemon (DaemonInfo.alerts).
public struct DaemonAlerts: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable { case off, unpaired, reporting, silent, refused, notHome }

    public var state: State
    public var device: String?
    public var lastReportAt: Date?
    public var error: String?

    public init(state: State, device: String? = nil, lastReportAt: Date? = nil, error: String? = nil) {
        self.state = state
        self.device = device
        self.lastReportAt = lastReportAt
        self.error = error
    }
}
