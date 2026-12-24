import Foundation
import OverSireCore
import OverSireAI

// The read actions. They read what the app holds and make no tracker or code host calls. Each result has a short summary and JSON data of at most `JSONValue.readLimit` bytes.
struct ReadActions {
    let link: ActionLink

    var specs: [ActionSpec] {
        [workContext, sessionList, questionList]
    }

    private var workContext: ActionSpec {
        let link = link
        return ActionSpec(id: "work.context", title: "Work context", help: "Reads all that OverSire knows about an item: item, sub-items, relations, blockers, areas, branch, PRs, "
                   + "runs with failed jobs, agent sessions on all machines, open questions, queue position and why it waits, work orders, last activity. "
                   + "`notes` tells what is not known.", kind: .read, input: ActionSpec.args(["key": ItemActions.key], required: ["key"])) { a in
            guard let k = a.string("key"), !k.isEmpty else { return .notAllowed("Give the key of an item, for example OVERSIRE-12.") }
            guard let d = await link.main(nil as AppData?, { d, done in done(d) }) else { return .failed("The app is closing.") }
            let f = await WorkContext(d).load(key: k)
            guard f.item != nil || !f.prs.isEmpty || !f.sessions.isEmpty else { return .notAllowed("OverSire has no loaded item \(k.uppercased()).") }
            return Self.ok(f.summary, JSONValue(encoding: f))
        }
    }

    private var sessionList: ActionSpec {
        ActionSpec(id: "session.list", title: "Sessions", help: "Lists the agent sessions: the item sessions on this Mac and the sessions on the other machines of the group. "
                   + "Returns {sessions}, each with the item key when OverSire knows it.", kind: .read)
    }

    private var questionList: ActionSpec {
        let link = link
        return ActionSpec(id: "question.list", title: "Questions", help: "Lists the agent questions that wait for an answer, with their items and options. Answer with question.answer. "
                   + "`all` true adds the answered ones. Returns {questions}.", kind: .read,
                   input: ActionSpec.args(["all": ("boolean", "Also the answered and closed questions.")])) { a in
            await link.run { d, done in
                let list = a.bool("all") == true ? d.questions.entries : d.questions.open
                let rows: [JSONValue] = list.map { e in
                    let q = e.question
                    let state: String
                    switch e.state {
                    case .open: state = "open"
                    case .sending: state = "sending"
                    case .answeredHere, .answeredElsewhere: state = "answered"
                    case .raced: state = "raced"
                    case .gone: state = "gone"
                    }
                    return .object([
                        "id": .string(q.id.rawValue), "key": d.questions.key(q).map(JSONValue.string) ?? .null, "state": .string(state),
                        "via": .string(q.via.rawValue), "answerable": .bool(q.answerable), "askedAt": JSONValue(encoding: q.askedAt) ?? .null,
                        "items": .array(q.items.map { i in
                            .object(["id": .string(i.id), "text": .string(i.text), "kind": .string(i.kind.rawValue),
                                     "options": .array(i.options.map { .string($0.label) }), "allowsOther": .bool(i.allowsOther)])
                        }),
                    ])
                }
                done(Self.ok("\(rows.count) question\(rows.count == 1 ? "" : "s").", .object(["questions": .array(rows)])))
            }
        }
    }

    // MARK: Rows

    static func ok(_ summary: String, _ data: JSONValue?) -> ActionResult {
        .ok(summary: summary, data: data.map { $0.clipped() })
    }

    static func limit(_ a: ActionArgs, _ fallback: Int) -> Int { min(200, max(1, a.int("limit") ?? fallback)) }

    static func run(_ repo: String, _ r: Run, _ d: AppData) -> JSONValue {
        var o: [String: JSONValue] = ["repo": .string(repo), "id": .string(r.id), "number": .int(r.number), "workflow": .string(r.workflowName ?? r.name),
                                      "title": .string(r.displayTitle), "branch": .string(r.headBranch), "sha": .string(r.headSha), "event": .string(r.event),
                                      "status": .string(r.status), "url": .string(r.url), "updatedAt": .string(r.updatedAt)]
        if let c = r.conclusion { o["conclusion"] = .string(c) }
        if let k = d.workstreams.link(runId: r.id)?.key { o["key"] = .string(k) }
        if IGNORED.contains(r) { o["ignored"] = .bool(true) }
        return .object(o)
    }
}
