import XCTest
@testable import OverSireCore

/// The pure decisions of the Autopilot switch of each project (OVERSIRE-1099).
final class QueueAutopilotEngineTests: XCTestCase {
    /// Monday 21 December 2026, 09:20 UTC.
    private let t0 = Date(timeIntervalSince1970: 1_797_844_800)
    private let key = "plane/ocral/p1"

    private func setting(_ plans: QueueAutopilot.Plans? = nil, pausedUntil: Date? = nil, mode: QueueAutopilot.Mode = .on) -> QueueAutopilot {
        QueueAutopilot(project: key, identifier: "OVERSIRE", mode: mode, pausedUntil: pausedUntil, plans: plans, since: t0, by: "human", updatedAt: t0)
    }

    private func row(_ n: Int, spec: Bool = true, hold: String? = nil, parent: Int? = nil) -> QueueAutopilotCandidate {
        QueueAutopilotCandidate(key: "OVERSIRE-\(n)", parent: parent.map { "OVERSIRE-\($0)" }, hasSpec: spec, hold: hold, why: spec ? "critical" : "slack")
    }

    private func item(_ n: Int, step: QueueAutopilotStep = .ship, _ state: QueueAutopilotItem.State) -> QueueAutopilotItem {
        QueueAutopilotItem(key: "OVERSIRE-\(n)", project: key, step: step, state: state, startedAt: t0, updatedAt: t0)
    }

    private func input(slots: Int = 2, setting: QueueAutopilot? = nil, order: [QueueAutopilotCandidate] = [], items: [QueueAutopilotItem] = [],
                       signals: [String: QueueAutopilotSignal] = [:], scope: Set<String>? = nil, global: QueueAutopilotGlobal? = nil,
                       limited: [QueueAutopilotLimit] = [], agents: [QueueAutopilotStep: Set<String>] = [:], mayStartNow: Bool = true,
                       noSpec: QueueAutopilotNoSpec = .plan) -> QueueAutopilotInput {
        QueueAutopilotInput(setting: setting, now: t0, slots: slots, mayStartNow: mayStartNow, noSpec: noSpec, order: order, items: items, signals: signals,
                            scopeKeys: scope, global: global, limited: limited, runbookAgents: agents)
    }

    private func starts(_ actions: [QueueAutopilotAction]) -> [QueueAutopilotAction] { actions.filter { if case .start = $0 { return true }; return false } }

    func testStartsTheReadyItemsInMapOrderUpToTheSlots() {
        let rows = (1...4).map { row($0) }
        let a = QueueAutopilotEngine.decide(input(slots: 2, setting: setting(), order: rows))
        XCTAssertEqual(a, [.start(key: "OVERSIRE-1", step: .ship, why: "critical"), .start(key: "OVERSIRE-2", step: .ship, why: "critical")])
        XCTAssertEqual(QueueAutopilotEngine.decide(input(slots: 4, setting: setting(), order: rows)).count, 4)
        XCTAssertEqual(QueueAutopilotEngine.decide(input(slots: 1, setting: setting(), order: rows)), [.start(key: "OVERSIRE-1", step: .ship, why: "critical")])
        XCTAssertEqual(QueueAutopilotEngine.decide(input(slots: 2, setting: nil, order: rows)), [], "no switch: nothing starts")
    }

    func testPlansFirstOnlyAnItemWithNoSpec() {
        let a = QueueAutopilotEngine.decide(input(setting: setting(), order: [row(1, spec: false), row(2)]))
        XCTAssertEqual(a, [.start(key: "OVERSIRE-1", step: .plan, why: "slack"), .start(key: "OVERSIRE-2", step: .ship, why: "critical")])
    }

    func testHoldsAnItemWithNoSpecWhenTheProjectSaysHold() {
        let a = QueueAutopilotEngine.decide(input(slots: 1, setting: setting(), order: [row(1, spec: false), row(2)], noSpec: .hold))
        XCTAssertEqual(a, [.start(key: "OVERSIRE-2", step: .ship, why: "critical")], "the item with no spec waits, the next row starts")
    }

