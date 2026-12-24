import Foundation
import OverSireCore

/// Inputs and replies of the agent session prompts: queue order, summaries and questions.
public enum AgentPrompts {
    // MARK: Queue order

    /// `vision`: the project vision. `blockers`: the open blocker keys of each entry.
    public static func orderInput(_ entries: [QueueEntry], bodies: [String: String], vision: String? = nil,
                                  blockers: [String: [String]] = [:]) -> AIInput {
        let list = entries.map { e in
            let held = blockers[e.key].flatMap { $0.isEmpty ? nil : "Blocked by: \($0.joined(separator: ", "))\n" } ?? ""
            return "\(e.key): \(e.title)\n\(held)\(bodies[e.key]?.prefix(600) ?? "")"
        }.joined(separator: "\n\n")
        guard let vision, !vision.isEmpty else { return AIInput(text: list) }
        return AIInput(text: "Project vision:\n\(vision)\n\nTasks:\n\(list)")
    }

    /// The new order of `keys`, or nil when the reply is not a change of the same keys.
    public static func parseOrder(_ text: String, keys: [String]) -> (order: [String], reason: String)? {
        guard let obj = replyObject(text), let order = obj["order"] as? [String] else { return nil }
        let clean = order.map { $0.uppercased() }.filter(keys.contains)
        guard Set(clean) == Set(keys), clean != keys else { return nil }
        return (clean, obj["reason"] as? String ?? "")
    }

    // MARK: Session

    public static func sessionInput(key: String, title: String, transcript: String) -> AIInput {
        AIInput(text: transcript, context: ["key": key, "title": title])
    }

    public static func questionInput(transcript: String, question: String) -> AIInput {
        AIInput(text: transcript, context: ["question": question])
    }
}
