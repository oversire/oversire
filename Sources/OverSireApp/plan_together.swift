import AppKit
import OverSireCore

/// Plan N together of the Map menu (OVERSIRE-1086). The daemon starts the one Plan session (`session.plan`), and the
/// toast shows its answer.
enum PlanTogether {
    static func installMenuHandler(actions: @escaping () -> AppActionCatalog?, agents: @escaping () -> AgentIndex?) {
        MapMany.planTogether = { keys, _, _, window in
            MainActor.assumeIsolated {
                actions()?.run("session.plan", ["keys": .array(keys.map(JSONValue.string))]) { r in
                    MainActor.assumeIsolated { show(r, in: window, agents: agents()) }
                }
            }
        }
    }

    /// The toast of a start tells where the session runs, with Open. A failure shows its reason.
    @MainActor static func show(_ r: ActionResult, in window: NSWindow?, agents: AgentIndex?) {
        guard case .ok(let summary, let data) = r, let card = data?["session"]?["workspace"]?["id"]?.string else {
            AlertConfirm.tell("Plan did not start", info: r.summary, in: window)
            return
        }
        PageToast.show(summary, action: ("Open", { agents?.reveal(card: card) { e in
            MainActor.assumeIsolated { if let e { ClickToast.show("Orca cannot show the session: \(e.message)", bad: true) } }
        } }), in: window)
    }
}
