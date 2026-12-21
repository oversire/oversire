import Cocoa
import OverSireCore

// ─── --uishots: the Map of the Plan tab ──────────────────────────────────────
// project-plan-map: epic lanes, fitted, 421 selected. project-plan-map-graph: one graph at 175 percent, the titles show.
// project-plan-map-tip: the tip of 432, a critical item with blockers and dependents.

extension UIShots {
    func planMapScene(_ scene: String, in w: AppWindow) {
        DispatchQueue.main.async {
            guard let page = w.page as? ProjectPage else { print("UISHOTS no project page"); return }
            let tip = scene.hasSuffix("-tip"), graph = scene.hasSuffix("-graph")
            PlanMapPane.preset = tip ? "OVERSIRE-432" : nil
            page.plan.grouping = graph ? .oneGraph : .epicLanes
            PlanMapPane.views["OVERSIRE"] = graph ? PlanCanvasTransform(k: 1.75, tx: 8, ty: 6) : nil
            PlanSelection.keys["OVERSIRE"] = "OVERSIRE-421"
            page.show(plan: .map, focus: tip ? "OVERSIRE-432" : nil)
        }
    }
}
