import OverSireCore
import XCTest
@testable import OverSireApp

/// The text of the run page from the fixtures conduct-run/held and conduct-run/parked, and the pace of GLM Coding Max.
final class ConductRunViewTests: XCTestCase {
    private let iso = ISO8601DateFormatter()
    /// 22:10 in the zone of the boards.
    private var heldAt: Date { iso.date(from: "2026-12-21T21:10:00Z")! }
    /// 00:20 the day after.
    private var parkedAt: Date { iso.date(from: "2026-12-21T23:20:00Z")! }
    private var back: Date { iso.date(from: "2026-12-21T22:12:00Z")! }
    private var reset: Date { iso.date(from: "2026-12-22T00:23:00Z")! }

    /// Berlin, the zone of the boards, so that a time in a text does not depend on the zone of the machine that runs the tests.
    private static let berlin: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()

    private func held() throws -> ConductRun { try verifyFixture(ConductRun.self, "conduct-run", "held") }

    private func view(_ run: ConductRun, pace: [PaceState] = [], now: Date, parentTitle: @escaping (String) -> String? = { _ in nil }) -> ConductRunView {
        ConductRunView(run: run, pace: pace, now: now, calendar: Self.berlin, parentTitle: parentTitle)
    }

    /// The pace of the account of the run: the 5 h window sets the state. The defined id is the account of the record.
    private func glm(_ state: PaceLevel, used: Double, until: Date?) -> PaceState {
        let window = PaceWindow(ref: "five_hour", minutes: 300, used: used, line: 29, reserve: 20, headroom: 100 - 20 - used, state: state,
                                resetsAt: reset, until: until)
        return PaceState(account: "opencode-9c4e7a1b3d5f2ad8", harness: "opencode", plan: "GLM Coding Max", defined: "opencode:glm", machines: ["mbp"],
                         state: state, worst: "five_hour", line: 29, used: used, headroom: 100 - 29 - used, until: until, wakeAt: until,
                         reserve: PaceReserve(fiveHour: 20, week: 10, month: 10), windows: [window])
    }

    func testHeldStrip() throws {
        let v = view(try held(), pace: [glm(.ahead, used: 45, until: back)], now: heldAt)
        let s = try XCTUnwrap(v.strip)
        XCTAssertEqual(s.mark, "▲")
        XCTAssertEqual(s.title, "Ahead of pace")
        XCTAssertEqual(s.body, "GLM Coding Max is at 45% of its 5 h window at 22:10. The pace line is at 29%. No new worker starts. Running work goes on.")
        XCTAssertEqual(s.next, "Back on pace about 23:12 · reset 01:23")
        XCTAssertTrue(v.canPause)
        XCTAssertFalse(v.canResume)
        XCTAssertTrue(v.canStop)
        XCTAssertNil(v.reserveLine)
        // On pace, or with no pace row for the account: no strip.
        XCTAssertNil(view(try held(), pace: [glm(.onPace, used: 20, until: nil)], now: heldAt).strip)
        XCTAssertNil(view(try held(), now: heldAt).strip)
    }

