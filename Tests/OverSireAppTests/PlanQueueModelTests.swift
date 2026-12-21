import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The Queue model of a project with one epic (OVERSIRE-1094). The estimates in days make ENG-2 critical, and ENG-1
/// critical through ENG-10. ENG-3, ENG-9 and ENG-10 wait on a blocker. ENG-4 is in progress with no agent, ENG-5 is in
/// Backlog, ENG-6 has a question, ENG-7 has an agent, ENG-8 is done.
@MainActor
final class PlanQueueModelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let ref = ProjectRef(workspace: "w", id: "p")
    private let epic = EpicID(rawValue: "e1")
    private let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")
    private let doing = StatusOption(id: "doing", name: "In Progress", color: "", group: "started")
    private let done = StatusOption(id: "done", name: "Done", color: "", group: "completed")
    private let backlog = StatusOption(id: "backlog", name: "Backlog", color: "", group: "backlog")

    private func item(_ n: Int, _ status: StatusOption, _ days: Int) -> Item {
        Item(id: "i\(n)", key: "ENG-\(n)", title: "Item \(n)", url: "", statusOptionId: status.id, fields: [Item.estimateField: "\(days)"], assignees: [], labels: [],
             author: nil, updatedBy: nil, updatedAt: now, activityAt: now, commentCount: 0, lastComment: nil, mentionsMe: false, epicId: epic)
    }

    private func itemRef(_ n: Int) -> ItemRef { ItemRef(project: ref, id: "i\(n)", key: "ENG-\(n)", url: URL(string: "https://plane/ENG-\(n)")!) }

    /// The plan of the project, with an agent on ENG-7 and an open question on ENG-6.
    private func rig() -> PlanModel {
        let d = TestAppData()
        d.agentIndex.seed("ENG-7", AgentSession(phase: .working, since: now.addingTimeInterval(-1200), card: "c", paneKey: "p", agent: .codex,
                                                startedAt: now.addingTimeInterval(-3600)))
        let account = AccountID(provider: .daemon, id: "mba")
        let session = SessionRef(workspace: WorkspaceRef(account: account, id: "w-plan"), id: "term-plan")
        let ask = QuestionItem(id: "q1", header: "CI", text: "Count a skipped CI job as green?", why: "A skipped job has no result.", kind: .single,
                               options: [.init(label: "Yes"), .init(label: "No")], allowsOther: true)
        let asked = now.addingTimeInterval(-600)
        d.questions.seed([QuestionBoard.Entry(question: SessionQuestion(id: QuestionID(rawValue: "daemon:mba:q6"), session: session, origin: .session, items: [ask],
                                                               via: .form, askedAt: asked), state: .open, firstSeen: asked)], keys: [session: "ENG-6"])
        let items = [item(1, todo, 2), item(2, todo, 6), item(3, todo, 2), item(4, doing, 1), item(5, backlog, 2), item(6, todo, 2), item(7, todo, 2),
                     item(8, done, 1), item(9, todo, 3), item(10, todo, 7)]
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "ENG", title: "Board", url: "", closed: false),
                                   statusOptions: [todo, doing, done, backlog], items: items, fetchedAt: now, epics: [Epic(id: epic, title: "Epic", state: .active, url: "u", project: ref)])
        d.projectStore.seed(snap)
        for (n, blockers) in [3: [1], 9: [2], 10: [1]] { d.projectStore.relations.seed("ENG-\(n)", blockers.map { ItemRelation(kind: .blockedBy, item: itemRef($0)) }) }
        return PlanModel.build(data: d, snap: snap, controls: PlanControls(), today: now)
    }

    /// A Ship run of four steps at Review.
    private func shipRun(_ n: Int) -> RunbookRun {
        let book = Runbook(id: "ship", name: "Ship", steps: ["implement", "verify", "review", "fixes"].map { RunbookStep(id: $0, name: $0.capitalized, agent: "claude", prompt: "") })
        return RunbookRun(id: RunbookRunID(rawValue: "rb_\(n)"), item: itemRef(n), machine: "mbp", runtime: "orca", repo: "/src", runbook: book, agents: [:], state: .running,
                          current: "review", steps: [
                              StepRun(step: "implement", state: .done, started: now.addingTimeInterval(-7200), ended: now.addingTimeInterval(-5400)),
                              StepRun(step: "verify", state: .done, started: now.addingTimeInterval(-5400), ended: now.addingTimeInterval(-3600)),
                              StepRun(step: "review", state: .working, started: now.addingTimeInterval(-1800)),
                          ], started: now.addingTimeInterval(-7200), updated: now)
    }

    private func lane(_ entries: [QueueEntry], pins: [String]? = nil) -> QueueLane {
        QueueLane(project: ref.storeKey, identifier: "ENG", entries: entries, pins: pins)
    }

    private func entry(_ n: Int, runbook: String? = nil) -> QueueEntry { QueueEntry(key: "ENG-\(n)", title: "Item \(n)", added: now, runbook: runbook) }

    private func build(_ plan: PlanModel, lane: QueueLane? = nil, running: [String] = ["ENG-7"], runs: [String: RunbookRun] = [:], human: Set<String> = ["ENG-4"],
                       slots: Int = 3, questions: [String: String]? = nil, rows: [Event] = [], pick: QueueLane.Pick? = nil,
                       sessions: [String: PlanQueueModel.Session] = [:], runbookName: @escaping (String) -> String? = { $0 == "ship" ? "Ship" : nil },
                       pins: [String]? = nil) -> PlanQueueModel {
        PlanQueueModel.build(plan: plan, lane: lane, running: running, runs: runs, human: human, slots: slots, questions: questions ?? plan.signals.input, rows: rows,
                             runbookName: runbookName, now: now, pick: pick, sessions: sessions, pins: pins)
    }

    private func world(_ busy: Int) -> QueueWorld { QueueWorld(busy: { _ in busy }, slots: { _ in 3 }, ciPassed: { _ in true }, done: { _ in false }, now: now) }

    private func row(_ id: String, _ minutes: Int, _ kind: Event.Kind, _ item: String?) -> Event {
        let at = now.addingTimeInterval(Double(minutes) * 60)
        return Event(seq: 1, seenAt: at, draft: EventDraft(id: id, at: at, kind: kind, item: item, project: "ENG", actorType: .system, actor: "queue", via: "daemon", summary: id))
    }

    func testUpNextIsTheMapOrderMinusRunning() {
        let plan = rig()
        let m = build(plan)
        XCTAssertEqual(m.next.map(\.key), ["ENG-1", "ENG-2", "ENG-5"], "critical items first by most unblocked work, then the item with no spec")
        XCTAssertEqual(m.next.map(\.number), [1, 2, 3])
        XCTAssertEqual(m.next.map(\.title), ["Item 1", "Item 2", "Item 5"])
        XCTAssertEqual(m.next.map(\.epic), [epic, epic, epic] as [EpicID?])
        XCTAssertEqual(m.ready, 3)
        XCTAssertEqual(PlanQueueModel.upNext(plan: plan, lane: nil, running: ["ENG-1", "ENG-7"], human: ["ENG-4"]), ["ENG-2", "ENG-5"], "a slot holder and an item that you started leave Up next")
    }

    func testQueuedAndPinnedTags() {
        let plan = rig()
        let m = build(plan, lane: lane([entry(2), entry(1, runbook: "ship")], pins: ["ENG-5"]))
        XCTAssertEqual(m.next.map(\.key), ["ENG-5", "ENG-1", "ENG-2"], "a pin comes before the map order")
        XCTAssertEqual(m.next.map(\.why), [.pinned, .critical, .critical])
        XCTAssertEqual(m.next.map(\.pinned), [true, false, false])
        XCTAssertEqual(m.next.map(\.queued), [false, true, true], "the pin names an item that is no entry")
        XCTAssertEqual(build(plan, lane: lane([entry(3)])).next.map(\.queued), [false, false, false], "an entry that waits on a blocker is not in Up next")
    }

    /// OVERSIRE-1095: "With suggestions" on the Queue page shows the queue as after Apply. The order lines of the draft become the pins.
    func testTheOrderLinesOfADraftPreviewAsPins() {
        let plan = rig()
        let l = lane([entry(2), entry(1, runbook: "ship")], pins: ["ENG-5"])
        let draft = PlanDraft(order: [.init(item: itemRef(1), lane: ref.storeKey, after: nil, reason: ""),
                                      .init(item: itemRef(2), lane: ref.storeKey, after: itemRef(1), reason: "")])
        let pins = draft.order(l.entries.map(\.key))
        XCTAssertEqual(pins, ["ENG-1", "ENG-2"])
        let m = build(plan, lane: l, pins: pins)
        XCTAssertEqual(m.next.map(\.key), ["ENG-1", "ENG-2", "ENG-5"], "the entries come first in the order of the draft, then the map order")
        XCTAssertEqual(m.next.map(\.pinned), [true, true, false], "the pins of the preview take the place of the pins of the lane")
        XCTAssertEqual(m.ready, 3, "a preview changes the order only")
        XCTAssertEqual(m.next.map(\.run), ["Ship", "Ship", "Plan → Ship"], "the entry keeps its runbook")
    }

    func testRunTagUsesTheRunbookOfTheEntry() {
        let plan = rig()
        let m = build(plan, lane: lane([entry(1, runbook: "ship"), entry(2, runbook: "small"), entry(5, runbook: "ship")]))
        XCTAssertEqual(m.next.map(\.run), ["Ship", "small", "Ship"], "the name of the runbook of the entry, or its id when the name is not known")
        XCTAssertEqual(build(plan).next.map(\.run), ["Ship", "Ship", "Plan → Ship"], "with no entry: Ship, or Plan → Ship for an item with no spec")
    }

    func testIsNextOnlyWhenAnEntryCanStart() {
        let plan = rig()
        let l = lane([entry(1), entry(2)])
        let saved = AGENTS
        defer { AGENTS = saved }
        for auto in [true, false] {
            AGENTS.autoStart = auto
            let m = build(plan, lane: l, pick: l.pick(state: nil, world: world(1)))
            XCTAssertEqual(m.next.map(\.key), ["ENG-1", "ENG-2", "ENG-5"])
            XCTAssertEqual(m.next.map(\.isNext), [true, false, false], "row 1 is the entry that the queue starts now, also with auto start \(auto)")
        }
        XCTAssertFalse(build(plan, lane: l, pick: l.pick(state: nil, world: world(3))).next[0].isNext, "no free slot")
        XCTAssertFalse(build(plan, lane: l).next[0].isNext, "no pick: no entry is next")
        let pinned = lane(l.entries, pins: ["ENG-5"])
        XCTAssertFalse(build(plan, lane: pinned, pick: pinned.pick(state: nil, world: world(1))).next[0].isNext, "row 1 is no entry")
    }

    func testReadyAndWaitingCounts() {
        let m = build(rig())
        XCTAssertEqual(m.ready, 3)
        XCTAssertEqual(m.waiting, 3, "ENG-3, ENG-9 and ENG-10 wait on an open blocker")
        XCTAssertEqual(m.busy, 1)
        XCTAssertEqual(m.slots, 3)
        XCTAssertEqual(m.end, 9, "ENG-9 ends on day 9")
    }

    func testHumanStartedItemIsNotInASlot() {
        let m = build(rig(), sessions: ["ENG-7": .init(group: ".wt/eng-7", since: now.addingTimeInterval(-2400))])
        XCTAssertEqual(m.running.map(\.key), ["ENG-7", "ENG-4"], "the slot holders first, then the items that you started")
        XCTAssertEqual(m.running.map(\.inSlot), [true, false])
        XCTAssertEqual(m.running.map(\.title), ["Item 7", "Item 4"])
        XCTAssertEqual(m.running[0].group, ".wt/eng-7")
        XCTAssertNil(m.running[1].group)
        XCTAssertFalse(m.next.contains { $0.key == "ENG-4" }, "an item that you started is not in Up next")
        XCTAssertEqual(m.busy, 1, "your own item takes no slot")
    }

    func testRunningShowsTheStepOfTheRun() {
        let plan = rig()
        let run = shipRun(7)
        let m = build(plan, runs: ["ENG-7": run])
        XCTAssertEqual(m.running.first?.step?.text, "Ship 3/4 Review")
        XCTAssertEqual(m.running.first?.since, run.started, "the time of the run")
        XCTAssertEqual(m.running.first?.epic, epic)
        XCTAssertNil(build(plan).running.first?.step, "no run, no step")
    }

    func testNeedsYouFromOpenQuestions() {
        let plan = rig()
        XCTAssertEqual(build(plan).needs.map(\.question), ["Count a skipped CI job as green?"], "the open questions of the plan signals")
        let m = build(plan, questions: ["ENG-6": "Count a skipped CI job as green?", "ENG-8": "Old question", "SLING-3": "Another project"])
        XCTAssertEqual(m.needs, [PlanQueueModel.Needs(key: "ENG-6", step: "", question: "Count a skipped CI job as green?")], "only the open items of the plan")
        let book = Runbook(id: "plan", name: "Plan", steps: [RunbookStep(id: "plan", name: "Plan", agent: "claude", prompt: "")])
        let run = RunbookRun(id: RunbookRunID(rawValue: "rb_6"), item: itemRef(6), machine: "mbp", runtime: "orca", repo: "/src", runbook: book, agents: [:], state: .gate,
                             current: "plan", steps: [StepRun(step: "plan", state: .asks)], started: now, updated: now)
        let withRun = build(plan, runs: ["ENG-6": run], questions: ["ENG-6": "Which fields?"])
        XCTAssertEqual(withRun.needs.first?.step, "Plan", "the step of the run that asks")
        XCTAssertEqual(withRun.needs.first?.question, "Which fields?")
    }

    func testMergedTodayFromShippedRows() {
        let rows = [row("shipped-8", -30, .itemShipped, "ENG-8"), row("pr-8", -40, .prMerged, "ENG-8"), row("shipped-1-old", -1440, .itemShipped, "ENG-1"),
                    row("picked", -10, .queuePicked, "ENG-7"), row("shipped-1", -20, .itemShipped, "ENG-1")]
        let m = build(rig(), rows: rows)
        XCTAssertEqual(m.merged.map(\.key), ["ENG-1", "ENG-8"], "one row for each item of today, newest first. The row of yesterday is out.")
        XCTAssertEqual(m.merged.map(\.text), ["Item 1", "Item 8"])
        XCTAssertEqual(m.merged.map(\.at), [now.addingTimeInterval(-1200), now.addingTimeInterval(-1800)])
        XCTAssertEqual(m.merged.map(\.critical), [true, false], "ENG-10, which waits on ENG-1, is on the critical path")
        let noItem = build(rig(), rows: [row("pr-42", -5, .prMerged, nil)])
        XCTAssertEqual(noItem.merged.map(\.key), [""])
        XCTAssertEqual(noItem.merged.map(\.text), ["pr-42"], "with no item, the summary of the row")
        XCTAssertEqual(m.log.map(\.text), ["picked", "shipped-1", "shipped-8", "pr-8", "shipped-1-old"], "the log has each row, newest first")
    }

    func testLogHasEightNewestRows() {
        let rows = (1...10).map { n -> Event in
            let at = now.addingTimeInterval(Double(n) * 60)
            return Event(seq: Int64(n), seenAt: at, draft: EventDraft(id: "row-\(n)", at: at, kind: .queuePicked, item: "ENG-7", project: "ENG", actorType: .system,
                                                                      actor: "queue", via: "daemon", summary: "Picked \(n)"))
        }.shuffled()
        let m = build(rig(), rows: rows)
        XCTAssertEqual(m.log.count, 8)
        XCTAssertEqual(m.log.map(\.text), (3...10).reversed().map { "Picked \($0)" }, "the 8 newest, newest first")
        XCTAssertEqual(m.log.first?.at, now.addingTimeInterval(600))
        XCTAssertEqual(m.merged, [], "a picked row is no merge")
    }

    func testSegmentLabelShowsTheCount() {
        XCTAssertEqual(PlanQueueModel.segmentLabel(6), "Queue 6")
        XCTAssertEqual(PlanQueueModel.segmentTip(6), "Queue, 6 items")
        XCTAssertEqual(PlanQueueModel.segmentTip(1), "Queue, 1 item")
        XCTAssertEqual(PlanView.Segment.allCases.map(\.title), ["Summary", "Map", "Timeline", "Queue"])
    }

    func testStartedByYouLeavesTheItemsWithAnAgent() {
        let plan = rig()
        XCTAssertEqual(PlanQueueModel.startedByYou(running: ["eng-7"], human: ["ENG-4", "ENG-7", "ENG-6", "ENG-8", "ENG-1"], graph: plan.graph), ["ENG-4"],
                       "a slot holder, an agent with a question and a done item stay out")
    }
}
