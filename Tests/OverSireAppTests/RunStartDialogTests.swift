import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The start dialog of a conductor run on the window (OVERSIRE-1160): its controls, the dry run with a fake catalog, and the
/// start that opens the run page at the start event. The epic is "Review desk" of the fixture: 10 leaves in 1 parent, 6 merged.
@MainActor
final class RunStartDialogTests: XCTestCase {
    private var saved: ProjectsConfig!
    private var d: TestAppData!
    private var actions: FakeQueueActions!
    private var routes: [Route] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        saved = PROJECTS_CFG
        PROJECTS_CFG = ProjectsConfig()
        d = TestAppData()
        d.projectStore.seed(EpicFixture.snap(subs: true))
        actions = FakeQueueActions()
    }

    override func tearDown() async throws {
        RunStartDialog.open?.close()
        PROJECTS_CFG = saved
    }

    private func key(_ code: UInt16, _ chars: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                        characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    private func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }

    private func all<V: NSView>(_ type: V.Type, in v: NSView) -> [V] { ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { all(type, in: $0) } }

    private func dialog() throws -> RunStartDialog {
        let snap = try XCTUnwrap(d.projectStore.snapshot("ENG"))
        let s = RunStartDialog(data: d, scope: .epic(project: "ENG", id: EpicFixture.deskId, short: "desk", title: "Review desk"), snap: snap, actions: actions, go: { [weak self] in self?.routes.append($0) })
        s.show(in: nil)
        return s
    }

    private func started(item: String, run: String) -> Event {
        Event(seq: 1, seenAt: Date(), draft: EventDraft(id: "daemon:\(run):conduct.started", at: Date(), kind: "conduct.started", item: item, actorType: .system,
                                                        actor: "daemon", via: "daemon", summary: "Run started: 4 tickets on epic desk", payload: ["run": .string(run)]))
    }

    func testDryRunShowsLines() throws {
        let s = try dialog()
        XCTAssertEqual(s.sheet.title, "Start a run")
        XCTAssertEqual(s.sheet.extraButton?.title, "Dry run")
        XCTAssertEqual(s.sheet.primaryButton?.title, "Start run")
        var p = try verifyFixture(ConductPreview.self, "conduct-preview", "with-forecast")
        p.allowed = 2
        actions.result = .ok(summary: (p.lines ?? []).joined(separator: "\n"), data: JSONValue(encoding: p))

        s.sheet.extraButton?.performClick(nil)
        XCTAssertEqual(actions.calls.map(\.id), ["conduct.preview"])
        XCTAssertEqual(actions.calls.first?.values, ["project": .string("ENG"), "epic": .string("desk"), "slots": .int(4), "workers": .string("subagent"),
                                                    "agent": .string("general-purpose"), "gateMerge": .string("touched"), "finish": .string("merge"),
                                                    "conductor": .string("claude"), "machine": .string("mbp")])
        let shown = texts(try XCTUnwrap(s.sheet.contentView))
        XCTAssertTrue(shown.contains((p.lines ?? []).joined(separator: "\n")), "the plan shows the lines of the dry run: \(shown)")
        XCTAssertTrue(shown.contains("pace allows 2 now"), "the slot note comes from the dry run")
        XCTAssertTrue(shown.contains(p.run.forecast?.text ?? "none"), "the forecast comes from the dry run")
        XCTAssertTrue(shown.contains("10 leaf tickets in 1 parent · repos oversire, cli, cloud · 6 merged"), "\(shown)")
        XCTAssertEqual(s.sheet.primaryButton?.isEnabled, true, "a clean plan starts")

        actions.result = .notAllowed("The project ENG has no workspace root. Set it in Settings › Projects and repos.")
        s.sheet.extraButton?.performClick(nil)
        XCTAssertTrue(texts(try XCTUnwrap(s.sheet.contentView)).contains("The project ENG has no workspace root. Set it in Settings › Projects and repos."), "a failure tells its reason")
        XCTAssertEqual(s.sheet.primaryButton?.isEnabled, false, "and the start stays off")
        XCTAssertEqual(s.sheet.cancelButton?.keyEquivalent, "\u{1b}")
    }

    func testStartOpensRunPage() throws {
        let epic = try XCTUnwrap(EpicFixture.snap(subs: true).epic(EpicFixture.deskId))
        let s = try dialog()
        let scope = ConductScope(kind: .epic, project: "ENG", item: epic.eventKey, title: epic.title, epic: EpicFixture.deskId.rawValue)
        actions.result = .ok(summary: "The conductor starts on mini as conduct:r-desk.", data: JSONValue(encoding: ConductLaunched(scope: scope, machine: "mini", key: "conduct:r-desk")))
        XCTAssertTrue(s.sheet.performKeyEquivalent(with: key(36, "\r")), "Return presses Start run")
        XCTAssertEqual(actions.calls.map(\.id), ["conduct.start"])
        XCTAssertEqual(actions.calls.first?.values["epic"], .string("desk"))
        let shown = texts(try XCTUnwrap(s.sheet.contentView))
        XCTAssertTrue(shown.contains("Starting the conductor on mini…"), "\(shown)")
        XCTAssertEqual(s.sheet.primaryButton?.isEnabled, false, "one launch at a time")
        XCTAssertEqual(s.sheet.extraButton?.isEnabled, false)

        s.received(started(item: "OVERSIRE-17", run: "r-other"))
        XCTAssertTrue(routes.isEmpty, "a start of another scope does not open the run page")
        s.received(started(item: epic.eventKey, run: "r-desk"))
        XCTAssertEqual(routes, [.conductRun("r-desk")])
        XCTAssertNil(RunStartDialog.open, "the dialog closes when the run page opens")
        XCTAssertEqual(actions.calls.count, 1, "the event starts nothing again")
    }

    func testControlsChangeTheStart() throws {
        let s = try dialog()
        let content = try XCTUnwrap(s.sheet.contentView)
        let labels = all(NSControl.self, in: content).compactMap { $0.accessibilityLabel() }
        for label in ["Conductor", "Workers are", "Worker agent", "Slots", "Gate 2, merge", "Gate 3, finish"] {
            XCTAssertTrue(labels.contains(label), "no control with the label \(label): \(labels)")
        }
        let slots = try XCTUnwrap(all(NSSegmentedControl.self, in: content).first { $0.accessibilityLabel() == "Slots" })
        slots.selectedSegment = 1
        _ = slots.sendAction(slots.action, to: slots.target)
        XCTAssertEqual(s.model.slots, 2)
        let workers = try XCTUnwrap(all(NSSegmentedControl.self, in: content).first { $0.accessibilityLabel() == "Workers are" })
        workers.selectedSegment = 1
        _ = workers.sendAction(workers.action, to: workers.target)
        XCTAssertEqual(s.model.kind, .session)
        XCTAssertTrue(texts(content).contains("An oversire worker session for each ticket, with the agent below. It can use another harness, account or machine."))
        XCTAssertEqual(s.model.args["workers"], .string("session"))
        XCTAssertTrue(actions.calls.isEmpty, "a choice runs no action")
    }
}
