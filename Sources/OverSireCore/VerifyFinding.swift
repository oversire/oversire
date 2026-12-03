import Foundation

// The findings of the Verify detectors. Contract: verify-finding.json.

public enum VerifyFindingState: String, Codable, Hashable, Sendable, CaseIterable { case new, open, inProgress, fixed, ignored }
public enum VerifySeverity: String, Codable, Hashable, Sendable, CaseIterable { case high, medium, low }
public enum VerifyFixKind: String, Codable, Hashable, Sendable, CaseIterable { case workOrder, item, mapChange }

/// A run that shows the waste.
public struct VerifyEvidenceRun: Codable, Hashable, Sendable {
    public var url: String
    public var minutes: Double?
    public var at: Date?

    public init(url: String, minutes: Double? = nil, at: Date? = nil) {
        self.url = url
        self.minutes = minutes
        self.at = at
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

    public init(id: String, repo: String, detector: String, severity: VerifySeverity, state: VerifyFindingState, title: String,
                evidence: VerifyEvidence, minutes30d: Double? = nil, fix: VerifyFixKind? = nil, reason: String? = nil,
                until: Date? = nil, item: String? = nil, run: String? = nil, openedAt: Date, changedAt: Date? = nil) {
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

    public init(findings: [VerifyFinding], next: String? = nil) {
        self.findings = findings
        self.next = next
    }
}
