import Cocoa
import OverSireCore

// ─── --uishots: epics ────────────────────────────────────────────────────────
// Sample epics in the OVERSIRE snapshot, in memory only. The store on disk stays as it is.
// The members are real items of the snapshot. "Review desk" has 8 members, 6 done, and a target date 2 days ago.

extension UIShots {
    /// The id of the epic that the shots open.
    static let epicID: EpicID = "4dc93800-c1e5-4c38-9cb2-49b367bec97f"

    func seedEpics() {
        guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS epics: no OVERSIRE project"); return }
        let now = Date()
        let day = { (d: Double) in now.addingTimeInterval(-d * 86_400) }
        let roots = snap.rootItems
        var used = Set<String>()
        func take(_ n: Int, closed: Bool, prefer: [String] = []) -> [Item] {
            let pool = roots.filter { !used.contains($0.id) && snap.isClosed($0.statusOptionId) == closed }
                .sorted { a, b in
                    let (pa, pb) = (prefer.contains(a.key), prefer.contains(b.key))
                    return pa != pb ? pa : a.updatedAt > b.updatedAt
                }
            let out = Array(pool.prefix(n))
            out.forEach { used.insert($0.id) }
            return out
        }
        let desk = take(6, closed: true) + take(2, closed: false, prefer: ["OVERSIRE-137", "OVERSIRE-141"])
        guard desk.count == 8 else { print("UISHOTS epics: needs 8 items, has \(desk.count)"); return }
        let ready = take(2, closed: true), finished = take(2, closed: true), later = take(2, closed: false)
        let ref = snap.summary.ref
        let me = snap.me ?? "Ada"
        func epic(_ id: EpicID, _ title: String, _ state: EpicState, goal: String? = nil, start: Double? = nil, target: Double? = nil) -> Epic {
            Epic(id: id, title: title, goal: goal, state: state, nativeState: state.rawValue, lead: me, startDate: start.map(day),
                 targetDate: target.map { day($0) }, url: "https://plane.example/ocral/projects/oversire/modules/\(id.rawValue)", project: ref,
                 createdAt: day(30), updatedAt: day(1))
        }
        let goal = """
        Give the reviewer one desk for **plans and diffs**.

        - Show the open reviews of all Macs in one list.
        - Mark the review that waits for you.
        - Keep the verdict of a review with its item.
        """
        let epics = [epic(Self.epicID, "Review desk", .active, goal: goal, start: 30, target: 2),
                     epic("7a1f0c52-3d84-4e0b-9a67-5e2d1ac61bea", "Planner docs", .active, start: 20, target: -5),
                     epic("b19e6a73-80cf-4f12-8d35-0c4e2bc61bea", "Mobile client", .planned, target: -40),
                     epic("e3c2a9d4-1b6f-4a58-8c07-2f9d4e6a31c8", "Contract v2", .done, start: 60, target: 10)]
        let members: [EpicID: [Item]] = [Self.epicID: desk, "7a1f0c52-3d84-4e0b-9a67-5e2d1ac61bea": ready, "b19e6a73-80cf-4f12-8d35-0c4e2bc61bea": later, "e3c2a9d4-1b6f-4a58-8c07-2f9d4e6a31c8": finished]
        var byItem: [String: EpicID] = [:]
        for (id, list) in members { list.forEach { byItem[$0.id] = id } }

        // The copy has the epic id on each member. The Item type has no setter for it, so the JSON carries it.
        let items = snap.items.map { i -> Item in
            guard let id = byItem[i.id], var o = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(i))) as? [String: Any] else { return i }
            o["epicId"] = id.rawValue
            return (try? JSONSerialization.data(withJSONObject: o)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) } ?? i
        }
        projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: items, fetchedAt: snap.fetchedAt,
                                          fields: snap.fields, me: snap.me, meId: snap.meId, index: snap.index, intake: snap.intake, epics: epics))

        // The rows for the burn-up: 6 members join before the chart starts, 2 join later, and 6 close one by one.
        let key = epics[0].eventKey
        var epicRows: [Event] = [], memberRows: [Event] = []
        var seq: Int64 = 9000
        func row(_ id: String, _ at: Date, _ kind: Event.Kind, item: String, parent: String?, summary: String, payload: [String: JSONValue]? = nil) -> Event {
            seq += 1
            return Event(seq: seq, seenAt: at, draft: EventDraft(id: id, at: at, kind: kind, item: item, parentItem: parent, project: "oversire", provider: "plane",
                                                                  actorType: .human, actor: me, via: "plane", summary: summary, payload: payload))
        }
        epicRows.append(row("uishots-epic-created", day(30), .epicCreated, item: key, parent: nil, summary: "Review desk"))
        let joined: [Double] = [29, 28, 28, 27, 26, 25, 12, 6]
        for (n, item) in desk.enumerated() {
            epicRows.append(row("uishots-add-\(n)", day(joined[n]), .epicItemAdded, item: item.key, parent: key, summary: "Added to Review desk"))
        }
        let closed: [Double] = [17, 14, 10, 7, 4, 1]
        for (n, item) in desk.prefix(6).enumerated() {
            memberRows.append(row("uishots-done-\(n)", day(closed[n]), .itemStateChanged, item: item.key, parent: nil, summary: "\(item.key) moved to Done",
                                  payload: ["group": .string("completed")]))
        }
        JOURNAL.reads = false
        JOURNAL.lookPath = nil
        JOURNAL.seed(key, epicRows)
        EPIC_BURNUPS.enabled = false
        EPIC_BURNUPS.seed(key, memberRows)
        print("UISHOTS epics \(desk.map(\.key))")
    }
}

