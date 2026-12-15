import OverSireCore
import XCTest
@testable import OverSireApp

final class TimeFiguresTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private typealias F = TimeFigures

    private func row(_ kind: OverSireCore.Event.Kind, _ payload: [String: JSONValue]) -> OverSireCore.Event {
        let d = EventDraft(id: "e1", at: t0, kind: kind, item: "ENG-1", machine: "mba", session: "s1", actorType: .agent, actor: "claude", via: "daemon",
                           summary: kind.rawValue, payload: payload)
        return OverSireCore.Event(seq: 1, seenAt: t0, draft: d)
    }

    private func time(_ m: Int, _ p: Int, _ r: Int, _ y: Int, _ t: Int) -> JSONValue {
        .object(["model": .int(m), "machine": .int(p), "remote": .int(r), "you": .int(y), "tool": .int(t)])
    }

    private func span(_ id: String, _ kind: AgentSpanKind, _ from: TimeInterval, _ to: TimeInterval, parent: String? = nil, turn: Int? = 1,
                      subagent: String? = nil, waitsOn: String? = nil) -> AgentSpan {
        AgentSpan(id: id, start: t0.addingTimeInterval(from), end: t0.addingTimeInterval(to), machine: "mini", harness: "claude", session: "s1",
                  kind: kind, source: "transcript", subagent: subagent, turn: turn, parent: parent, waitsOn: waitsOn)
    }

    func testMarkOfTurnEnded() throws {
        let m = try XCTUnwrap(F.mark(row(.turnEnded, ["durationSec": .int(1082), "time": time(120_000, 414_000, 528_000, 0, 20000)])))
        XCTAssertEqual(m.text, "18m 02s · Remote 8m 48s")
        let end = Int(t0.timeIntervalSince1970 * 1000)
        XCTAssertEqual(m.focus, "time-turn:\(end - 1_082_000)-\(end)")
        XCTAssertEqual(F.window(m.focus), DateInterval(start: t0.addingTimeInterval(-1082), end: t0))
        XCTAssertEqual(m.spoken, "agent time 18 minutes 2 seconds: remote 8 minutes 48 seconds, machine 6 minutes 54 seconds, model 2 minutes, tools 20 seconds")
    }

    func testMarkOfWaitEnded() throws {
        let m = try XCTUnwrap(F.mark(row(.waitEnded, ["waitedSec": .int(250)])))
        XCTAssertEqual(m.text, "You 4m 10s")
        XCTAssertEqual(m.split.you, 250_000)
        XCTAssertEqual(F.window(m.focus)?.start, t0.addingTimeInterval(-250))
    }

    func testMarkOfSessionEnded() {
        XCTAssertEqual(F.mark(row(.sessionEnded, ["time": time(1000, 0, 0, 0, 0)]))?.text, "1s · Model 1s")
        XCTAssertNotNil(F.mark(row(.subagentEnded, ["time": time(0, 0, 0, 5000, 0)])))
    }

    func testNoMarkWithNoTime() {
        XCTAssertNil(F.mark(row(.turnEnded, ["durationSec": .int(10)])))
        XCTAssertNil(F.mark(row(.waitEnded, [:])))
        XCTAssertNil(F.mark(row(.gitCommit, ["time": time(1, 1, 1, 1, 1)])))
    }

    func testDurationFormat() {
        XCTAssertEqual(F.duration(820), "820 ms")
        XCTAssertEqual(F.duration(42_900), "42s")
        XCTAssertEqual(F.duration(62_000), "1m 02s")
        XCTAssertEqual(F.duration(3_840_000), "1h 04m")
        XCTAssertEqual(F.approx(F.duration(62_000)), "≈ 1m 02s")
        XCTAssertEqual(F.precise(28_160), "28.1s")
        XCTAssertEqual(F.precise(159_100), "2m 39.1s")
        XCTAssertEqual(F.words(3_840_000), "1 hour 4 minutes")
    }

    func testPhasesHaveOther() {
        let p = AgentTimePage(key: "K-1", total: AgentTimeSplit(model: 3), activeMs: 3, idleMs: 0, openMs: 3,
                              phases: [.init(phase: "other", time: AgentTimeSplit(model: 1)), .init(phase: "weird", time: AgentTimeSplit(model: 1)),
                                       .init(phase: .work, time: AgentTimeSplit(model: 1))])
        let rows = F.phases(p)
        XCTAssertEqual(rows.map(\.title), ["Work", "Other", "Total"])
        XCTAssertEqual(rows[1].time.model, 2, "an unknown phase folds into Other")
    }

    func testTurnByOverlap() throws {
        let p = AgentTimePage(key: "K-1", total: AgentTimeSplit(), activeMs: 0, idleMs: 0, openMs: 0)
        let spans = [span("a", .model, 0, 60, turn: 1), span("b", .model, 60, 600, turn: 2), span("c", .model, 600, 660, turn: 3)]
        let turns = F.turns(F.lanes(p, spans: spans))
        XCTAssertEqual(turns.count, 3)
        let w = DateInterval(start: t0.addingTimeInterval(61), end: t0.addingTimeInterval(601))
        XCTAssertEqual(F.turn(for: w, in: turns)?.turn, 2)
        XCTAssertNil(F.turn(for: DateInterval(start: t0.addingTimeInterval(9000), duration: 10), in: turns))
    }

    func testTurnPrefersTheClosestFit() {
        let p = AgentTimePage(key: "K-1", total: AgentTimeSplit(), activeMs: 0, idleMs: 0, openMs: 0)
        let spans = [span("m", .model, 0, 600, turn: 1), span("w", .subagent, 100, 400, turn: 1, waitsOn: "a1"),
                     span("s", .model, 100, 400, turn: 1, subagent: "a1")]
        let turns = F.turns(F.lanes(p, spans: spans))
        let w = DateInterval(start: t0.addingTimeInterval(100), end: t0.addingTimeInterval(400))
        XCTAssertEqual(F.turn(for: w, in: turns)?.lane, F.laneID("s1", "a1"))
    }

    func testLanesBreakMark() throws {
        let p = AgentTimePage(key: "K-1", total: AgentTimeSplit(), activeMs: 0, idleMs: 0, openMs: 0)
        let spans = [span("m1", .model, 0, 60), span("y", .you, 60, 60 + 50 * 60), span("m2", .model, 60 + 50 * 60, 61 + 50 * 60),
                     span("w", .subagent, 0, 30, waitsOn: "a1")]
        let lane = try XCTUnwrap(F.lanes(p, spans: spans).first)
        XCTAssertEqual(lane.breaks.map(\.text), ["You 50m 00s"])
        XCTAssertEqual(lane.waits.count, 1)
        XCTAssertFalse(lane.pieces.contains { $0.span == "w" }, "a wait on a subagent gives no piece")
        XCTAssertEqual(lane.time.model, 61_000)
        let axis = F.Axis(start: lane.first, end: lane.last, folds: F.folds([lane]), foldWidth: 80)
        XCTAssertEqual(axis.x(lane.last, width: 400), 400, accuracy: 0.01)
        XCTAssertEqual(axis.x(t0.addingTimeInterval(60 + 50 * 60), width: 400) - axis.x(t0.addingTimeInterval(60), width: 400), 80, accuracy: 0.01)
    }

    @MainActor func testAxisCutsLongIdle() throws {
        let p = AgentTimePage(key: "K-1", total: AgentTimeSplit(), activeMs: 0, idleMs: 0, openMs: 0)
        let gap: TimeInterval = 13 * 86_400 + 19 * 3600
        let spans = [span("m1", .model, 0, 600), span("y", .you, 600, 600 + 50 * 60), span("m2", .model, 600 + 50 * 60, 4000),
                     span("m3", .model, 4000 + gap, 4600 + gap)]
        let lanes = F.lanes(p, spans: spans)
        let lane = try XCTUnwrap(lanes.first)
        let axis = F.Axis(start: lane.first, end: lane.last, folds: F.folds(lanes), active: F.active(lanes))
        XCTAssertEqual(axis.cut.cuts, [DateInterval(start: t0.addingTimeInterval(4000), end: t0.addingTimeInterval(4000 + gap))])
        XCTAssertEqual(axis.folds.count, 1, "the fold in the cut goes; the wait on you stays a fold")
        XCTAssertEqual(axis.folds.first?.start, t0.addingTimeInterval(600))
        let f = axis.cut.frames(width: 634)
        XCTAssertEqual(axis.x(t0.addingTimeInterval(4000), width: 634), f.parts[0].maxX, accuracy: 0.01)
        XCTAssertEqual(axis.x(t0.addingTimeInterval(4000 + gap), width: 634), f.parts[1].x, accuracy: 0.01)
        XCTAssertEqual(axis.x(lane.last, width: 634), 634, accuracy: 0.01)
        XCTAssertGreaterThan(axis.x(t0.addingTimeInterval(600 + 50 * 60), width: 634) - axis.x(t0.addingTimeInterval(600), width: 634), 0)
        let view = TimeLanesView(lanes, zone: TimeZone(identifier: "UTC")!) { _ in }
        XCTAssertTrue(view.cut.isCut)
        XCTAssertEqual(view.spokenCuts.count, 1)
    }

    func testLanesIdleBreak() {
        let p = AgentTimePage(key: "K-1", total: AgentTimeSplit(), activeMs: 0, idleMs: 0, openMs: 0)
        let spans = [span("m1", .model, 0, 60), span("m2", .model, 7200, 7260)]
        XCTAssertEqual(F.lanes(p, spans: spans).first?.breaks.map(\.text), ["Idle 1h 59m"])
    }

    func testTilesNotes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let page: AgentTimePage = try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("Contract/fixtures/agent-time-page/item.json")))
        let t = F.tiles(page)
        XCTAssertTrue(t.youApprox)
        XCTAssertEqual(t.notes[.machine], "tests")
        XCTAssertEqual(t.notes[.remote], "CI")
        XCTAssertEqual(t.notes[.you], "approvals")
        XCTAssertEqual(t.share(.machine), 47)
    }
}
