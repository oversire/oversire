import AppKit
import OverSireCore

// The tab rule of a start in a tab (OVERSIRE-1073): one tab for each epic, else the tab of the parent item, else the tab of the item.
enum SessionTab {
    /// The longest tab title.
    static let maxTitle = 60

    /// The tab of an item: of its epic, else of its parent item, else its own tab.
    static func of(_ item: Item, in snap: ProjectSnapshot) -> LaunchTab {
        if let id = item.epicId, let epic = snap.epics?.first(where: { $0.id == id }) {
            let title = epic.key.flatMap { $0.isEmpty ? nil : "\($0) · \(epic.title)" } ?? epic.title
            return LaunchTab(key: "epic:\(id.rawValue)", title: cut(title))
        }
        if let pid = item.parentId, let parent = snap.items.first(where: { $0.id == pid }) {
            return LaunchTab(key: "item:\(parent.key)", title: cut("\(parent.key) · \(parent.title)"))
        }
        return LaunchTab(key: "item:\(item.key)", title: item.key)
    }

    /// The title of the pane of a Work start: "CAR-153 · claude-max". An agent kind of Orca shows its id: "CAR-153 · opencode" (OVERSIRE-1077).
    static func paneTitle(_ key: String, agent: AgentLaunch) -> String {
        "\(key) · " + (OrcaAgentName.id(agent.profile) ?? agent.profile)
    }

    static func cut(_ title: String) -> String { String(title.prefix(maxTitle)) }
}
