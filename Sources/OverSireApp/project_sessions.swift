import Foundation
import OverSireAssistant
import OverSireCore

/// The read model of the app calls project.sessions and project.setSessions: where the sessions of a project open (OVERSIRE-1073),
/// and with which agent and model (OVERSIRE-1077).
/// openIn is tab: each session is a pane of the tab of its epic, else of its parent item, else of the item, in the main workspace.
/// openIn is workspace: each session gets its own Orca workspace.
/// root is the main Orca workspace of the project. group is the folder of the code of an item under it: {key} is the lower-case item key.
/// agent is the agent of the sessions of the project, or null for the default agent of the app. model is the model of that agent, or null for its own default.
struct ProjectSessions: Codable, Equatable {
    var project: String
    var openIn: SessionPlace
    var root: String?
    var group: String
    var agent: String?
    var model: String?

    init(project: String, openIn: SessionPlace, root: String?, group: String = ".wt/{key}", agent: String? = nil, model: String? = nil) {
        self.project = project
        self.openIn = openIn
        self.root = root
        self.group = group
        self.agent = agent
        self.model = model
    }

    /// The text of the project.sessions and project.setSessions results.
    var line: String {
        let where_ = root.map { " in \($0)" } ?? ""
        let code = " Code goes to \(group)."
        let place: String
        switch openIn {
        case .tab: place = "\(project) sessions open as tabs\(where_): one tab for each epic."
        case .workspace: place = "\(project) sessions open in an own Orca workspace\(where_) for each item."
        }
        if let model { return place + code + " Sessions use \(agent ?? "the default agent") with model \(model)." }
        if let agent { return place + code + " Sessions use \(agent)." }
        return place + code
    }
}

/// A change of the card "Agent sessions": "Sessions open in", the agent and its model. The settings page and the `project.setSessions` call use it.
struct SessionsChange {
    var openIn: SessionPlace?
    /// The agent of the sessions. `.some(nil)`: the default agent of the app.
    var agent: String??
    /// The model of that agent. `.some(nil)`: the default of the agent.
    var model: String??

    /// Saves the change in the config and writes the `project.settings_changed` row. Gives the changed fields: empty when each value stays the same.
    @discardableResult
    func save(project p: ProjectSummary, events: EventDesk, actor: EventActor) throws -> [String] {
        var cfg = PROJECTS_CFG
        var l = cfg.local(p.identifier)
        var fields: [String] = []
        if let openIn, l.sessionsIn != openIn { l.sessionsIn = openIn; fields.append("sessionsIn") }
        if let agent, l.agent != agent { l.agent = agent; fields.append("agent") }
        if let model, l.agentModel != model { l.agentModel = model; fields.append("agentModel") }
        guard !fields.isEmpty else { return [] }
        cfg.setLocal(p.identifier, l)
        PROJECTS_CFG = cfg
        saveConfig()
        ChangeBus.shared.post(.config())
        events.action(.projectSettingsChanged, item: nil, project: p.identifier, verb: "settings",
                       "Settings of \(p.identifier) changed: \(fields.joined(separator: ", "))",
                       payload: ["project": .string(p.identifier), "fields": .array(fields.map(JSONValue.string))],
                       actorType: actor.type, actor: actor.name, via: actor.via)
        return fields
    }
}

extension ProjectsConfig {
    /// Where the sessions of a project open, and with which agent and model, as the `project.sessions` call gives it.
    func sessions(of p: ProjectSummary) -> ProjectSessions {
        let l = local(p.identifier)
        return ProjectSessions(project: p.identifier, openIn: sessionPlace(p.identifier), root: orcaRoot(p),
                               agent: l.agent.flatMap { $0.isEmpty ? nil : $0 }, model: l.agentModel.flatMap { $0.isEmpty ? nil : $0 })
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
