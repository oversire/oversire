import Cocoa
import OverSireCore

// ─── --uishots: the Map of the Plan tab ──────────────────────────────────────
// project-plan-map: epic lanes, fitted, 421 selected. project-plan-map-graph: one graph at 175 percent, the titles show.
// project-plan-map-tip: the tip of 432, a critical item with blockers and dependents.
// project-plan-map-outside: the tip of SLING-940, a dependent in a project that is not watched: "state unknown".
// project-plan-map-select: 431, 432, 435 and 436 selected, a chain of the critical path, and the bar of the selection.

extension UIShots {
    func planMapScene(_ scene: String, in w: AppWindow) {
        if scene.hasSuffix("-plan") { planTogetherScene(scene, in: w); return }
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
            // Four ⇧ clicks on the critical path. The other scenes start with no selection of many keys.
            var many = MapSelection()
            if scene.hasSuffix("-select") {
                for n in [431, 432, 435, 436] { many.click("OVERSIRE-\(n)", extend: !many.isEmpty) }
            }
            PlanSelection.many["OVERSIRE"] = many.isEmpty ? nil : many
            PlanSelection.keys["OVERSIRE"] = "OVERSIRE-421"
            page.show(plan: .map, focus: tip)
        }
    }
}
