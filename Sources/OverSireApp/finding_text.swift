import Foundation
import OverSireCore

/// The text of a finding for the item title and for the prompts. Summaries only: no log lines.
enum FindingText {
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
}
