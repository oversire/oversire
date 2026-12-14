import Cocoa
import OverSireCore

// ─── --uishots: Item › Usage (OVERSIRE-892) ──────────────────────────────────
// The book holds sample pages and makes no read. The items are real items of the OVERSIRE snapshot.
extension UIShots {
    /// usage:item (a leaf), usage:item-parent (an item with sub-items), usage:item-share (an epic member, epic share on),
    /// usage:item-account (one account), usage:item-empty, usage:item-olddaemon and usage:item-nodaemon.
    static let usageScenes: Set<String> = ["usage:item", "usage:item-parent", "usage:item-share", "usage:item-account", "usage:item-empty",
                                           "usage:item-olddaemon", "usage:item-nodaemon"]

    private static var savedUsage: (labels: UsageLabels, share: Bool, measure: String?)?

    func usageScene(_ scene: String, in w: AppWindow) {
        MainActor.assumeIsolated {
            guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS usage: no OVERSIRE project"); return }
            if UIShots.savedUsage == nil {
                UIShots.savedUsage = (UsageLabels.current, UserDefaults.standard.bool(forKey: "usageEpicShare"), UserDefaults.standard.string(forKey: "usageMeasure"))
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

    /// Puts the book, the labels and the settings back after a usage scene.
    func endUsage() {
        MainActor.assumeIsolated {
            USAGE.clear()
            UsageSample.epicKeys = []
            UsageSample.members = 6
            UsageSample.parent = (JourneySample.key, JourneySample.subs)
            if let s = UIShots.savedUsage {
                UsageLabels.current = s.labels
                UserDefaults.standard.set(s.share, forKey: "usageEpicShare")
                if let m = s.measure { UserDefaults.standard.set(m, forKey: "usageMeasure") } else { UserDefaults.standard.removeObject(forKey: "usageMeasure") }
            }
            UIShots.savedUsage = nil
        }
    }
}
