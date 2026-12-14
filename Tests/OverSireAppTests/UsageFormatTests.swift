import XCTest
@testable import OverSireApp

final class UsageFormatTests: XCTestCase {
    func testTokens() {
        XCTAssertEqual(UsageFormat.tokens(224), "224")
        XCTAssertEqual(UsageFormat.tokens(747_574), "748K")
        XCTAssertEqual(UsageFormat.tokens(18_925_000), "18.9M")
        XCTAssertEqual(UsageFormat.tokens(29_800_000_000), "29.8B")
        XCTAssertEqual(UsageFormat.tokens(999_950), "1.0M")
        XCTAssertEqual(UsageFormat.tokens(999), "999")
        XCTAssertEqual(UsageFormat.tokens(0), "0")
    }

    func testFull() {
        XCTAssertEqual(UsageFormat.full(619_446), "619,446")
        XCTAssertEqual(UsageFormat.full(0), "0")
    }

    func testCost() {
        XCTAssertEqual(UsageFormat.cost(.priced(6.59)), "$6.59")
        XCTAssertEqual(UsageFormat.cost(.priced(10_827.4)), "$10,827")
        XCTAssertEqual(UsageFormat.cost(.provisional(50)), "≈ $50")
        XCTAssertEqual(UsageFormat.cost(.partlyPriced(6.59)), "$6.59")
        XCTAssertEqual(UsageFormat.costNote(.partlyPriced(6.59)), "part not priced")
        XCTAssertNil(UsageFormat.costNote(.priced(6.59)))
    }

    func testShare() {
        XCTAssertEqual(UsageFormat.share(17_995_759, of: 18_925_000), "95%")
        XCTAssertEqual(UsageFormat.share(973, of: 1000), "97.3%")
        XCTAssertEqual(UsageFormat.share(9996, of: 10_000), "100%")
        XCTAssertEqual(UsageFormat.share(3, of: 1000), "<1%")
        XCTAssertEqual(UsageFormat.share(0, of: 0), "0%")
    }

    func testModelNames() {
        XCTAssertEqual(UsageLabels.model("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(UsageLabels.model("claude-sonnet-5-5"), "Sonnet 5.5")
        XCTAssertEqual(UsageLabels.model("claude-fable-5-2"), "Fable 5.2")
        XCTAssertEqual(UsageLabels.model("claude-haiku-5-5"), "Haiku 5.5")
        XCTAssertEqual(UsageLabels.model("gpt-5.3-codex"), "gpt-5.3-codex")
    }

    func testWords() {
        XCTAssertEqual(UsageFormat.words(1_200_000), "1.2 million tokens")
        XCTAssertEqual(UsageFormat.words(748_000), "748 thousand tokens")
        XCTAssertEqual(UsageFormat.words(224), "224 tokens")
        XCTAssertEqual(UsageFormat.words(1), "1 token")
    }

    func testPhaseLook() {
        XCTAssertEqual(PhaseLook.of(.orchestration).hatch, true)
        XCTAssertEqual(PhaseLook.order.filter { PhaseLook.of($0).hatch }, [.orchestration])
        XCTAssertEqual(PhaseLook.of(.specCheck).word, "Spec check")
        XCTAssertEqual(PhaseLook.of("something-new").word, "Other", "an unknown phase shows as other")
        XCTAssertEqual(Set(PhaseLook.order.map { PhaseLook.of($0).letter }).count, PhaseLook.order.count, "each phase has its own letter")
    }
}
