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
        JOURNAL.seed(key, epicRows)
        EPIC_BURNUPS.enabled = false
        EPIC_STUBS.enabled = false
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
        // The daemon closed "Contract v2" two hours ago.
        JOURNAL.reads = false
        let closedAt = Date().addingTimeInterval(-2 * 3600)
        var seeded = epics + [long]
        if let i = seeded.firstIndex(where: { $0.id == "e3c2a9d4-1b6f-4a58-8c07-2f9d4e6a31c8" }) {
            seeded[i].updatedAt = closedAt
            let key = seeded[i].eventKey
            JOURNAL.seed(key, [Event(seq: 1, seenAt: closedAt, draft: EventDraft(
                id: "uishots-auto-close", at: closedAt, kind: .epicClosed, item: key, project: "oversire", provider: "plane",
                actorType: .system, actor: "epic-auto-close", via: "plane", summary: "Contract v2 closed"))])
        }
        projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: snap.items, fetchedAt: snap.fetchedAt,
                                          fields: snap.fields, me: snap.me, meId: snap.meId, index: snap.index, intake: snap.intake, epics: seeded))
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
        JOURNAL.seed(key, epicRows)
        EPIC_BURNUPS.enabled = false
        EPIC_STUBS.enabled = false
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

    /// epic-changes: the ticket tree of the Changes tab of "Review desk". 2 merged tickets, 1 ticket with a stale approval,
    /// 1 approved ticket (hidden), 1 ready ticket with 2 repos, and 1 ticket that the agent works on. One file of the ready ticket is picked.
    /// epic-changes-approved: the same with the Approved switch on and the toast of an approve.
    /// epic-changes-max: the large view. epic-changes-allapproved: each open ticket is approved, with the Pending filter.
    func epicChangesState(_ scene: String, in w: AppWindow) {
        guard let snap = projectStore.snapshot("OVERSIRE"), let epic = snap.epic(Self.epicID) else { print("UISHOTS no Review desk"); return }
        let keys = snap.items.filter { $0.epicId == Self.epicID }.map(\.key).sorted { PlanGraph.keyOrder($0, $1) }
        guard keys.count >= 8 else { print("UISHOTS epic-changes: needs 8 members"); return }
        // The real index adds stubs with no title. This shot lists only the loaded members.
        let loaded = Set(snap.items.map(\.id))
        projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: snap.items, fetchedAt: snap.fetchedAt,
                                          fields: snap.fields, me: snap.me, meId: snap.meId, index: snap.index?.filter { $0.epicId != Self.epicID || loaded.contains($0.id) },
                                          intake: snap.intake, epics: snap.epics))
        let now = Date()
        let ago = { (hours: Double) in now.addingTimeInterval(-hours * 3600) }
        func pr(_ n: Int, _ branch: String, _ state: ReviewPRState) -> ReviewPR {
            ReviewPR(repo: "sling/sling-cli", folder: "sling-cli", number: n, url: "https://github.com/sling/sling-cli/pull/\(n)", branch: branch, base: "main", headSha: "a1b2c3d", state: state)
        }
        let all = scene == "epic-changes-allapproved"
        func approval(_ stale: Bool = false) -> ReviewApproval {
            ReviewApproval(round: 1, at: ago(3), heads: [], stale: stale, staleBy: stale ? .heads : nil)
        }
        func review(_ key: String, _ state: ReviewState, mode: ReviewMode, prs: [ReviewPR]? = nil, ahead: Int, files: Int, added: Int, removed: Int,
                    dirty: Bool = false, merged: Double? = nil, approval: ReviewApproval? = nil, second: (files: Int, added: Int, removed: Int)? = nil) -> ReviewSummary {
            var repos = [ReviewRepo(name: "sling-cli", branch: "agent/\(key.lowercased())", base: "main", ahead: ahead, added: added, removed: removed, files: files, dirty: dirty)]
            if let second {
                repos.append(ReviewRepo(name: "sling-python", branch: "agent/\(key.lowercased())", base: "main", ahead: 1, added: second.added, removed: second.removed, files: second.files))
            }
            return ReviewSummary(key: key, kind: .code, machine: "mini", state: state, root: "/Users/ada/src/sling", repos: repos,
                                 updatedAt: ago(1), mode: mode, prs: prs, mergedAt: merged.map(ago), approval: approval)
        }
        func file(_ path: String, _ status: FileStatus, _ add: Int, _ del: Int, repo: String = "sling-cli") -> ReviewFile {
            ReviewFile(repo: repo, path: path, status: status, added: add, removed: del)
        }
        func lines(_ rows: [(DiffLine.Kind, String)], from start: Int) -> [DiffLine] {
            var o = start, n = start
            return rows.map { kind, text in
                defer { if kind != .add { o += 1 }; if kind != .del { n += 1 } }
                return DiffLine(kind: kind, old: kind == .add ? nil : o, new: kind == .del ? nil : n, text: text)
            }
        }
        let server = FileDiff(repo: "sling-cli", path: "mcp/server.go", status: .modified, hunks: [
            DiffHunk(oldStart: 40, oldLines: 6, newStart: 40, newLines: 10, header: "func (s *Server) tools() []Tool {", lines: lines([
                (.ctx, "\treturn []Tool{"), (.ctx, "\t\ts.listConnections(),"),
                (.add, "\t\ts.runReplication(),"), (.add, "\t\ts.runStatus(),"),
                (.ctx, "\t}"), (.ctx, "}"), (.ctx, ""),
                (.add, "// runStatus reports the state of one replication run."),
                (.add, "func (s *Server) runStatus() Tool {"),
                (.add, "\treturn Tool{Name: \"run_status\", Schema: statusSchema, Do: s.status}"),
                (.add, "}"),
                (.del, "// TODO: run tools"),
            ], from: 40)),
        ])
        var sets: [(String, ReviewSummary, [ReviewFile], [FileDiff])] = [
            (keys[0], review(keys[0], .merged, mode: .pr, prs: [pr(1398, "agent/\(keys[0].lowercased())", .merged)], ahead: 3, files: 2, added: 230, removed: 0, merged: 26),
             [file("mcp/transport.go", .added, 142, 0), file("mcp/transport_test.go", .added, 88, 0)], []),
            (keys[1], review(keys[1], .merged, mode: .pr, prs: [pr(1405, "agent/\(keys[1].lowercased())", .merged)], ahead: 2, files: 2, added: 108, removed: 30, merged: 20),
             [file("mcp/schema.go", .modified, 96, 21), file("cmd/flags.go", .modified, 12, 9)], []),
            (keys[4], review(keys[4], .ready, mode: .local, ahead: 2, files: 2, added: 64, removed: 8, approval: approval(!all)),
             [file("cmd/auth.go", .modified, 40, 8), file("cmd/auth_test.go", .added, 24, 0)], []),
            (keys[5], review(keys[5], .ready, mode: .local, ahead: 1, files: 1, added: 18, removed: 4, approval: approval()),
             [file("docs/mcp.md", .modified, 18, 4)], []),
            (keys[6], review(keys[6], .ready, mode: .pr, prs: [pr(1412, "agent/\(keys[6].lowercased())", .open)], ahead: 4, files: 3, added: 219, removed: 12,
                             approval: all ? approval() : nil, second: (files: 1, added: 12, removed: 2)),
             [file("mcp/server.go", .modified, 74, 12), file("mcp/run.go", .added, 81, 0), file("mcp/run_test.go", .added, 64, 0),
              file("sling/mcp.py", .modified, 12, 2, repo: "sling-python")], [server]),
            (keys[7], review(keys[7], all ? .merged : .waiting, mode: .local, ahead: 0, files: 1, added: 24, removed: 46, dirty: !all, merged: all ? 5 : nil),
             [file("skills/sling/SKILL.md", .modified, 24, 46)], []),
        ]
        if scene == "epic-changes-arbor" {
            sets = sets.enumerated().map { i, item in
                var s = item.1
                s.machine = i % 2 == 0 ? "mbp" : "mba"
                return (item.0, s, item.2, item.3)
            }
        }
        var page = ReviewsPage()
        REVIEWS.reads = false
        var picked: ReviewDesk?
        for (_, s, files, diffs) in sets {
            page.reviews.append(s)
            let desk = ReviewDesk(detail: ReviewDetail(summary: s, files: files, comments: []), diffs: diffs)
            REVIEWS.put(desk)
            if s.key == keys[6] { picked = desk; desk.file = "sling-cli/mcp/server.go" }
        }
        REVIEWS.set(["mini": page])

        let rows = keys[2...3].enumerated().map { n, k in Event(seq: 9900 + Int64(n), seenAt: ago(30), draft: EventDraft(id: "uishots-changes-pr-\(n)", at: ago(30), kind: .prMerged, item: k, project: "oversire", provider: "github",
                                                                         actorType: .provider, actor: "github", via: "poll", summary: "#\(1390 + n) merged",
                                                                         payload: ["number": .int(1390 + n), "url": .string("https://github.com/sling/sling-cli/pull/\(1390 + n)")])) }
        JOURNAL.reads = false
        JOURNAL.seed(epic.eventKey, [])
        EPIC_BURNUPS.enabled = false
        EPIC_STUBS.enabled = false
        EPIC_BURNUPS.seed(epic.eventKey, rows)
        w.router.go(.epic("OVERSIRE", Self.epicID.rawValue, .changes))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard let page = w.page as? EpicPage, let desk = picked else { return }
            if !all { page.changesPick = (desk.id, "sling-cli/mcp/server.go") }
            page.changesOpen = all || scene == "epic-changes-approved" ? [] : [keys[6]]
            if all { page.changesFilter = .pending }
            page.changesShowApproved = scene == "epic-changes-approved"
            desk.maximized = scene == "epic-changes-max"
            if scene == "epic-changes-arbor" {
                page.arborBases = [
                    "mbp": ArborBase(machine: "mbp", url: URL(string: "http://127.0.0.1:7691")!),
                    "mba": ArborBase(machine: "mba", url: URL(string: "http://mba.tail1234.ts.net:7691")!),
                ]
            }
            page.reload()
            guard scene == "epic-changes-approved" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                PageToast.show("\(keys[5]) approved.", action: ("Undo", {}), in: w.window)
            }
        }
    }
}

