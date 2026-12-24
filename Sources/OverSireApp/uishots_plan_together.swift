import Cocoa
import OverSireCore

// ─── --uishots: Plan N together ──────────────────────────────────────────────
// project-plan-map-plan: 431, 432 and 433 selected, a chain of one epic, and the toast after "Plan 3 together" (OVERSIRE-1088).

extension UIShots {
    func planTogetherScene(_ scene: String, in w: AppWindow) {
        DispatchQueue.main.async {
            guard let page = w.page as? ProjectPage else { print("UISHOTS no project page"); return }
            page.show(plan: .summary)
            PlanMapPane.preset = nil
            page.plan.grouping = .epicLanes
            PlanMapPane.views["OVERSIRE"] = nil
            let keys = ["OVERSIRE-431", "OVERSIRE-432", "OVERSIRE-433"]
            var many = MapSelection()
            for k in keys { many.click(k, extend: !many.isEmpty) }
            PlanSelection.many["OVERSIRE"] = many
            PlanSelection.keys["OVERSIRE"] = keys[0]
            page.show(plan: .map, focus: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let line = "One Plan session for OVERSIRE-431, OVERSIRE-432 and OVERSIRE-433 starts in oversire-workspace."
                PlanTogether.show(.ok(summary: line, data: .object(["session": .object(["workspace": .object(["id": .string("w1")])])])),
                                  in: w.window, agents: nil)
            }
        }
    }
}