    func testParkedStripAndResume() throws {
        var parked = try verifyFixture(ConductRun.self, "conduct-run", "parked")
        let pace = [glm(.atReserve, used: 80, until: reset)]
        let running = view(parked, pace: pace, now: parkedAt)
        XCTAssertEqual(running.strip?.mark, "‖")
        XCTAssertEqual(running.strip?.title, "At your reserve")
        XCTAssertEqual(running.strip?.body, "GLM Coding Max is at 80% at 00:20. That is your reserve. Workers park at their next safe point. They use no tokens while parked.")
        XCTAssertEqual(running.strip?.next, "Wake at the reset, 01:23 · in 63 min")
        XCTAssertEqual(running.reserveLine, "20% of the 5 h window stays free for you and your other workflows.")
        XCTAssertEqual(running.workers.map { "\($0.mark) \($0.ticket) \($0.step) \($0.state)" },
                       ["◐ OVERSIRE-1081 implement parks next", "‖ OVERSIRE-1068 implement parked", "‖ OVERSIRE-1091 tests parked"])
        XCTAssertEqual(running.slotsLine, "1 running · 2 parked · max 4")
        XCTAssertEqual(running.slotRows, ["slot 4 · free · no start until the reset · next is 1098"])
        XCTAssertTrue(running.canPause, "a running run pauses")
        XCTAssertFalse(running.canResume)
        // The board shows Resume run: the run is paused. A pause holds before the pace, as in `conduct next`.
        parked.state = .paused
        parked.reason = "Paused by you."
        let paused = view(parked, pace: pace, now: parkedAt)
        XCTAssertEqual(paused.strip?.title, "At your reserve", "the pace wins over the pause")
        XCTAssertTrue(paused.canResume)
        XCTAssertFalse(paused.canPause)
        XCTAssertTrue(paused.canStop)
        XCTAssertEqual(paused.needs, ["The run is paused. Paused by you."])
        XCTAssertEqual(paused.slotRows, ["slot 4 · free · no start while the run is paused · next is 1098"])
        XCTAssertEqual(paused.next.map(\.held), ["paused", "paused"])
    }

    func testTreeRowsHaveWords() throws {
        let run = try held()
        let v = view(run, now: heldAt) { "Parent \($0)" }
        XCTAssertEqual(v.tree.filter { $0.depth == 0 }.map(\.key), ["OVERSIRE-1064", "OVERSIRE-1090", "OVERSIRE-1078", "OVERSIRE-1097", "OVERSIRE-1074"])
        XCTAssertTrue(v.tree.filter { $0.depth == 0 }.allSatisfy { $0.title == "Parent \($0.key)" }, "the parent title comes from the lookup")
        let marks: Set<String> = ["✓", "●", "‖", "◐", "○", "▲"]
        let words = ["merged", "skipped", "working", "parked", "worker", "parks next", "waits", "ready", "starting", "blocked", "reported"]
        for row in v.tree {
            XCTAssertTrue(marks.contains(row.mark), row.mark)
            XCTAssertTrue(words.contains { row.tail.contains($0) }, "the tail of \(row.key) says the state: \(row.tail)")
        }
        XCTAssertEqual(v.tree.filter { $0.depth == 1 }.map { "\($0.key) \($0.mark) \($0.tail)" }, [
            "OVERSIRE-1068 ● · worker", "OVERSIRE-1069 ○ · waits 1068", "OVERSIRE-1091 ● · worker", "OVERSIRE-1081 ● · worker",
            "OVERSIRE-1082 ○ · ready", "OVERSIRE-1098 ○ · ready", "OVERSIRE-1077 ✓ · merged",
        ])
        XCTAssertEqual(v.tree[0].tail, "0 of 2 merged · 1 working")
        XCTAssertEqual(v.tree[3].tail, "0 of 1 merged · 1 working")
        XCTAssertEqual(v.tree[8].tail, "0 of 1 merged")
        XCTAssertEqual(v.tree[10].tail, "1 of 1 merged")
        XCTAssertEqual(v.scopeLine, "1 of 7 merged")
    }

