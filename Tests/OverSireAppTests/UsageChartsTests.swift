import Cocoa
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class UsageChartsTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)

    func testPhaseBarElements() {
        let slices = [UsageFigures.PhaseSlice(phase: .plan, tokens: 1_000_000, cost: .absent), .init(phase: .specCheck, tokens: 1_000_000, cost: .absent),
                      .init(phase: .work, tokens: 3_000_000, cost: .absent), .init(phase: .review, tokens: 0, cost: .absent),
                      .init(phase: .orchestration, tokens: 1_000_000, cost: .absent)]
        let bar = PhaseBar(slices, measure: .tokens)
        XCTAssertEqual(bar.spoken, ["Plan, 1.0 million tokens, 17%", "Spec check, 1.0 million tokens, 17%", "Work, 3.0 million tokens, 50%",
                                    "Orchestration, 1.0 million tokens, 17%"])
        XCTAssertTrue(PhaseLook.of(.orchestration).hatch)
        bar.frame = NSRect(x: 0, y: 0, width: 600, height: PhaseBar.height)
        bar.layoutSubtreeIfNeeded()
        XCTAssertNotNil(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
    }

    func testPhaseBarCostMeasureUsesCost() {
        let slices = [UsageFigures.PhaseSlice(phase: .plan, tokens: 1, cost: .priced(1.08)), .init(phase: .work, tokens: 9, cost: .priced(3.34))]
        XCTAssertEqual(PhaseBar(slices, measure: .cost).spoken, ["Plan, $1.08, 24%", "Work, $3.34, 76%"])
    }

    private func rows() -> [UsageFigures.AgentRow] {
        UsageSample.epicKeys = ["EPIC-1"]
        let q = UsageFigures.itemQueries(key: "K-1", created: nil, account: nil, epicKey: "EPIC-1", now: t0, zone: utc)
        let p = q.map { UsageSample.page($0, now: t0)! }
        return UsageFigures.item(key: "K-1", subs: [], byItemPhase: p[0], bySessionItem: p[1], bySessionAccount: p[2], epicShare: (p[3], 6)).agents
    }

    func testAgentLanesElements() {
        var picked: [String] = []
        let rs = rows()
        XCTAssertEqual(rs.count, 4)
        let span = (rs.map(\.first).min()!, rs.map(\.last).max()!)
        let lanes = AgentLanes(rs, span: span, measure: .tokens, zone: utc) { picked.append($0) }
        XCTAssertEqual(lanes.laneRoles, Array(repeating: .button, count: 4))
        XCTAssertEqual(lanes.spoken.count, 4)
        XCTAssertTrue(lanes.spoken[0].hasPrefix("Implement OVERSIRE-859 hook approver, Work, "), lanes.spoken[0])
        XCTAssertTrue(lanes.spoken[0].contains(" to "))
        XCTAssertTrue(lanes.spoken[0].hasSuffix("9.5 million tokens"), lanes.spoken[0])
        lanes.press(1)
        XCTAssertEqual(picked, [rs[1].id])
    }

    func testReturnOnALanePicksIt() throws {
        var picked: [String] = []
        let rs = rows()
        let lanes = AgentLanes(rs, span: (rs[0].first, rs[0].last), measure: .tokens, zone: utc) { picked.append($0) }
        func key(_ code: UInt16, _ ch: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: ch,
                             charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!
        }
        lanes.select(0)
        lanes.keyDown(with: key(125, "\u{F701}"))
        XCTAssertEqual(lanes.selected, 1)
        lanes.keyDown(with: key(36, "\r"))
        XCTAssertEqual(picked, [rs[1].id])
        lanes.keyDown(with: key(126, "\u{F700}"))
        lanes.keyDown(with: key(126, "\u{F700}"))
        XCTAssertEqual(lanes.selected, 0, "the selection stops at the first lane")
    }

    func testTickStepGivesAtMostSixTicks() {
        XCTAssertEqual(AgentLanes.tickStep(hours: 5), 1)
        XCTAssertEqual(AgentLanes.tickStep(hours: 5.25), 1)
        XCTAssertEqual(AgentLanes.tickStep(hours: 7), 2)
        XCTAssertEqual(AgentLanes.tickStep(hours: 30), 6)
        XCTAssertEqual(AgentLanes.tickStep(hours: 24 * 20), 96)
    }

    func testLegendNamesAnEmptyPhase() {
        let legend = PhaseLegend([.init(phase: .plan, tokens: 5, cost: .absent), .init(phase: .review, tokens: 0, cost: .absent)])
        let texts = legend.descendant { ($0 as? NSTextField)?.stringValue == "Review: none" }
        XCTAssertNotNil(texts)
    }

    func testUsageItemsTableBuildsRowsAndOpensUsage() {
        let rows = [UsageFigures.ItemSplitRow(key: "K-1", title: "This item (own work)", own: true, phases: [.plan: 1000], models: ["claude-opus-5-5"], tokens: 1000, cost: .absent),
                    UsageFigures.ItemSplitRow(key: "K-2", title: "Contract", own: false, phases: [.work: 5000], models: [], tokens: 5000, cost: .absent)]
        var went: [Route] = []
        let t = StatTable.usageItems(title: "Tokens by item", rows: rows, measure: .tokens, hasCost: false) { went.append($0) }
        let lines = t.descendant { ($0 as? Row)?.accessibilityLabel() == "K-2  Contract: 5 thousand tokens" } as? Row
        XCTAssertNotNil(lines)
        lines?.onClick?()
        XCTAssertEqual(went, [.item("K-2", .usage)])
        XCTAssertNil((t.descendant { ($0 as? Row)?.accessibilityLabel() == "This item (own work): 1 thousand tokens" } as? Row)?.onClick)
    }
}
