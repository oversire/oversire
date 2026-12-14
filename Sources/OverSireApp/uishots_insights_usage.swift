import Cocoa
import OverSireCore

// ─── --uishots: Insights › Usage (OVERSIRE-895) ──────────────────────────────
// The book holds sample pages and makes no read.
extension UIShots {
    /// usage:insights (30 days, prices known), usage:insights-cost (the Cost measure), usage:insights-nocost (no prices), usage:insights-7d,
    /// usage:insights-phase, usage:insights-account, usage:insights-project (the filter is OverSire), usage:insights-olddaemon.
    static let insightsUsageScenes: Set<String> = ["usage:insights", "usage:insights-cost", "usage:insights-nocost", "usage:insights-7d", "usage:insights-phase",
                                                   "usage:insights-account", "usage:insights-project", "usage:insights-olddaemon"]

    private static var savedInsightsUsage: (labels: UsageLabels, defaults: [String: Any?], machines: () -> [String])?
    private static let insightsKeys = ["insightsDays", "usageSegment", "insightsUsageProject", "insightsUsageMachine", "usageMeasure"]

    func insightsUsageScene(_ scene: String, in w: AppWindow) {
        MainActor.assumeIsolated {
            if UIShots.savedInsightsUsage == nil {
                UIShots.savedInsightsUsage = (UsageLabels.current, Dictionary(uniqueKeysWithValues: UIShots.insightsKeys.map { ($0, UserDefaults.standard.object(forKey: $0)) }),
                                              InsightsPage.machineNames)
            }
            USAGE.reads = false
            USAGE.clear()
            var labels = UsageLabels()
            labels.accountLabel = { UsageSample.insightsAccountLabels[$0] }
            UsageLabels.current = labels
            InsightsPage.nameOverrides = (UsageSample.insightsProjectNames, UsageSample.insightsItemNames)
            InsightsPage.machineNames = { ["mbp", "mba", "mini"] }

            let segment = ["usage:insights-phase": "phase", "usage:insights-account": "account"][scene] ?? "model"
            UserDefaults.standard.set(scene == "usage:insights-7d" ? 7 : 30, forKey: "insightsDays")
            UserDefaults.standard.set(segment, forKey: "usageSegment")
            UserDefaults.standard.set(scene == "usage:insights-cost" ? "cost" : "tokens", forKey: "usageMeasure")
            UserDefaults.standard.set(scene == "usage:insights-project" ? "oversire" : nil, forKey: "insightsUsageProject")
            UserDefaults.standard.removeObject(forKey: "insightsUsageMachine")

            w.router.go(.insights(.usage))
            guard let page = w.page as? InsightsPage else { print("UISHOTS usage: no Insights page"); return }
            // A page from the scene before keeps its own state.
            page.days = scene == "usage:insights-7d" ? 7 : 30
            page.usageSegment = UsageSegment(rawValue: segment) ?? .model
            page.usageMeasure = scene == "usage:insights-cost" ? .cost : .tokens
            page.usageProject = scene == "usage:insights-project" ? "oversire" : nil
            page.usageMachine = nil
            let now = Date()
            for q in page.usageQueries.all {
                if scene == "usage:insights-olddaemon" { USAGE.seed(q, nil, status: .oldDaemon("devbox")) }
                else { USAGE.seed(q, scene == "usage:insights-nocost" ? Self.withoutCost(UsageSample.insights(q, now: now)) : UsageSample.insights(q, now: now)) }
            }
            page.reload(reason: "uishots")
        }
    }

    /// A page as an old home gives it: no cost object.
    private static func withoutCost(_ page: TokenUsagePage) -> TokenUsagePage {
        var p = page
        p.total.cost = nil
        p.groups = p.groups.map { var g = $0; g.cost = nil; return g }
        return p
    }

    /// Puts the book, the labels, the names and the settings back after an Insights usage scene.
    func endInsightsUsage() {
        MainActor.assumeIsolated {
            USAGE.clear()
            InsightsPage.nameOverrides = ([:], [:])
            guard let s = UIShots.savedInsightsUsage else { return }
            UsageLabels.current = s.labels
            InsightsPage.machineNames = s.machines
            for (k, v) in s.defaults { if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) } }
            UIShots.savedInsightsUsage = nil
        }
    }
}
