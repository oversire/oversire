import XCTest
@testable import OverSireApp

final class CutAxisTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private let utc = TimeZone(identifier: "UTC")!

    private func at(_ hours: Double) -> Date { t0.addingTimeInterval(hours * 3600) }
    private func span(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: at(a), end: at(b)) }

    func testCutsOnlyLongGaps() {
        // 10 h of work, 13 d 19 h idle, 17.5 h of work.
        let long = CutAxis(start: at(0), end: at(357.5), active: [span(0, 10), span(340, 357.5)])
        XCTAssertEqual(long.cuts, [span(10, 340)])
        XCTAssertEqual(long.parts, [span(0, 10), span(340, 357.5)])
        XCTAssertEqual(long.cutTime, 330 * 3600)
        // 7 h is over 6 h but under 10% of 3 days.
        XCTAssertFalse(CutAxis(start: at(0), end: at(72), active: [span(0, 30), span(37, 72)]).isCut)
        // 5 h is over 10% of 20 h but under 6 h.
        XCTAssertFalse(CutAxis(start: at(0), end: at(20), active: [span(0, 5), span(10, 20)]).isCut)
        // No cut before the first or after the last active time.
        XCTAssertFalse(CutAxis(start: at(0), end: at(100), active: [span(50, 60)]).isCut)
    }

    func testGapsMergeOverlaps() {
        let gaps = CutAxis.gaps([span(0, 5), span(4, 8), span(8, 9), span(20, 21), span(1, 2)], start: at(0), end: at(21))
        XCTAssertEqual(gaps, [span(9, 20)])
        XCTAssertEqual(CutAxis.gaps([span(0, 10), span(2, 3), span(12, 13)], start: at(0), end: at(13)), [span(10, 12)], "a nested interval keeps the reach")
    }

    func testTwoPartsFloor() {
        let w = CutAxis.widths([10.0 * 3600, 17.5 * 3600], room: 550)
        XCTAssertEqual(w[0], 200, accuracy: 0.01)
        XCTAssertEqual(w[1], 350, accuracy: 0.01)
        let small = CutAxis.widths([25.0 * 60, 5.0 * 60], room: 500)
        XCTAssertEqual(small[0], 350, accuracy: 0.01)
        XCTAssertEqual(small[1], 150, accuracy: 0.01, "30% of the room")
    }

    func testManyPartsFloor() {
        let w = CutAxis.widths([1, 100, 1000, 0], room: 600)
        XCTAssertTrue(w.allSatisfy { $0 >= 60 - 0.01 }, "\(w)")
        XCTAssertEqual(w.reduce(0, +), 600, accuracy: 0.01)
        XCTAssertEqual(w[0], 60, accuracy: 0.01)
        XCTAssertEqual(w[3], 60, accuracy: 0.01)
        XCTAssertGreaterThan(w[2], w[1])
        XCTAssertEqual(CutAxis.widths([1, 100, 1000, 5], room: 200), [50, 50, 50, 50], "no room for the floors: equal parts")
        XCTAssertEqual(CutAxis.widths([5], room: 300), [300])
    }

    func testXMapsEachPart() {
        let a = CutAxis(start: at(0), end: at(357.5), active: [span(0, 10), span(340, 357.5)])
        let f = a.frames(width: 584)
        XCTAssertEqual(f.cuts, [CutAxis.Frame(x: 200, width: 34)])
        XCTAssertEqual(f.parts.map(\.width), [200, 350])
        XCTAssertEqual(a.x(at(0), width: 584), 0)
        XCTAssertEqual(a.x(at(5), width: 584), 100, accuracy: 0.01)
        XCTAssertEqual(a.x(at(10), width: 584), 200, accuracy: 0.01, "the edge of a cut is in the part")
        XCTAssertEqual(a.x(at(175), width: 584), 217, accuracy: 0.01, "the middle of the cut")
        XCTAssertEqual(a.x(at(340), width: 584), 234, accuracy: 0.01)
        XCTAssertEqual(a.x(at(357.5), width: 584), 584, accuracy: 0.01)
        XCTAssertEqual(a.place(at(100)), .cut(0))
        XCTAssertEqual(a.place(at(400)), .part(1))
    }

    func testSegmentsOfACrossingBar() {
        let a = CutAxis(start: at(0), end: at(357.5), active: [span(0, 10), span(340, 357.5)])
        let s = a.segments(at(3), at(345), width: 584)
        XCTAssertEqual(s.map(\.part), [0, 1])
        XCTAssertEqual(s[0].from, 60, accuracy: 0.01)
        XCTAssertEqual(s[0].to, 200, accuracy: 0.01)
        XCTAssertEqual(s[1].from, 234, accuracy: 0.01)
        XCTAssertEqual(s[1].to, 334, accuracy: 0.01)
        XCTAssertEqual(a.segments(at(341), at(342), width: 584).map(\.part), [1])
        XCTAssertTrue(a.segments(at(100), at(200), width: 584).isEmpty, "a bar in the cut is not drawn")
    }

    func testText() {
        XCTAssertEqual(CutAxis.text(330 * 3600 + 59), "13 d 18 h")
        XCTAssertEqual(CutAxis.text(9 * 3600 + 20 * 60), "9 h 20 m")
        XCTAssertEqual(CutAxis.words(331 * 3600), "13 days 19 hours")
        XCTAssertEqual(CutAxis.words(3600 + 60), "1 hour 1 minute")
        let a = CutAxis(start: at(0), end: at(357.5), active: [span(0, 10), span(341, 357.5)])
        XCTAssertEqual(a.note, "⫽ Cut: 13 d 19 h with no agent active")
        XCTAssertEqual(a.spoken, "Cut: 13 days 19 hours with no agent active")
        XCTAssertNil(CutAxis(start: at(0), end: at(1), active: []).note)
    }

    func testTicksAndLabels() {
        // t0 is 2026-10-26 07:33:20 UTC.
        let p = DateInterval(start: t0, end: t0.addingTimeInterval(24 * 3600))
        let ticks = CutAxis.ticks(p, step: 6 * 3600, zone: utc)
        XCTAssertEqual(ticks.map { CutAxis.label($0, step: 6 * 3600, zone: utc) }, ["12:00", "18:00", "Oct 27", "06:00"])
        XCTAssertEqual(CutAxis.label(t0, step: 3600, zone: utc, first: true), "Oct 26 07:33")
        XCTAssertEqual(CutAxis.label(t0, step: 86_400, zone: utc), "Oct 26")
    }
}
