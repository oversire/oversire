import Cocoa
import OverSireCore

// The Approvals scenes of --uishots (OVERSIRE-861). The model is frozen: it makes no network call.
extension UIShots {
    /// settings-approvals, -off and -old: the page. settings-after-limit: the usage-limit section.
    /// questions-keepgoing: the three states of the card. glance-keepgoing: the small popover.
    static let approvalScenes: Set<String> = ["settings-approvals", "settings-approvals-off", "settings-approvals-old", "settings-after-limit",
                                              "questions-keepgoing", "glance-keepgoing"]

    private static let sampleQuestion: QuestionID = "daemon:mbp:OVERSIRE-842:turn"
    private static let sampleKeys = ["OVERSIRE-844", "OVERSIRE-842"]
    private static let sampleSession = SessionRef(workspace: WorkspaceRef(account: AccountID(provider: .daemon, id: "mbp"), id: "w1"), id: "term_1")

    /// Returns the window of the panel, else nil.
    func approvalsScene(_ scene: String, in w: AppWindow) -> NSWindow? {
        MainActor.assumeIsolated {
            switch scene {
            case "questions-keepgoing": return UIShots.keepGoingCards()
            case "glance-keepgoing": return keepGoingGlance(in: w)
            default:
                let off = scene == "settings-approvals-off"
                if scene == "settings-approvals-old" {
                    APPROVALS.seed(.oldDaemon("mini"), keepGoing: false)
                } else {
                    APPROVALS.seed(.ready, settings: UIShots.approvalSettings(off: off), activity: UIShots.approvalActivity(), keepGoing: true)
                }
                w.router.go(.settings(.general))
                if scene == "settings-after-limit" {
                    w.router.go(.settings(.agents, tab: .approvals, anchor: SettingsAnchor.afterLimit.rawValue))
                } else {
                    w.router.go(.settings(.agents, tab: .approvals))
                }
                return nil
            }
        }
    }

    /// Puts the model, the sessions and the questions back after an approvals scene.
    func endApprovals() {
        MainActor.assumeIsolated {
            APPROVALS.unfreeze()
            for k in UIShots.sampleKeys { agentIndex.unseed(k) }
            questions.seed(questions.entries.filter { $0.question.id != UIShots.sampleQuestion }, keys: [:])
        }
    }

    static func approvalSettings(off: Bool) -> ApprovalSettings {
        var s = ApprovalSettings.defaults
        s.revision = 7
        s.autoApprove = !off
        s.keepGoing = .init(on: !off, afterSec: 120, reply: "Yes, continue.", limit: 3)
        s.afterLimit = AfterLimit(on: !off, waitSec: 60, text: "continue", cap: 3)
        return s
    }

