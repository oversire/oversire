import AppKit
import OverSireCore

// ┊ OVERSIRE-1124 The picker of a running session for the link of an artifact ┊

/// The menu that links an artifact to a running session of its machine (OVERSIRE-1124): one item for each session, a
/// check on the linked one, and Unlink when the artifact is linked.
enum ArtifactSessionPicker {
    static func menu(_ page: ArtifactSessionPage, machine: String, now: Date, pick: @escaping (String) -> Void,
                     clear: @escaping () -> Void) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        for s in page.sessions {
            let item = ClosureItem(Self.line(s, now: now)) { pick(s.id) }
            item.state = s.id == page.link.session?.id ? .on : .off
            m.addItem(item)
        }
        if page.sessions.isEmpty {
            let none = NSMenuItem(title: "No running sessions on \(machine)", action: nil, keyEquivalent: "")
            none.isEnabled = false
            m.addItem(none)
        }
        if page.link.state != .none { m.addItem(ClosureItem("Unlink", clear)) }
        return m
    }

    /// "claude · “plan X” · oversire-workspace · 3 min ago": the harness, the title, the last folder and the last turn.
    private static func line(_ s: ArtifactSession, now: Date) -> String {
        var parts = [s.harness ?? "", s.title.map { "“\($0)”" } ?? "", s.folder.map { ($0 as NSString).lastPathComponent } ?? ""]
            .filter { !$0.isEmpty }
        if let t = s.lastTurn { parts.append(MachinesModel.ago(t, now: now)) }
        return parts.joined(separator: " · ")
    }
}
