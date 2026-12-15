import Foundation
import OverSireCore
import OverSireAssistant

// The agent time actions (OVERSIRE-931). The tie calls the home daemon through TimeBook.
// The CLI has its own command: `oversire item time tie` and `untie`.
struct TimeActions {
    let link: ActionLink
    var time: @MainActor @Sendable () -> TimeBook = { TIME }

    var specs: [ActionSpec] { [tie] }

    private var tie: ActionSpec {
        let time = time
        return ActionSpec(id: "time.tie", title: "Tie agent time to an item",
                          help: "Ties the agent time of a session to an item by hand, or unties it. The tie wins over each inferred tie. "
                              + "Since and until limit the time. No agent ties all agents of the session.",
                          kind: .change, input: ActionSpec.args([
                              "item": ("string", "The item key. Not with untie."),
                              "session": ("string", "The harness session id, or a unique start of 8 or more characters."),
                              "agent": ("string", "main, or a subagent id. None: all agents."),
                              "since": ("string", "The start of the time, RFC 3339."),
                              "until": ("string", "The end of the time, RFC 3339."),
                              "untie": ("boolean", "Remove the manual tie."),
                          ], required: ["session"])) { a in
            let untie = a.bool("untie") ?? false
            let item = a.string("item")?.trimmingCharacters(in: .whitespaces).uppercased() ?? ""
            guard let session = a.string("session"), !session.isEmpty else { return .notAllowed("Give the session.") }
            if untie, !item.isEmpty { return .notAllowed("An untie takes no item.") }
            if !untie, item.isEmpty { return .notAllowed("Give the item.") }
            func date(_ k: String) -> (Date?, Bool) {
                guard let s = a.string(k), !s.isEmpty else { return (nil, true) }
                let d = parseISO(s)
                return (d, d != nil)
            }
            let (since, okSince) = date("since"), (until, okUntil) = date("until")
            guard okSince, okUntil else { return .notAllowed("Give since and until as RFC 3339 times.") }
            let agent = a.string("agent").flatMap { $0.isEmpty ? nil : $0 }
            let r = AgentSpanTieRequest(item: untie ? nil : item, session: session, agent: agent, since: since, until: until, untie: untie ? true : nil)
            let book = await MainActor.run { time() }
            do {
                guard let res = try await book.tie([r]).first else { return .failed("The home daemon sent no result.") }
                let rows = "\(res.spans) span\(res.spans == 1 ? "" : "s") and \(res.usage) usage row\(res.usage == 1 ? "" : "s")"
                let short = String(res.session.prefix(8))
                let summary = untie ? "Untied \(rows) of session \(short)." : "Tied \(rows) of session \(short) to \(res.item ?? item)."
                return .ok(summary: summary, data: JSONValue(encoding: res))
            } catch {
                return .failed(TimeTie.why(error))
            }
        }
    }
}
