import Cocoa
import OverSireCore

// ─── --uishots: Item › Usage (OVERSIRE-892) ──────────────────────────────────
// The book holds sample pages and makes no read. The items are real items of the OVERSIRE snapshot.
extension UIShots {
    /// usage:item (a leaf), usage:item-parent (an item with sub-items), usage:item-share (an epic member, epic share on),
    /// usage:item-account (one account), usage:item-empty, usage:item-olddaemon and usage:item-nodaemon.
    /// usage:epic, usage:epic-split (epic work split over the items), usage:epic-cost (a cost view) and usage:epic-empty.
    static let usageScenes: Set<String> = ["usage:item", "usage:item-parent", "usage:item-share", "usage:item-account", "usage:item-empty",
                                           "usage:item-olddaemon", "usage:item-nodaemon", "usage:epic", "usage:epic-split", "usage:epic-cost", "usage:epic-empty"]

    private static var savedUsage: (labels: UsageLabels, share: Bool, measure: String?, split: Bool)?

    func usageScene(_ scene: String, in w: AppWindow) {
        MainActor.assumeIsolated {
            guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS usage: no OVERSIRE project"); return }
            if UIShots.savedUsage == nil {
                UIShots.savedUsage = (UsageLabels.current, UserDefaults.standard.bool(forKey: "usageEpicShare"), UserDefaults.standard.string(forKey: "usageMeasure"),
                                      UserDefaults.standard.bool(forKey: "usageEpicSplit"))
            }
            USAGE.reads = false
            USAGE.clear()
            var labels = UsageLabels()
            labels.accountLabel = { UsageSample.labels[$0] }
            UsageLabels.current = labels
            let share = scene == "usage:item-share"
            UserDefaults.standard.set(share, forKey: "usageEpicShare")
            UserDefaults.standard.removeObject(forKey: "usageMeasure")
            UsageSample.epicKeys = []
            if scene.hasPrefix("usage:epic") { usageEpicScene(scene, in: w, snap: snap, labels: labels); return }

            let epicMembers = snap.members(of: UIShots.epicID)
            let item: Item?
            switch scene {
            case "usage:item-parent":
                item = snap.items.filter { !snap.subItemsByKey(of: $0.id).isEmpty }.max { snap.subItemsByKey(of: $0.id).count < snap.subItemsByKey(of: $1.id).count }
                if let item { UsageSample.parent = (item.key, snap.subItemsByKey(of: item.id).map(\.key)) }
            case "usage:item-share":
                item = epicMembers.first.flatMap { m in snap.items.first { $0.id == m.id } }
                if let e = snap.epic(UIShots.epicID) {
                    UsageSample.epicKeys = [e.eventKey]
                    UsageSample.members = epicMembers.count
                }
            default:
                item = snap.rootItems.first { $0.epicId == nil && snap.subItemsByKey(of: $0.id).isEmpty }
            }
            guard let item else { print("UISHOTS usage: no item for \(scene)"); return }

            let now = Date()
            let accounts: [String?] = scene == "usage:item-account" ? [nil, UsageSample.claudeMax] : [nil]
            for account in accounts {
                let qs = UsageFigures.itemQueries(key: item.key, created: item.createdAt, account: account,
                                                  epicKey: share ? snap.epic(UIShots.epicID)?.eventKey : nil, now: now, zone: .current)
                for q in qs {
                    switch scene {
                    case "usage:item-olddaemon": USAGE.seed(q, nil, status: .oldDaemon("devbox"))
                    case "usage:item-nodaemon": USAGE.seed(q, nil, status: .noDaemon)
                    case "usage:item-empty": USAGE.seed(q, UsageSample.empty(q, now: now))
                    default: USAGE.seed(q, UsageSample.page(q, now: now))
                    }
                }
            }
            w.router.go(.item(item.key, .usage))
            // The same route as the scene before keeps the page, with its account and epic switch.
            if let page = w.page as? ItemPage {
                page.usageEpicShare = share
                page.pickUsageAccount(scene == "usage:item-account" ? UsageSample.claudeMax : nil)
            }
        }
    }

    @MainActor private func usageEpicScene(_ scene: String, in w: AppWindow, snap: ProjectSnapshot, labels: UsageLabels) {
        guard let epic = snap.epic(UIShots.epicID) else { print("UISHOTS usage: no epic"); return }
        let cost = scene == "usage:epic-cost", split = scene == "usage:epic-split"
        var labels = labels
        if cost {
            // A flat price for each model, so the cost view has numbers.
            func price(_ g: TokenUsageGroup) -> Double { Double(g.tokens.total) / 1e6 * (g.models.contains { $0.contains("opus") } ? 0.348 : 0.176) }
            labels.cost = { .priced(price($0)) }
            labels.totalCost = { p in .priced(p.groups.reduce(0) { $0 + price($1) }) }
            UsageLabels.current = labels
        }
        let keys = snap.members(of: epic.id).compactMap(\.key).sorted { PlanGraph.keyOrder($0, $1) }
        UsageSample.epicMembers = keys
        UserDefaults.standard.set(split, forKey: "usageEpicSplit")
        if cost { UserDefaults.standard.set("cost", forKey: "usageMeasure") } else { UserDefaults.standard.removeObject(forKey: "usageMeasure") }
        let now = Date()
        let q = UsageFigures.epicQueries(eventKey: epic.eventKey, start: epic.startDate, now: now, zone: .current)
        for query in [q.items, q.sessions] {
            USAGE.seed(query, scene == "usage:epic-empty" ? UsageSample.empty(query, now: now) : UsageSample.epic(query, now: now))
        }
        w.router.go(.epic("OVERSIRE", UIShots.epicID.rawValue, .usage))
        if let page = w.page as? EpicPage {
            page.usageSplit = split
            page.usageMeasure = cost ? .cost : .tokens
            page.reload()
        }
    }

    /// Puts the book, the labels and the settings back after a usage scene.
    func endUsage() {
        MainActor.assumeIsolated {
            USAGE.clear()
            UsageSample.epicKeys = []
            UsageSample.epicMembers = []
            UsageSample.members = 6
            UsageSample.parent = (JourneySample.key, JourneySample.subs)
            if let s = UIShots.savedUsage {
                UsageLabels.current = s.labels
                UserDefaults.standard.set(s.share, forKey: "usageEpicShare")
                UserDefaults.standard.set(s.split, forKey: "usageEpicSplit")
                if let m = s.measure { UserDefaults.standard.set(m, forKey: "usageMeasure") } else { UserDefaults.standard.removeObject(forKey: "usageMeasure") }
            }
            UIShots.savedUsage = nil
        }
    }
}
