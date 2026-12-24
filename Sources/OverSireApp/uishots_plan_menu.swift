import Cocoa
import OverSireCore

// ─── --uishots: the menu of the Map ──────────────────────────────────────────
// project-plan-map-menu-one: the menu of OVERSIRE-426. project-plan-map-menu-many: the menu of 431, 432, 433 and 435,
// a chain of the critical path with its two branches. project-plan-map-menu-external: the menu of SLING-940, an item of
// another project. The menu opens at the last key, above the bar of the selection.
// A native menu is not in a window snapshot: the scenes draw the entries with `MapMenuPreview` (OVERSIRE-1086, Q13).
// `uishots_plan_map.swift` builds the Map, then calls `planMenuScene`.

extension UIShots {
    func planMenuScene(_ scene: String, in w: AppWindow) {
        guard let page = w.page as? ProjectPage, let pane = page.view.descendant({ $0 is PlanMapPane }) as? PlanMapPane,
              let map = pane.descendant({ $0 is PlanMapView }) as? PlanMapView else { print("UISHOTS no map pane"); return }
        // The features of the commands for many items (OVERSIRE-1088, OVERSIRE-1089) set their handlers at the start of
        // the app. A shot that runs without one lists its entry with a handler that does nothing, for this scene only.
        let saved = (MapMany.planTogether, MapMany.shipInOrder, MapMany.addToQueue)
        MapMany.planTogether = saved.0 ?? { _, _, _, _ in }
        MapMany.shipInOrder = saved.1 ?? { _, _, _ in }
        MapMany.addToQueue = saved.2 ?? { _, _, _ in }
        defer { (MapMany.planTogether, MapMany.shipInOrder, MapMany.addToQueue) = saved }
        // Select as the user does: ⇧ clicks on the nodes. The menu opens at the last key.
        let keys = scene.hasSuffix("-menu-many") ? [431, 432, 433, 435].map { "OVERSIRE-\($0)" }
            : [scene.hasSuffix("-menu-external") ? "SLING-940" : "OVERSIRE-426"]
        // The shot counts each item: no selected key is in the queue of the shot.
        for var lane in queue.lanes {
            lane.entries.removeAll { keys.contains($0.key) }
            queue.seed(lane)
        }
        // The menu takes the place of the tip of the node: the shot shows no tip, whatever the pointer covers.
        map.onHover(nil, .zero)
        map.onHover = { _, _ in }
        // The map gets its place before the clicks: a click hits a node through the zoom and the pan of the layout.
        w.window?.contentView?.layoutSubtreeIfNeeded()
        for (i, k) in keys.enumerated() {
            let r = map.rect(of: k)
            let e = NSEvent.mouseEvent(with: .leftMouseDown, location: map.convert(CGPoint(x: r.midX, y: r.midY), to: nil), modifierFlags: i == 0 ? [] : [.shift],
                                       timestamp: 0, windowNumber: w.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
            map.mouseDown(with: e)
        }
        pane.showMenuPreview(at: keys.last!)
    }
}
