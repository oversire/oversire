import Foundation

// The findings of the Verify detectors. Contract: verify-finding.json.

public enum VerifyFindingState: String, Codable, Hashable, Sendable, CaseIterable { case new, open, inProgress, fixed, ignored }
public enum VerifySeverity: String, Codable, Hashable, Sendable, CaseIterable { case high, medium, low }
public enum VerifyChangedBy: String, Codable, Hashable, Sendable, CaseIterable { case detector, human, agent }
public enum VerifyFixKind: String, Codable, Hashable, Sendable, CaseIterable { case workOrder, item, mapChange }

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

    public init(id: String, repo: String, detector: String, severity: VerifySeverity, state: VerifyFindingState, title: String,
                evidence: VerifyEvidence, minutes30d: Double? = nil, fix: VerifyFixKind? = nil, reason: String? = nil,
                until: Date? = nil, item: String? = nil, run: String? = nil, openedAt: Date, changedAt: Date? = nil,
                subject: String? = nil, rule: String? = nil, workflow: String? = nil, lastSeen: Date? = nil,
                changedBy: VerifyChangedBy? = nil, waitsFor: String? = nil) {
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
    }
}

public struct VerifyFindingPatch: Codable, Hashable, Sendable {
    public var state: VerifyFindingState
    public var reason: String?
    public var until: Date?
    public var item: String?
    public var run: String?

    public init(state: VerifyFindingState, reason: String? = nil, until: Date? = nil, item: String? = nil, run: String? = nil) {
        self.state = state
        self.reason = reason
        self.until = until
        self.item = item
        self.run = run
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
