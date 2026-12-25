import Foundation

// The findings of the Verify detectors. Contract: verify-finding.json.

public enum VerifyFindingState: String, Codable, Hashable, Sendable, CaseIterable { case new, open, inProgress, fixed, ignored }
public enum VerifySeverity: String, Codable, Hashable, Sendable, CaseIterable { case high, medium, low }
public enum VerifyChangedBy: String, Codable, Hashable, Sendable, CaseIterable { case detector, human, agent }
public enum VerifyFixKind: String, Codable, Hashable, Sendable, CaseIterable { case workOrder, item, mapChange }
/// The shape of a one-click work order fix.
public enum VerifyFixShape: String, Codable, Hashable, Sendable, CaseIterable { case timeout, concurrency, cache, `guard`, other }

/// A run that shows the waste.
public struct VerifyEvidenceRun: Codable, Hashable, Sendable {
    public var url: String
    public var minutes: Double?
    public var at: Date?
    public var id: String?
    public var number: Int?
    public var attempt: Int?

    public init(url: String, minutes: Double? = nil, at: Date? = nil, id: String? = nil, number: Int? = nil, attempt: Int? = nil) {
        self.url = url
        self.minutes = minutes
        self.at = at
        self.id = id
        self.number = number
        self.attempt = attempt
    }
}

public struct VerifyEvidence: Codable, Hashable, Sendable {
    public var runs: [VerifyEvidenceRun]?
    public var minutes: Double?
    public var count: Int
    public var note: String?

    public init(runs: [VerifyEvidenceRun]? = nil, minutes: Double? = nil, count: Int, note: String? = nil) {
        self.runs = runs
        self.minutes = minutes
        self.count = count
        self.note = note
    }
}

public struct VerifyFinding: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var repo: String
    /// For example `noTimeout`.
    public var detector: String
    public var severity: VerifySeverity
    public var state: VerifyFindingState
    public var title: String
    public var evidence: VerifyEvidence
    public var minutes30d: Double?
    public var fix: VerifyFixKind?
    public var reason: String?
    public var until: Date?
    public var item: String?
    /// A runbook run id.
    public var run: String?
    public var openedAt: Date
    public var changedAt: Date?
    /// What the finding is about, for example a workflow file. The key is detector, repo and subject.
    public var subject: String?
    /// The one-line rule of the detector.
    public var rule: String?
    public var workflow: String?
    public var lastSeen: Date?
    public var changedBy: VerifyChangedBy?
    /// Set on an `inProgress` finding that waits for a Verify run.
    public var waitsFor: String?
    /// The agent session of the fix.
    public var session: String?
    /// The pull request URL of the fix.
    public var pr: String?
    // The fields of the weekly AI job (verify-findings-ai.json).
    /// 1 is first.
    public var rank: Int?
    public var why: String?
    public var fixShape: VerifyFixShape?
    /// A proposed change as unified diff text. Nothing checked it.
    public var diff: String?
    public var steps: [String]?
    public var aiAt: Date?
    public var aiModel: String?
    /// The text of Copy prompt, only in the answer for one finding.
    public var prompt: String?

    public init(id: String, repo: String, detector: String, severity: VerifySeverity, state: VerifyFindingState, title: String,
                evidence: VerifyEvidence, minutes30d: Double? = nil, fix: VerifyFixKind? = nil, reason: String? = nil,
                until: Date? = nil, item: String? = nil, run: String? = nil, openedAt: Date, changedAt: Date? = nil,
                subject: String? = nil, rule: String? = nil, workflow: String? = nil, lastSeen: Date? = nil,
                changedBy: VerifyChangedBy? = nil, waitsFor: String? = nil, session: String? = nil, pr: String? = nil,
                rank: Int? = nil, why: String? = nil, fixShape: VerifyFixShape? = nil, diff: String? = nil, steps: [String]? = nil,
                aiAt: Date? = nil, aiModel: String? = nil) {
        self.id = id
        self.repo = repo
        self.detector = detector
        self.severity = severity
        self.state = state
        self.title = title
        self.evidence = evidence
        self.minutes30d = minutes30d
        self.fix = fix
        self.reason = reason
        self.until = until
        self.item = item
        self.run = run
        self.openedAt = openedAt
        self.changedAt = changedAt
        self.subject = subject
        self.rule = rule
        self.workflow = workflow
        self.lastSeen = lastSeen
        self.changedBy = changedBy
        self.waitsFor = waitsFor
        self.session = session
        self.pr = pr
        self.rank = rank
        self.why = why
        self.fixShape = fixShape
        self.diff = diff
        self.steps = steps
        self.aiAt = aiAt
        self.aiModel = aiModel
    }
}

