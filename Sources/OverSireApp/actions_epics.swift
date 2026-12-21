import Foundation
import OverSireCore
import OverSireAI
import OverSireAssistant

// The epic actions. They write through ProjectStore. Each needs a tracker with the epics capability.
struct EpicActions {
    let link: ActionLink

    static let project = ("string", "The project identifier, for example OVERSIRE.")
    static let projectOptional = ("string", "The project identifier, for example OVERSIRE. Optional: without it, the search covers all projects.")
    static let epic = ("string", "The short ID, the id, the key or the title of the epic.")
    static let day = ("string", "A date as YYYY-MM-DD. `none` removes it.")

    var specs: [ActionSpec] {
        let link = link
        return [
            ActionSpec(id: "item.setEpic", title: "Set epic", help: "Puts an item in an epic of its project, or takes it out. Give the short ID, the id, the key or the title of the epic, or `none`.",
                       kind: .change, input: ActionSpec.args(["key": ItemActions.key, "epic": ("string", "The short ID, the id, the key or the title of the epic. `none` takes the item out of its epic.")],
                                                              required: ["key", "epic"]), capability: .epics) { a in
                await link.item(a) { d, f, done in
                    let text = a.string("epic") ?? ""
                    var target: Epic?
                    if text.caseInsensitiveCompare("none") != .orderedSame {
                        switch d.projectStore.lookUpEpic(text, project: f.snap.summary.ref.storeKey) {
                        case .refused(let why): done(.notAllowed(why)); return
                        case .found(_, let e): target = e
                        }
                    }
                    d.projectStore.setEpic(target?.id, itemId: f.item.id, by: a.caller.actor) {
                        done(ActionLink.stored(d, $0, target.map { "\(f.item.key) is in \($0.title)." } ?? "\(f.item.key) is in no epic."))
                    }
                }
            },
            ActionSpec(id: "epic.list", title: "List epics", help: "Lists the epics of a project, or of all projects, with the progress, the late days and the next items to start.",
                       kind: .read, input: ActionSpec.args(["project": Self.project]), capability: .epics) { a in
                await link.run { d, done in
                    let snaps: [ProjectSnapshot]
                    if let p = a.string("project") {
                        guard let s = d.projectStore.snapshot(p) else { done(.notAllowed("OverSire has no loaded project \(p).")); return }
                        snaps = [s]
                    } else {
                        snaps = d.projectStore.allEpics.reduce(into: [ProjectSnapshot]()) { out, e in
                            if !out.contains(where: { $0.summary.ref.storeKey == e.snap.summary.ref.storeKey }) { out.append(e.snap) }
                        }
                    }
                    var rows: [JSONValue] = []
                    let ids = d.projectStore.epicShortIDs
                    for s in snaps {
                        let blocked = Set(s.items.filter { !d.projectStore.blockers(of: $0.key).isEmpty }.map(\.id))
                        let keys = Dictionary(s.items.map { ($0.id, $0.key) }, uniquingKeysWith: { x, _ in x })
                        for e in s.epics ?? [] {
                            let r = s.rollup(e, blocked: blocked)
                            var o: [String: JSONValue] = [
                                "project": .string(s.summary.identifier), "id": .string(e.id.rawValue), "shortId": .string(ids[e]), "title": .string(e.title),
                                "state": .string(e.state.rawValue), "progress": .string("\(r.done) of \(r.total) done"),
                                "next": .array(r.next.compactMap { keys[$0] }.map(JSONValue.string)),
                            ]
                            if let late = r.lateDays { o["lateDays"] = .int(late) }
                            if r.readyToClose { o["readyToClose"] = .bool(true) }
                            if let h = e.health { o["health"] = .string(h.rawValue) }
                            rows.append(.object(o))
                        }
                    }
                    done(.ok(summary: "\(rows.count) epic\(rows.count == 1 ? "" : "s").", data: .array(rows)))
                }
            },
            ActionSpec(id: "epic.create", title: "New epic", help: "Makes an epic in a project. Returns its id.", kind: .change,
                       input: ActionSpec.args(["project": Self.project, "title": ("string", "The title."), "goal": ("string", "The goal, in Markdown."),
                                               "targetDate": Self.day, "startDate": Self.day, "lead": ("string", "A person id from people.list.")],
                                              required: ["project", "title"]), capability: .epics) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard let title = a.string("title"), !title.isEmpty else { done(.notAllowed("Give a title.")); return }
                    var draft = EpicDraft(title: title, goal: a.string("goal"), lead: a.string("lead"))
                    for name in ["targetDate", "startDate"] {
                        guard let text = a.string(name) else { continue }
                        guard let day = Self.parseDay(text) else { done(.notAllowed("\(name) must be a date as YYYY-MM-DD.")); return }
                        if name == "targetDate" { draft.targetDate = day } else { draft.startDate = day }
                    }
                    d.projectStore.createEpic(draft, projectKey: snap.summary.ref.storeKey, by: a.caller.actor) { r in
                        switch r {
                        case .success(let e): done(.ok(summary: "Epic \(e.title) is made.", data: .object(["id": .string(e.id.rawValue), "shortId": .string(d.projectStore.epicShortIDs[e])])))
                        case .failure(let e): done(.failed(d.projectStore.lastError ?? e.message))
                        }
                    }
                }
            },
            ActionSpec(id: "epic.update", title: "Update epic", help: "Changes the title, the goal, the state, the dates or the lead of an epic, or posts an epic update with a health. "
                           + "State: planned, active, paused, done or canceled.", kind: .change,
                       input: ActionSpec.args(["project": Self.projectOptional, "epic": Self.epic, "title": ("string", "The new title."),
                                               "goal": ("string", "The new goal, in Markdown."), "state": ("string", "planned, active, paused, done or canceled."),
                                               "targetDate": Self.day, "startDate": Self.day, "lead": ("string", "A person id. `none` removes the lead."),
                                               "health": ("string", "on_track, at_risk or off_track. Posts an epic update."),
                                               "note": ("string", "The Markdown text of the epic update.")],
                                              required: ["epic"]), capability: .epics) { a in
                await link.epic(a) { d, f, done in
                    let note = a.string("note")
                    var health: EpicHealth?
                    if note != nil || a.string("health") != nil {
                        guard d.projectStore.has(.epicHealth, in: f.snap) else { done(ActionLink.unsupported(f.snap, "epic health")); return }
                    }
                    if let h = a.string("health") {
                        guard let value = EpicHealth(rawValue: h.lowercased()) else {
                            done(.notAllowed("No health \(h). Use: \(EpicHealth.allCases.map(\.rawValue).joined(separator: ", ")).")); return
                        }
                        health = value
                    }
                    var patch = EpicPatch(title: a.string("title"), goal: a.string("goal"), lead: a.string("lead"))
                    if let s = a.string("state") {
                        guard let state = EpicState(rawValue: s.lowercased()) else {
                            done(.notAllowed("No state \(s). Use: \(EpicState.allCases.map(\.rawValue).joined(separator: ", ")).")); return
                        }
                        patch.state = state
                    }
                    if patch.lead?.lowercased() == "none" { (patch.lead, patch.clear) = (nil, patch.clear.union([.lead])) }
                    for (name, field) in [("targetDate", EpicField.targetDate), ("startDate", .startDate)] {
                        guard let text = a.string(name) else { continue }
                        if text.lowercased() == "none" { patch.clear.insert(field); continue }
                        guard let day = Self.parseDay(text) else { done(.notAllowed("\(name) must be a date as YYYY-MM-DD.")); return }
                        if field == .targetDate { patch.targetDate = day } else { patch.startDate = day }
                    }
                    guard !patch.isEmpty || health != nil || note != nil else { done(.notAllowed("Give a field to change.")); return }
                    let title = patch.title ?? f.epic.title
                    let actor = a.caller.actor
                    // One epic.updated row for the whole call.
                    func finish(_ ok: Bool) {
                        if ok {
                            let fields = ["title", "goal", "state", "targetDate", "startDate", "lead", "health", "note"].filter { a.string($0) != nil }
                            var p: [String: JSONValue] = ["epic": .string(f.epic.id.rawValue), "title": .string(title),
                                                          "fields": .array(fields.map(JSONValue.string))]
                            if let s = patch.state { p["state"] = .string(s.rawValue) }
                            if let h = health { p["health"] = .string(h.rawValue) }
                            d.projectStore.events.action(.epicUpdated, item: f.epic.eventKey, project: f.snap.summary.identifier, verb: "epic-update",
                                                         "\(title) updated: \(fields.joined(separator: ", "))", payload: p,
                                                         actorType: actor.type, actor: actor.name, via: actor.via)
                        }
                        done(ActionLink.stored(d, ok, "Epic \(title) is updated."))
                    }
                    func post() {
                        guard health != nil || note != nil else { finish(true); return }
                        let body = note ?? "Health: \(health?.label ?? "")"
                        d.projectStore.postEpicUpdate(f.epic, health: health, note: body, by: actor) { finish($0) }
                    }
                    if patch.isEmpty { post(); return }
                    d.projectStore.updateEpic(f.epic, patch, by: actor) { ok in
                        if ok { post() } else { finish(false) }
                    }
                }
            },
            ActionSpec(id: "epic.close", title: "Close epic", help: "Sets an epic to done. An epic with open items does not close.", kind: .change,
                       input: ActionSpec.args(["project": Self.projectOptional, "epic": Self.epic], required: ["epic"]), capability: .epics) { a in
                await link.epic(a) { d, f, done in
                    guard !f.epic.state.isClosed else { done(.notAllowed("\(f.epic.title) is \(f.epic.state.rawValue) already.")); return }
                    let open = f.snap.rollup(f.epic).open
                    guard open == 0 else { done(.notAllowed("\(open) item\(open == 1 ? " is" : "s are") open.")); return }
                    d.projectStore.updateEpic(f.epic, EpicPatch(state: .done), by: a.caller.actor) { done(ActionLink.stored(d, $0, "Epic \(f.epic.title) is done.")) }
                }
            },
            ActionSpec(id: "epic.autoClose", title: "Epic auto-close",
                       help: "Reads or sets the Epic auto-close setting of a project. When it is on, OverSire sets an epic to Done when all its items are done. Without `on`, it reads the setting. Returns {project, on}.",
                       kind: .change,
                       input: ActionSpec.args(["project": Self.project, "on": ("boolean", "True closes an epic when all its items are done. Omit it to read the setting.")],
                                              required: ["project"]), capability: .epics) { a in
                await link.run { d, done in
                    guard let p = d.projectStore.snapshot(a.string("project") ?? "")?.summary else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    if let on = a.bool("on") { EpicAutoCloseSetting.set(on, project: p, events: d.projectStore.events, actor: a.caller.actor) }
                    let on = PROJECTS_CFG.local(p.identifier).closeDoneEpics
                    done(.ok(summary: "Epic auto-close is \(on ? "on" : "off") for \(p.identifier).",
                             data: .object(["project": .string(p.identifier), "on": .bool(on)])))
                }
            },
            ActionSpec(id: "epic.addItems", title: "Add items to epic", help: "Puts items in an epic of their project. An item sits in one epic only.", kind: .change,
                       input: ActionSpec.args(["project": Self.projectOptional, "epic": Self.epic, "keys": ("array", "The item keys.")],
                                              required: ["epic", "keys"]), capability: .epics) { a in
                await link.epic(a) { d, f, done in
                    let keys = a.list("keys").map { $0.uppercased() }
                    guard !keys.isEmpty else { done(.notAllowed("Give the item keys.")); return }
                    var ids: [String] = []
                    for k in keys {
                        guard let i = f.snap.items.first(where: { $0.key.uppercased() == k }) else {
                            done(.notAllowed("\(f.snap.summary.identifier) has no loaded item \(k).")); return
                        }
                        ids.append(i.id)
                    }
                    func next(_ n: Int) {
                        guard n < ids.count else { done(.ok(summary: "\(n) item\(n == 1 ? " is" : "s are") in \(f.epic.title).")); return }
                        d.projectStore.setEpic(f.epic.id, itemId: ids[n], by: a.caller.actor) { ok in
                            if ok { next(n + 1) } else { done(.failed("\(keys[n]) did not move. \(d.projectStore.lastError ?? "")" + (n > 0 ? " \(n) before it moved." : ""))) }
                        }
                    }
                    next(0)
                }
            },
            ActionSpec(id: "epic.removeItems", title: "Remove items from epic", help: "Takes items out of their epic. The items stay in their project.",
                       kind: .change, input: ActionSpec.args(["project": Self.project, "keys": ("array", "The item keys.")], required: ["project", "keys"]),
                       capability: .epics) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    let keys = a.list("keys").map { $0.uppercased() }
                    guard !keys.isEmpty else { done(.notAllowed("Give the item keys.")); return }
                    var items: [Item] = []
                    for k in keys {
                        guard let i = snap.items.first(where: { $0.key.uppercased() == k }) else {
                            done(.notAllowed("\(snap.summary.identifier) has no loaded item \(k).")); return
                        }
                        items.append(i)
                    }
                    let moving = items.filter { $0.epicId != nil }
                    func next(_ n: Int) {
                        guard n < moving.count else {
                            done(.ok(summary: "\(n) item\(n == 1 ? " is" : "s are") in no epic." + (moving.count < items.count ? " \(items.count - moving.count) had no epic." : "")))
                            return
                        }
                        d.projectStore.setEpic(nil, itemId: moving[n].id, by: a.caller.actor) { ok in
                            if ok { next(n + 1) } else { done(.failed("\(moving[n].key) did not move. \(d.projectStore.lastError ?? "")" + (n > 0 ? " \(n) before it moved." : ""))) }
                        }
                    }
                    next(0)
                }
            },
            ActionSpec(id: "epic.show", title: "Show epic", help: "Gives an epic: the progress, the members, the numbered next steps and the forecast.",
                       kind: .read, input: ActionSpec.args(["project": Self.projectOptional, "epic": Self.epic], required: ["epic"]),
                       capability: .epics) { a in
                await link.epic(a) { d, f, done in
                    d.projectStore.loadPlan(f.snap.summary.ref.storeKey)
                    let m = PlanModel.build(data: d, snap: f.snap, controls: PlanControls())
                    done(.ok(summary: m.epicText(f.epic), data: m.epicJSON(f.epic, shortID: d.projectStore.epicShortIDs[f.epic])))
                }
            },
            ActionSpec(id: "epic.plan", title: "Project plan", help: "Gives the plan of a project, or of one epic: the ordered steps, the critical path, "
                           + "the slack and the forecast of each epic. Relations that did not load yet can change the order.",
                       kind: .read, input: ActionSpec.args(["project": Self.projectOptional, "epic": ("string", "The short ID, the id, the key or the title of the epic. Empty: all open epics.")],
                                                            required: []), capability: .epics) { a in
                await link.run { d, done in
                    let text = a.string("epic") ?? ""
                    let snap: ProjectSnapshot
                    var only: Epic?
                    if text.isEmpty {
                        guard let p = a.string("project"), !p.isEmpty else { done(.notAllowed("Give the project or an epic.")); return }
                        guard let s = d.projectStore.snapshot(p) else { done(.notAllowed("OverSire has no loaded project \(p).")); return }
                        snap = s
                    } else {
                        switch d.projectStore.lookUpEpic(text, project: a.string("project")) {
                        case .refused(let why): done(.notAllowed(why)); return
                        case .found(let s, let e): (snap, only) = (s, e)
                        }
                    }
                    d.projectStore.loadPlan(snap.summary.ref.storeKey)
                    let m = PlanModel.build(data: d, snap: snap, controls: PlanControls())
                    done(.ok(summary: m.planText(only: only), data: m.planJSON(only: only, shortIDs: d.projectStore.epicShortIDs)))
                }
            },
            ActionSpec(id: "epic.scope", title: "Run scope",
                       help: "Gives the leaf tickets of a run of an epic or of a parent item: the open leaves in plan order, each with its "
                       + "parent, its blockers in the scope and its open blockers outside the scope. Give an epic, or the key of a parent item. "
                       + "Relations that did not load yet can change the order.",
                       kind: .read, input: ActionSpec.args(["project": Self.projectOptional, "epic": Self.epic, "key": ItemActions.key]),
                       capability: .epics) { a in
                await link.run { d, done in
                    let store = d.projectStore
                    let text = a.string("epic") ?? "", key = a.string("key") ?? ""
                    guard !text.isEmpty || !key.isEmpty else { done(.notAllowed("Give an epic or the key of a parent item.")); return }
                    guard text.isEmpty || key.isEmpty else { done(.notAllowed("Give an epic or a key, not both.")); return }
                    func ofEpic(_ snap: ProjectSnapshot, _ e: Epic) {
                        store.loadPlan(snap.summary.ref.storeKey)
                        let m = PlanModel.build(data: d, snap: snap, controls: PlanControls())
                        done(.ok(summary: m.scopeText(epic: e, parent: nil, graph: m.graph, relations: m.progress),
                                 data: m.scopeJSON(epic: e, shortID: store.epicShortIDs[e], parent: nil, graph: m.graph, relations: m.progress)))
                    }
                    if !text.isEmpty {
                        switch store.lookUpEpic(text, project: a.string("project")) {
                        case .refused(let why): done(.notAllowed(why))
                        case .found(let snap, let e): ofEpic(snap, e)
                        }
                    } else if let e = store.allEpics.first(where: { $0.epic.key?.uppercased() == key.uppercased() }) {
                        ofEpic(e.snap, e.epic) // a key that names an epic (a Jira key) is that epic
                    } else if let hit = store.item(key: key) {
                        // The open leaves under a parent item, in any state.
                        let (snap, parent) = (hit.snap, hit.item)
                        guard snap.openSubItems(of: parent.id) > 0 else { done(.notAllowed("\(parent.key) is one ticket. A run of one ticket is a Ship.")); return }
                        let keys = PlanGraph.scopeKeys(snap, epics: snap.epics ?? [], root: parent.key)
                        let at = Dictionary(snap.items.map { ($0.key.uppercased(), $0.updatedAt) }, uniquingKeysWith: { x, _ in x })
                        store.relations.loadPlan(keys, updatedAt: { at[$0.uppercased()] })
                        let m = PlanModel.build(data: d, snap: snap, controls: PlanControls())
                        let graph = PlanGraph.build(snap, epics: snap.epics ?? [], relations: store.relations.byKey, signals: m.signals, today: m.today,
                                                    outside: { store.doneState(key: $0) }, scope: .under, root: parent.key)
                        let relations = store.relations.progress(keys)
                        done(.ok(summary: m.scopeText(epic: nil, parent: parent, graph: graph, relations: relations),
                                 data: m.scopeJSON(epic: nil, shortID: "", parent: parent, graph: graph, relations: relations)))
                    } else {
                        done(.notAllowed("OverSire has no loaded item \(key.uppercased())."))
                    }
                }
            },
        ]
    }

    /// A day as YYYY-MM-DD, in the calendar of the Mac.
    static func parseDay(_ s: String) -> Date? {
        let n = s.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard n.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: n[0], month: n[1], day: n[2]))
    }
}

