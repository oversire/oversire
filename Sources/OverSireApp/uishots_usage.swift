import Cocoa
import OverSireCore

// ─── --uishots: Item › Usage (OVERSIRE-892) ──────────────────────────────────
// The book holds sample pages and makes no read. The items are real items of the OVERSIRE snapshot.
extension UIShots {
    /// usage:item (a leaf), usage:item-parent (an item with sub-items), usage:item-cost (the same, with the cost object: provisional,
    /// priced, part not priced and not priced), usage:item-share (an epic member, epic share on),
    /// usage:item-account (one account), usage:item-empty, usage:item-olddaemon and usage:item-nodaemon.
    /// usage:epic, usage:epic-split (epic work split over the items), usage:epic-cost (a cost view) and usage:epic-empty.
    /// usage:timeline-cost is the Timeline with the cost of the subagent marks.
    /// usage:item-gap is a leaf with 13 idle days between two stretches of work: the lanes cut the gap (OVERSIRE-939).
    static let usageScenes: Set<String> = ["usage:item", "usage:item-parent", "usage:item-cost", "usage:item-share", "usage:item-account", "usage:item-empty",
                                           "usage:item-gap", "usage:item-olddaemon", "usage:item-nodaemon", "usage:timeline", "usage:timeline-cost", "usage:timeline-nobook",
                                           "usage:timeline-rows", "usage:timeline-cost-rows", "usage:timeline-nobook-rows", "usage:epic", "usage:epic-split",
                                           "usage:epic-cost", "usage:epic-empty"]

    private static var savedUsage: (labels: UsageLabels, share: Bool, measure: String?, split: Bool)?

    func usageScene(_ scene: String, in w: AppWindow) {
        if scene.hasPrefix("usage:timeline") { return usageTimeline(scene, in: w) }
        MainActor.assumeIsolated {
            guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS usage: no OVERSIRE project"); return }
            if UIShots.savedUsage == nil {
                UIShots.savedUsage = (UsageLabels.current, UserDefaults.standard.bool(forKey: "usageEpicShare"), UserDefaults.standard.string(forKey: "usageMeasure"),
                                      UserDefaults.standard.bool(forKey: "usageEpicSplit"))
            }
            USAGE.reads = false
            USAGE.clear()
            UsageLabels.current = .live(AccountLabelSource(defined: { UsageSample.defined(UsageSample.labels) }))
            let share = scene == "usage:item-share"
            let cost = scene == "usage:item-cost"
            UsageSample.costed = cost
            UsageSample.gap = scene == "usage:item-gap"
            UserDefaults.standard.set(share, forKey: "usageEpicShare")
            if cost { UserDefaults.standard.set("cost", forKey: "usageMeasure") } else { UserDefaults.standard.removeObject(forKey: "usageMeasure") }
            UsageSample.epicKeys = []
            if scene.hasPrefix("usage:epic") { usageEpicScene(scene, in: w, snap: snap); return }

            let epicMembers = snap.members(of: UIShots.epicID)
            let item: Item?
            switch scene {
            case "usage:item-parent", "usage:item-cost":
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
                page.usageMeasure = cost ? .cost : .tokens
                page.pickUsageAccount(scene == "usage:item-account" ? UsageSample.claudeMax : nil)
            }
        }
    }

    /// usage:timeline (the Timeline of the journey sample with the book seeded: header, phase letters and costs) and
    /// usage:timeline-nobook (the book has no page: the header and the marks come from the rows).
    /// The `-rows` scenes scroll to the rows of the table.
    private func usageTimeline(_ scene: String, in w: AppWindow) {
        MainActor.assumeIsolated {
            guard let snap = projectStore.snapshot("OVERSIRE"),
                  let item = snap.items.filter({ !snap.subItemsByKey(of: $0.id).isEmpty }).max(by: { snap.subItemsByKey(of: $0.id).count < snap.subItemsByKey(of: $1.id).count })
            else { print("UISHOTS usage: no item with sub-items"); return }
            let subs = snap.subItemsByKey(of: item.id).map(\.key)
            UsageSample.parent = (item.key, subs)
            if UIShots.savedUsage == nil {
                UIShots.savedUsage = (UsageLabels.current, UserDefaults.standard.bool(forKey: "usageEpicShare"), UserDefaults.standard.string(forKey: "usageMeasure"),
                                       UserDefaults.standard.bool(forKey: "usageEpicSplit"))
            }
            USAGE.reads = false
            USAGE.clear()
            let labels = UsageLabels()
            UsageSample.costed = scene.contains("cost")
            if !scene.contains("nobook") {
                let now = Date()
                let q = UsageFigures.itemQueries(key: item.key, created: item.createdAt, account: nil, epicKey: nil, now: now, zone: .current)[1]
                USAGE.seed(q, UsageSample.page(q, now: now))
            }
            UsageLabels.current = labels
            journeyState("timeline", in: w, key: item.key, subs: subs)
            guard scene.hasSuffix("-rows") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let row = w.page?.scroll.row("tl-rows"), let s = row.enclosingScrollView else { return }
                s.contentView.scroll(to: NSPoint(x: 0, y: s.contentView.convert(row.bounds, from: row).minY - 50))
                s.reflectScrolledClipView(s.contentView)
            }
        }
    }

    @MainActor private func usageEpicScene(_ scene: String, in w: AppWindow, snap: ProjectSnapshot) {
        guard let epic = snap.epic(UIShots.epicID) else { print("UISHOTS usage: no epic"); return }
        let cost = scene == "usage:epic-cost", split = scene == "usage:epic-split"
        UsageSample.costed = cost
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
            UsageSample.costed = false
            UsageSample.gap = false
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