public struct VerifyFindingPatch: Codable, Hashable, Sendable {
    public var state: VerifyFindingState
    public var reason: String?
    public var until: Date?
    public var item: String?
    public var run: String?
    public var session: String?
    public var pr: String?

    public init(state: VerifyFindingState, reason: String? = nil, until: Date? = nil, item: String? = nil, run: String? = nil,
                session: String? = nil, pr: String? = nil) {
        self.state = state
        self.reason = reason
        self.until = until
        self.item = item
        self.run = run
        self.session = session
        self.pr = pr
    }
}

public struct VerifyFindingsPage: Codable, Hashable, Sendable {
    public var findings: [VerifyFinding]
    public var next: String?
    /// The number of findings for each state, over all findings that match the filter.
    public var counts: [String: Int]?
    public var lastRun: Date?

    public init(findings: [VerifyFinding], next: String? = nil, counts: [String: Int]? = nil, lastRun: Date? = nil) {
        self.findings = findings
        self.next = next
        self.counts = counts
        self.lastRun = lastRun
    }
}

/// A frame of GET /v1/connect: a finding that changed.
public struct VerifyFindingFrame: Codable, Hashable, Sendable {
    public var type: String
    public var finding: VerifyFinding

    public init(type: String = "verifyFinding", finding: VerifyFinding) {
        self.type = type
        self.finding = finding
    }
}

// The weekly AI job of the findings. Contract: verify-findings-ai.json.

/// The AI fields of one finding.
public struct VerifyFindingAI: Codable, Hashable, Sendable {
    public var id: String
    public var rank: Int
    public var why: String
    public var fix: VerifyFixKind
    public var fixShape: VerifyFixShape?
    public var diff: String?
    public var steps: [String]?

    public init(id: String, rank: Int, why: String, fix: VerifyFixKind, fixShape: VerifyFixShape? = nil, diff: String? = nil, steps: [String]? = nil) {
        self.id = id
        self.rank = rank
        self.why = why
        self.fix = fix
        self.fixShape = fixShape
        self.diff = diff
        self.steps = steps
    }
}

public struct VerifyNotePeriod: Codable, Hashable, Sendable {
    public var since: Date
    public var until: Date

    public init(since: Date, until: Date) {
        self.since = since
        self.until = until
    }
}

/// The body of POST /v1/verify/findings/ai. A missing note keeps the note of the week.
public struct VerifyFindingsAI: Codable, Hashable, Sendable {
    public struct Note: Codable, Hashable, Sendable {
        public var text: String
        public var period: VerifyNotePeriod

        public init(text: String, period: VerifyNotePeriod) {
            self.text = text
            self.period = period
        }
    }

    /// An ISO week, for example `2026-W50`.
    public var week: String
    public var at: Date
    public var model: String?
    public var findings: [VerifyFindingAI]
    public var note: Note?

    public init(week: String, at: Date, model: String? = nil, findings: [VerifyFindingAI], note: Note? = nil) {
        self.week = week
        self.at = at
        self.model = model
        self.findings = findings
        self.note = note
    }

    /// The ISO week of a date, for example `2026-W50`.
    public static func week(of date: Date) -> String {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return String(format: "%04d-W%02d", c.yearForWeekOfYear ?? 0, c.weekOfYear ?? 0)
    }
}

public struct VerifyFindingsAIResult: Codable, Hashable, Sendable {
    public var updated: Int

    public init(updated: Int) { self.updated = updated }
}

/// The newest What changed note of the home.
public struct VerifyNote: Codable, Hashable, Sendable {
    public var week: String
    /// One fact on each line.
    public var text: String
    public var at: Date
    public var model: String?
    public var since: Date?
    public var until: Date?

    public init(week: String, text: String, at: Date, model: String? = nil, since: Date? = nil, until: Date? = nil) {
        self.week = week
        self.text = text
        self.at = at
        self.model = model
        self.since = since
        self.until = until
    }

    /// The lines of the text that are not empty.
    public var lines: [String] { text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
}