extension UIShots {
    /// work-epics: Work › Epics with one epic in each group, a long title, and "Contract v2" closed by OverSire today.
    func workEpicsState(in w: AppWindow) {
        guard let snap = projectStore.snapshot("OVERSIRE"), let epics = snap.epics else { print("UISHOTS no OVERSIRE epics"); return }
        let ref = snap.summary.ref
        let long = Epic(id: "c0ffee00-5a1d-4f3e-9b2a-77d0c1e4a9b3", title: "Unify the review desk, the plan view and the diff reader into one page with a very long title",
                        state: .planned, nativeState: "planned", lead: snap.me, url: "https://plane.example/ocral/projects/oversire/modules/c0ffee00",
                        project: ref, createdAt: Date().addingTimeInterval(-86_400 * 3), updatedAt: Date().addingTimeInterval(-86_400))
        projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: snap.items, fetchedAt: snap.fetchedAt,
                                          fields: snap.fields, me: snap.me, meId: snap.meId, index: snap.index, intake: snap.intake, epics: epics + [long]))
        epicAutoClose.seed("\(ref.storeKey)/e3c2a9d4-1b6f-4a58-8c07-2f9d4e6a31c8", at: Date().addingTimeInterval(-2 * 3600))
        w.router.go(.work(.epics))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { (w.page as? EpicsPage)?.show(project: "OVERSIRE") }
    }

    /// epic-overview-open: the Overview of "Review desk", an open epic. The chart runs from the first event to now.
    /// epic-overview-closed: the Overview of "Contract v2", closed, with a short goal, 2 loaded done items and 4 done items that the app did not load.
    func epicOverviewState(_ scene: String, in w: AppWindow) {
        guard scene == "epic-overview-closed" else { w.router.go(.epic("OVERSIRE", Self.epicID.rawValue, .overview)); return }
        guard let snap = projectStore.snapshot("OVERSIRE"), let done = snap.statusOptions.first(where: { $0.category == .done }) else { print("UISHOTS no OVERSIRE project"); return }
        let id: EpicID = "e3c2a9d4-1b6f-4a58-8c07-2f9d4e6a31c8"
        let now = Date()
        let day = { (d: Double) in now.addingTimeInterval(-d * 86_400) }
        let loaded = snap.items.filter { $0.epicId == id }
        let stubKeys = ["OVERSIRE-801", "OVERSIRE-802", "OVERSIRE-803", "OVERSIRE-804"]
        let stubs = stubKeys.enumerated().map { ItemStub(id: "uishots-old-\($0.offset)", parentId: nil, stateId: done.id, activityAt: nil, epicId: id, key: $0.element) }
        var epics = snap.epics ?? []
        guard let n = epics.firstIndex(where: { $0.id == id }) else { print("UISHOTS no closed epic"); return }
        epics[n].goal = "Freeze the wire contract for v2."
        epics[n].startDate = day(9)
        epics[n].createdAt = day(10)
        epics[n].updatedAt = day(2)
        projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: snap.items, fetchedAt: snap.fetchedAt,
                                          fields: snap.fields, me: snap.me, meId: snap.meId, index: (snap.index ?? []) + stubs, intake: snap.intake, epics: epics))
        let key = epics[n].eventKey
        let me = snap.me ?? "Ada"
        var seq: Int64 = 9500
        func row(_ id: String, _ at: Date, _ kind: Event.Kind, item: String, parent: String?, summary: String, payload: [String: JSONValue]? = nil) -> Event {
            seq += 1
            return Event(seq: seq, seenAt: at, draft: EventDraft(id: id, at: at, kind: kind, item: item, parentItem: parent, project: "oversire", provider: "plane",
                                                                  actorType: .human, actor: me, via: "plane", summary: summary, payload: payload))
        }
        let keys = loaded.map(\.key) + stubKeys
        var epicRows = [row("uishots-closed-created", day(10), .epicCreated, item: key, parent: nil, summary: "Contract v2")]
        var memberRows: [Event] = []
        for (i, k) in keys.enumerated() {
            epicRows.append(row("uishots-closed-add-\(i)", day(9 - Double(i) * 0.3), .epicItemAdded, item: k, parent: key, summary: "Added to Contract v2"))
            memberRows.append(row("uishots-closed-done-\(i)", day(7 - Double(i)), .itemStateChanged, item: k, parent: nil, summary: "\(k) moved to Done",
                                  payload: ["group": .string("completed")]))
        }
        epicRows.append(row("uishots-closed-close", day(2), .epicClosed, item: key, parent: nil, summary: "Contract v2 closed"))
        JOURNAL.seed(key, epicRows)
        EPIC_BURNUPS.seed(key, memberRows)
        w.router.go(.epic("OVERSIRE", id.rawValue, .overview))
    }

    /// epic-timeline-items: the Timeline of "Review desk", Items and below. It has a sub-item row (indented), 5 adds folded into one line,
    /// and rows of sessions, pull requests, CI and state changes.
    func epicTimelineState(in w: AppWindow) {
        guard let snap = projectStore.snapshot("OVERSIRE"), let epic = snap.epic(Self.epicID) else { print("UISHOTS no Review desk"); return }
        let keys = snap.items.filter { $0.epicId == Self.epicID }.map(\.key).sorted { PlanGraph.keyOrder($0, $1) }
        guard keys.count >= 6 else { print("UISHOTS epic-timeline-items: needs 6 members"); return }
        let key = epic.eventKey
        let me = snap.me ?? "Ada"
        let now = Date()
        let ago = { (hours: Double) in now.addingTimeInterval(-hours * 3600) }
        var seq: Int64 = 9800
        func row(_ id: String, _ at: Date, _ kind: Event.Kind, item: String, parent: String? = nil, summary: String, actor: String? = nil, type: ActorType = .human) -> Event {
            seq += 1
            return Event(seq: seq, seenAt: at, draft: EventDraft(id: id, at: at, kind: kind, item: item, parentItem: parent, project: "oversire", provider: "plane",
                                                                  actorType: type, actor: actor ?? me, via: "plane", summary: summary))
        }
        var epicRows = [row("tl-created", ago(24 * 30), .epicCreated, item: key, summary: "Review desk")]
        for (n, k) in keys.prefix(5).enumerated() {
            epicRows.append(row("tl-add-\(n)", ago(24 * 29).addingTimeInterval(Double(n) * 4), .epicItemAdded, item: k, parent: key, summary: "Added to Review desk"))
        }
        epicRows.append(row("tl-add-5", ago(24 * 12), .epicItemAdded, item: keys[5], parent: key, summary: "Added to Review desk"))
        epicRows.append(row("tl-updated", ago(30), .epicUpdated, item: key, summary: "Review desk: target date moved"))
        let sub = "OVERSIRE-901"
        let member: [Event] = [
            row("tl-sess", ago(26), "session.started", item: keys[6 % keys.count], summary: "Session starts", actor: "claude", type: .agent),
            row("tl-pr", ago(20), "pr.opened", item: keys[6 % keys.count], summary: "PR #412 opened: Add the review desk list", actor: "claude", type: .agent),
            row("tl-sub", ago(14), .itemStateChanged, item: sub, parent: keys[0], summary: "\(sub) moved to In Progress"),
            row("tl-ci", ago(6), "ci.completed", item: keys[0], summary: "CI passed on main", actor: "github", type: .provider),
            row("tl-done", ago(2), .itemStateChanged, item: keys[0], summary: "\(keys[0]) moved to Done"),
        ]
        JOURNAL.reads = false
        JOURNAL.lookPath = nil
        JOURNAL.seed(key, epicRows)
        EPIC_BURNUPS.enabled = false
        EPIC_BURNUPS.seed(key, member)
        w.router.go(.epic("OVERSIRE", Self.epicID.rawValue, .timeline))
    }

    /// epic-steps: the Steps tab of "Review desk" with 5 open steps: working, ready, ready, no spec, and one that waits on a step.
    /// epic-steps-question: the same, and the first ready step waits on an answer.
    func epicStepsState(_ scene: String, in w: AppWindow) {
        guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS no OVERSIRE project"); return }
        var open = snap.items.filter { $0.epicId == Self.epicID && !snap.isFinished($0) }
        let todo = snap.statusOptions.first { $0.group == "unstarted" }, backlog = snap.statusOptions.first { $0.group == "backlog" }
        let extra = snap.rootItems.filter { $0.epicId == nil && !snap.isClosed($0.statusOptionId) }.sorted { $0.key < $1.key }.prefix(max(0, 5 - open.count))
        open = (open + extra).sorted { PlanGraph.keyOrder($0.key, $1.key) }
        guard open.count == 5, let todo, let backlog else { print("UISHOTS epic-steps: needs 5 open items and the unstarted and backlog states"); return }
        let status: [String: String] = [open[1].id: todo.id, open[2].id: todo.id, open[3].id: backlog.id, open[4].id: todo.id]
        let items = snap.items.map { i -> Item in
            let inEpic = open.contains { $0.id == i.id }
            guard inEpic, var o = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(i))) as? [String: Any] else { return i }
            o["epicId"] = Self.epicID.rawValue
            if let s = status[i.id] { o["statusOptionId"] = s }
            return (try? JSONSerialization.data(withJSONObject: o)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) } ?? i
        }
        projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: items, fetchedAt: snap.fetchedAt,
                                          fields: snap.fields, me: snap.me, meId: snap.meId, index: snap.index, intake: snap.intake, epics: snap.epics))

        let ref = snap.summary.ref
        for i in open { projectStore.relations.seed(i.key, []) }
        if let blocker = open[2].ref(in: ref) { projectStore.relations.seed(open[4].key, [ItemRelation(kind: .blockedBy, item: blocker)]) }

        let now = Date()
        agentIndex.hold = true
        agentIndex.seed(open[0].key, AgentSession(phase: .working, since: now.addingTimeInterval(-14 * 60), card: "uishots-steps", paneKey: "p-steps",
                                                  agent: .claude, repo: "oversire", startedAt: now.addingTimeInterval(-14 * 60)))
        let gists = ["Add Open, Revert and Copy path to the right-click menu of a changed file.",
                     "Block Approve until CI is green and no thread is open.",
                     "J and K move between files; A approves; R asks for changes.",
                     "Write the page of the review desk in the docs.",
                     "Show the review desk of each Mac in one list."]
        for (i, item) in open.enumerated() {
            itemSummaries.seed(item.key, ItemSummary(gist: gists[i], hash: ItemSummary.hash((item.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines))))
        }

        let account = ENV.machines?.sessions?.account ?? AccountID(provider: .daemon, id: "mba")
        let session = SessionRef(workspace: WorkspaceRef(account: account, id: "w-steps"), id: "term-steps")
        let id = QuestionID(rawValue: "daemon:mba:steps")
        var entries = questions.entries.filter { $0.id != id }
        if scene == "epic-steps-question" {
            let ask = QuestionItem(id: "q1", header: "CI", text: "Count a skipped CI job as green?", why: "A skipped job has no result.", kind: .single,
                                   options: [.init(label: "Yes"), .init(label: "No")], allowsOther: true)
            let at = now.addingTimeInterval(-2 * 86_400)
            entries.append(QuestionBoard.Entry(question: SessionQuestion(id: id, session: session, origin: .session, items: [ask], via: .form, askedAt: at),
                                               state: .open, firstSeen: at))
        }
        questions.seed(entries, keys: [session: open[1].key])
        w.router.go(.epic("OVERSIRE", Self.epicID.rawValue, .steps))
    }
}
