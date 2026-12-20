import Cocoa
import OverSireCore

// ─── --uishots: Item › Time (OVERSIRE-920) ───────────────────────────────────
// The book holds the pages and the spans of the Contract fixtures and makes no read. The items are real items of the OVERSIRE snapshot.
extension UIShots {
    /// time:item (a leaf, this item only), time:item-tree (an item with sub-items), time:item-agent (the subagent only),
    /// time:item-empty, time:item-olddaemon, time:turn (the turn detail) and time:timeline-rows (the Timeline with the time chips).
    /// time:epic (Epic › Time, agent time), time:epic-waits (the same, scrolled to "Waits on you"), time:epic-wall (wall time)
    /// and time:epic-empty (OVERSIRE-921). time:epic-tie (the Not tied row with "Tie to item…"), time:tie-sheet, time:tie-sheet-error
    /// and time:item-tie (an item with sub-items and time with no item) (OVERSIRE-931).
    /// time:item-gap: the fixture spans, a copy 20 min later and a copy 13 d 19 h later. The lanes cut the gap (OVERSIRE-939).
    static let timeScenes: Set<String> = ["time:item", "time:item-tree", "time:item-agent", "time:item-empty", "time:item-olddaemon", "time:turn",
                                          "time:timeline-rows", "time:epic", "time:epic-waits", "time:epic-wall", "time:epic-empty",
                                          "time:epic-tie", "time:tie-sheet", "time:tie-sheet-error", "time:item-tie", "time:item-gap"]

    /// Two agents of a planning session with no item, and the Not tied row of their time.
    static func withUntied(_ p: AgentTimePage) -> AgentTimePage {
        var out = p
        let t0 = p.first ?? Date()
        let session = "24aa1807-5c3e-4b8a-9d21-7f0e3a6c1b55"
        let main = AgentTimeSplit(model: 2_890_000, machine: 610_000, remote: 420_000, you: 300_000, tool: 95_000)
        let explore = AgentTimeSplit(model: 780_000, machine: 240_000, tool: 60_000)
        out.agents += [
            AgentTimePage.AgentRow(session: session, model: "claude-opus-5-5", phase: .plan, time: main, first: t0.addingTimeInterval(-3 * 3600),
                                   last: t0.addingTimeInterval(-3600), spans: 412),
            AgentTimePage.AgentRow(session: session, subagent: "a7f3c2e1", subagentType: "Explore", model: "claude-sonnet-5-5", phase: .plan, time: explore,
                                   first: t0.addingTimeInterval(-2.6 * 3600), last: t0.addingTimeInterval(-2.3 * 3600), spans: 96),
        ]
        let sum = AgentTimeSplit(model: main.model + explore.model, machine: main.machine + explore.machine, remote: main.remote, you: main.you,
                                 tool: main.tool + explore.tool)
        out.items.append(AgentTimePage.ItemRow(item: "", time: sum, activeMs: sum.active, openMs: 7_200_000, first: t0.addingTimeInterval(-3 * 3600),
                                               last: t0.addingTimeInterval(-3600)))
        out.total = AgentTimeSplit(model: p.total.model + sum.model, machine: p.total.machine + sum.machine, remote: p.total.remote + sum.remote,
                                   you: p.total.you + sum.you, tool: p.total.tool + sum.tool)
        out.activeMs = p.activeMs + sum.active
        out.first = t0.addingTimeInterval(-3 * 3600)
        out.openMs = Int(((p.last ?? t0).timeIntervalSince(out.first!) * 1000).rounded())
        return out
    }

