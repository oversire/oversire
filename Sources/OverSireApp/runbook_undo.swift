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

/// The runbook changes of the editor and of the assistant. Each change keeps a copy of the runbooks and of the
/// project defaults before it, so Undo reverts it. It keeps at most 20 copies.
/// Use it on the main thread.
final class RunbookUndo {
    static let limit = 20

    private struct Snapshot {
        let label: String
        let runbooks: [Runbook]
        let defaults: [String: ProjectRunbookDefaults]   // project key → the four values
    }

    private let bus: ChangeBus
    private var stack: [Snapshot] = []

    init(bus: ChangeBus = .shared) { self.bus = bus }

    /// The label of the change that Undo reverts, for example "Delete Small".
    var last: String? { stack.last?.label }

    /// Applies `body` to the config, saves it and tells the pages.
    func change(_ label: String, _ body: (inout ProjectsConfig) -> Void) {
        let c = PROJECTS_CFG
        stack.append(Snapshot(label: label, runbooks: c.runtime.runbooks, defaults: c.settings.mapValues { ProjectRunbookDefaults($0) }))
        if stack.count > Self.limit { stack.removeFirst() }
        body(&PROJECTS_CFG)
        commit()
    }

    /// Reverts the last change. Nil when there is none.
    func undo() -> String? {
        guard let s = stack.popLast() else { return nil }
        PROJECTS_CFG.runtime.runbooks = s.runbooks
        for key in Set(PROJECTS_CFG.settings.keys).union(s.defaults.keys) {
            var l = PROJECTS_CFG.local(key)
            (s.defaults[key] ?? ProjectRunbookDefaults()).apply(to: &l)
            PROJECTS_CFG.setLocal(key, l)
        }
        commit()
        return s.label
    }

    private func commit() {
        saveConfig()
        bus.post(.config())
    }
}

let RUNBOOK_UNDO = RunbookUndo()
