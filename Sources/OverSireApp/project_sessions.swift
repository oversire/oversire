import Foundation
import OverSireAssistant
import OverSireCore

/// The read model of the app calls project.sessions and project.setSessions: where the sessions of a project open (OVERSIRE-1073).
/// openIn is tab: each session is a pane of the tab of its epic, else of its parent item, else of the item, in the main workspace.
/// openIn is workspace: each session gets its own Orca workspace.
/// root is the main Orca workspace of the project. group is the folder of the code of an item under it: {key} is the lower-case item key.
struct ProjectSessions: Codable, Equatable {
    var project: String
    var openIn: SessionPlace
    var root: String?
    var group: String

    init(project: String, openIn: SessionPlace, root: String?, group: String = ".wt/{key}") {
        self.project = project
        self.openIn = openIn
        self.root = root
        self.group = group
    }

    /// The text of the project.sessions and project.setSessions results.
    var line: String {
        let where_ = root.map { " in \($0)" } ?? ""
        let code = " Code goes to \(group)."
        switch openIn {
        case .tab: return "\(project) sessions open as tabs\(where_): one tab for each epic.\(code)"
        case .workspace: return "\(project) sessions open in an own Orca workspace\(where_) for each item.\(code)"
        }
    }
}

/// A change of "Sessions open in". The settings page and the `project.setSessions` call use it.
struct SessionsChange {
    var openIn: SessionPlace?

    /// Saves the change in the config and writes the `project.settings_changed` row. Gives the changed fields: empty when the value stays the same.
    @discardableResult
    func save(project p: ProjectSummary, events: EventDesk, actor: EventActor) throws -> [String] {
        guard let openIn, PROJECTS_CFG.local(p.identifier).sessionsIn != openIn else { return [] }
        var cfg = PROJECTS_CFG
        var l = cfg.local(p.identifier)
        l.sessionsIn = openIn
        cfg.setLocal(p.identifier, l)
        PROJECTS_CFG = cfg
        saveConfig()
        ChangeBus.shared.post(.config())
        events.action(.projectSettingsChanged, item: nil, project: p.identifier, verb: "settings",
                      "Settings of \(p.identifier) changed: sessionsIn",
                      payload: ["project": .string(p.identifier), "fields": .array([.string("sessionsIn")])],
                      actorType: actor.type, actor: actor.name, via: actor.via)
        return ["sessionsIn"]
    }
}

extension ProjectsConfig {
    /// Where the sessions of a project open, as the `project.sessions` call gives it.
    func sessions(of p: ProjectSummary) -> ProjectSessions {
        ProjectSessions(project: p.identifier, openIn: sessionPlace(p.identifier), root: orcaRoot(p))
    }
}

extension ProjectActions {
    /// The answer of project.sessions and project.setSessions: the setting of the project as JSON, with its text.
    static func sessionsAnswer(_ p: ProjectSummary, _ done: @escaping (ActionResult) -> Void) {
        let r = PROJECTS_CFG.sessions(of: p)
        guard let data = try? JSONValue.encoded(r) else { done(.failed("The setting did not encode.")); return }
        done(.ok(summary: r.line, data: data))
    }
}
