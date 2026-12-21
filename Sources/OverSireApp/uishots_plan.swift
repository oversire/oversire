import Cocoa
import OverSireCore

// ─── --uishots: the Plan tab ─────────────────────────────────────────────────
// The data of the design (Map.dc.html) in the OVERSIRE snapshot, in memory only. Today is day 0.
// project-plan-summary: the first visit. project-plan-summary-away: the last visit was 7 days ago.

extension UIShots {
    func planState(_ scene: String, in w: AppWindow) {
        defer { if scene.hasPrefix("project-plan-map") { planMapScene(scene, in: w) } }
        guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS no OVERSIRE project"); return }
        // Leave the page of a scene before, so its visit ends before the seed.
        w.router.go(.activity)
        let opts = snap.statusOptions
        guard let todo = opts.first(where: { $0.group == "unstarted" }), let backlog = opts.first(where: { $0.group == "backlog" }),
              let doing = opts.first(where: { $0.group == "started" }), let done = opts.first(where: { $0.group == "completed" }) else {
            print("UISHOTS plan: needs the backlog, unstarted, started and completed states"); return
        }
        let cal = Calendar.current, now = Date()
        let today = cal.startOfDay(for: now)
        func date(_ d: Int) -> Date { cal.date(byAdding: .day, value: d, to: today)! }
        func ymd(_ d: Int) -> String {
            let c = cal.dateComponents([.year, .month, .day], from: date(d))
            return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        }
        let ref = snap.summary.ref
        let me = snap.me ?? "Ada"
        func epic(_ id: String, _ title: String, _ state: EpicState, _ goal: String, start: Int? = nil, due: Int? = nil) -> Epic {
            Epic(id: EpicID(rawValue: "plan-" + id), title: title, goal: goal, state: state, nativeState: state.rawValue, lead: me,
                 startDate: start.map(date), targetDate: due.map(date), url: "https://plane.example/ocral/projects/oversire/modules/\(id)",
                 project: ref, createdAt: date(-30), updatedAt: date(-1))
        }
        let epics = [
            epic("rd", "Review desk", .active, "Diff, checks and verdicts work. Left: the changes menu and approval checks.", start: -16, due: -2),
            epic("cs", "Cloud store", .active, "Protocol and local store are done. Next: the hub schema, then sync from the Mac.", start: -16, due: 23),
            epic("rb", "Runbooks v2", .active, "The engine runs. Retries are in work; history and templates follow.", start: -13, due: 16),
            epic("ep", "Epics", .active, "Group tickets for one goal.", start: -9, due: 0),
            epic("mc", "Mobile client", .planned, "See what needs you away from the Mac.", due: 40),
            epic("c2", "Contract v2", .planned, "Clean wire fields before the store ships.", due: 16),
            epic("pl", "Planner cloud", .planned, "Order the queue lanes by code area. Paid."),
            epic("ln", "Linear tracker", .planned, "Teams on Linear can use OverSire."),
            epic("gl", "GitLab host", .planned, "Users on GitLab get PRs and CI."),
        ]
        var items: [Item] = []
        func item(_ n: Int, _ e: String, _ status: StatusOption, _ title: String, start: Int? = nil, days: Int? = nil, updated: Int = -10) {
            var fields: [String: String] = [:]
            if let days {
                fields["Start"] = ymd(start ?? 0)
                fields["Due"] = ymd((start ?? 0) + days - 1)
            }
            let key = "OVERSIRE-\(n)"
            items.append(Item(id: "uishots-plan-\(n)", key: key, title: title, url: "https://plane.example/ocral/browse/\(key)", statusOptionId: status.id,
                              fields: fields, assignees: [me], labels: [], author: me, updatedBy: me, updatedAt: date(updated), activityAt: date(updated),
                              commentCount: 0, lastComment: nil, mentionsMe: false, epicId: EpicID(rawValue: "plan-" + e)))
        }
        let finished: [(String, [String])] = [
            ("rd", ["Diff view", "Check list", "Verdict store", "Review list", "Thread view", "Approve button"]),
            ("cs", ["Store protocol", "Local JSON store"]),
            ("rb", ["Run engine", "Step done command", "Runbook editor"]),
            ("ep", ["Epic model", "Event kinds", "Plane modules", "Store actions", "Epics tab", "Epic page", "Burn-up", "Group by epic",
                    "New epic sheet", "Epic picker", "Close epic"]),
        ]
        var n = 300
        for (e, titles) in finished {
            for t in titles {
                item(n, e, done, t, updated: n % 3 == 0 ? -3 : -12)
                n += 1
            }
        }
        item(425, "rd", doing, "Changes menu", start: -1, days: 2)
        item(421, "rd", doing, "Approval checks", start: -2, days: 1)
        item(426, "rd", todo, "Keyboard review", days: 2)
        item(429, "rd", backlog, "Review docs", days: 1)
        item(431, "cs", todo, "Store schema", days: 2)
        item(432, "cs", todo, "Sync from Mac", days: 3)
        item(433, "cs", todo, "Conflict rules", days: 2)
        item(460, "rb", doing, "Step retries", start: -1, days: 2)
        item(461, "rb", todo, "Run history", days: 2)
        item(462, "rb", backlog, "Runbook templates", days: 2)
        item(435, "mc", todo, "Status feed", days: 3)
        item(436, "mc", backlog, "Push alerts", days: 2)
        item(437, "mc", backlog, "Approve from phone", days: 2)
        item(440, "c2", todo, "Rename fields", days: 2)
        item(441, "c2", todo, "Schema check in CI", days: 1)
        item(470, "pl", backlog, "Area claims API", days: 3)
        item(471, "pl", backlog, "Hub order job", days: 3)
        item(450, "ln", todo, "Linear discovery", days: 1)
        item(451, "ln", backlog, "Linear adapter", days: 4)
        item(452, "ln", backlog, "Linear webhooks", days: 2)
        item(480, "gl", backlog, "GitLab discovery", days: 1)
        // The Map shows a parent with a sub-item and items with no epic (OVERSIRE-1064). The Timeline has no row for them.
        func loose(_ n: Int, _ title: String, parent: Int? = nil) {
            items.append(Item(id: "uishots-plan-\(n)", key: "OVERSIRE-\(n)", title: title, url: "https://plane.example/ocral/browse/OVERSIRE-\(n)",
                              statusOptionId: todo.id, fields: [:], assignees: [me], labels: [], author: me, updatedBy: me, updatedAt: date(-2), activityAt: date(-2),
                              commentCount: 0, lastComment: nil, mentionsMe: false, parentId: parent.map { "uishots-plan-\($0)" }))
        }
        loose(490, "Docs pass")
        loose(491, "Release")
        loose(492, "Release notes", parent: 491)
        projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: opts, items: items, fetchedAt: now, fields: snap.fields,
                                          me: snap.me, meId: snap.meId, index: nil, intake: snap.intake, epics: epics))

        let blocks: [Int: [Int]] = [426: [421], 429: [426], 432: [431, 440], 433: [432], 461: [460], 462: [461], 435: [432], 436: [435],
                                    437: [421], 441: [440], 470: [431], 471: [470], 451: [450], 452: [451], 490: [431], 492: [490]]
        let byKey = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for i in items where !snap.isClosed(i.statusOptionId) {
            let rels = (blocks[Int(i.key.dropFirst(9)) ?? 0] ?? []).compactMap { byKey["OVERSIRE-\($0)"]?.ref(in: ref) }.map { ItemRelation(kind: .blockedBy, item: $0) }
            projectStore.relations.seed(i.key, rels)
        }
        // One blocker in a watched project and one dependent in a project that is not watched, so the Map has an "Other
        // projects" lane. The high numbers keep the keys clear of the real items.
        func outside(_ project: ProjectRef, _ key: String) -> ItemRef {
            ItemRef(project: project, id: "uishots-" + key.lowercased(), key: key, url: URL(string: "https://plane.example/ocral/browse/\(key)")!)
        }
        func add(_ key: String, _ relation: ItemRelation) {
            projectStore.relations.seed(key, (projectStore.relations.byKey[key] ?? []) + [relation])
        }
        let trebi = projectStore.snapshot("TREBI")
        let trebiRef = trebi?.summary.ref ?? ProjectRef(account: ref.account, id: "uishots-trebi", key: "TREBI")
        let blocker = outside(trebiRef, "TREBI-917")
        add("OVERSIRE-433", ItemRelation(kind: .blockedBy, item: blocker))
        add("OVERSIRE-441", ItemRelation(kind: .blocks, item: outside(ProjectRef(account: ref.account, id: "uishots-sling", key: "SLING"), "SLING-940")))
        let trebiItem = Item(id: blocker.id, key: blocker.key, title: "Hub schema", url: blocker.url.absoluteString,
                             statusOptionId: (trebi?.statusOptions ?? opts).first { $0.group == "unstarted" }?.id ?? todo.id, fields: [:], assignees: [], labels: [],
                             author: me, updatedBy: me, updatedAt: date(-2), activityAt: date(-2), commentCount: 0, lastComment: nil, mentionsMe: false)
        if let trebi {
            projectStore.seed(ProjectSnapshot(summary: trebi.summary, statusOptions: trebi.statusOptions, items: trebi.items + [trebiItem], fetchedAt: trebi.fetchedAt,
                                              fields: trebi.fields, me: trebi.me, meId: trebi.meId, index: trebi.index, intake: trebi.intake, epics: trebi.epics))
        } else {
            projectStore.seed(ProjectSnapshot(summary: ProjectSummary(ref: trebiRef, identifier: "TREBI", title: "Trebi", url: "", closed: false),
                                              statusOptions: opts, items: [trebiItem], fetchedAt: now))
        }
        // An open Plan run on 426: the node shows ◇.
        let planRun = RunbookRun(id: RunbookRunID(rawValue: "rb_uishots_plan"), item: byKey["OVERSIRE-426"]!.ref(in: ref)!, title: "Keyboard review", machine: "mba",
                                 runtime: "oversire", repo: "/Users/fritz/Projects/oversire-workspace", runbook: Runbook(id: Runbook.planID, name: "Plan", steps: []),
                                 agents: [:], state: .running, current: "plan", steps: [], started: now.addingTimeInterval(-20 * 60), updated: now)
        RUNBOOKS.set(RUNBOOKS.open.filter { $0.runbook.id != Runbook.planID } + [planRun])

        agentIndex.hold = true
        for (key, agent, card) in [("OVERSIRE-425", AgentName.claude, "uishots-plan-a"), ("OVERSIRE-460", AgentName.codex, "uishots-plan-b")] {
            agentIndex.seed(key, AgentSession(phase: .working, since: now.addingTimeInterval(-20 * 60), card: card, paneKey: card + "-p",
                                              agent: agent, repo: "oversire", startedAt: now.addingTimeInterval(-20 * 60)))
        }
        let account = ENV.machines?.sessions?.account ?? AccountID(provider: .daemon, id: "mba")
        let session = SessionRef(workspace: WorkspaceRef(account: account, id: "w-plan"), id: "term-plan")
        let id = QuestionID(rawValue: "daemon:mba:plan")
        let ask = QuestionItem(id: "q1", header: "CI", text: "Count a skipped CI job as green?", why: "A skipped job has no result.", kind: .single,
                               options: [.init(label: "Yes"), .init(label: "No")], allowsOther: true)
        let at = now.addingTimeInterval(-3 * 3600)
        let entries = questions.entries.filter { $0.id != id }
            + [QuestionBoard.Entry(question: SessionQuestion(id: id, session: session, origin: .session, items: [ask], via: .form, askedAt: at),
                                   state: .open, firstSeen: at)]
        questions.seed(entries, keys: [session: "OVERSIRE-421"])

        try? memory.saveVision("One quiet place that shows where all my work stands: CI, pull requests, tickets and agents.", of: ref)
        PlanVisits.shared.seed("OVERSIRE", since: scene.hasSuffix("-away") ? date(-7) : nil)
        w.router.go(.project("OVERSIRE"))
        // project-plan-timeline-days: 426 selected, with its tip. project-plan-timeline-weeks: 432 selected, no tip.
        if scene.hasPrefix("project-plan-timeline") {
            DispatchQueue.main.async {
                guard let page = w.page as? ProjectPage else { print("UISHOTS no project page"); return }
                let weeks = scene.hasSuffix("-weeks")
                page.plan.zoom = weeks ? .weeks : .days
                PlanSelection.keys["OVERSIRE"] = "OVERSIRE-432"
                page.show(plan: .timeline, focus: weeks ? nil : "OVERSIRE-426")
            }
        }
    }
}
// ─── --uishots: autopilot (OVERSIRE-1101) ───────────────────────────────────
// The pilot is seeded in memory: no store write, and the pilot acts never.
// project-plan-queue-autopilot-on, -pause-menu, -paused, -all-paused and -off: the Queue with the switch in each state.
// project-plan-map-autopilot: the Map with the switch in the header. work-pause-all and work-all-paused: the header of Work › Items.
// project-settings-autopilot: Settings › Projects › OVERSIRE. autopilot-confirm: the sheet for an agent that asks.

