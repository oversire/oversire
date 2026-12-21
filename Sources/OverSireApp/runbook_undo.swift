import Foundation
import OverSireCore

/// The four values of the Work card of a project (OVERSIRE-1079): the Plan runbook, the Ship runbook, the rule for an item with no spec,
/// and the agent of one session. Nil is the default of the app.
struct ProjectRunbookDefaults: Equatable {
    var plan: String?
    var ship: String?
    var noSpec: NoSpecRule?
    var agent: String?

    init(plan: String? = nil, ship: String? = nil, noSpec: NoSpecRule? = nil, agent: String? = nil) {
        self.plan = plan
        self.ship = ship
        self.noSpec = noSpec
        self.agent = agent
    }

    init(_ l: ProjectLocalSettings) { self.init(plan: l.planRunbook, ship: l.runbook, noSpec: l.noSpec, agent: l.agent) }

    /// Writes the four values into the settings of a project.
    func apply(to l: inout ProjectLocalSettings) {
        l.planRunbook = plan
        l.runbook = ship
        l.noSpec = noSpec
        l.agent = agent
    }
}

/// One change of a runbook (event runbook.changed): the runbook id, the action, the fields that changed, and who did it.
/// `action` is created, saved, deleted, restored, fixed or undone. `fix` is the label of the fix, for action fixed.
struct RunbookEvent {
    let runbook: String
    let action: String
    var fields: [String]
    let fix: String?
    let actor: EventActor

    init(runbook: String, action: String, fields: [String] = [], fix: String? = nil, actor: EventActor) {
        self.runbook = runbook
        self.action = action
        self.fields = fields
        self.fix = fix
        self.actor = actor
    }
}

/// The runbook changes of the editor and of the assistant. Each change keeps a copy of the runbooks and of the
/// project defaults before it, so Undo reverts it. It keeps at most 20 copies.
/// Use it on the main thread.
final class RunbookUndo {
    static let limit = 20

    private struct Snapshot {
        let label: String
        let runbooks: [Runbook]
        let defaults: [String: ProjectRunbookDefaults]   // project key → the four values
        /// Nil: a change of the project defaults only, which writes project.settings_changed.
        let event: RunbookEvent?
    }

    private let bus: ChangeBus
    private let events: () -> EventDesk?
    private var stack: [Snapshot] = []

    init(bus: ChangeBus = .shared, events: @escaping () -> EventDesk? = { EVENTS }) {
        self.bus = bus
        self.events = events
    }

    /// The label of the change that Undo reverts, for example "Delete Small".
    var last: String? { stack.last?.label }

    /// Applies `body` to the config, saves it and tells the pages. With `event`, one runbook.changed row follows the save.
    func change(_ label: String, event: RunbookEvent? = nil, _ body: (inout ProjectsConfig) -> Void) {
        let c = PROJECTS_CFG
        stack.append(Snapshot(label: label, runbooks: c.runtime.runbooks, defaults: c.settings.mapValues { ProjectRunbookDefaults($0) }, event: event))
        if stack.count > Self.limit { stack.removeFirst() }
        body(&PROJECTS_CFG)
        commit()
        if let event { record(event) }
    }

    /// Reverts the last change. Nil when there is none. The undo of a runbook change writes one runbook.changed row.
    func undo(by actor: EventActor = .user) -> String? {
        guard let s = stack.popLast() else { return nil }
        PROJECTS_CFG.runtime.runbooks = s.runbooks
        for key in Set(PROJECTS_CFG.settings.keys).union(s.defaults.keys) {
            var l = PROJECTS_CFG.local(key)
            (s.defaults[key] ?? ProjectRunbookDefaults()).apply(to: &l)
            PROJECTS_CFG.setLocal(key, l)
        }
        commit()
        if let e = s.event { record(RunbookEvent(runbook: e.runbook, action: "undone", fields: e.fields, actor: actor)) }
        return s.label
    }

    /// Writes one runbook.changed row.
    func record(_ e: RunbookEvent) {
        var p: [String: JSONValue] = ["runbook": .string(e.runbook), "action": .string(e.action)]
        if !e.fields.isEmpty { p["fields"] = .array(e.fields.map(JSONValue.string)) }
        if let f = e.fix { p["fix"] = .string(f) }
        var text = "Runbook \(e.runbook) \(e.action)"
        if let f = e.fix { text += ": " + f }
        if !e.fields.isEmpty {
            text += e.fix == nil ? ": " + e.fields.joined(separator: ", ") : " (" + e.fields.joined(separator: ", ") + ")"
        }
        events()?.action(.runbookChanged, item: nil, verb: "runbook.\(e.action)", text, payload: p,
                         actorType: e.actor.type, actor: e.actor.name, via: e.actor.via)
    }

    private func commit() {
        saveConfig()
        bus.post(.config())
    }
}

let RUNBOOK_UNDO = RunbookUndo()
