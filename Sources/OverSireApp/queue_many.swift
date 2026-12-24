import AppKit
import OverSireCore

// ─── Ship N in map order, Add N to the queue (OVERSIRE-1089) ────────────────
// The two handlers of the Map menu that put many items in the queue (MapMany). Both run `queue.add` with the keys in
// map order. Ship uses the Ship runbook of the project (OVERSIRE-1079). Add uses one session. The result shows a toast.

enum QueueMany {
    /// The alert of "Ship N in map order" when the project has no Ship runbook.
    static let noShipRunbook = "Pick a Ship runbook in the project settings first."

    /// Sets the two handlers of the Map menu. `actions` runs `queue.add`. `runbook` gives the Ship runbook of a project.
    /// `tell` shows an alert (title, info, window).
    static func installMenuHandlers(actions: @escaping () -> AppActionCatalog?, runbook: @escaping (ProjectSummary) -> Runbook?,
                                    tell: @escaping (String, String, NSWindow?) -> Void = AlertConfirm.tell) {
        MapMany.shipInOrder = { keys, project, window in
            guard let book = runbook(project) else {
                tell("Ship in map order", noShipRunbook, window)
                return
            }
            add(keys, project: project, runbook: book, actions: actions(), in: window)
        }
        MapMany.addToQueue = { keys, project, window in add(keys, project: project, runbook: nil, actions: actions(), in: window) }
    }

    /// Runs `queue.add` for the keys, then shows the toast with "Open queue". A refusal shows its reason.
    private static func add(_ keys: [String], project: ProjectSummary, runbook: Runbook?, actions: AppActionCatalog?, in window: NSWindow?) {
        var args: [String: JSONValue] = ["keys": .array(keys.map(JSONValue.string))]
        if let runbook { args["runbook"] = .string(runbook.id) }
        let id = project.identifier
        // Not `click`: its toast of the sent action covers this one.
        actions?.run("queue.add", args) { r in
            // `done` runs on the main thread.
            MainActor.assumeIsolated {
                switch r {
                case .ok(let summary, let data):
                    _ = PageToast.show(toast(data, summary: summary, project: id, runbook: runbook?.name), action: ("Open queue", { openQueue(window) }), in: window)
                case .failed(let m), .notAllowed(let m): ClickToast.show(m, bad: true)
                }
            }
        }
    }

    /// "4 items are in the queue of CAR with Ship, in map order." A key that the queue had, or that no project has, adds a
    /// note. With no added key: the line of the action.
    static func toast(_ data: JSONValue?, summary: String, project: String, runbook name: String?) -> String {
        func keys(_ k: String) -> [String] { data?[k]?.array?.compactMap(\.string) ?? [] }
        let added = keys("added"), queued = keys("queued"), unknown = keys("unknown"), n = added.count
        guard n > 0 else { return summary }
        let with = name.map { " with \($0)" } ?? ""
        var text = "\(n) item\(n == 1 ? "" : "s") \(n == 1 ? "is" : "are") in the queue of \(project)\(with), in map order."
        if !queued.isEmpty { text += " \(queued.count) \(queued.count == 1 ? "was" : "were") in the queue already." }
        if !unknown.isEmpty { text += " \(unknown.count) \(unknown.count == 1 ? "is" : "are") not a loaded item." }
        return text
    }

    /// Opens Work › Queues in the window of the toast.
    static func openQueue(_ window: NSWindow?) { (window?.windowController as? AppWindow)?.go(.work(.lanes)) }
}