    /// The sample three times: as it is, 20 min later, and 13 d 19 h later. Each copy has its own span ids and turns.
    static func withGap(_ s: (page: AgentTimePage, spans: [AgentSpan])) -> (page: AgentTimePage, spans: [AgentSpan]) {
        let copies: [(shift: TimeInterval, suffix: String, turns: Int)] = [(0, "", 0), (20 * 60, "-b", 10), (13 * 86_400 + 19 * 3600, "-c", 20)]
        let spans = copies.flatMap { c in
            s.spans.map { sp -> AgentSpan in
                var x = sp
                x.id += c.suffix
                x.start = sp.start.addingTimeInterval(c.shift)
                x.end = sp.end.addingTimeInterval(c.shift)
                x.turn = sp.turn.map { $0 + c.turns }
                x.parent = sp.parent.map { $0 + c.suffix }
                return x
            }
        }
        func triple(_ t: AgentTimeSplit) -> AgentTimeSplit {
            AgentTimeSplit(model: t.model * 3, machine: t.machine * 3, remote: t.remote * 3, you: t.you * 3, tool: t.tool * 3)
        }
        var page = s.page
        let shift = copies.last!.shift
        page.total = triple(page.total)
        page.activeMs *= 3
        page.last = page.last?.addingTimeInterval(shift)
        if let f = page.first, let l = page.last { page.openMs = Int(l.timeIntervalSince(f) * 1000) }
        for i in page.agents.indices {
            page.agents[i].time = triple(page.agents[i].time)
            page.agents[i].last = page.agents[i].last.addingTimeInterval(shift)
            page.agents[i].spans *= 3
        }
        return (page, spans)
    }