extension UIShots {
    /// The scenes of autopilot that are not scenes of the Plan tab.
    static let autopilotScenes = ["work-pause-all", "work-all-paused", "project-settings-autopilot", "autopilot-confirm"]

    /// The store keys of the two projects with autopilot on in a shot.
    private static let shotOver = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE").storeKey
    private static let shotSling = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p2", key: "SLING").storeKey

    /// The next Monday 09:00, as the pause menu gives it.
    private static var mondayNine: Date {
        (try? QueueAutopilotPause.until("until mon", now: Date(), calendar: .current)) ?? Date().addingTimeInterval(86_400)
    }

    /// A switch that is on, with its running items.
    private static func shotSwitches(_ global: Bool, at now: Date) -> (records: [QueueAutopilot], items: [QueueAutopilotItem], global: QueueAutopilotGlobal?) {
        let over = Self.shotOver, sling = Self.shotSling
        func run(_ key: String, _ pk: String) -> QueueAutopilotItem { QueueAutopilotItem(key: key, project: pk, step: .ship, state: .running, startedAt: now, updatedAt: now) }
        return ([QueueAutopilot(project: over, identifier: "OVERSIRE", mode: .on, since: now, by: "human", updatedAt: now),
                 QueueAutopilot(project: sling, identifier: "SLING", mode: .on, since: now, by: "human", updatedAt: now)],
                [run("OVERSIRE-425", over), run("OVERSIRE-460", over), run("SLING-1", sling)],
                global ? QueueAutopilotGlobal(pausedUntil: Self.mondayNine, spec: "until mon", by: "human", updatedAt: now) : nil)
    }

