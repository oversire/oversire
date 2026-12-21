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

    private func seed(slots: Int, rules: ProjectQueueSettings = ProjectQueueSettings(), edit: (inout ProjectLocalSettings) -> Void = { _ in }) -> Rig {
        _ = NSApplication.shared
        let cfg = PROJECTS_CFG, agents = AGENTS
        let d = TestAppData()
        let p = ProjectSummary(ref: ProjectRef(workspace: "ocral", id: "p1"), identifier: "OVERSIRE", title: "OverSire", url: "", closed: false)
        var l = ProjectLocalSettings()
        l.queue = rules
        edit(&l)
        PROJECTS_CFG.setLocal("OVERSIRE", l)
        AGENTS.slots[p.ref.storeKey] = slots
        return Rig(d: d, project: p, actions: FakeQueueActions(), restore: { PROJECTS_CFG = cfg; AGENTS = agents })
    }

    private func all<V: NSView>(_ type: V.Type, in v: NSView) -> [V] {
        ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { all(type, in: $0) }
    }

    private func labels(_ s: NSSegmentedControl) -> [String] { (0..<s.segmentCount).compactMap { s.label(forSegment: $0) } }

    /// The text of each chip of the view, in order.
    private func chipTexts(_ v: NSView) -> [String] {
        all(Chiplet.self, in: v).map { all(NSTextField.self, in: $0).map(\.stringValue).joined(separator: " ") }
    }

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

    /// "Sessions open in" reads `sessionsIn` of the project and runs project.setSessions (OVERSIRE-1073).
    func testSessionPlaceRunsTheT2Action() throws {
        let own = seed(slots: 2) { $0.sessionsIn = .workspace }
        defer { own.restore() }
        let vc = QueueSettingsPopover(project: own.project, data: own.d, actions: own.actions)
        let seg = try control(NSSegmentedControl.self, "Sessions open in", in: vc.view)
        XCTAssertEqual(labels(seg), ["Tab in main", "Own workspace"])
        XCTAssertEqual(seg.selectedSegment, 1, "the setting of the project is on")
        seg.selectedSegment = 0
        _ = seg.sendAction(seg.action, to: seg.target)
        XCTAssertEqual(own.actions.calls.map(\.id), ["project.setSessions"])
        XCTAssertEqual(own.actions.calls.first?.values, ["project": .string("OVERSIRE"), "openIn": .string("tab")])
        own.d.clock.advance(1)
        XCTAssertEqual(own.d.bus.sent, 1, "the change tells the pages")

        let tab = seed(slots: 2)
        defer { tab.restore() }
        let vc2 = QueueSettingsPopover(project: tab.project, data: tab.d, actions: tab.actions)
        let seg2 = try control(NSSegmentedControl.self, "Sessions open in", in: vc2.view)
        XCTAssertEqual(seg2.selectedSegment, 0, "Tab in main is the default")
        seg2.selectedSegment = 1
        _ = seg2.sendAction(seg2.action, to: seg2.target)
        XCTAssertEqual(tab.actions.calls.map(\.id), ["project.setSessions"])
        XCTAssertEqual(tab.actions.calls.first?.values, ["project": .string("OVERSIRE"), "openIn": .string("workspace")])
    }

    /// "Runbooks" shows the Plan and Ship runbooks of the project as chips (OVERSIRE-1082).
    func testRunbookChipsListTheProjectRunbooks() throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        let custom = seed(slots: 1) { $0.runbook = "ship-fast" }
        defer { custom.restore() }
        PROJECTS_CFG.runtime.runbooks.append(Runbook(id: "ship-fast", name: "Ship fast", steps: [RunbookStep(id: "go", name: "Go", agent: "claude", prompt: "")]))
        let vc = QueueSettingsPopover(project: custom.project, data: custom.d, actions: custom.actions)
        XCTAssertEqual(chipTexts(vc.view), ["Plan · 3 steps", "Ship fast · 1 step"], "Plan with, then Ship with, as the Work card names them")
        XCTAssertEqual(all(Chiplet.self, in: vc.view).map { $0.accessibilityLabel() ?? "" }, ["Plan with: Plan · 3 steps", "Ship with: Ship fast · 1 step"])
        vc.render()
        XCTAssertEqual(chipTexts(vc.view), ["Plan · 3 steps", "Ship fast · 1 step"], "a build again keeps one chip for each role")

        PROJECTS_CFG.runtime.runbooks.removeAll { $0.id == Runbook.planID }
        vc.render()
        XCTAssertEqual(chipTexts(vc.view), ["No Plan runbook", "Ship fast · 1 step"], "a removed Plan runbook shows as none")
        XCTAssertTrue(custom.actions.calls.isEmpty, "the chips run no action")
    }

    /// The link "Settings › Projects" opens the Work card of the project settings, where the runbooks change.
    func testRunbooksLinkOpensProjectSettings() throws {
        let r = seed(slots: 1)
        defer { r.restore() }
        var routes: [Route] = []
        let vc = QueueSettingsPopover(project: r.project, data: r.d, actions: r.actions, go: { routes.append($0) })
        let link = try XCTUnwrap(all(ActionButton.self, in: vc.view).first { $0.title == "Settings › Projects" }, "no link to the project settings")
        link.onClick?()
        XCTAssertEqual(routes, [.projectSettings("OVERSIRE", .sessions)])
        XCTAssertTrue(r.actions.calls.isEmpty, "the link runs no action")
    }
}