    func testNoStartWhilePausedOrOff() {
        let rows = (1...3).map { row($0) }
        let running = [item(1, step: .plan, .running), item(2, .running)]
        let signals: [String: QueueAutopilotSignal] = ["OVERSIRE-1": .done, "OVERSIRE-2": .codeReady]
        let paused = QueueAutopilotEngine.decide(input(setting: setting(pausedUntil: t0.addingTimeInterval(3600)), order: rows, items: running, signals: signals))
        XCTAssertEqual(paused, [.finish(key: "OVERSIRE-1")], "no start and no merge while the project is paused; Done still closes the item")
        let off = QueueAutopilotEngine.decide(input(setting: setting(mode: .off), order: rows, items: running, signals: signals))
        XCTAssertEqual(off, [.finish(key: "OVERSIRE-1")])
        let all = QueueAutopilotGlobal(pausedUntil: t0.addingTimeInterval(3600), spec: "1h", by: "human", updatedAt: t0)
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), order: rows, items: running, signals: signals, global: all)), [.finish(key: "OVERSIRE-1")])
    }

    func testApprovesAPassedPlanThenShips() {
        let a = QueueAutopilotEngine.decide(input(slots: 1, setting: setting(), order: [row(1)], items: [item(1, step: .plan, .running)], signals: ["OVERSIRE-1": .planReady]))
        XCTAssertEqual(a, [.approvePlan(key: "OVERSIRE-1")], "the item is tracked, so no second start: the app starts Ship after the approve")
    }

    func testAPlanStopsForYouWhenPlansIsReview() {
        let a = QueueAutopilotEngine.decide(input(setting: setting(.review), items: [item(1, step: .plan, .running)], signals: ["OVERSIRE-1": .planReady]))
        XCTAssertEqual(a, [.stop(key: "OVERSIRE-1", step: .plan, reason: .planReview, note: "The plan waits for your review")])
    }

    func testMergesAPassedShip() {
        let a = QueueAutopilotEngine.decide(input(setting: setting(), items: [item(1, .running)], signals: ["OVERSIRE-1": .codeReady]))
        XCTAssertEqual(a, [.merge(key: "OVERSIRE-1")])
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), items: [item(1, .running)], signals: ["OVERSIRE-1": .merged])), [.finish(key: "OVERSIRE-1")])
    }

    func testEachStopRuleStopsOnlyThatItem() {
        struct Case { var signal: QueueAutopilotSignal; var reason: QueueAutopilotStop; var step: QueueAutopilotStep = .ship; var note: String? }
        let cases = [
            Case(signal: .gate(step: "review-plan"), reason: .decision, note: "review-plan waits for your decision"),
            Case(signal: .gaps(step: "review"), reason: .reviewGaps, note: "review still finds gaps after its rounds"),
            Case(signal: .stepEnded(step: "plan", note: "the session ended"), reason: .stepEnded, note: "the session ended"),
            Case(signal: .blocked(step: "implement", note: "tests fail"), reason: .blocked, note: "tests fail"),
            Case(signal: .limited(agent: "claude-max"), reason: .accountLimit, note: "claude-max is at its account limit"),
            Case(signal: .conflict, reason: .mergeConflict, step: .merge, note: "The code conflicts with the base branch"),
        ]
        for c in cases {
            let a = QueueAutopilotEngine.decide(input(slots: 1, setting: setting(), order: [row(1), row(2)], items: [item(1, .running)],
                                                      signals: ["OVERSIRE-1": c.signal]))
            XCTAssertEqual(a, [.stop(key: "OVERSIRE-1", step: c.step, reason: c.reason, note: c.note),
                               .start(key: "OVERSIRE-2", step: .ship, why: "critical")], "\(c.signal): only that item stops, the slot goes on")
        }
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), items: [item(1, step: .plan, .running)])),
                       [.stop(key: "OVERSIRE-1", step: .plan, reason: .stepEnded, note: "The step ended with no verdict")], "no run and no review")
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), items: [item(1, .stopped)], signals: ["OVERSIRE-1": .gate(step: "review")])),
                       [], "a stopped item stays stopped")
    }

    // User decision B for Q6: a limited agent holds the new starts that use it until the reset.
    func testALimitedAgentHoldsNewStartsUntilTheReset() {
        let reset = t0.addingTimeInterval(4 * 3600 + 40 * 60)
        let agents: [QueueAutopilotStep: Set<String>] = [.ship: ["claude", "claude-max"], .plan: ["codex"]]
        let rows = [row(1), row(2, spec: false)]
        let held = QueueAutopilotEngine.decide(input(slots: 2, setting: setting(), order: rows, limited: [QueueAutopilotLimit(agent: "claude-max", resetsAt: reset)], agents: agents))
        XCTAssertEqual(held, [.start(key: "OVERSIRE-2", step: .plan, why: "slack"), .holds(step: .ship, agents: ["claude-max"], until: reset, key: "OVERSIRE-1")])
        XCTAssertEqual(QueueAutopilotEngine.decide(input(slots: 2, setting: setting(), order: rows, limited: [], agents: agents)),
                       [.start(key: "OVERSIRE-1", step: .ship, why: "critical"), .start(key: "OVERSIRE-2", step: .plan, why: "slack")])
        let unknown = QueueAutopilotEngine.decide(input(setting: setting(), order: [row(1)], limited: [QueueAutopilotLimit(agent: "claude-max")], agents: agents))
        XCTAssertEqual(unknown, [.holds(step: .ship, agents: ["claude-max"], until: nil, key: "OVERSIRE-1")], "no reset time: the hold stays until the limit board changes")
    }

    func testALimitedShipAgentHoldsThePlanApproval() {
        let reset = t0.addingTimeInterval(3600)
        let a = QueueAutopilotEngine.decide(input(setting: setting(), items: [item(1, step: .plan, .running)], signals: ["OVERSIRE-1": .planReady],
                                                 limited: [QueueAutopilotLimit(agent: "claude-max", resetsAt: reset)], agents: [.ship: ["claude-max"]]))
        XCTAssertEqual(a, [.holds(step: .ship, agents: ["claude-max"], until: reset, key: "OVERSIRE-1")], "no approve: the plan waits for the reset")
    }

    // OVERSIRE-1145: the pace holds the new starts. The hold names the item, for the pace.held row.
    func testAPaceHoldNamesTheFirstHeldItem() {
        let until = t0.addingTimeInterval(3600)
        let ahead = QueueAutopilotLimit(agent: "claude", resetsAt: until, why: .ahead, account: "claude-0a1b", harness: "claude", window: "five_hour")
        let agents: [QueueAutopilotStep: Set<String>] = [.ship: ["claude"]]
        let a = QueueAutopilotEngine.decide(input(setting: setting(), order: [row(1), row(2)], limited: [ahead], agents: agents))
        XCTAssertEqual(a, [.holds(step: .ship, agents: ["claude"], until: until, key: "OVERSIRE-1")], "two candidates: the hold names the first, and no start goes")
        let b = QueueAutopilotEngine.decide(input(setting: setting(), order: [row(2)], items: [item(1, step: .plan, .running)], signals: ["OVERSIRE-1": .planReady],
                                                  limited: [ahead], agents: agents))
        XCTAssertEqual(b, [.holds(step: .ship, agents: ["claude"], until: until, key: "OVERSIRE-1")], "a held plan approval names its item")
    }

    func testWorkThatRunsGoesOnWhenThePaceHolds() {
        let until = t0.addingTimeInterval(3600)
        let ahead = QueueAutopilotLimit(agent: "claude", resetsAt: until, why: .ahead)
        let a = QueueAutopilotEngine.decide(input(slots: 1, setting: setting(), order: [row(2)], items: [item(1, .running)], signals: ["OVERSIRE-1": .running],
                                                  limited: [ahead], agents: [.ship: ["claude"]]))
        XCTAssertEqual(a, [.holds(step: .ship, agents: ["claude"], until: until, key: "OVERSIRE-2")], "the running item keeps its slot: no stop, no back, and no new start")
    }

    func testGlobalPauseHoldsEachProjectAndKeepsTheSwitch() {
        let until = t0.addingTimeInterval(3600)
        let g = QueueAutopilotGlobal(pausedUntil: until, spec: "1h", by: "human", updatedAt: t0)
        let s = setting()
        XCTAssertEqual(s.phase(at: t0, global: g), .paused(until: until, all: true))
        let a = QueueAutopilotEngine.decide(input(setting: s, order: [row(1)], items: [item(2, .running)], signals: ["OVERSIRE-2": .codeReady], global: g))
        XCTAssertEqual(a, [], "no start, no merge")
        XCTAssertEqual(s.phase(at: until.addingTimeInterval(1), global: g), .on, "the mode stayed on: autopilot comes back by itself")
        XCTAssertEqual(s.mode, .on, "no write to the project record")
        XCTAssertFalse(a.contains { if case .turnOff = $0 { return true }; return false })
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: s, order: [row(1)], global: QueueAutopilotGlobal(updatedAt: t0))), [.start(key: "OVERSIRE-1", step: .ship, why: "critical")],
                       "a clear global record holds nothing")
    }

    func testTheLaterPauseHolds() {
        let s = setting(pausedUntil: t0.addingTimeInterval(2 * 3600 + 40 * 60))   // 12:00
        let sooner = QueueAutopilotGlobal(pausedUntil: t0.addingTimeInterval(40 * 60), spec: "until 10:00", by: "human", updatedAt: t0)
        XCTAssertEqual(s.phase(at: t0, global: sooner), .paused(until: t0.addingTimeInterval(2 * 3600 + 40 * 60), all: false), "the project pause ends later")
        let later = QueueAutopilotGlobal(pausedUntil: t0.addingTimeInterval(4 * 3600 + 40 * 60), spec: "until 14:00", by: "human", updatedAt: t0)
        XCTAssertEqual(s.phase(at: t0, global: later), .paused(until: t0.addingTimeInterval(4 * 3600 + 40 * 60), all: true), "the global pause ends later")
    }

    func testGlobalPauseLeavesAnOffProjectOff() {
        let g = QueueAutopilotGlobal(pausedUntil: t0.addingTimeInterval(3600), spec: "1h", by: "human", updatedAt: t0)
        XCTAssertEqual(setting(mode: .off).phase(at: t0, global: g), .off)
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(mode: .off), order: [row(1)], global: g)), [])
    }

    func testAQuestionFreesTheSlot() {
        let a = QueueAutopilotEngine.decide(input(slots: 1, setting: setting(), order: [row(2)], items: [item(1, .running)], signals: ["OVERSIRE-1": .asks]))
        XCTAssertEqual(a, [.waits(key: "OVERSIRE-1"), .start(key: "OVERSIRE-2", step: .ship, why: "critical")])
        let back = QueueAutopilotEngine.decide(input(slots: 1, setting: setting(), items: [item(1, .waits)], signals: ["OVERSIRE-1": .running]))
        XCTAssertEqual(back, [.back(key: "OVERSIRE-1")], "the answer came: the item runs again and keeps the slot")
    }

    func testAStoppedItemComesBackWhenItRunsAgain() {
        let a = QueueAutopilotEngine.decide(input(setting: setting(), items: [item(1, .stopped)], signals: ["OVERSIRE-1": .running]))
        XCTAssertEqual(a, [.back(key: "OVERSIRE-1")])
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), items: [item(1, .stopped)], signals: ["OVERSIRE-1": .done])), [.finish(key: "OVERSIRE-1")])
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), items: [item(1, .stopped)])), [], "a stopped item waits for you")
    }

    func testSkipsTrackedItemsAndTheSubItemsOfATrackedPlan() {
        // 1 runs its plan; 2 is its sub-item; 3 is skipped; 4 has a hold; 5 is out of the scope; 6 is free.
        let rows = [row(1), row(2, parent: 1), row(3), row(4, hold: "waits on OVERSIRE-9"), row(5), row(6)]
        let items = [item(1, step: .plan, .running), item(3, .skipped)]
        let scope: Set<String> = ["OVERSIRE-1", "OVERSIRE-2", "OVERSIRE-3", "OVERSIRE-4", "OVERSIRE-6"]
        let a = QueueAutopilotEngine.decide(input(slots: 4, setting: setting(), order: rows, items: items, scope: scope))
        XCTAssertEqual(starts(a), [.start(key: "OVERSIRE-6", step: .ship, why: "critical")])
        let merged = QueueAutopilotEngine.decide(input(slots: 4, setting: setting(), order: rows, items: [item(1, step: .plan, .merged)], scope: scope))
        XCTAssertEqual(starts(merged).map { if case .start(let k, _, _) = $0 { return k }; return "" }, ["OVERSIRE-2", "OVERSIRE-3", "OVERSIRE-6"], "a finished plan frees its sub-item; a merged record is no longer tracked")
    }

    func testScopeDoneTurnsItOff() {
        let scope: Set<String> = ["OVERSIRE-1"]
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), order: [row(2)], scope: scope)), [.turnOff(reason: "scope-done")])
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), order: [row(1)], scope: scope)), [.start(key: "OVERSIRE-1", step: .ship, why: "critical")],
                       "the scope still has a candidate")
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), order: [row(2)], items: [item(1, .stopped)], scope: scope)), [], "a stopped item of the scope waits for you")
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), order: [row(2), row(1, hold: "session runs")], scope: scope)), [], "a held row of the scope is still a candidate")
        let all = QueueAutopilotEngine.decide(input(setting: setting(), order: [row(2)]))
        XCTAssertEqual(starts(all).count, 1, "the whole project starts")
        XCTAssertFalse(all.contains { if case .turnOff = $0 { return true }; return false }, "the whole project stays on")
        let g = QueueAutopilotGlobal(pausedUntil: t0.addingTimeInterval(3600), spec: "1h", by: "human", updatedAt: t0)
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), order: [row(2)], scope: scope, global: g)), [], "a global pause keeps the switch")
    }

    func testMayStartNowFalseStartsNothing() {
        let a = QueueAutopilotEngine.decide(input(setting: setting(), order: [row(1), row(2)], mayStartNow: false))
        XCTAssertEqual(a, [])
        let scope: Set<String> = ["OVERSIRE-1"]
        XCTAssertEqual(QueueAutopilotEngine.decide(input(setting: setting(), order: [row(2)], scope: scope, mayStartNow: false)), [.turnOff(reason: "scope-done")],
                       "the scope check needs no start rule")
    }

    // MARK: Signal

    private var ref: ProjectRef { ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE") }

    private func run(_ state: RunbookRun.State, step: String = "plan", last: StepRun.State? = nil, reason: String? = nil, note: String? = nil) -> RunbookRun {
        let book = Runbook(id: "plan", name: "Plan", steps: [
            RunbookStep(id: "plan", name: "Plan", agent: "claude-max", prompt: "p"),
            RunbookStep(id: "review-plan", name: "Review Plan", agent: "claude", prompt: "p", review: .init(fix: "plan-fixes")),
        ])
        let steps = last.map { [StepRun(step: step, state: $0, note: note)] } ?? []
        return RunbookRun(id: "rb1", item: ItemRef(project: ref, id: "i1", key: "OVERSIRE-1", url: URL(string: "https://app.plane.so/ocral/browse/OVERSIRE-1/")!),
                          machine: "mba", runtime: "orca", repo: "/w", runbook: book, agents: [:], state: state, reason: reason, current: step, steps: steps,
                          started: t0, updated: t0)
    }

    private func review(_ kind: ReviewKind, _ state: ReviewState) -> ReviewSummary {
        ReviewSummary(key: "OVERSIRE-1", kind: kind, machine: "mba", state: state, root: "/w", updatedAt: t0)
    }

    func testSignalMapsRunsAndReviews() {
        typealias S = QueueAutopilotSignal
        typealias E = QueueAutopilotEngine
        struct Case { var run: RunbookRun?; var plan: ReviewSummary?; var code: ReviewSummary?; var limited = false; var done = false; var want: S }
        let cases = [
            Case(run: nil, plan: nil, code: nil, want: .none),
            Case(run: nil, plan: nil, code: nil, done: true, want: .done),
            Case(run: run(.running), plan: nil, code: nil, want: .running),
            Case(run: run(.running, last: .working), plan: nil, code: nil, want: .running),
            Case(run: run(.running, last: .asks), plan: nil, code: nil, want: .asks),
            Case(run: run(.gate), plan: nil, code: nil, want: .gate(step: "plan")),
            Case(run: run(.paused, last: .gaps), plan: nil, code: nil, want: .gaps(step: "plan")),
            Case(run: run(.paused, last: .blocked, note: "tests fail"), plan: nil, code: nil, want: .blocked(step: "plan", note: "tests fail")),
            Case(run: run(.paused, last: .ended, reason: "the session ended"), plan: nil, code: nil, want: .stepEnded(step: "plan", note: "the session ended")),
            Case(run: run(.paused, last: .failed), plan: nil, code: nil, want: .stepEnded(step: "plan", note: nil)),
            Case(run: run(.paused, last: .waits), plan: nil, code: nil, want: .running),
            Case(run: run(.paused), plan: nil, code: nil, want: .running),
            Case(run: run(.running, step: "review-plan"), plan: nil, code: nil, limited: true, want: .limited(agent: "claude")),
            Case(run: nil, plan: nil, code: nil, limited: true, want: .limited(agent: nil)),
            Case(run: run(.done), plan: review(.plan, .ready), code: nil, want: .planReady),
            Case(run: run(.running), plan: review(.plan, .ready), code: nil, want: .running),
            Case(run: nil, plan: nil, code: review(.code, .ready), want: .codeReady),
            Case(run: nil, plan: nil, code: review(.code, .conflict), want: .conflict),
            Case(run: nil, plan: nil, code: review(.code, .merged), want: .merged),
            Case(run: nil, plan: nil, code: review(.code, .waiting), want: .none),
            Case(run: nil, plan: review(.plan, .ready), code: review(.code, .ready), want: .planReady),
            Case(run: run(.failed), plan: nil, code: review(.code, .ready), want: .codeReady),
            Case(run: run(.stopped), plan: nil, code: review(.code, .merged), want: .merged),
            Case(run: run(.running), plan: review(.plan, .ready), code: nil, done: true, want: .done),
        ]
        for c in cases {
            XCTAssertEqual(E.signal(run: c.run, plan: c.plan, code: c.code, limited: c.limited, done: c.done), c.want, "\(c.want)")
        }
    }

    // MARK: Phase

    func testPhase() {
        let until = t0.addingTimeInterval(3600)
        XCTAssertEqual(setting().phase(at: t0), .on)
        XCTAssertEqual(setting(pausedUntil: until).phase(at: t0), .paused(until: until, all: false), "paused before the time")
        XCTAssertEqual(setting(pausedUntil: until).phase(at: until), .on, "on at the time")
        XCTAssertEqual(setting(pausedUntil: until).phase(at: until.addingTimeInterval(60)), .on, "on after the time")
        XCTAssertEqual(setting(mode: .off).phase(at: t0), .off)
        XCTAssertEqual(setting(pausedUntil: until, mode: .off).phase(at: t0), .off, "an off project with an old pause is off")
        let g = QueueAutopilotGlobal(pausedUntil: until, spec: "1h", by: "human", updatedAt: t0)
        XCTAssertEqual(setting().phase(at: t0, global: g), .paused(until: until, all: true))
        XCTAssertEqual(setting().phase(at: until.addingTimeInterval(1), global: g), .on, "the global pause ended")
        XCTAssertEqual(setting(pausedUntil: until).phase(at: t0, global: g), .paused(until: until, all: true), "the same end: the global pause names the cause")
        XCTAssertEqual(setting().phase(at: t0, global: QueueAutopilotGlobal(pausedUntil: t0.addingTimeInterval(-60), spec: "1h", by: "human", updatedAt: t0)), .on, "a past global pause holds nothing")
    }
}

