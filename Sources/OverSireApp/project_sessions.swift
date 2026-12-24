import Foundation
import OverSireCore

/// A change of the card "Agent sessions": "Sessions open in", the agent and its model. The settings page uses it.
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
