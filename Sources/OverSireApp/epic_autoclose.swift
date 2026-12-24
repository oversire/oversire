import Foundation
import OverSireCore

/// The per-project switch. The settings page and the `epic.autoClose` action use it.
enum EpicAutoCloseSetting {
    /// Saves the setting and writes the `project.settings_changed` row. Gives false when the value stays the same.
    @discardableResult
    static func set(_ on: Bool, project p: ProjectSummary, events: EventDesk, actor: EventActor) -> Bool {
        var l = PROJECTS_CFG.local(p.identifier)
        guard l.closeDoneEpics != on else { return false }
        l.closeDoneEpics = on
        PROJECTS_CFG.setLocal(p.identifier, l)
        saveConfig()
        ChangeBus.shared.post(.config())
        events.action(.projectSettingsChanged, item: nil, project: p.identifier, verb: "settings",
                      "Settings of \(p.identifier) changed: epicAutoClose",
                      payload: ["project": .string(p.identifier), "fields": .array([.string("epicAutoClose")])],
                      actorType: actor.type, actor: actor.name, via: actor.via)
        return true
    }
}