    /// The member rows of the epic before a time scene.
    private static var savedBurnUp: (key: String, rows: [Event])?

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
        if scene.hasPrefix("time:epic") { return timeEpic(scene, in: w) }
        MainActor.assumeIsolated {
            guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS time: no OVERSIRE project"); return }
            TIME.reads = false
            TIME.clear()
            let tree = scene == "time:item-tree" || scene == "time:item-tie"
            let item = tree ? snap.items.filter { !snap.subItemsByKey(of: $0.id).isEmpty }.max { snap.subItemsByKey(of: $0.id).count < snap.subItemsByKey(of: $1.id).count }
                            : snap.rootItems.first { $0.epicId == nil && snap.subItemsByKey(of: $0.id).isEmpty }
            guard let item, let base = UIShots.timeSample(key: item.key) else { print("UISHOTS time: no item or no fixture for \(scene)"); return }
            let sample = scene == "time:item-gap" ? UIShots.withGap(base) : base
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
            case "time:item-tie":
                TIME.canTie = true
                TIME.seed(q, UIShots.withUntied(sample.page))
                TIME.seedSpans(sq, sample.spans)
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

    /// The page of agent-time-page/epic-wall.json for the epic "Review desk": its items go to two open members of the epic.
    /// The first member gets a merge 40 minutes after its last span, so its open time ends at the merge.
    func timeEpic(_ scene: String, in w: AppWindow) {
        MainActor.assumeIsolated {
            guard let snap = projectStore.snapshot("OVERSIRE"), let epic = snap.epic(UIShots.epicID) else { print("UISHOTS time: no epic"); return }
            let all = snap.members(of: epic.id).sorted { !snap.isClosed($0.state) && snap.isClosed($1.state) }.compactMap(\.key)
            var seen = Set<String>()
            let keys = all.filter { seen.insert($0).inserted }
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Contract/fixtures/agent-time-page/epic-wall.json")
            guard keys.count >= 2, let data = try? Data(contentsOf: root), var page: AgentTimePage = try? DaemonClient.decode(data) else {
                print("UISHOTS time: no epic members or no fixture")
                return
            }
            let map = [page.key: epic.eventKey, page.items[0].item: keys[0], page.items[1].item: keys[1]]
            func key(_ k: String?) -> String? { k.map { map[$0] ?? $0 } }
            page.key = epic.eventKey
            for i in page.items.indices { page.items[i].item = key(page.items[i].item) ?? "" }
            for i in page.agents.indices { page.agents[i].item = key(page.agents[i].item) }
            for i in page.longest.indices {
                page.longest[i].item = key(page.longest[i].item)
                page.longest[i].parentItem = key(page.longest[i].parentItem)
            }
            TIME.reads = false
            TIME.clear()
            if scene == "time:epic-tie" || scene.hasPrefix("time:tie-sheet") {
                page = UIShots.withUntied(page)
                TIME.canTie = true
            }
            if UIShots.savedBurnUp == nil { UIShots.savedBurnUp = (epic.eventKey, EPIC_BURNUPS.rows(epic.eventKey) ?? []) }
            let last = page.items[0].last ?? Date()
            let merge = Event(seq: 9900, seenAt: last, draft: EventDraft(id: "uishots-time-merge", at: last.addingTimeInterval(40 * 60), kind: .gitMerge, item: keys[0],
                                                                       project: "oversire", actorType: .agent, actor: "claude", via: "git", summary: "Merged \(keys[0])"))
            EPIC_BURNUPS.enabled = false
            EPIC_STUBS.enabled = false
            EPIC_BURNUPS.seed(epic.eventKey, (UIShots.savedBurnUp?.rows ?? []) + [merge])
            let mode: EpicTimeMode = scene == "time:epic-wall" ? .wall : .agent
            w.router.go(.epic("OVERSIRE", UIShots.epicID.rawValue, .time))
            guard let p = w.page as? EpicPage else { return }
            p.timeMode = mode
            if scene == "time:epic-empty" {
                TIME.seed(p.timeQuery(epic), AgentTimePage(key: epic.eventKey, total: AgentTimeSplit(), activeMs: 0, idleMs: 0, openMs: 0))
            } else {
                TIME.seed(p.timeQuery(epic), page)
                TIME.seedSpans(p.spanQuery(epic), page.longest)
            }
            p.reload()
            if scene == "time:epic-tie" {
                // The Not tied row is the last row of the table.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard let row = w.page?.scroll.row("time-items"), let s = row.enclosingScrollView else { return }
                    let r = s.contentView.convert(row.bounds, from: row)
                    s.contentView.scroll(to: NSPoint(x: 0, y: max(0, r.maxY + 40 - s.contentView.bounds.height)))
                    s.reflectScrolledClipView(s.contentView)
                }
            }
            guard scene == "time:epic-waits" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let row = w.page?.scroll.row("time-waits"), let s = row.enclosingScrollView else { return }
                let r = s.contentView.convert(row.bounds, from: row)
                s.contentView.scroll(to: NSPoint(x: 0, y: max(0, r.maxY + 80 - s.contentView.bounds.height)))
                s.reflectScrolledClipView(s.contentView)
            }
        }
    }

    /// The tie sheet over Epic › Time, with the agents of time:epic-tie. The tie of a shot changes nothing. Returns the window of the sheet.
    func timeTieSheet(_ scene: String, in w: AppWindow) -> NSWindow? {
        timeEpic(scene, in: w)
        return MainActor.assumeIsolated { () -> NSWindow? in
            guard let snap = projectStore.snapshot("OVERSIRE"), let epic = snap.epic(UIShots.epicID), let p = w.page as? EpicPage,
                  let page = TIME.page(p.timeQuery(epic)) else { print("UISHOTS time: no epic page for \(scene)"); return nil }
            let members = snap.members(of: epic.id).compactMap { m in m.key.map { k in (key: k, title: snap.items.first { $0.key == k }?.title ?? "") } }
            let sheet = TimeTieSheet(agents: TimeTie.agents(page), choices: TimeTie.choices(epicKey: epic.eventKey, members: members),
                                     tie: { _ in throw ProviderError.transport("No tie in a shot.") }, done: { _ in })
            let win = NSWindow(contentRect: NSRect(x: 1360, y: 200, width: 608, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
            win.title = TimeTieSheet.title
            win.contentViewController = sheet
            if scene.hasSuffix("error") { sheet.showError("Session 24aa1807 ended more than 90 days ago; its ties do not change.") }
            win.orderFrontRegardless()
            return win
        }
    }

    /// Puts the book and the member rows back after a time scene.
    func endTime() {
        MainActor.assumeIsolated {
            TIME.canTie = false
            TIME.reads = true
            TIME.clear()
            if let s = UIShots.savedBurnUp {
                EPIC_BURNUPS.seed(s.key, s.rows)
                UIShots.savedBurnUp = nil
            }
        }
    }
}