    /// Seeds the switch of OVERSIRE for a scene of the Plan tab. Call it before the page builds: the header reads the pilot.
    func autopilotScene(_ p: String) {
        guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS no OVERSIRE project"); return }
        let pk = snap.summary.ref.storeKey, now = Date()
        let on = p.hasSuffix("-on") || p.hasSuffix("-pause-menu") || p.hasSuffix("-paused") || p.hasSuffix("-all-paused") || p.hasSuffix("map-autopilot")
        pilot.mayAct = { false }
        var rec = QueueAutopilot(project: pk, identifier: "OVERSIRE", mode: on ? .on : .off, agentsMay: true, since: now.addingTimeInterval(-3 * 3600), by: "human", updatedAt: now)
        var items: [QueueAutopilotItem] = on ? [
            QueueAutopilotItem(key: "OVERSIRE-425", project: pk, step: .ship, state: .running, startedAt: now.addingTimeInterval(-95 * 60), updatedAt: now),
            QueueAutopilotItem(key: "OVERSIRE-460", project: pk, step: .ship, state: .running, startedAt: now.addingTimeInterval(-41 * 60), updatedAt: now),
            QueueAutopilotItem(key: "OVERSIRE-421", project: pk, step: .plan, state: .waits, note: "Asks a question", startedAt: now.addingTimeInterval(-62 * 60), updatedAt: now),
            QueueAutopilotItem(key: "OVERSIRE-301", project: pk, step: .merge, state: .merged, startedAt: now.addingTimeInterval(-3600), updatedAt: now.addingTimeInterval(-20 * 60)),
            QueueAutopilotItem(key: "OVERSIRE-300", project: pk, step: .merge, state: .merged, startedAt: now.addingTimeInterval(-7200), updatedAt: now.addingTimeInterval(-50 * 60)),
        ] : []
        var global: QueueAutopilotGlobal?
        if p.hasSuffix("-paused") {
            rec.pausedUntil = Self.mondayNine
            items.append(QueueAutopilotItem(key: "OVERSIRE-433", project: pk, step: .ship, state: .stopped, stop: .mergeConflict,
                                            note: "The code conflicts with the base branch: Sources/OverSireApp/store.swift",
                                            startedAt: now.addingTimeInterval(-90 * 60), updatedAt: now.addingTimeInterval(-12 * 60)))
        }
        if p.hasSuffix("-all-paused") { global = QueueAutopilotGlobal(pausedUntil: Self.mondayNine, spec: "until mon", by: "human", updatedAt: now) }
        pilot.seed(records: on ? [rec] : [], items: p.hasSuffix("map-autopilot") ? [items[0]] : items, global: global)
        // One agent at its limit while autopilot runs.
        pilot.limits = { on ? [QueueAutopilotLimit(agent: "claude-max", resetsAt: Date().addingTimeInterval(110 * 60))] : [] }
    }