    static func approvalActivity(now: Date = Date()) -> ApprovalActivity {
        let day = Calendar.current.startOfDay(for: now)
        func at(_ h: Int, _ m: Int) -> Date { Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: day) ?? day }
        func event(_ n: Int, _ kind: Event.Kind, _ when: Date, item: String? = nil, repo: String? = nil, summary: String, _ payload: [String: JSONValue]) -> Event {
            Event(seq: Int64(n), seenAt: when, draft: EventDraft(id: "sample:\(n)", at: when, kind: kind, item: item, repo: repo, actorType: .system, actor: "oversire",
                                                                 via: "hook", summary: summary, payload: payload))
        }
        let recent = [
            event(5, "approval.allowed", at(19, 42), item: "OVERSIRE-844", summary: "Allowed by rule",
                  ["rule": .string("worktreeBash"), "tool": .string("Bash"), "agentType": .string("general-purpose"),
                   "input": .string("CONFIG=debug NO_RESTART=1 ./build.sh; rm -f $D/*.png")]),
            event(4, "approval.held", at(19, 40), repo: "oversire/cloud", summary: "Asked you: Push and release",
                  ["group": .string("push"), "tool": .string("Bash"), "input": .string("git push origin main")]),
            event(3, "keepgoing.answered", at(19, 31), item: "OVERSIRE-842", summary: "Keep going answered",
                  ["question": .string("Shall I run the full tests now?"), "reply": .string("Yes, continue."), "inRow": .int(1), "limit": .int(3)]),
            event(2, "keepgoing.skipped", at(19, 28), item: "OVERSIRE-842", summary: "Keep going did not answer",
                  ["reason": .string("choice"), "question": .string("Do you want SQLite or JSON files for the store?")]),
            event(1, "approval.allowed", at(19, 12), item: "OVERSIRE-844", summary: "Allowed by rule",
                  ["rule": .string("worktreeEdits"), "tool": .string("Edit"), "input": .string("Edit Sources/OverSireApp/limits_card.swift")]),
        ]
        return ApprovalActivity(since: day, counts: ["worktreeBash": 41, "worktreeEdits": 118, "testsBuilds": 0], answered: 1, recent: recent)
    }

    /// The question card with a countdown, with a held plan and with a stopped plan.
    private static func keepGoingCards() -> NSWindow {
        let now = Date()
        let project = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE")
        let work = SessionQuestion.Origin.work(ItemRef(project: project, id: "OVERSIRE-842", key: "OVERSIRE-842",
                                                       url: URL(string: "https://app.plane.so/ocral/browse/OVERSIRE-842/")!))
        func card(_ id: String, _ text: String, mins: Double, _ plan: KeepGoingPlan) -> QuestionCard {
            let item = QuestionItem(id: "q1", text: text, kind: .free)
            let q = SessionQuestion(id: QuestionID(rawValue: "daemon:mbp:\(id)"), session: sampleSession, origin: work, items: [item], via: .turn,
                                    askedAt: now.addingTimeInterval(-mins * 60), keepGoing: plan)
            var a = QuestionCard.Actions()
            a.hold = {}
            a.reveal = {}
            return QuestionCard(QuestionBoard.Entry(question: q, state: .open, firstSeen: q.askedAt),
                                place: QuestionPlace(runtime: "OverSire daemon", host: "this Mac"), checkedAt: now.addingTimeInterval(-8), now: { now }, actions: a)
        }
        let cards = [
            card("t1", "Both parts are merged. Shall I run the full tests now?", mins: 0.3,
                 KeepGoingPlan(state: .planned, answerAt: now.addingTimeInterval(102), reply: "Yes, continue.", inRow: 0, limit: 3)),
            card("t2", "Which store should the hub use, D1 or Durable Object storage?", mins: 2, KeepGoingPlan(state: .skipped, reason: .choice)),
            card("t3", "The tests pass. Shall I go on with part 4?", mins: 6,
                 KeepGoingPlan(state: .stopped, reply: "Yes, continue.", inRow: 3, limit: 3, reason: .limit)),
        ]
        let col = NSStackView(v: [], spacing: 14)
        cards.forEach { col.addFull($0) }
        col.widthAnchor.constraint(equalToConstant: 600).isActive = true
        let w = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 680, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "Question card · Keep going"
        let page = PageScroll(maxWidth: 680)
        let root = Box(fill: Palette.bg, border: nil, radius: 0)
        root.addSubview(page)
        NSLayoutConstraint.activate([page.leadingAnchor.constraint(equalTo: root.leadingAnchor), page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                                     page.topAnchor.constraint(equalTo: root.topAnchor), page.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        w.contentView = root
        page.rebuild { $0.addArrangedSubview(col) }
        w.orderFrontRegardless()
        return w
    }

    /// The Now tab with two sessions that have the Keep going switch, and a question with a countdown.
    @MainActor
    private func keepGoingGlance(in w: AppWindow) -> NSWindow {
        let now = Date()
        APPROVALS.seed(.ready, settings: UIShots.approvalSettings(off: false), activity: UIShots.approvalActivity(), keepGoing: true)
        agentIndex.seed("OVERSIRE-844", AgentSession(phase: .working, since: now.addingTimeInterval(-18 * 60), paneKey: "s-844", repo: "oversire",
                                                     auto: .init(keepGoing: true, allowed: 41, answered: 2, inRow: 1), machine: "mbp"))
        agentIndex.seed("OVERSIRE-842", AgentSession(phase: .working, since: now.addingTimeInterval(-6 * 60), paneKey: "s-842", repo: "oversire",
                                                     auto: .init(keepGoing: false, allowed: 0, answered: 0, inRow: 0), machine: "mbp"))
        let project = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE")
        let ref = ItemRef(project: project, id: "OVERSIRE-842", key: "OVERSIRE-842", url: URL(string: "https://app.plane.so/ocral/browse/OVERSIRE-842/")!)
        let q = SessionQuestion(id: UIShots.sampleQuestion, session: UIShots.sampleSession, origin: .work(ref),
                                items: [QuestionItem(id: "q1", text: "Both parts are merged. Shall I run the full tests now?", kind: .free)], via: .turn,
                                askedAt: now.addingTimeInterval(-18), keepGoing: KeepGoingPlan(state: .planned, answerAt: now.addingTimeInterval(102), reply: "Yes, continue.", inRow: 0, limit: 3))
        questions.seed(questions.entries + [QuestionBoard.Entry(question: q, state: .open, firstSeen: q.askedAt)], keys: [:])
        GlanceVC.tab = .now
        let g = NSWindow(contentRect: NSRect(origin: NSPoint(x: 1360, y: 200), size: GlanceVC.size), styleMask: [.borderless], backing: .buffered, defer: false)
        g.appearance = NSApp.appearance
        g.contentViewController = GlanceVC(data: self) { w.router.go($0) }
        g.orderFrontRegardless()
        return g
    }
}
