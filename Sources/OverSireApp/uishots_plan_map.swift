import Cocoa
import OverSireCore

// ─── --uishots: the Map of the Plan tab ──────────────────────────────────────
// project-plan-map: epic lanes, fitted, 421 selected. project-plan-map-graph: one graph at 175 percent, the titles show.
// project-plan-map-tip: the tip of 432, a critical item with blockers and dependents.
// project-plan-map-outside: the tip of SLING-940, a dependent in a project that is not watched: "state unknown".

extension UIShots {
    func planMapScene(_ scene: String, in w: AppWindow) {
        DispatchQueue.main.async {
            guard let page = w.page as? ProjectPage else { print("UISHOTS no project page"); return }
            let graph = scene.hasSuffix("-graph")
            let tip = scene.hasSuffix("-tip") ? "OVERSIRE-432" : scene.hasSuffix("-outside") ? "SLING-940" : nil
            // The page keeps a row whose data did not change. A visit of the Summary segment drops the Map pane of the
            // scene before, so each scene builds its own pane after the state below is set.
            page.show(plan: .summary)
            PlanMapPane.preset = tip
            page.plan.grouping = graph ? .oneGraph : .epicLanes
            PlanMapPane.views["OVERSIRE"] = graph ? PlanCanvasTransform(k: 1.75, tx: 8, ty: 6) : nil
            PlanSelection.keys["OVERSIRE"] = "OVERSIRE-421"
            page.show(plan: .map, focus: tip)
        }
    }
}
