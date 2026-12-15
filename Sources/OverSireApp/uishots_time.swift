import Cocoa
import OverSireCore

// ─── --uishots: Item › Time (OVERSIRE-920) ───────────────────────────────────
// The book holds the pages and the spans of the Contract fixtures and makes no read. The items are real items of the OVERSIRE snapshot.
extension UIShots {
    /// time:item (a leaf, this item only), time:item-tree (an item with sub-items), time:item-agent (the subagent only),
    /// time:item-empty, time:item-olddaemon, time:turn (the turn detail) and time:timeline-rows (the Timeline with the time chips).
    static let timeScenes: Set<String> = ["time:item", "time:item-tree", "time:item-agent", "time:item-empty", "time:item-olddaemon", "time:turn",
                                          "time:timeline-rows"]

    /// The time page and all spans of the fixtures (agent-time-page/item.json and agent-span/*.json), with the key of `key`.
    static func timeSample(key: String, file: String = #filePath) -> (page: AgentTimePage, spans: [AgentSpan])? {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contract/fixtures")
        guard let data = try? Data(contentsOf: root.appendingPathComponent("agent-time-page/item.json")),
              var page: AgentTimePage = try? DaemonClient.decode(data) else { return nil }
        let files = (try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("agent-span"), includingPropertiesForKeys: nil)) ?? []
        var spans: [AgentSpan] = files.filter { $0.pathExtension == "json" }.compactMap { u in (try? Data(contentsOf: u)).flatMap { try? DaemonClient.decode($0) } }
        spans = spans.filter { $0.item == page.key }.sorted { $0.start < $1.start }
        let old = page.key
        page.key = key
        for i in page.items.indices where page.items[i].item == old { page.items[i].item = key }
        for i in page.agents.indices where page.agents[i].item == old { page.agents[i].item = key }
        return (page, spans)
    }

    /// The page of one subagent: its own time only.
    private static func agentPage(_ p: AgentTimePage, _ a: AgentTimePage.AgentRow) -> AgentTimePage {
        var out = p
        out.total = a.time
        out.activeMs = a.time.active
        out.idleMs = 0
        out.openMs = Int(a.last.timeIntervalSince(a.first) * 1000)
        out.first = a.first
        out.last = a.last
        out.approxMs = nil
        out.phases = [AgentTimePage.Phase(phase: a.phase, time: a.time)]
        out.agents = [a]
        out.machine = a.time.machine > 0 ? p.machine : []
        out.remote = a.time.remote > 0 ? p.remote : []
        out.longest = p.longest.filter { $0.subagent == a.subagent }
        out.waits = AgentTimePage.Waits()
        return out
    }

    func timeScene(_ scene: String, in w: AppWindow) {
        if scene == "time:timeline-rows" { return timeTimeline(in: w) }
        MainActor.assumeIsolated {
            guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS time: no OVERSIRE project"); return }
            TIME.reads = false
            TIME.clear()
            let tree = scene == "time:item-tree"
            let item = tree ? snap.items.filter { !snap.subItemsByKey(of: $0.id).isEmpty }.max { snap.subItemsByKey(of: $0.id).count < snap.subItemsByKey(of: $1.id).count }
                            : snap.rootItems.first { $0.epicId == nil && snap.subItemsByKey(of: $0.id).isEmpty }
            guard let item, let sample = UIShots.timeSample(key: item.key) else { print("UISHOTS time: no item or no fixture for \(scene)"); return }
            let sub = sample.page.agents.first { $0.subagent != nil }
            let agent = scene == "time:item-agent" ? sub?.subagent ?? "" : ""
            let all = AgentTimeQuery(key: item.key, tree: tree)
            let q = AgentTimeQuery(key: item.key, tree: tree, agent: agent)
            let sq = AgentSpanQuery(key: item.key, tree: tree, agent: agent)
            switch scene {
            case "time:item-olddaemon":
                TIME.seed(q, nil, status: .oldDaemon("devbox"))
                TIME.seedSpans(sq, nil, status: .oldDaemon("devbox"))
            case "time:item-empty":
                TIME.seed(q, AgentTimePage(key: item.key, total: AgentTimeSplit(), activeMs: 0, idleMs: 0, openMs: 0))
                TIME.seedSpans(sq, [])
            case "time:item-agent":
                TIME.seed(all, sample.page)
                if let sub { TIME.seed(q, UIShots.agentPage(sample.page, sub)) }
                TIME.seedSpans(sq, sample.spans.filter { $0.subagent == agent })
            default:
                TIME.seed(q, sample.page)
                TIME.seedSpans(sq, sample.spans)
            }
            w.router.go(.item(item.key, .time))
            guard let page = w.page as? ItemPage else { return }
            page.timeTree = tree
            page.timeAgent = agent
            page.timeTurn = scene == "time:turn" ? "turn:\(TimeFigures.laneID(sample.page.agents[0].session, nil)):1" : nil
            page.reload()
        }
    }

    /// The Timeline of the journey sample with a time block on each ended row, scrolled to the rows.
    private func timeTimeline(in w: AppWindow) {
        MainActor.assumeIsolated {
            guard let snap = projectStore.snapshot("OVERSIRE"),
                  let item = snap.items.filter({ !snap.subItemsByKey(of: $0.id).isEmpty }).max(by: { snap.subItemsByKey(of: $0.id).count < snap.subItemsByKey(of: $1.id).count })
            else { print("UISHOTS time: no item with sub-items"); return }
            let subs = snap.subItemsByKey(of: item.id).map(\.key)
            let now = Date()
            var n = 0
            let rows = JourneySample.rows(now: now, key: item.key, subs: subs).map { e -> Event in
                guard [Event.Kind.turnEnded, .subagentEnded, .sessionEnded, .waitEnded].contains(e.kind) else { return e }
                n += 1
                var d = e.draft
                var p = d.payload ?? [:]
                if e.kind == .waitEnded {
                    p["waitedSec"] = .int(35 * 60)
                } else {
                    // A turn of 18 min with a different mix for each row.
                    let sec = [1082, 302, 845, 2410, 610][n % 5]
                    let mix = [[11, 38, 49, 1, 1], [20, 75, 0, 3, 2], [55, 23, 9, 8, 5], [30, 10, 35, 22, 3], [62, 18, 0, 0, 20]][n % 5]
                    let ms = mix.map { sec * 10 * $0 }
                    p["durationSec"] = .int(sec)
                    p["time"] = .object(["model": .int(ms[0]), "machine": .int(ms[1]), "remote": .int(ms[2]), "you": .int(ms[3]), "tool": .int(ms[4])])
                }
                d.payload = p
                return Event(seq: e.seq, seenAt: e.seenAt, draft: d)
            }
            journeyState("timeline", in: w, key: item.key, subs: subs)
            TIME.reads = false
            JOURNAL.seed(item.key, rows)
            (w.page as? ItemPage)?.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let row = w.page?.scroll.row("tl-rows"), let s = row.enclosingScrollView else { return }
                s.contentView.scroll(to: NSPoint(x: 0, y: s.contentView.convert(row.bounds, from: row).minY - 50))
                s.reflectScrolledClipView(s.contentView)
            }
        }
    }

    /// Puts the book back after a time scene.
    func endTime() {
        MainActor.assumeIsolated {
            TIME.reads = true
            TIME.clear()
        }
    }
}
