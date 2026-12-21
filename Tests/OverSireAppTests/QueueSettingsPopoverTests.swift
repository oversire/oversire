import AppKit
import OverSireCore
import OverSireAssistant
import XCTest
@testable import OverSireApp

/// A catalog that notes each call and answers at once.
@MainActor
private final class FakeQueueActions: QueueActionRunning {
    var calls: [(id: String, values: [String: JSONValue])] = []
    var result: ActionResult = .ok(summary: "Done.")

    func run(_ id: String, _ values: [String: JSONValue], done: @escaping (ActionResult) -> Void) {
        calls.append((id, values))
        done(result)
    }
}

/// The settings popover of the Queue page (OVERSIRE-1094), with the settings of the project in memory.
@MainActor
final class QueueSettingsPopoverTests: XCTestCase {
    private struct Rig {
        let d: TestAppData
        let project: ProjectSummary
        let actions: FakeQueueActions
        let restore: () -> Void
    }

    private func seed(slots: Int, rules: ProjectQueueSettings = ProjectQueueSettings()) -> Rig {
        _ = NSApplication.shared
        let cfg = PROJECTS_CFG, agents = AGENTS
        let d = TestAppData()
        let p = ProjectSummary(ref: ProjectRef(workspace: "ocral", id: "p1"), identifier: "OVERSIRE", title: "OverSire", url: "", closed: false)
        var l = ProjectLocalSettings()
        l.queue = rules
        PROJECTS_CFG.setLocal("OVERSIRE", l)
        AGENTS.slots[p.ref.storeKey] = slots
        return Rig(d: d, project: p, actions: FakeQueueActions(), restore: { PROJECTS_CFG = cfg; AGENTS = agents })
    }

    private func all<V: NSView>(_ type: V.Type, in v: NSView) -> [V] {
        ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { all(type, in: $0) }
    }

    private func labels(_ s: NSSegmentedControl) -> [String] { (0..<s.segmentCount).compactMap { s.label(forSegment: $0) } }

    private func control<V: NSView>(_ type: V.Type, _ label: String, in v: NSView) throws -> V {
        try XCTUnwrap(all(type, in: v).first { $0.accessibilityLabel() == label }, "no \(type) with the label \(label)")
    }

    func testSlotsShowFourOnlyWhenSet() throws {
        let three = seed(slots: 3)
        defer { three.restore() }
        let vc = QueueSettingsPopover(project: three.project, data: three.d, actions: three.actions)
        let seg = try control(NSSegmentedControl.self, "Slots", in: vc.view)
        XCTAssertEqual(labels(seg), ["1", "2", "3"], "a fourth slot shows only when it is set")
        XCTAssertEqual(seg.selectedSegment, 2)
        seg.selectedSegment = 0
        _ = seg.sendAction(seg.action, to: seg.target)
        XCTAssertEqual(three.actions.calls.map(\.id), ["queue.setSlots"])
        XCTAssertEqual(three.actions.calls.first?.values, ["project": .string("OVERSIRE"), "slots": .int(1)])
        three.d.clock.advance(1)
        XCTAssertEqual(three.d.bus.sent, 1, "a change tells the pages")

        let four = seed(slots: 4)
        defer { four.restore() }
        let seg4 = try control(NSSegmentedControl.self, "Slots", in: QueueSettingsPopover(project: four.project, data: four.d, actions: four.actions).view)
        XCTAssertEqual(labels(seg4), ["1", "2", "3", "4"])
        XCTAssertEqual(seg4.selectedSegment, 3)
    }

    func testStartRuleRunsSetRules() throws {
        let r = seed(slots: 2, rules: ProjectQueueSettings(startWhen: .slot, afterPlan: .ship))
        defer { r.restore() }
        let vc = QueueSettingsPopover(project: r.project, data: r.d, actions: r.actions)
        let popup = try control(NSPopUpButton.self, "Start the next item when", in: vc.view)
        XCTAssertEqual(popup.itemTitles, QueueEntry.Condition.allCases.map(\.label))
        XCTAssertEqual(popup.indexOfSelectedItem, 0, "the start rule of the project is on")
        popup.selectItem(at: 2)
        _ = popup.sendAction(popup.action, to: popup.target)
        XCTAssertEqual(r.actions.calls.map(\.id), ["queue.setRules"])
        XCTAssertEqual(r.actions.calls.first?.values, ["project": .string("OVERSIRE"), "startWhen": .string("done")])
        r.d.clock.advance(1)
        XCTAssertEqual(r.d.bus.sent, 1, "the change tells the pages")

        let plan = try control(NSSegmentedControl.self, "A plan that passes its review", in: vc.view)
        XCTAssertEqual(labels(plan), ["Goes on to Ship", "Stops for me"])
        XCTAssertEqual(plan.selectedSegment, 0, "the default: the plan goes on to Ship")
        plan.selectedSegment = 1
        _ = plan.sendAction(plan.action, to: plan.target)
        XCTAssertEqual(r.actions.calls.map(\.id), ["queue.setRules", "queue.setRules"])
        XCTAssertEqual(r.actions.calls.last?.values, ["project": .string("OVERSIRE"), "afterPlan": .string("stop")], "the plan review rule sends its field only")
        r.d.clock.advance(1)
        XCTAssertEqual(r.d.bus.sent, 2, "each change tells the pages")
    }

    func testRowsShowTheRulesOfTheProject() throws {
        let r = seed(slots: 1, rules: ProjectQueueSettings(startWhen: .tonight, afterPlan: .stop))
        defer { r.restore() }
        let vc = QueueSettingsPopover(project: r.project, data: r.d, actions: r.actions)
        XCTAssertEqual(try control(NSPopUpButton.self, "Start the next item when", in: vc.view).indexOfSelectedItem, 3, "Tonight from 22:00")
        XCTAssertEqual(try control(NSSegmentedControl.self, "A plan that passes its review", in: vc.view).selectedSegment, 1, "Stops for me")
        XCTAssertEqual(try control(NSSegmentedControl.self, "Slots", in: vc.view).selectedSegment, 0)
        XCTAssertTrue(r.actions.calls.isEmpty, "a build runs no action")
        XCTAssertNil(QueueSettingsPopover.windowNumber, "the popover is not shown")
    }
}
