import Foundation
import OverSireCore
import OverSireAI

// The epic actions. The daemon runs them. Each needs a tracker with the epics capability.
struct EpicActions {
    static let project = ("string", "The project identifier, for example OVERSIRE.")
    static let projectOptional = ("string", "The project identifier, for example OVERSIRE. Optional: without it, the search covers all projects.")
    static let epic = ("string", "The short ID, the id, the key or the title of the epic.")
    static let day = ("string", "A date as YYYY-MM-DD. `none` removes it.")

    static var specs: [ActionSpec] {
        return [
            ActionSpec(id: "item.setEpic", title: "Set epic", help: "Puts an item in an epic of its project, or takes it out. Give the short ID, the id, the key or the title of the epic, or `none`.",
                       kind: .change, input: ActionSpec.args(["key": ItemActions.key, "epic": ("string", "The short ID, the id, the key or the title of the epic. `none` takes the item out of its epic.")],
                                                              required: ["key", "epic"]), capability: .epics),
            ActionSpec(id: "epic.create", title: "New epic", help: "Makes an epic in a project. Returns its id.", kind: .change,
                       input: ActionSpec.args(["project": Self.project, "title": ("string", "The title."), "goal": ("string", "The goal, in Markdown."),
                                               "targetDate": Self.day, "startDate": Self.day, "lead": ("string", "A person id from people.list.")],
                                              required: ["project", "title"]), capability: .epics),
            ActionSpec(id: "epic.update", title: "Update epic", help: "Changes the title, the goal, the state, the dates or the lead of an epic, or posts an epic update with a health. "
                           + "State: planned, active, paused, done or canceled.", kind: .change,
                       input: ActionSpec.args(["project": Self.projectOptional, "epic": Self.epic, "title": ("string", "The new title."),
                                               "goal": ("string", "The new goal, in Markdown."), "state": ("string", "planned, active, paused, done or canceled."),
                                               "targetDate": Self.day, "startDate": Self.day, "lead": ("string", "A person id. `none` removes the lead."),
                                               "health": ("string", "on_track, at_risk or off_track. Posts an epic update."),
                                               "note": ("string", "The Markdown text of the epic update.")],
                                              required: ["epic"]), capability: .epics),
            ActionSpec(id: "epic.close", title: "Close epic", help: "Sets an epic to done. An epic with open items does not close.", kind: .change,
                       input: ActionSpec.args(["project": Self.projectOptional, "epic": Self.epic], required: ["epic"]), capability: .epics),
            ActionSpec(id: "epic.autoClose", title: "Epic auto-close",
                       help: "Reads or sets the Epic auto-close setting of a project. When it is on, OverSire sets an epic to Done when all its items are done. Without `on`, it reads the setting. Returns {project, on}.",
                       kind: .change,
                       input: ActionSpec.args(["project": Self.project, "on": ("boolean", "True closes an epic when all its items are done. Omit it to read the setting.")],
                                              required: ["project"]), capability: .epics),
            ActionSpec(id: "epic.addItems", title: "Add items to epic", help: "Puts items in an epic of their project. An item sits in one epic only.", kind: .change,
                       input: ActionSpec.args(["project": Self.projectOptional, "epic": Self.epic, "keys": ("array", "The item keys.")],
                                              required: ["epic", "keys"]), capability: .epics),
            ActionSpec(id: "epic.removeItems", title: "Remove items from epic", help: "Takes items out of their epic. The items stay in their project.",
                       kind: .change, input: ActionSpec.args(["project": Self.project, "keys": ("array", "The item keys.")], required: ["project", "keys"]),
                       capability: .epics),
        ]
    }

    // MARK: Run scope

    /// The run scope of an epic or of a parent item: the open leaves in plan order, each with its open parent, its
    /// open blockers in the scope and its open blockers outside the scope. `ConductActions` reads it in process.
    static func runScope(_ d: AppData, epic text: String, key: String, project: String?) -> ActionResult {
        let store = d.projectStore
        guard !text.isEmpty || !key.isEmpty else { return .notAllowed("Give an epic or the key of a parent item.") }
        guard text.isEmpty || key.isEmpty else { return .notAllowed("Give an epic or a key, not both.") }
        func ofEpic(_ snap: ProjectSnapshot, _ e: Epic) -> ActionResult {
            store.loadPlan(snap.summary.ref.storeKey)
            let m = PlanModel.build(data: d, snap: snap, controls: PlanControls())
            return .ok(summary: m.scopeText(epic: e, parent: nil, graph: m.graph, relations: m.progress),
                       data: m.scopeJSON(epic: e, shortID: store.epicShortIDs[e], parent: nil, graph: m.graph, relations: m.progress))
        }
        if !text.isEmpty {
            switch store.lookUpEpic(text, project: project) {
            case .refused(let why): return .notAllowed(why)
            case .found(let snap, let e): return ofEpic(snap, e)
            }
        }
        if let e = store.allEpics.first(where: { $0.epic.key?.uppercased() == key.uppercased() }) {
            return ofEpic(e.snap, e.epic) // a key that names an epic (a Jira key) is that epic
        }
        guard let hit = store.item(key: key) else { return .notAllowed("OverSire has no loaded item \(key.uppercased()).") }
        // The open leaves under a parent item, in any state.
        let (snap, parent) = (hit.snap, hit.item)
        guard snap.openSubItems(of: parent.id) > 0 else { return .notAllowed("\(parent.key) is one ticket. A run of one ticket is a Ship.") }
        let keys = PlanGraph.scopeKeys(snap, epics: snap.epics ?? [], root: parent.key)
        let at = Dictionary(snap.items.map { ($0.key.uppercased(), $0.updatedAt) }, uniquingKeysWith: { x, _ in x })
        store.relations.loadPlan(keys, updatedAt: { at[$0.uppercased()] })
        let m = PlanModel.build(data: d, snap: snap, controls: PlanControls())
        let graph = PlanGraph.build(snap, epics: snap.epics ?? [], relations: store.relations.byKey, signals: m.signals, today: m.today,
                                    outside: { store.doneState(key: $0) }, scope: .under, root: parent.key)
        let relations = store.relations.progress(keys)
        return .ok(summary: m.scopeText(epic: nil, parent: parent, graph: graph, relations: relations),
                   data: m.scopeJSON(epic: nil, shortID: "", parent: parent, graph: graph, relations: relations))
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