extension ActionLink {
    /// Runs `body` with the epic of the `epic` arg: a short ID, an id, a key or a title. The `project` arg narrows the search.
    func epic(_ a: ActionArgs, _ body: @escaping (AppData, (snap: ProjectSnapshot, epic: Epic), @escaping (ActionResult) -> Void) -> Void) async -> ActionResult {
        await run { d, done in
            switch d.projectStore.lookUpEpic(a.string("epic") ?? "", project: a.string("project")) {
            case .refused(let why): done(.notAllowed(why))
            case .found(let snap, let e): body(d, (snap, e), done)
            }
        }
    }
}

enum EpicLookup {
    case found(snap: ProjectSnapshot, epic: Epic)
    case refused(String)
}

extension ProjectStore {
    /// Finds an epic in one project, or in all loaded projects when `project` is nil or empty.
    func lookUpEpic(_ text: String, project: String?) -> EpicLookup {
        let ids = epicShortIDs
        let scoped = project.flatMap { $0.isEmpty ? nil : $0 }
        var pool = allEpics
        if let scoped {
            guard let snap = snapshot(scoped) else { return .refused("OverSire has no loaded project \(scoped).") }
            pool = (snap.epics ?? []).map { (snap, $0) }
        }
        func label(_ p: (snap: ProjectSnapshot, epic: Epic), project: Bool) -> String {
            (project ? "\(p.snap.summary.identifier) " : "") + "\(ids[p.epic]) \(p.epic.title)"
        }
        switch ids.find(text, in: pool.map(\.epic)) {
        case .one(let e):
            guard let hit = pool.first(where: { $0.epic.id == e.id && $0.epic.project.storeKey == e.project.storeKey }) else { return .refused("No loaded project has an epic \(text).") }
            return .found(snap: hit.snap, epic: hit.epic)
        case .many(let list):
            let hits = list.compactMap { e in pool.first { $0.epic.id == e.id && $0.epic.project.storeKey == e.project.storeKey } }
            return .refused("\(text) matches \(hits.count) epics: \(hits.map { label($0, project: true) }.joined(separator: ", ")). "
                            + (scoped == nil ? "Give more characters or the project." : "Give more characters."))
        case .none:
            guard let scoped, let snap = snapshot(scoped) else { return .refused("No loaded project has an epic \(text).") }
            guard !pool.isEmpty else { return .refused("\(snap.summary.identifier) has no epics.") }
            return .refused("\(snap.summary.identifier) has no epic \(text). It has: \(pool.map { label($0, project: false) }.joined(separator: ", ")).")
        }
    }
}
