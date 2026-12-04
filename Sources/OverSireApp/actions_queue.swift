import Foundation
import OverSireCore
import OverSireAI
import OverSireAssistant

// The queue and Planner actions: WorkQueue and SuggestionBook.
struct QueueActions {
    let link: ActionLink

    var specs: [ActionSpec] {
        let link = link
        let key = ItemActions.key
        let device: () -> String? = { RELAY.deviceID.isEmpty ? nil : RELAY.deviceID }
        return [
            ActionSpec(id: "queue.add", title: "Add to queue", help: "Adds the item to the queue lane of its project. The queue starts it when a slot is free. "
                       + "The queue holds an item in Backlog or Triage with \"Plan first\", except with the plan runbook. "
                       + "`runbook`: a runbook id that runs in place of one session. Leave it out for one session.",
                       kind: .change, input: ActionSpec.args(["key": key, "runbook": ("string", "A runbook id, for example ship.")], required: ["key"])) { a in
                await link.item(a) { d, f, done in
                    guard !d.queue.contains(f.item.key) else { done(.ok(summary: "\(f.item.key) is in the queue.")); return }
                    let id = a.string("runbook").flatMap { $0.isEmpty ? nil : $0 }
                    let book = id.flatMap { PROJECTS_CFG.runtime.runbook($0) }
                    if let id, book == nil { done(.notAllowed(RunbookActions.unknown(id).summary)); return }
                    d.queue.add(f.item, snap: f.snap, runbook: id)
                    done(.ok(summary: "\(f.item.key) is in the queue of \(f.snap.summary.identifier)" + (book.map { " with \($0.name)." } ?? ".")))
                }
            },
            ActionSpec(id: "queue.remove", title: "Remove from queue", help: "Removes the item from its queue lane.", kind: .change,
                       input: ActionSpec.args(["key": key], required: ["key"])) { a in
                await link.run { d, done in
                    guard let k = a.string("key")?.uppercased(), d.queue.contains(k) else { done(.notAllowed("\(a.string("key") ?? "It") is not in the queue.")); return }
                    d.queue.remove(k)
                    done(.ok(summary: "\(k) is out of the queue."))
                }
            },
            ActionSpec(id: "queue.move", title: "Move in queue", help: "Moves the item up (negative) or down (positive) in its lane.", kind: .change,
                       input: ActionSpec.args(["key": key, "by": ("integer", "Steps: -1 is one up, 1 is one down.")], required: ["key", "by"])) { a in
                await link.run { d, done in
                    guard let k = a.string("key")?.uppercased(), d.queue.contains(k) else { done(.notAllowed("\(a.string("key") ?? "It") is not in the queue.")); return }
                    d.queue.move(k, by: a.int("by") ?? 0)
                    done(.ok(summary: "\(k) moved."))
                }
            },
            ActionSpec(id: "queue.start", title: "Start now", help: "Starts the queue entry now, also when no slot is free. `root` sets the Orca workspace of a project that has none.",
                       kind: .outward, input: ActionSpec.args(["key": key, "root": ("string", "The Orca workspace path.")], required: ["key"]), capability: .sessionInput) { a in
                await link.run { d, done in
                    guard let k = a.string("key")?.uppercased(), let lane = d.queue.lanes.first(where: { $0.entries.contains { $0.key == k } }) else {
                        done(.notAllowed("\(a.string("key") ?? "It") is not in the queue.")); return
                    }
                    if let e = d.queue.start(k, project: lane.project, root: a.string("root")) { done(.notAllowed(e)) } else { done(.ok(summary: "\(k) starts.")) }
                }
            },
            ActionSpec(id: "queue.setSlots", title: "Set slots", help: "Sets how many sessions of a project run at a time (1 to 4).", kind: .settings,
                       input: ActionSpec.args(["project": ItemActions.project, "slots": ("integer", "1 to 4.")], required: ["project", "slots"])) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else { done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return }
                    let n = min(4, max(1, a.int("slots") ?? 1)), pk = snap.summary.ref.storeKey
                    AGENTS.slots[pk] = n
                    saveConfig()
                    // The hub gate reads the slots from the Planner settings.
                    if d.planner.settings(pk).slots != n { d.planner.update(pk) { $0.slots = n } }
                    done(.ok(summary: "\(snap.summary.identifier) runs \(n) session\(n == 1 ? "" : "s") at a time."))
                }
            },
            ActionSpec(id: "plan.list", title: "Plan changes", help: "Lists the open Planner plan changes. Each has an id, its project, and its lines with the index that `drop` of plan.accept takes. "
                       + "Returns {plans}.", kind: .read) { _ in
                await link.run { d, done in
                    let plans = d.suggestions.openPlans().compactMap { s -> JSONValue? in
                        guard let draft = s.plan else { return nil }
                        var o: [String: JSONValue] = ["id": .string(s.id), "title": .string(s.title), "lines": .array(Self.lines(draft))]
                        if case .project(let p) = s.subject { o["project"] = .string(p.key ?? p.id) }
                        if let x = draft.overlaps { o["overlaps"] = .string(x.phrase) }
                        return .object(o)
                    }
                    done(ReadActions.ok("\(plans.count) open plan change\(plans.count == 1 ? "" : "s").", .object(["plans": .array(plans)])))
                }
            },
            ActionSpec(id: "plan.accept", title: "Apply plan", help: "Applies a Planner change. `drop` lists the line indexes to leave out.", kind: .change,
                       input: ActionSpec.args(["id": ("string", "The suggestion id."), "drop": ("array", "Line indexes to leave out.")], required: ["id"])) { a in
                await link.run { d, done in
                    guard let id = a.string("id"), d.suggestions.openPlans().contains(where: { $0.id == id }) else { done(.notAllowed("No open plan change \(a.string("id") ?? "").")); return }
                    d.suggestions.accept(id, drop: Set((a["drop"]?.array ?? []).compactMap { $0.int ?? $0.string.flatMap { Int($0) } } + a.list("drop").compactMap { Int($0) }), by: device())
                    done(.ok(summary: "The plan change is applied."))
                }
            },
            ActionSpec(id: "plan.dismiss", title: "Dismiss plan", help: "Dismisses a Planner change.", kind: .change,
                       input: ActionSpec.args(["id": ("string", "The suggestion id.")], required: ["id"])) { a in
                await link.run { d, done in
                    guard let id = a.string("id") else { done(.notAllowed("Give the suggestion id.")); return }
                    d.suggestions.dismiss(id, by: device())
                    done(.ok(summary: "The plan change is dismissed."))
                }
            },
        ]
    }

    /// The lines of a plan change, numbered as `PlanDraft.lines` (the indexes of `drop`).
    static func lines(_ draft: PlanDraft) -> [JSONValue] {
        draft.lines.enumerated().map { i, line in
            let (kind, key, text): (String, String, String)
            switch line {
            case .order(let l):
                (kind, key) = ("order", l.item.key)
                text = l.after.map { "Move \(l.item.key) after \($0.key)." } ?? "Move \(l.item.key) to the start."
            case .relation(let l):
                let rel = { (r: ItemRelation) in "\(r.kind.rawValue) \(r.item.key)" }
                (kind, key) = ("relation", l.item.key)
                text = ((l.add.map { "Add " + rel($0) } + l.remove.map { "Remove " + rel($0) }).joined(separator: ", ")) + " on \(l.item.key)."
            case .area(let l):
                (kind, key) = ("area", l.item.key)
                text = ((l.add.map { "Add area " + $0 } + l.remove.map { "Remove area " + $0 }).joined(separator: ", ")) + " on \(l.item.key)."
            }
            return .object(["index": .int(i), "kind": .string(kind), "key": .string(key), "text": .string(text), "reason": .string(line.reason)])
        }
    }
}
