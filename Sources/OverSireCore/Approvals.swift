import Foundation

// ─── Auto-approve and Keep going ─────────────────────────────────────────────
// Contract: approvals.json. The plan and the counts also sit in daemon.json (DaemonQuestion.keepGoing, DaemonSession.auto).

/// A preset rule that allows a tool call.
public enum ApprovalRule: String, Codable, Hashable, Sendable, CaseIterable {
    case worktreeBash, worktreeEdits, testsBuilds, allBash

    public var title: String {
        switch self {
        case .worktreeBash: "Bash commands in worktree groups"
        case .worktreeEdits: "File edits in worktree groups"
        case .testsBuilds: "Tests and builds everywhere"
        case .allBash: "All Bash commands"
        }
    }
}

/// A group of risky commands that always wait for the user.
public enum AskGroup: String, Codable, Hashable, Sendable, CaseIterable {
    case push, deploy, merge, deleteWork, system, secrets

    public var title: String {
        switch self {
        case .push: "Push and release"
        case .deploy: "Deploy"
        case .merge: "Merge"
        case .deleteWork: "Delete or reset work"
        case .system: "Change the system"
        case .secrets: "Read secrets"
        }
    }
}

/// GET and PUT /v1/approvals/settings.
public struct ApprovalSettings: Codable, Hashable, Sendable {
    public struct Rules: Codable, Hashable, Sendable {
        public var worktreeBash: Bool
        public var worktreeEdits: Bool
        public var testsBuilds: Bool
        public var allBash: Bool

        public init(worktreeBash: Bool, worktreeEdits: Bool, testsBuilds: Bool, allBash: Bool) {
            self.worktreeBash = worktreeBash
            self.worktreeEdits = worktreeEdits
            self.testsBuilds = testsBuilds
            self.allBash = allBash
        }
    }

    public struct AlwaysAsk: Codable, Hashable, Sendable {
        public var push: Bool
        public var deploy: Bool
        public var merge: Bool
        public var deleteWork: Bool
        public var system: Bool
        public var secrets: Bool

        public init(push: Bool, deploy: Bool, merge: Bool, deleteWork: Bool, system: Bool, secrets: Bool) {
            self.push = push
            self.deploy = deploy
            self.merge = merge
            self.deleteWork = deleteWork
            self.system = system
            self.secrets = secrets
        }
    }

    public struct KeepGoing: Codable, Hashable, Sendable {
        public var on: Bool
        /// 0, 120, 300 or 600.
        public var afterSec: Int
        public var reply: String
        /// 1, 3 or 5. 0: no limit.
        public var limit: Int

        public init(on: Bool, afterSec: Int, reply: String, limit: Int) {
            self.on = on
            self.afterSec = afterSec
            self.reply = reply
            self.limit = limit
        }
    }

    /// The daemon sets the revision. A PUT sends the revision that it read.
    public var revision: Int
    public var updatedAt: Date?
    public var updatedBy: String?
    public var autoApprove: Bool
    public var rules: Rules
    public var alwaysAsk: AlwaysAsk
    public var keepGoing: KeepGoing
    public var afterLimit: AfterLimit?

    public init(revision: Int, updatedAt: Date? = nil, updatedBy: String? = nil, autoApprove: Bool, rules: Rules,
                alwaysAsk: AlwaysAsk, keepGoing: KeepGoing, afterLimit: AfterLimit? = nil) {
        self.revision = revision
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
        self.autoApprove = autoApprove
        self.rules = rules
        self.alwaysAsk = alwaysAsk
        self.keepGoing = keepGoing
        self.afterLimit = afterLimit
    }

    /// Resume after a usage limit. Absent: the defaults.
    public var limitResume: AfterLimit { afterLimit ?? .defaults }

    public static let defaults = ApprovalSettings(
        revision: 0, autoApprove: false,
        rules: Rules(worktreeBash: true, worktreeEdits: true, testsBuilds: false, allBash: false),
        alwaysAsk: AlwaysAsk(push: true, deploy: true, merge: true, deleteWork: true, system: true, secrets: true),
        keepGoing: KeepGoing(on: false, afterSec: 120, reply: "Yes, continue.", limit: 3))

    public func isOn(_ r: ApprovalRule) -> Bool {
        switch r {
        case .worktreeBash: rules.worktreeBash
        case .worktreeEdits: rules.worktreeEdits
        case .testsBuilds: rules.testsBuilds
        case .allBash: rules.allBash
        }
    }

    public func asks(_ g: AskGroup) -> Bool {
        switch g {
        case .push: alwaysAsk.push
        case .deploy: alwaysAsk.deploy
        case .merge: alwaysAsk.merge
        case .deleteWork: alwaysAsk.deleteWork
        case .system: alwaysAsk.system
        case .secrets: alwaysAsk.secrets
        }
    }
}

/// Resume a session after a usage limit of its provider.
public struct AfterLimit: Codable, Hashable, Sendable {
    public var on: Bool
    /// 30, 60 or 300.
    public var waitSec: Int
    public var text: String
    /// 1, 3 or 5.
    public var cap: Int

    public init(on: Bool, waitSec: Int, text: String, cap: Int) {
        self.on = on
        self.waitSec = waitSec
        self.text = text
        self.cap = cap
    }

    public static let defaults = AfterLimit(on: true, waitSec: 60, text: "continue", cap: 3)
}

/// GET /v1/approvals/activity.
public struct ApprovalActivity: Codable, Hashable, Sendable {
    public var since: Date
    /// The key is an ApprovalRule raw value.
    public var counts: [String: Int]
    /// The Keep going replies since `since`.
    public var answered: Int?
    /// Newest first.
    public var recent: [Event]

    public init(since: Date, counts: [String: Int], answered: Int? = nil, recent: [Event]) {
        self.since = since
        self.counts = counts
        self.answered = answered
        self.recent = recent
    }
}

/// What Keep going does with one open question (DaemonQuestion.keepGoing).
public struct KeepGoingPlan: Codable, Hashable, Sendable {
    /// planned: the daemon answers at answerAt. held: the user pressed Wait for me. stopped: the limit is reached.
    public enum State: String, Codable, Hashable, Sendable { case planned, held, stopped, skipped }

    /// Why Keep going does not answer. An open set: a reader keeps a value that it does not know.
    public struct Reason: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(stringLiteral value: String) { rawValue = value }
        public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }

        public static let notGoOn: Reason = "notGoOn"
        public static let choice: Reason = "choice"
        public static let options: Reason = "options"
        public static let inquiry: Reason = "inquiry"
        public static let notAnswerable: Reason = "notAnswerable"
        public static let held: Reason = "held"
        public static let limit: Reason = "limit"
        public static let failed: Reason = "failed"
    }

    public var state: State
    public var answerAt: Date?
    public var reply: String?
    public var inRow: Int?
    /// 0: no limit.
    public var limit: Int?
    public var reason: Reason?

    public init(state: State, answerAt: Date? = nil, reply: String? = nil, inRow: Int? = nil, limit: Int? = nil, reason: Reason? = nil) {
        self.state = state
        self.answerAt = answerAt
        self.reply = reply
        self.inRow = inRow
        self.limit = limit
        self.reason = reason
    }
}

/// The body of PUT /v1/sessions/{id}/keep-going.
public struct KeepGoingSwitch: Codable, Hashable, Sendable {
    public var on: Bool
    public init(on: Bool) { self.on = on }
}