    /// After the Queue scene (uishots_plan_queue.swift): two slots, a Ship run for the second item of a slot, the autopilot
    /// log, and the page again. Call it after `planQueueScene`, so that this block runs after the block of that scene.
    func autopilotQueueScene(_ p: String, theme: Theme, in w: AppWindow) {
        DispatchQueue.main.async {
            guard let page = w.page as? ProjectPage, let snap = self.projectStore.snapshot("OVERSIRE") else { return }
            let pk = snap.summary.ref.storeKey, ref = snap.summary.ref, now = Date()
            AGENTS.slots[pk] = 2
            if let found = self.projectStore.item(key: "OVERSIRE-460"), let item = found.item.ref(in: ref) {
                // A Ship run of four steps, at Implement.
                let ship = Runbook(id: Runbook.shipID, name: "Ship", steps: [
                    RunbookStep(id: "implement", name: "Implement", agent: "claude", prompt: ""), RunbookStep(id: "verify", name: "Verify", agent: "codex", prompt: ""),
                    RunbookStep(id: "review", name: "Review", agent: "claude-max", prompt: "", review: .init(fix: "fixes")), RunbookStep(id: "fixes", name: "Fixes", agent: "claude", prompt: ""),
                ])
                let ws = WorkspaceRef(account: AccountID(provider: "orca", id: "mba"), id: "wt-oversire-460")
                let run = RunbookRun(id: "rb_uishots_autopilot_460", item: item, title: found.item.title, machine: "mba", runtime: "orca", repo: "/Users/fritz/Projects/oversire-workspace",
                                     runbook: ship, agents: [:], state: .running, current: "implement",
                                     steps: [StepRun(step: "implement", state: .working, session: SessionRef(workspace: ws, id: "term-implement"), started: now.addingTimeInterval(-41 * 60))],
                                     started: now.addingTimeInterval(-41 * 60), updated: now)
                RUNBOOKS.set(RUNBOOKS.open.filter { $0.item.key.caseInsensitiveCompare("OVERSIRE-460") != .orderedSame } + [run])
            }
            self.queueLog.seed("OVERSIRE", self.autopilotLog(paused: p.hasSuffix("-paused"), allPaused: p.hasSuffix("-all-paused"), off: p.hasSuffix("-off")))
            page.show(plan: .queue, focus: nil, epic: nil)
            guard p.hasSuffix("-pause-menu") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let button = w.window?.contentView?.descendant({ ($0 as? NSButton)?.title == "Pause ▾" }) else { print("UISHOTS no Pause button"); return }
                let menu = (button as? PauseMenuButton)?.prepare() ?? AutopilotSwitch.pauseMenu(now: Date(), calendar: .current, pick: { _ in })
                self.shootMenuWindow(menu, under: button, name: "\(theme.rawValue)-project-plan-queue-autopilot-pause-menu-open")
            }
        }
    }

    /// Opens `menu` under `v` and shoots the window of the app while the menu is open. The capture of a window by its
    /// number includes the menu. A capture of a region of the display needs the permission to record the display.
    func shootMenuWindow(_ menu: NSMenu, under v: NSView, name: String) {
        guard let win = v.window else { return }
        let out = (outDir as NSString).appendingPathComponent(name + ".png")
        let t = Timer(timeInterval: 0.8, repeats: false) { _ in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", "\(win.windowNumber)", out]
            try? p.run()
            p.waitUntilExit()
            print("UISHOTS \(out)")
            menu.cancelTracking()
        }
        RunLoop.main.add(t, forMode: .common)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: v.bounds.height + 2), in: v)
    }

    /// The `autopilot.*` rows of the day, newest first.
    private func autopilotLog(paused: Bool, allPaused: Bool, off: Bool) -> [Event] {
        let now = Date(), until = AutopilotSwitch.timeText(Self.mondayNine, now: Date(), calendar: .current)
        func row(_ n: Int, _ minutes: Int, _ kind: Event.Kind, _ item: String?, _ project: String?, _ summary: String) -> Event {
            let t = now.addingTimeInterval(-Double(minutes) * 60)
            return Event(seq: Int64(n), seenAt: t, draft: EventDraft(id: "uishots-autopilot-\(n)", at: t, kind: kind, item: item, project: project, actorType: .system,
                                                                      actor: "autopilot", via: "app@mbp", summary: summary))
        }
        var rows = [row(1, 18, .autopilotItemStarted, "OVERSIRE-460", "OVERSIRE", "Autopilot started OVERSIRE-460 at Ship"),
                    row(2, 20, .autopilotItemMerged, "OVERSIRE-301", "OVERSIRE", "Autopilot merged OVERSIRE-301: oversire"),
                    row(3, 50, .autopilotItemMerged, "OVERSIRE-300", "OVERSIRE", "Autopilot merged OVERSIRE-300: oversire"),
                    row(4, 62, .autopilotItemStarted, "OVERSIRE-425", "OVERSIRE", "Autopilot started OVERSIRE-425 at Ship (critical)")]
        if paused { rows.insert(row(5, 1, .autopilotPaused, nil, "OVERSIRE", "Autopilot of OVERSIRE paused until \(until)"), at: 0) }
        if allPaused { rows.insert(row(6, 1, .autopilotPausedAll, nil, nil, "All projects paused until \(until)"), at: 0) }
        if off { rows = [row(7, 1, .autopilotTurnedOff, nil, "OVERSIRE", "Autopilot of OVERSIRE off")] + rows }
        return rows
    }

    /// work-pause-all: "Pause all ▾" in the header of Work › Items. work-all-paused: the global pause and "Resume all".
    func workAutopilotScene(_ p: String, in w: AppWindow) {
        let s = Self.shotSwitches(p == "work-all-paused", at: Date())
        pilot.mayAct = { false }
        pilot.seed(records: s.records, items: s.items, global: s.global)
        w.router.go(.work(.items))
    }

    /// The autopilot line of the popover footer, from a pilot seeded in memory. The pilot of the shots stays as it was.
    func popoverAutopilotLine(allPaused: Bool) -> AutopilotPauseAll.Line? {
        let pilot = QueuePilot(writes: writes, store: projectStore, queue: queue, reviews: REVIEWS, agents: agentIndex, events: projectStore.events)
        let s = Self.shotSwitches(allPaused, at: Date())
        pilot.seed(records: s.records, items: s.items, global: s.global)
        return AutopilotPauseAll.line(pilot, now: Date(), calendar: pilot.calendar)
    }

    /// Settings › Projects › OVERSIRE: the card "Autopilot" with the switch on and "Let agents turn on autopilot" on.
    func projectSettingsAutopilotScene(in w: AppWindow) {
        guard let snap = projectStore.snapshot("OVERSIRE") else { print("UISHOTS no OVERSIRE project"); return }
        let now = Date(), pk = snap.summary.ref.storeKey
        pilot.mayAct = { false }
        pilot.seed(records: [QueueAutopilot(project: pk, identifier: "OVERSIRE", mode: .on, agentsMay: true, since: now, by: "human", updatedAt: now)],
                   items: [QueueAutopilotItem(key: "OVERSIRE-425", project: pk, step: .ship, state: .running, startedAt: now, updatedAt: now)])
        w.router.go(.projectSettings("OVERSIRE", .sessions))
    }

    /// The dry run of the confirm: the ready items of the design in the map order.
    private static let confirmOrder: [QueueAutopilotCandidate] = [
        QueueAutopilotCandidate(key: "OVERSIRE-426", hasSpec: true, why: "critical"), QueueAutopilotCandidate(key: "OVERSIRE-431", hasSpec: true, why: "critical"),
        QueueAutopilotCandidate(key: "OVERSIRE-432", hasSpec: true, hold: "waits on OVERSIRE-431", why: "critical"),
        QueueAutopilotCandidate(key: "OVERSIRE-433", hasSpec: true, hold: "waits on OVERSIRE-432", why: "critical"),
        QueueAutopilotCandidate(key: "OVERSIRE-461", hasSpec: true, why: "slack", slack: 2), QueueAutopilotCandidate(key: "OVERSIRE-440", hasSpec: true, why: "slack", slack: 3),
        QueueAutopilotCandidate(key: "OVERSIRE-441", hasSpec: true, why: "slack", slack: 3, unblocks: 2), QueueAutopilotCandidate(key: "OVERSIRE-450", hasSpec: true, why: "slack", slack: 1),
        QueueAutopilotCandidate(key: "OVERSIRE-435", hasSpec: true, why: "slack", slack: 3), QueueAutopilotCandidate(key: "OVERSIRE-436", hasSpec: true, hold: "waits on OVERSIRE-435", why: "slack", slack: 2),
        QueueAutopilotCandidate(key: "OVERSIRE-437", hasSpec: true, hold: "waits on OVERSIRE-421", why: "slack", slack: 2),
    ]

    /// The sheet that asks you to turn autopilot on for an agent, over Plan › Queue of OVERSIRE.
    func autopilotConfirmScene(in w: AppWindow) {
        DispatchQueue.main.async {
            guard let win = w.window, let snap = self.projectStore.snapshot("OVERSIRE") else { return }
            self.pilot.order = { _ in Self.confirmOrder }
            self.pilot.planEnd = { _ in 12 }
            let preview = self.pilot.preview(snap.summary, options: QueueAutopilotOptions(slots: 2))
            let c = AutopilotConfirm.content(snap.summary, agent: "claude s1", preview: preview, calendar: self.pilot.calendar)
            let (view, dry) = AutopilotConfirm.accessory(c)
            let alert = AlertConfirm.show(.init(title: c.title, info: c.from, buttons: ["Turn on", "Cancel"], accessory: view, suppression: c.check), in: win) { _ in }
            dry.relayout = { [weak alert] in alert?.layout() }
        }
    }

    /// Ends the scenes of autopilot: the pilot of the shots is as it was.
    func endAutopilotScene() {
        pilot.seed(records: [], items: [], global: nil)
        pilot.mayAct = { true }
        pilot.limits = { MainActor.assumeIsolated { QueuePilot.limits(page: LIMITS.page) } }
        pilot.order = { _ in nil }
        pilot.planEnd = { _ in nil }
    }
}
