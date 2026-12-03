import Foundation
import OverSireCore

/// The AI view of one finding, from the weekly rank reply.
public struct RankedFinding: Codable, Hashable, Sendable {
    public var id: String
    public var rank: Int
    public var why: String
    public var fix: VerifyFixKind
    public var fixShape: VerifyFixShape?
    public var diff: String?
    public var steps: [String]

    public init(id: String, rank: Int, why: String, fix: VerifyFixKind, fixShape: VerifyFixShape? = nil, diff: String? = nil, steps: [String] = []) {
        self.id = id
        self.rank = rank
        self.why = why
        self.fix = fix
        self.fixShape = fixShape
        self.diff = diff
        self.steps = steps
    }
}

/// Inputs and replies of the weekly Verify AI tasks: the finding rank and the "What changed" note.
public enum VerifyPrompts {
    /// `findings`: one text block for each finding. `facts`: one line for each CI fact of the week.
    public static func rankInput(findings: [String], facts: [String]) -> AIInput {
        AIInput(text: findings.joined(separator: "\n\n"), context: ["facts": facts.joined(separator: "\n")])
    }

    /// The ranked findings of `ids`, ranks 1, 2, 3… in the order of the reply. Nil when the reply has no valid JSON.
    public static func parseRank(_ text: String, ids: Set<String>) -> [RankedFinding]? {
        guard let obj = replyObject(text), let list = obj["findings"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        let found: [(Int, RankedFinding)] = list.enumerated().compactMap { i, o in
            guard let id = o["id"] as? String, ids.contains(id), !seen.contains(id),
                  let why = o["why"] as? String, let fix = (o["fix"] as? String).flatMap(VerifyFixKind.init(rawValue:)) else { return nil }
            seen.insert(id)
            let shape = fix == .workOrder ? (o["fixShape"] as? String).flatMap(VerifyFixShape.init(rawValue:)) : nil
            let diff = (o["diff"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            let steps = (o["steps"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let r = (o["rank"] as? Int) ?? (i + 1)
            return (r, RankedFinding(id: id, rank: r, why: twoSentences(why), fix: fix, fixShape: shape, diff: diff, steps: steps))
        }
        return found.sorted { $0.0 < $1.0 }.enumerated().map { i, p in
            var f = p.1
            f.rank = i + 1
            return f
        }
    }

    /// The first two sentences of `s`.
    static func twoSentences(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        var out = "", count = 0
        var i = t.startIndex
        while i < t.endIndex {
            let c = t[i]
            out.append(c)
            let next = t.index(after: i)
            if ".!?".contains(c), next == t.endIndex || t[next] == " " {
                count += 1
                if count == 2 { break }
            }
            i = next
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// `current` and `previous`: the CI facts of this week and of the last week. `findings`: the top finding titles.
    public static func noteInput(current: [String], previous: [String], findings: [String]) -> AIInput {
        AIInput(text: current.joined(separator: "\n"),
                context: ["previous": previous.isEmpty ? "No data." : previous.joined(separator: "\n"),
                          "findings": findings.prefix(5).joined(separator: "\n")])
    }

    /// The note text with no empty lines and no list marks. Nil when the reply is empty.
    public static func parseNote(_ text: String) -> String? {
        let lines = unfenced(text).split(separator: "\n").map { l -> String in
            var s = l.trimmingCharacters(in: .whitespaces)
            while let f = s.first, "-*•#".contains(f) { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
            return s
        }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.prefix(4).joined(separator: "\n")
    }
}