extension UIShots {
    /// project-list-epics: the project List grouped by epic, with one done epic, open epics and No epic, all open.
    /// project-list-epics-collapsed: the same with all groups folded. plan-summary-hover: the Summary with the first card in the hover state.
    func epicListState(_ scene: String, in w: AppWindow) {
        planState("project-plan-summary", in: w)
        if scene == "plan-summary-hover" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let card = Self.first(EpicCard.self, in: w.window?.contentView) else { print("UISHOTS no epic card"); return }
                card.reveal()
            }
            return
        }
        guard let snap = projectStore.snapshot("OVERSIRE"), var epics = snap.epics, let n = epics.firstIndex(where: { $0.id.rawValue == "plan-ep" }) else {
            print("UISHOTS no plan-ep epic"); return
        }
        epics[n].state = .done
        epics[n].nativeState = "done"
        projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: snap.items, fetchedAt: snap.fetchedAt,
                                          fields: snap.fields, me: snap.me, meId: snap.meId, index: snap.index, intake: snap.intake, epics: epics))
        DispatchQueue.main.async {
            guard let page = w.page as? ProjectPage else { print("UISHOTS no project page"); return }
            page.showList(folded: scene.hasSuffix("collapsed"), showDone: true)
        }
    }

    static func first<V: NSView>(_ type: V.Type, in view: NSView?) -> V? {
        guard let view else { return nil }
        if let v = view as? V { return v }
        for s in view.subviews { if let v = first(type, in: s) { return v } }
        return nil
    }
}