/// The pause specs of the header menu and of the CLI (OVERSIRE-1099).
final class QueueAutopilotPauseTests: XCTestCase {
    func testSpecs() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        // Friday 18 December 2026, 15:45 UTC.
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 15, minute: 45)))
        XCTAssertEqual(cal.component(.weekday, from: now), 6)
        func at(_ d: Int, _ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
        typealias P = QueueAutopilotPause
        XCTAssertEqual(try P.until("1h", now: now, calendar: cal), at(18, 16, 45))
        XCTAssertEqual(try P.until("4h", now: now, calendar: cal), at(18, 19, 45))
        XCTAssertEqual(try P.until("72h", now: now, calendar: cal), at(21, 15, 45))
        XCTAssertEqual(try P.until("1d", now: now, calendar: cal), at(19, 15, 45), "Saturday")
        XCTAssertEqual(try P.until("7d", now: now, calendar: cal), at(25, 15, 45))
        XCTAssertEqual(try P.until("until 09:00", now: now, calendar: cal), at(19, 9, 0), "the next such time after now")
        XCTAssertEqual(try P.until("until 9:00", now: now, calendar: cal), at(19, 9, 0), "one digit of the hour")
        XCTAssertEqual(try P.until("until 16:00", now: now, calendar: cal), at(18, 16, 0), "later today")
        XCTAssertEqual(try P.until("until tomorrow", now: now, calendar: cal), at(19, 9, 0))
        XCTAssertEqual(try P.until("until sat", now: now, calendar: cal), at(19, 9, 0))
        XCTAssertEqual(try P.until("until mon", now: now, calendar: cal), at(21, 9, 0), "Monday")
        XCTAssertEqual(try P.until("until fri", now: now, calendar: cal), at(25, 9, 0), "today 09:00 passed: next Friday")
        XCTAssertEqual(try P.until(" Until Sun ", now: now, calendar: cal), at(20, 9, 0), "the case and the spaces do not matter")
        for bad in ["0h", "73h", "8d", "0d", "until 25:00", "until 24:00", "until 9:60", "until someday", "until", "", "1w"] {
            XCTAssertThrowsError(try P.until(bad, now: now, calendar: cal), bad) { e in XCTAssertTrue(e is P.BadSpec, bad) }
        }
        XCTAssertEqual(P.menu.map(\.spec), ["1h", "4h", "until tomorrow", "1d", "until mon"])
        for m in P.menu { XCTAssertNoThrow(try P.until(m.spec, now: now, calendar: cal), m.spec) }
        XCTAssertEqual(P.BadSpec().localizedDescription, "Give 1h to 72h, 1d to 7d, until HH:MM, until tomorrow, or until mon to sun.")
    }
}
