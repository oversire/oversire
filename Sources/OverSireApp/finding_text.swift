import Foundation
import OverSireCore

/// The text of a finding for the assistant, for the item body and for the prompts. Summaries only: no log lines.
enum FindingText {
    /// The composer chip: "◆ Finding: Many second attempts · trebi-ai/trebi".
    static func chip(_ f: VerifyFinding) -> String { "◆ Finding: \(f.title) · \(f.repo)" }

    static func itemTitle(_ f: VerifyFinding) -> String { "Fix CI waste: \(f.title) (\(f.repo))" }

    /// "2,552 min in 30 days", or nil.
    static func cost(_ f: VerifyFinding) -> String? {
        (f.minutes30d ?? f.evidence.minutes).map { "\(InsightsFormat.int($0)) min in 30 days" }
    }

    /// One line for each part of the evidence.
    static func evidence(_ f: VerifyFinding) -> [String] {
        var out = ["\(f.evidence.count) \(f.evidence.count == 1 ? "case" : "cases")"
                   + (f.evidence.minutes.map { ", \(InsightsFormat.int($0)) min" } ?? "")
                   + (f.evidence.note.map { " (\($0))" } ?? "")]
        for r in (f.evidence.runs ?? []).prefix(8) {
            let name = r.number.map { "Run #\($0)" } ?? "Run"
            let min = r.minutes.map { ", \(InsightsFormat.int($0)) min" } ?? ""
            out.append("\(name)\(min): \(r.url)")
        }
        return out
    }

    static func markdown(_ f: VerifyFinding) -> String {
        var s = "# Finding: \(f.title)\n\n"
        s += facts(f).map { "- \($0)\n" }.joined()
        s += "\n## Evidence\n\n" + evidence(f).map { "- \($0)\n" }.joined()
        s += ai(f)
        return s
    }

    static func itemBody(_ f: VerifyFinding, review: ProjectReview?) -> String {
        var s = "OverSire found CI waste in \(f.repo).\n\n"
        s += facts(f).map { "- \($0)\n" }.joined()
        s += "\n## Evidence\n\n" + evidence(f).map { "- \($0)\n" }.joined()
        s += ai(f)
        s += "\n## Task\n\n\(FindingPrompt.text(f, item: nil, review: review))\n"
        s += "\n## This session\n\n\(review?.line ?? "- Review: unknown.")\n"
        s += "\nRead the finding with `oversire verify findings show \(f.id) --json`.\n"
        return s
    }

    private static func facts(_ f: VerifyFinding) -> [String] {
        var out = ["Finding: `\(f.id)`", "Repository: \(f.repo)"]
        if let w = f.subject ?? f.workflow { out.append("Workflow: `\(w)`") }
        out.append("Detector: \(VerifyLook.detector(f.detector))" + (f.rule.map { ". Rule: \($0)" } ?? ""))
        if let c = cost(f) { out.append("Cost: \(c)") }
        return out
    }

    private static func ai(_ f: VerifyFinding) -> String {
        var s = ""
        if let why = f.why { s += "\n## Why, from the AI\n\n\(why)\n" }
        if let d = f.diff, !d.isEmpty { s += "\n## Proposed change (proposed, not checked)\n\n```diff\n\(d)\n```\n" }
        if let steps = f.steps, !steps.isEmpty {
            s += "\n## Steps\n\n" + steps.enumerated().map { "\($0.offset + 1). \($0.element)\n" }.joined()
        }
        return s
    }
}
