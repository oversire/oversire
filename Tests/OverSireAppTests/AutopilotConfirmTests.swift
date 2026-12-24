import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The sheet that asks you to turn autopilot on for an agent (OVERSIRE-1100).
@MainActor
final class AutopilotConfirmTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private var car: ProjectSummary {
        ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p3", key: "CAR"), identifier: "CAR", title: "Carromator",
                       url: "", closed: false)
    }

    /// 5 rows of the order, `more` more ready items, and `later` that wait for a blocker.
    private func preview(slots: Int = 2, more: Int = 6, later: Int = 23, plans: QueueAutopilot.Plans? = .auto, paused: Date? = nil) -> QueueAutopilotPreview {
        let rows = (1...5).map { n in
            QueueAutopilotPreview.Row(key: "OVERSIRE-110\(n)", critical: n == 1 ? true : nil, slack: n == 2 ? 2 : nil, unblocks: n == 1 ? 3 : nil,
                                      run: n == 5 ? .planShip : .ship, place: ".wt/oversire-110\(n)")
        }
        return QueueAutopilotPreview(project: "CAR", name: "Carromator", slots: slots, plans: plans, order: rows, moreReady: more, later: later,
                                     runbooks: .init(plan: .init(id: "plan", name: "Plan", steps: 4), ship: .init(id: "ship", name: "Ship", steps: 3)),
                                     merge: .init(mode: .local, method: "rebase", base: "main"),
                                     stops: ["A decision at a gate", "A failed test"], allPausedUntil: paused, forecastEnd: "2027-01-08")
    }

    /// The daemon puts the ask in the switch record (OVERSIRE-1273). The app shows one sheet and sends your answer.
    func testAnAskShowsOneSheetAndSendsTheAnswer() async throws {
        let r = AutopilotTestRig()
        defer { r.end() }
        var sheets: [AutopilotConfirm.Content] = [], answers: [(Bool, Bool) -> Void] = []
        let asks = AutopilotAsks(data: { r.d })
        asks.present = { sheets.append($0); answers.append($1) }
        func ask(_ state: QueueAutopilotStatus.Ask.State, after: TimeInterval) {
            var rec = r.record(r.over, mode: .off, at: r.sunday)
            rec.ask = QueueAutopilot.Ask(agent: "claude s1", at: r.sunday.addingTimeInterval(after), state: state, slots: 2)
            r.d.pilot.seed(records: [rec])
            asks.show()
        }
        ask(.waits, after: 0)
        ask(.waits, after: 0)
        XCTAssertEqual(sheets.map(\.title), ["Turn on autopilot for OverSire?"], "one sheet for one ask")
        ask(.declined, after: 30)
        ask(.waits, after: 60)
        XCTAssertEqual(sheets.count, 2, "a new ask shows a new sheet")
        guard answers.count == 2 else { return }
        answers[0](true, false)
        _ = await r.sent(1)
        answers[0](true, true)
        _ = await r.sent(2)
        answers[1](false, true)
        let sent = await r.sent(3)
        XCTAssertEqual(sent.map(\.action), Array(repeating: "autopilot.answer", count: 3))
        XCTAssertEqual(sent.map { $0.args["answer"]?.string }, ["yes", "always", "no"])
    }

    func testContentLines() {
        let c = AutopilotConfirm.content(car, agent: "claude s1", preview: preview(), calendar: utc)
        XCTAssertEqual(c.project, "CAR")
        XCTAssertEqual(c.title, "Turn on autopilot for Carromator?")
        XCTAssertEqual(c.from, "The Claude session in Carromator asks for it.")
        XCTAssertEqual(c.lines, ["2 slots · 11 ready items now, 34 in all", "Plan, then Ship · merges to main (local)",
                                 "Plans that pass their review go on to Ship", "No push · you can pause it or turn it off at any time"])
        XCTAssertEqual(c.check, "Let agents turn on autopilot for this project with no question")
        XCTAssertEqual(c.preview, ["2 slots, in the map order", "1. OVERSIRE-1101 · ship · critical · unblocks 3", "2. OVERSIRE-1102 · ship · 2 days of slack",
                                   "3. OVERSIRE-1103 · ship · pinned", "4. OVERSIRE-1104 · ship · pinned", "5. OVERSIRE-1105 · plan, then ship · pinned",
                                   "… and 6 more ready items now", "… and 23 more when their blockers merge", "Runbooks: Plan (4 steps), Ship (3 steps)",
                                   "Merges to main (rebase), on the home", "Stops an item for: A decision at a gate; A failed test", "The order ends 2027-01-08"])
        let review = AutopilotConfirm.content(car, agent: "codex s1", preview: preview(slots: 1, more: 0, later: 0, plans: .review), calendar: utc)
        XCTAssertEqual(review.lines, ["1 slot · 5 ready items now, 5 in all", "Plan, then Ship · merges to main (local)", "Plans stop for you",
                                      "No push · you can pause it or turn it off at any time"])
        XCTAssertEqual(review.from, "The Codex session in Carromator asks for it.")
        XCTAssertEqual(review.preview.filter { $0.hasPrefix("…") }, [], "nothing more to list")
    }

    func testContentTellsTheGlobalPause() {
        // Tuesday 22 December 2026, 09:00 UTC.
        let until = Date(timeIntervalSince1970: 1_797_930_000)
        XCTAssertEqual(AutopilotConfirm.dayTime(until, calendar: utc), "Tue 09:00")
        let c = AutopilotConfirm.content(car, agent: "claude s1", preview: preview(paused: until), calendar: utc)
        XCTAssertEqual(c.lines.last, "All projects are paused until Tue 09:00. Autopilot starts then.")
        XCTAssertEqual(c.lines.count, 5, "the pause adds one line")
        XCTAssertEqual(AutopilotConfirm.content(car, agent: "claude s1", preview: preview(), calendar: utc).lines.count, 4)
    }

    /// The name of the project is its title, else its identifier.
    func testContentFallsBackToTheIdentifier() {
        let bare = ProjectSummary(ref: car.ref, identifier: "CAR", title: "", url: "", closed: false)
        XCTAssertEqual(AutopilotConfirm.content(bare, agent: "assistant", preview: preview()).title, "Turn on autopilot for CAR?")
        XCTAssertEqual(AutopilotConfirm.content(bare, agent: "assistant", preview: preview()).from, "The Assistant session in CAR asks for it.")
    }

    /// The dry run opens behind a disclosure. The accessory view grows with it and lays the sheet out again.
    func testAccessoryGrowsWithTheDryRun() {
        let c = AutopilotConfirm.content(car, agent: "claude s1", preview: preview(), calendar: utc)
        let (view, dry) = AutopilotConfirm.accessory(c)
        XCTAssertEqual(view.frame.width, 380)
        let closed = view.frame.height
        XCTAssertFalse(dry.isOpen)
        var laid = 0
        dry.relayout = { laid += 1 }
        dry.toggle()
        XCTAssertTrue(dry.isOpen)
        XCTAssertGreaterThan(view.frame.height, closed)
        XCTAssertEqual(laid, 1)
        dry.toggle()
        XCTAssertFalse(dry.isOpen)
        XCTAssertEqual(view.frame.height, closed)
        XCTAssertEqual(laid, 2)
    }
}
