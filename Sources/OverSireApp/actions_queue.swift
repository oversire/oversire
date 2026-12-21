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
                       + "`runbook`: a runbook id that runs in place of one session. Leave it out for one session. "
                       + "Give `key` or `keys`. `keys` adds many items and keeps the given order: the first goes to its priority place, each next one "
                       + "right after it. Keys in the queue stay where they are. Returns {added, queued, unknown}.",
                       kind: .change, input: Self.addInput) { a in
                await link.run { d, done in
                    let one = a.string("key")?.uppercased() ?? "", many = a.list("keys").filter { !$0.isEmpty }
                    guard one.isEmpty != many.isEmpty else { done(.notAllowed("Give key or keys.")); return }
                    guard many.count <= 50 else { done(.notAllowed("Give at most 50 keys.")); return }
                    let keys = one.isEmpty ? many : [one]
                    let id = a.string("runbook").flatMap { $0.isEmpty ? nil : $0 }
                    let book = id.flatMap { PROJECTS_CFG.runtime.runbook($0) }
                    if let id, book == nil { done(.notAllowed(RunbookActions.unknown(id).summary)); return }
                    let r = d.queue.add(keys: keys, runbook: id)
                    // One queue.added row for each added key (OVERSIRE-1089).
                    for k in r.added {
                        guard let f = d.projectStore.item(key: k), let at = d.queue.lane(f.snap.summary.ref.storeKey)?.entries.firstIndex(where: { $0.key == k }) else { continue }
                        var payload: [String: JSONValue] = ["lane": .string(f.snap.summary.identifier), "position": .int(at), "batch": .int(keys.count)]
                        if let id { payload["runbook"] = .string(id) }
                        d.projectStore.events.action(.queueAdded, item: k, project: f.snap.summary.identifier, verb: "add",
                                                     "Added \(k) to the queue of \(f.snap.summary.identifier)" + (book.map { " with \($0.name)" } ?? ""),
                                                     payload: payload, actorType: a.caller.actor.type, actor: a.caller.actor.name, via: a.caller.actor.via)
                    }
                    done(Self.added(r, project: { k in d.projectStore.item(key: k)?.snap.summary.identifier }, runbook: book?.name))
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
            // OVERSIRE-1091
            ActionSpec(id: "queue.pin", title: "Pin to the top", help: "Pins the item to the top of the queue of its project, before the map order. The item can be a ready item that is no entry. "
                        + "`off` true removes the pin.", kind: .change,
                        input: ActionSpec.args(["key": key, "off": ("boolean", "True: remove the pin.")], required: ["key"])) { a in
                await link.item(a) { d, f, done in
                    let k = f.item.key.uppercased()
                    let on = a.bool("off") != true
                    d.queue.pin(k, on: on, by: a.caller.actor)
                    done(.ok(summary: on ? "\(k) is first in the queue of \(f.snap.summary.identifier)." : "\(k) is not pinned."))
                }
            },
            ActionSpec(id: "queue.move", title: "Move in queue", help: "Moves a pinned entry up (negative) or down (positive) among the pins of its lane. "
                        + "An entry with no pin follows the map order: pin it with queue.pin.", kind: .change,
                       input: ActionSpec.args(["key": key, "by": ("integer", "Steps: -1 is one up, 1 is one down.")], required: ["key", "by"])) { a in
                await link.run { d, done in
                    guard let k = a.string("key")?.uppercased() else { done(.notAllowed("Give the key of an item, for example OVERSIRE-12.")); return }
                    func place() -> (at: Int, lane: QueueLane)? {
                        d.queue.lanes.first { $0.pins?.contains(k) == true }.flatMap { l in l.pins?.firstIndex(of: k).map { ($0, l) } }
                    }
                    let before = place()
                    guard d.queue.move(k, by: a.int("by") ?? 0) else {
                        done(.notAllowed("\(k) follows the map order. Pin it first: oversire queue pin \(k).")); return
                    }
                    guard let after = place(), after.at != before?.at else { done(.ok(summary: "\(k) did not move: it is already at that end of the pins.")); return }
                    done(.ok(summary: "\(k) is pin \(after.at + 1) of \(after.lane.pins?.count ?? 0) in \(after.lane.identifier)."))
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
            // OVERSIRE-1092
            ActionSpec(id: "queue.setRules", title: "Set the queue rules",
                        help: "Sets the queue rules of a project. `startWhen`: when the queue starts the next item of the lane. It wins over the start condition of each entry. "
                            + "`afterPlan`: what happens to a plan that passes its review. A missing rule stays as it is.",
                        kind: .settings,
                        input: ActionSpec.args(["project": ItemActions.project,
                                                "startWhen": ("string", "slot, ciPassed, done or tonight."),
                                                "afterPlan": ("string", "ship: the plan goes on to Ship. stop: the plan stops for the user.")], required: ["project"])) { a in
                await link.run { d, done in
                    guard let p = d.projectStore.snapshot(a.string("project") ?? "")?.summary else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard a.string("startWhen") != nil || a.string("afterPlan") != nil else { done(.notAllowed("Give a rule to set.")); return }
                    var rules = PROJECTS_CFG.local(p.identifier).queue ?? ProjectQueueSettings()
                    var fields: [String] = []
                    if let raw = a.string("startWhen") {
                        guard let c = QueueEntry.Condition(rawValue: raw) else { done(.notAllowed("startWhen is slot, ciPassed, done or tonight.")); return }
                        if c != rules.startWhen { rules.startWhen = c; fields.append("startWhen") }
                    }
                    if let raw = a.string("afterPlan") {
                        guard let plan = ProjectQueueSettings.AfterPlan(rawValue: raw) else { done(.notAllowed("afterPlan is ship or stop.")); return }
                        if plan != rules.afterPlan { rules.afterPlan = plan; fields.append("afterPlan") }
                    }
                    let start = rules.startWhen.label
                    let after = rules.afterPlan == .ship ? "goes on to Ship" : "stops for you"
                    let line = "\(p.identifier) starts the next item \(start.prefix(1).lowercased())\(start.dropFirst()). A plan that passes its review \(after)."
                    guard !fields.isEmpty else { done(.ok(summary: line)); return }
                    var l = PROJECTS_CFG.local(p.identifier)
                    l.queue = rules
                    PROJECTS_CFG.setLocal(p.identifier, l)
                    saveConfig()
                    ChangeBus.shared.post(.config())
                    d.projectStore.events.action(.projectSettingsChanged, item: nil, project: p.identifier, verb: "settings",
                                                 "Settings of \(p.identifier) changed: \(fields.joined(separator: ", "))",
                                                 payload: ["project": .string(p.identifier), "fields": .array(fields.map(JSONValue.string))],
                                                 actorType: a.caller.actor.type, actor: a.caller.actor.name, via: a.caller.actor.via)
                    done(.ok(summary: line))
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

    /// The schema of `queue.add`: `keys` is an array of 1 to 50 keys.
    private static let addInput: JSONValue = {
        guard case .object(var schema) = ActionSpec.args(["key": ItemActions.key, "keys": ("array", "The keys of many items, in the given order. Give key or keys."),
                                                                    "runbook": ("string", "A runbook id, for example ship.")]),
              case .object(var props)? = schema["properties"], case .object(var keys)? = props["keys"] else { return .null }
        keys["minItems"] = .int(1)
        keys["maxItems"] = .int(50)
        props["keys"] = .object(keys)
        schema["properties"] = .object(props)
        return .object(schema)
    }()

    /// The answer of `queue.add`. The added keys of each project make one sentence: "A, B and C are in the queue of CAR
    /// with Ship." Then "D was in it." for the keys that were in the queue, and the keys that no project has.
    static func added(_ r: QueueAddResult, project: (String) -> String?, runbook name: String?) -> ActionResult {
        let unknown = "OverSire has no loaded item \(QueueAddResult.line(r.unknown))."
        var groups: [(project: String, keys: [String])] = []
        for k in r.added {
            let p = project(k) ?? ""
            if let i = groups.firstIndex(where: { $0.project == p }) { groups[i].keys.append(k) } else { groups.append((p, [k])) }
        }
        var lines = groups.map { g in
            "\(QueueAddResult.line(g.keys)) \(g.keys.count == 1 ? "is" : "are") in the queue of \(g.project)" + (name.map { " with \($0)" } ?? "") + "."
        }
        if !r.queued.isEmpty {
            let names = QueueAddResult.line(r.queued), one = r.queued.count == 1
            lines.append(r.added.isEmpty ? "\(names) \(one ? "is" : "are") in the queue." : "\(names) \(one ? "was" : "were") in it.")
        }
        guard !lines.isEmpty else { return .notAllowed(unknown) }
        if !r.unknown.isEmpty { lines.append(unknown) }
        return .ok(summary: lines.joined(separator: " "), data: .object([
            "added": .array(r.added.map(JSONValue.string)), "queued": .array(r.queued.map(JSONValue.string)), "unknown": .array(r.unknown.map(JSONValue.string)),
        ]))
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