    func testWorkersAndSlots() throws {
        let run = try held()
        let v = view(run, pace: [glm(.ahead, used: 45, until: back)], now: heldAt)
        XCTAssertEqual(v.workers.map { "\($0.mark) \($0.ticket) \($0.step) \($0.state)" },
                       ["● OVERSIRE-1068 implement working", "● OVERSIRE-1091 implement working", "● OVERSIRE-1081 implement working"])
        XCTAssertEqual(v.workers.map(\.tokens), [338_800, 234_500, 423_700].map(UsageFormat.tokens))
        XCTAssertEqual(v.workers.map(\.time), ["52m", "18m", "50m"])
        XCTAssertEqual(v.workers.first?.account, "GLM …2ad8")
        XCTAssertEqual(v.slotRows, ["slot 4 · start held by the pace · next is 1082"])
        XCTAssertEqual(v.slotsLine, "3 running · max 4 · pace allows 3")
        XCTAssertEqual(v.next.map { "\($0.rank) \($0.key) \($0.repos.joined(separator: ",")) \($0.held ?? "-")" },
                       ["1 OVERSIRE-1082 oversire pace", "2 OVERSIRE-1098 oversire,cli,cloud pace"])

        // The same run with the account on pace: the free slot starts the next ticket, the one after waits for a slot.
        let open = view(run, pace: [glm(.onPace, used: 20, until: nil)], now: heldAt)
        XCTAssertEqual(open.slotRows, ["slot 4 · free · next is 1082"])
        XCTAssertEqual(open.slotsLine, "3 running · max 4")
        XCTAssertEqual(open.next.map(\.held), [nil, "slots"] as [String?])
    }

    func testUpNextAndTokens() throws {
        let run = try held()
        let v = view(run, pace: [glm(.ahead, used: 45, until: back)], now: heldAt)
        XCTAssertEqual(v.waitLine, "2 ready · 1 waits on a blocker. They join when their last blocker merges.")
        XCTAssertEqual(v.tokensLine, "2.2M in + out, no cache reads · 0% conductor · 100% 4 workers · all on GLM Coding Max")
        XCTAssertEqual(view(run, now: heldAt).tokensLine, "2.2M in + out, no cache reads · 0% conductor · 100% 4 workers · all on opencode:glm")
        XCTAssertEqual(v.gateLines, [
            "Worker · localized tests · 412 passed, 0 failed",
            "Merge · gate 2 runs the suites that a merge touches",
            "Finish · full suites, then a local merge to main · waits for 6 of 7",
        ])
        XCTAssertEqual(v.needs, [])
        XCTAssertEqual(v.head, "Critical path, agent tabs and autopilot · run started Mon 21:10 · conductor opencode glm-5.4 on mbp")
    }

    func testLogNewestFirst() throws {
        let v = view(try held(), now: heldAt)
        XCTAssertEqual(v.log.count, ConductRunView.logRows, "the newest 8 of the 9 lines")
        XCTAssertEqual(Array(v.log.prefix(2)), [
            "22:10 Pace ahead: GLM Coding Max is at 45% of its 5 h window. The start of 1098 is held; back on pace about 23:12.",
            "22:04 1081: tests passed (localized), 18 tests.",
        ])
    }

    func testNeedsGateAndSteps() throws {
        var run = try held()
        run.state = .waiting
        run.reason = "Gate 3 failed. Fix the run branch, then run conduct finish again."
        run.finish = ConductFinish(at: heldAt, gate: ConductGate(gate: 3, state: "failed", at: heldAt, runs: [ConductGateRun(repo: "oversire", dir: "/w", state: "failed", passed: 10, failed: 2)]))
        run.tickets?[3].state = .blocked
        run.tickets?[3].note = "The tracker refused the key."
        run.tickets?[1].note = "Parked before its tests."
        let v = view(run, now: heldAt)
        XCTAssertEqual(v.needs, ["The run waits for you. Gate 3 failed. Fix the run branch, then run conduct finish again.", "OVERSIRE-1069 is blocked: The tracker refused the key."])
        XCTAssertEqual(v.gateLines.last, "Finish · gate 3 failed · 12 tests")
        XCTAssertEqual(v.strip?.title, "Needs you")
        XCTAssertEqual(v.strip?.body, run.reason)
        XCTAssertEqual(v.workers.map(\.step), ["implement", "tests", "implement"])
        XCTAssertEqual(v.tree.first { $0.key == "OVERSIRE-1069" }?.tail, "· blocked: The tracker refused the key.")
        XCTAssertFalse(v.canPause)
        XCTAssertFalse(v.canResume)
        XCTAssertTrue(v.canStop, "a run that waits can stop")
    }
}
