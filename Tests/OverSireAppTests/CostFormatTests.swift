import XCTest
import OverSireCore
@testable import OverSireApp

final class CostFormatTests: XCTestCase {
    func testMoney() {
        XCTAssertEqual(CostFormat.usd(6610.2), "$6,610")
        XCTAssertEqual(CostFormat.usd(200), "$200")
        XCTAssertEqual(CostFormat.usd(6.59), "$6.59")
        XCTAssertEqual(CostFormat.usd(0), "$0")
        XCTAssertEqual(CostFormat.usd(0.004), "<$0.01")
    }

    func testProvisionalMark() {
        XCTAssertEqual(CostFormat.cost(UsageCost(usd: 150, listUsd: 3300, provisional: true, unpricedTokens: 0)), "≈ $150")
        XCTAssertEqual(CostFormat.cost(UsageCost(usd: 150, listUsd: 3300, provisional: false, unpricedTokens: 0)), "$150")
    }

    func testFactorAndPercent() {
        XCTAssertEqual(CostFormat.factor(0.0302572), "× 0.030")
        XCTAssertEqual(CostFormat.percent(0.0302572), "3.0%")
    }

    func testRates() {
        XCTAssertEqual(CostFormat.rate(4), "4.00")
        XCTAssertEqual(CostFormat.rate(0.025), "0.025")
        XCTAssertEqual(CostFormat.rateShort(4), "$4")
        XCTAssertEqual(CostFormat.rateShort(0.15), "$0.15")
    }

    func testTokens() {
        XCTAssertEqual(CostFormat.tokens(18_200_000_000), "18.2B")
        XCTAssertEqual(CostFormat.tokens(100_000_000), "0.1B")
        XCTAssertEqual(CostFormat.tokens(12_500_000), "12.5M")
        XCTAssertEqual(CostFormat.tokens(3_200), "3.2K")
        XCTAssertEqual(CostFormat.tokens(12), "12")
    }

    func testDays() {
        XCTAssertEqual(CostFormat.day("2026-11-01"), "Nov 1, 2026")
        XCTAssertTrue(CostFormat.validDay("2028-02-29"))
        XCTAssertFalse(CostFormat.validDay("2027-02-29"))
        XCTAssertFalse(CostFormat.validDay("2027-13-01"))
        XCTAssertEqual(CostFormat.ordinal(3), "3rd")
        XCTAssertEqual(CostFormat.ordinal(12), "12th")
        XCTAssertEqual(CostFormat.ordinal(21), "21st")
    }
}
