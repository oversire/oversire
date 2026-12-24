import XCTest
@testable import OverSireCore

/// The global pause, the phase of a switch and the pause specs (OVERSIRE-1099).
final class QueueAutopilotGlobalTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_797_844_320)
    /// Monday 21 December 2026, 09:20 UTC.
    private let t0 = Date(timeIntervalSince1970: 1_797_844_800)

    private func setting(pausedUntil: Date? = nil, mode: QueueAutopilot.Mode = .on) -> QueueAutopilot {
        QueueAutopilot(project: "plane/ocral/p1", identifier: "OVERSIRE", mode: mode, pausedUntil: pausedUntil, since: t0, by: "human", updatedAt: t0)
    }

    func testPausedUntil() {
        let later = now.addingTimeInterval(3_600)
        XCTAssertEqual(QueueAutopilotGlobal(pausedUntil: later, updatedAt: now).pausedUntil(at: now), later, "an end time after now")
        XCTAssertNil(QueueAutopilotGlobal(pausedUntil: now, updatedAt: now).pausedUntil(at: now), "the end time itself is past")
        XCTAssertNil(QueueAutopilotGlobal(pausedUntil: now.addingTimeInterval(-60), updatedAt: now).pausedUntil(at: now), "a past time")
        XCTAssertNil(QueueAutopilotGlobal(updatedAt: now).pausedUntil(at: now), "no end time")
    }

    func testTheLaterPauseHolds() {
        let s = setting(pausedUntil: t0.addingTimeInterval(2 * 3600 + 40 * 60))   // 12:00
        let sooner = QueueAutopilotGlobal(pausedUntil: t0.addingTimeInterval(40 * 60), spec: "until 10:00", by: "human", updatedAt: t0)
        XCTAssertEqual(s.phase(at: t0, global: sooner), .paused(until: t0.addingTimeInterval(2 * 3600 + 40 * 60), all: false), "the project pause ends later")
        let later = QueueAutopilotGlobal(pausedUntil: t0.addingTimeInterval(4 * 3600 + 40 * 60), spec: "until 14:00", by: "human", updatedAt: t0)
        XCTAssertEqual(s.phase(at: t0, global: later), .paused(until: t0.addingTimeInterval(4 * 3600 + 40 * 60), all: true), "the global pause ends later")
    }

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
