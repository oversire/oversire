import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The Queue page with autopilot (OVERSIRE-1101): the strip, the marks of Up next, the cards of the stopped items and
/// the lines of the agents at their limit. The plan is the one of PlanQueueModelTests.
@MainActor
final class QueuePageTests: XCTestCase {
    private var r: AutopilotTestRig!

    override func setUp() async throws { r = AutopilotTestRig() }
    override func tearDown() async throws { r.end() }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)   // Friday 15 January 2027, 08:00 UTC
    private let ref = ProjectRef(workspace: "w", id: "p")
    private let epic = EpicID(rawValue: "e1")
    private let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")
    private let doing = StatusOption(id: "doing", name: "In Progress", color: "", group: "started")
    private let done = StatusOption(id: "done", name: "Done", color: "", group: "completed")
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func item(_ n: Int, _ status: StatusOption, _ days: Int) -> Item {
        Item(id: "i\(n)", key: "ENG-\(n)", title: "Item \(n)", url: "", statusOptionId: status.id, fields: [Item.estimateField: "\(days)"], assignees: [], labels: [],
             author: nil, updatedBy: nil, updatedAt: now, activityAt: now, commentCount: 0, lastComment: nil, mentionsMe: false, epicId: epic)
    }

    private func itemRef(_ n: Int) -> ItemRef { ItemRef(project: ref, id: "i\(n)", key: "ENG-\(n)", url: URL(string: "https://plane/ENG-\(n)")!) }

    /// A project with one epic. ENG-7 has an agent, ENG-6 has a question.
    private func rig() -> (d: TestAppData, plan: PlanModel, snapshot: ProjectSnapshot) {
        let d = r.d
        d.agentIndex.seed("ENG-7", AgentSession(phase: .working, since: now.addingTimeInterval(-1200), card: "c", paneKey: "p", agent: .codex,
                                                startedAt: now.addingTimeInterval(-3600)))
        let account = AccountID(provider: .daemon, id: "mba")
        let session = SessionRef(workspace: WorkspaceRef(account: account, id: "w-plan"), id: "term-plan")
        let ask = QuestionItem(id: "q1", header: "CI", text: "Count a skipped CI job as green?", why: "A skipped job has no result.", kind: .single,
                               options: [.init(label: "Yes"), .init(label: "No")], allowsOther: true)
        let asked = now.addingTimeInterval(-600)
        d.questions.seed([QuestionBoard.Entry(question: SessionQuestion(id: QuestionID(rawValue: "daemon:mba:q6"), session: session, origin: .session, items: [ask],
                                                                via: .form, askedAt: asked), state: .open, firstSeen: asked)], keys: [session: "ENG-6"])
        let backlog = StatusOption(id: "backlog", name: "Backlog", color: "", group: "backlog")
        let items = [item(1, todo, 2), item(2, todo, 6), item(3, todo, 2), item(4, doing, 1), item(5, backlog, 2),
                     item(6, todo, 2), item(7, todo, 2), item(8, done, 1), item(9, todo, 3), item(10, todo, 7)]
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "ENG", title: "Board", url: "", closed: false),
                                   statusOptions: [todo, doing, done, backlog], items: items, fetchedAt: now, epics: [Epic(id: epic, title: "Epic", state: .active, url: "u", project: ref)])
        d.projectStore.seed(snap)
        for (n, blockers) in [3: [1], 9: [2], 10: [1]] { d.projectStore.relations.seed("ENG-\(n)", blockers.map { ItemRelation(kind: .blockedBy, item: itemRef($0)) }) }
        return (d, PlanModel.build(data: d, snap: snap, controls: PlanControls(), today: now), snap)
    }

    private func status(_ state: QueueAutopilotStatus.State, by: QueueAutopilotStatus.PausedBy? = nil, until: Date? = nil,
                        running: [QueueAutopilotStatus.Running] = [], needsYou: [QueueAutopilotStatus.NeedsYou] = [],
                        limited: [QueueAutopilotStatus.Limited] = [], merged: [QueueAutopilotStatus.Merged] = []) -> QueueAutopilotStatus {
        QueueAutopilotStatus(project: "ENG", name: "Board", state: state, pausedBy: by, until: until, slots: 2, busy: running.count,
                             running: running, needsYou: needsYou, limited: limited, mergedToday: merged)
    }

    private func build(_ plan: PlanModel, lane: QueueLane? = nil, _ status: QueueAutopilotStatus?) -> PlanQueueModel {
        PlanQueueModel.build(plan: plan, lane: lane, running: ["ENG-7"], runs: [:], human: ["ENG-4"], slots: 2, questions: plan.signals.input, rows: [],
                             runbookName: { _ in nil }, now: now, status: status)
    }

    private func ship(_ n: Int) -> QueueAutopilotStatus.Running { .init(key: "ENG-\(n)", step: .ship, runbook: "Ship", position: 3, steps: 4, stepName: "Review") }

    private func record(_ p: ProjectSummary, at t: Date) -> QueueAutopilot {
        QueueAutopilot(project: p.ref.storeKey, identifier: "ENG", mode: .on, since: t, by: "human", updatedAt: t)
    }

    private func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
    private func buttons(_ v: NSView) -> [String] { ((v as? NSButton).map { [$0.title] } ?? []) + v.subviews.flatMap(buttons) }

    /// The Queue page of the project on the pilot state. The pilot is seeded in memory.
    private func page(_ d: TestAppData, _ snapshot: ProjectSnapshot, global: QueueAutopilotGlobal? = nil, items: [QueueAutopilotItem] = []) -> ProjectPage {
        d.pilot.seed(records: global == nil && items.isEmpty ? [] : [record(snapshot.summary, at: Date())], items: items, global: global)
        let page = ProjectPage(.project("ENG"), data: d, router: Router())
        _ = page.view
        page.show(plan: .queue, focus: nil, epic: nil)
        return page
    }

    func testStripAndRowsForEachState() {
        let (d, plan, snapshot) = rig()
        let until = now.addingTimeInterval(25 * 3600)
        let on = build(plan, status(.on, running: [ship(7)]))
        XCTAssertEqual(on.autopilot?.state, .on)
        XCTAssertEqual(on.autopilot?.lead(now: now, calendar: cal), "● Autopilot on")
        XCTAssertEqual(on.autopilot?.body(running: 1), "")
        XCTAssertEqual(on.next.first?.mark, .next, "on: row 1 is next")
        XCTAssertEqual(on.next.dropFirst().map(\.mark), [nil, nil], "only row 1 has the mark")
        XCTAssertEqual(on.running.first?.byAutopilot, true, "the item that autopilot runs")
        XCTAssertTrue(on.autopilot?.pins ?? false, "on: the pin buttons stay")
        XCTAssertEqual(on.autopilot?.stops, [])

        let paused = build(plan, status(.paused, by: .project, until: until))
        XCTAssertEqual(paused.autopilot?.lead(now: now, calendar: cal), "‖ Paused until Sat 09:00")
        XCTAssertEqual(paused.autopilot?.body(running: 1), "No new item starts. The 1 running step finishes.")
        XCTAssertEqual(paused.next.first?.mark, .afterPause, "paused: row 1 comes after the pause")
        XCTAssertEqual(build(plan, status(.paused, by: .project, until: until, running: [])).autopilot?.body(running: 0), "No new item starts.")

        let all = build(plan, status(.paused, by: .all, until: until))
        XCTAssertEqual(all.autopilot?.state, .allPaused)
        XCTAssertEqual(all.autopilot?.lead(now: now, calendar: cal), "‖ All paused until Sat 09:00")
        XCTAssertEqual(all.autopilot?.body(running: 1), "No new item starts in any project. The 1 running step finishes.")
        XCTAssertEqual(all.next.first?.mark, .afterPause)
        XCTAssertTrue(all.autopilot?.pins ?? false, "a pause keeps the order and the pins")

        let off = build(plan, status(.off))
        XCTAssertEqual(off.autopilot?.lead(now: now, calendar: cal), "○ Autopilot off")
        XCTAssertEqual(off.autopilot?.body(running: 1), "An item starts only when you start it. The order and the pins stay.")
        XCTAssertEqual(off.next.map(\.mark), [nil, nil, nil], "off: no mark")
        XCTAssertFalse(off.autopilot?.pins ?? true, "off: Start in place of the pin")
        XCTAssertEqual(off.next.map(\.key), on.next.map(\.key), "the order stays")

        // The page: all paused shows "Resume all" in the strip, and Start replaces the pin when autopilot is off.
        let pausedPage = page(d, snapshot, global: QueueAutopilotGlobal(pausedUntil: Date().addingTimeInterval(3600), spec: "1h", by: "human", updatedAt: Date()))
        XCTAssertTrue(buttons(pausedPage.view).contains("Resume all"), "the strip of the global pause has Resume all")
        XCTAssertTrue(texts(pausedPage.view).contains { $0.hasPrefix("All paused until") }, "the strip names the global pause")
        XCTAssertFalse(buttons(pausedPage.view).contains("Start"), "a pause keeps the pins")
        let offPage = page(d, snapshot)
        XCTAssertEqual(buttons(offPage.view).filter { $0 == "Start" }.count, off.next.count, "off: a Start button on each row of Up next")
        XCTAssertFalse(buttons(offPage.view).contains("⤒"), "off: no pin button")
        XCTAssertTrue(texts(offPage.view).contains("Autopilot off"), "the strip tells that autopilot is off")
        XCTAssertNotNil(offPage.view.descendant { $0.accessibilityLabel() == "○ Autopilot off" }, "the glyph is in the text for accessibility")
    }

    func testStoppedItemIsANeedsYouCardWithSkip() async throws {
        let (d, plan, snapshot) = rig()
        let stopped = QueueAutopilotStatus.NeedsYou(key: "ENG-2", step: .ship, reason: .mergeConflict, note: "src/app.swift")
        let asks = QueueAutopilotStatus.NeedsYou(key: "ENG-6", step: .plan, reason: nil, note: "Asks a question")
        let m = build(plan, status(.on, needsYou: [stopped, asks]))
        XCTAssertEqual(m.autopilot?.stops, [.init(key: "ENG-2", reason: .mergeConflict, step: "Ship", note: "src/app.swift")],
                       "a stopped item is a card. An item that asks is the question card.")
        XCTAssertEqual(m.needs.map(\.key), ["ENG-6"], "the question card stays")
        XCTAssertEqual(m.needs.first?.skip, true, "autopilot follows the item that asks: the card can skip it")
        XCTAssertEqual(PlanQueueModel.Autopilot.Stop.mark(.mergeConflict).word, "merge conflict")
        XCTAssertEqual(PlanQueueModel.Autopilot.Stop.mark(.decision).glyph, "◆")
        XCTAssertEqual(PlanQueueModel.Autopilot.Stop.mark(.reviewGaps).word, "review gaps")
        XCTAssertEqual(PlanQueueModel.Autopilot.Stop.mark(.accountLimit).word, "account limit")

        // The page: the card has "Open item" and "Skip item". Skip runs autopilot.skip.
        let key = snapshot.summary.ref.storeKey, now = Date()
        let opened = page(d, snapshot, items: [
            QueueAutopilotItem(key: "ENG-2", project: key, step: .ship, state: .stopped, stop: .mergeConflict, note: "src/app.swift", startedAt: now, updatedAt: now),
            QueueAutopilotItem(key: "ENG-6", project: key, step: .plan, state: .waits, note: "Asks a question", startedAt: now, updatedAt: now),
        ])
        let card = try XCTUnwrap(opened.view.descendant { ($0 as? Row)?.accessibilityLabel()?.hasPrefix("ENG-2 needs you: merge conflict") == true })
        let skip = try XCTUnwrap(card.descendant { ($0 as? NSButton)?.accessibilityLabel() == "Skip item ENG-2" } as? ActionButton)
        XCTAssertNotNil(card.descendant { ($0 as? NSButton)?.title == "Open item" }, "the card opens the item")
        XCTAssertTrue(opened.view.descendant { ($0 as? NSTextField)?.stringValue == "The slot is free while it waits." } != nil, "the text under the question card")
        final class Sent: @unchecked Sendable { var calls: [MemberCallRequest] = [] }
        let sent = Sent()
        d.actions.forward = { r in
            sent.calls.append(r)
            return AppCallResult(id: "m", status: .ok, summary: "")
        }
        skip.onClick?()
        let skipped = await Wait.until(timeout: .seconds(2)) { !sent.calls.isEmpty }
        XCTAssertTrue(skipped, "Skip item sends to the daemon")
        XCTAssertEqual(sent.calls.map(\.action), ["autopilot.skip"])
        XCTAssertEqual(sent.calls.first?.args["key"]?.string, "ENG-2")
    }

    func testLimitedAgentLine() {
        let (_, plan, _) = rig()
        let at = now.addingTimeInterval(6 * 3600)
        struct Case { var l: QueueAutopilotStatus.Limited; var mark: String; var text: String }
        let cases = [
            Case(l: .init(agent: "claude-max", resetsAt: at), mark: "■", text: "■ claude-max is at its account limit until 14:00. A new start that uses it waits for the reset."),
            Case(l: .init(agent: "codex"), mark: "■", text: "■ codex is at its account limit. A new start that uses it waits for the reset."),
            Case(l: .init(agent: "claude", resetsAt: at, why: .ahead), mark: "▲", text: "▲ claude is ahead of the pace until 14:00. A new start that uses it waits."),
            Case(l: .init(agent: "claude", resetsAt: at, why: .reserve), mark: "‖", text: "‖ claude is at your reserve until the reset at 14:00. A new start that uses it waits."),
            Case(l: .init(agent: "claude", why: .failed), mark: "?", text: "? OverSire cannot read the pace of claude. A new start that uses it waits."),
        ]
        let m = build(plan, status(.on, limited: cases.map(\.l)))
        XCTAssertEqual(m.autopilot?.limited.count, cases.count)
        for (c, line) in zip(cases, m.autopilot?.limited ?? []) {
            XCTAssertEqual(line.mark.glyph, c.mark, "\(c.l.agent): the shape tells the why")
            XCTAssertEqual(line.text(now: now, calendar: cal), c.text, c.l.agent)
        }
    }
}
