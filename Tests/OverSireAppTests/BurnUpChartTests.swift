import XCTest
import OverSireCore
@testable import OverSireApp

final class BurnUpChartTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func burn(start: Date, end: Date, closed: Bool) -> EpicBurnUp {
        EpicBurnUp(points: [], target: nil, start: start, end: end, closed: closed)
    }

    func testTicksHourlyUnderTwoDays() {
        let t = BurnUpChart.ticks(start: date(10, 9, 12), end: date(10, 15, 12), calendar: utc)
        XCTAssertTrue(t.hourly)
        XCTAssertEqual(t.dates, (10...15).map { date(10, $0) })
        let long = BurnUpChart.ticks(start: date(10, 0), end: date(11, 20), calendar: utc)
        XCTAssertTrue(long.hourly)
        XCTAssertLessThanOrEqual(long.dates.count, 8)
        XCTAssertGreaterThan(long.dates.count, 3)
    }

    func testTicksDaily() {
        let t = BurnUpChart.ticks(start: date(5, 9), end: date(10, 15), calendar: utc)
        XCTAssertFalse(t.hourly)
        XCTAssertEqual(t.dates, (6...10).map { date($0, 0) })
        let year = BurnUpChart.ticks(start: date(1, 0).addingTimeInterval(-300 * 86_400), end: date(10, 0), calendar: utc)
        XCTAssertLessThanOrEqual(year.dates.count, 8)
    }

    func testEdgeLabels() {
        let open = BurnUpChart.edgeLabels(burn(start: date(10, 9, 12), end: date(10, 15, 30), closed: false), now: date(10, 15, 30), calendar: utc)
        XCTAssertEqual(open.left, "Started Dec 10, 09:12")
        XCTAssertEqual(open.right, "Now 15:30")
        let closed = BurnUpChart.edgeLabels(burn(start: date(10, 9, 12), end: date(10, 14, 2), closed: true), now: date(11, 8), calendar: utc)
        XCTAssertEqual(closed.right, "Closed Dec 10, 14:02")
    }
}
