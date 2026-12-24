import AppKit
import OverSireCore
import OverSireSync
import OverSireTestKit
import RuntimeDaemon
import XCTest
@testable import OverSireApp

private final class Keys: CredentialKeeping, @unchecked Sendable {
    func get(_ key: String) -> String? { "t" }
    func set(_ key: String, _ value: String) {}
}

/// The Start dialog on the window (OVERSIRE-1083): its keys, and its start through SessionStartMenu to the daemon.
@MainActor
final class StartDialogTests: XCTestCase {
    private let car = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "CAR"),
                                     identifier: "CAR", title: "Carromator", url: "", closed: false)
    private var saved = ProjectsConfig()
    private var savedMachines: MachineHub?
    private var hub: MachineHub!
    private var d: TestAppData!
    private var daemon: FakeDaemon!
    private final class Sent: @unchecked Sendable { var calls: [MemberCallRequest] = [] }
    private var sent: Sent!

    override func setUp() async throws {
        saved = PROJECTS_CFG
        savedMachines = ENV.machines
        var cfg = ProjectsConfig()
        cfg.setOrcaRoot(car, "/src/car")
        // Plan step 1 names claude-max. No agent claude-max exists, so the step runs the default agent (OVERSIRE-1080).
        if let i = cfg.runtime.runbooks.firstIndex(where: { $0.id == Runbook.planID }) { cfg.runtime.runbooks[i].steps[0].agent = Runbook.strongAgent }
        PROJECTS_CFG = cfg
        d = TestAppData()
        d.caps = [.runbooks, .sessionInput]
        sent = Sent()
        d.actions.forward = { [sent = sent!] r in
            sent.calls.append(r)
            return AppCallResult(id: "m", status: .ok, summary: "")
        }
        let backlog = StatusOption(id: "backlog", name: "Backlog", color: "#000000", group: "backlog")
        let item = Item(id: "i165", key: "CAR-165", title: "Add a Start dialog", url: "https://app.plane.so/ocral/browse/CAR-165/",
                        statusOptionId: "backlog", fields: [:], assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(),
                        activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        d.projectStore.seed(ProjectSnapshot(summary: car, statusOptions: [backlog], items: [item], fetchedAt: Date()))
        // The daemon of this Mac runs the sessions. `ENV` holds the hub weakly, so the test keeps it.
        daemon = FakeDaemon()
        var info = daemon.info
        info.features = [DaemonInfo.launchTabs]
        daemon.info = info
        hub = MachineHub(local: DaemonClient(base: DaemonClient.loopback, token: nil, http: daemon), keychain: Keys(), http: daemon, cache: nil)
        hub.config = { MachinesConfig() }
        hub.pause = { _ in await Task.yield() }
        hub.use([MachineLink(machine: "mba", base: DaemonClient.loopback, token: nil, local: true)])
        ENV.machines = hub
        try await hub.runtime("mba")?.refresh()
    }

    override func tearDown() async throws {
        StartDialog.open?.close()
        ENV.machines = savedMachines
        PROJECTS_CFG = saved
        RUNBOOKS.set([])
    }

    private func key(_ code: UInt16, _ chars: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    /// The views of the key loop from the first one. The walk passes the labels too, so the limit is high.
    private func loop(_ w: NSWindow) -> [NSView] {
        var out: [NSView] = []
        var v = w.contentView?.nextValidKeyView ?? w.contentView?.nextKeyView
        while let x = v, !out.contains(x), out.count < 200 { out.append(x); v = x.nextKeyView }
        return out
    }

    private func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }

    private func dialog() throws -> StartDialog {
        let found = try XCTUnwrap(d.projectStore.item(key: "CAR-165"))
        let s = StartDialog(data: d, item: found.item, snap: found.snap)
        s.show(in: nil)
        return s
    }

    func testReturnRunsTheRunbookStart() async throws {
        let s = try dialog()
        XCTAssertEqual(s.model.run, .plan, "an item in Backlog plans first")
        XCTAssertEqual(s.sheet.title, "Start CAR-165")
        XCTAssertEqual(s.sheet.primaryButton?.title, "Run Plan")
        XCTAssertEqual(s.sheet.primaryButton?.keyEquivalent, "\r")
        XCTAssertEqual(s.sheet.cancelButton?.keyEquivalent, "\u{1b}")
        XCTAssertTrue(s.sheet.performKeyEquivalent(with: key(36, "\r")), "Return presses Run Plan")
        XCTAssertNil(StartDialog.open, "the dialog closes")
        let sent = try XCTUnwrap(sent)
        let started = await Wait.until { !sent.calls.isEmpty }
        XCTAssertTrue(started, "the daemon got the start")
        XCTAssertEqual(sent.calls.map(\.action), ["runbook.start"])
        XCTAssertEqual(sent.calls.first?.args, .object(["key": .string("CAR-165"), "id": .string("plan")]),
                       "the daemon takes the saved folder and the place of the project")
    }

    func testEscapeClosesAndStartsNothing() throws {
        let s = try dialog()
        XCTAssertEqual(texts(try XCTUnwrap(s.sheet.contentView)).filter { $0.contains("not planned") },
                       ["CAR-165 is in Backlog, not planned. Project default: Plan, then Ship."])
        s.sheet.cancelOperation(nil)
        XCTAssertNil(StartDialog.open)
        XCTAssertTrue(sent.calls.isEmpty)
    }

    func testTabReachesEachControl() throws {
        let s = try dialog()
        s.sheet.recalculateKeyViewLoop()
        let views = loop(s.sheet)
        func has(_ match: (NSView) -> Bool) -> Bool { views.contains(where: match) }
        // The key loop follows the view tree from top to bottom: Run, the radios, the first call, then the buttons.
        let content = try XCTUnwrap(s.sheet.contentView)
        let walk = names(views).joined(separator: " | ")
        XCTAssertTrue(has { $0 is Segmented }, walk)
        XCTAssertTrue(has { ($0 as? NSButton)?.title == "Tab in the main workspace" }, walk)
        XCTAssertTrue(has { ($0 as? NSButton)?.title == "Own Orca workspace" }, walk)
        XCTAssertTrue(has { ($0 as? NSTextField)?.accessibilityLabel() == "First call" }, walk)
        XCTAssertTrue(has { $0 === s.sheet.cancelButton }, walk)
        XCTAssertTrue(has { $0 === s.sheet.primaryButton }, walk)
        let mark = try XCTUnwrap(content.descendant { $0.accessibilityLabel()?.hasPrefix("agent not found, runs ") == true })
        XCTAssertEqual(mark.accessibilityLabel(), "agent not found, runs claude", "Plan step 1 names claude-max, which does not exist")
        s.close()
    }

    /// The class and the title of each view, for a failure message.
    private func names(_ views: [NSView]) -> [String] {
        views.map { "\(type(of: $0)) \(($0 as? NSButton)?.title ?? ($0 as? NSTextField).map { String($0.stringValue.prefix(30)) } ?? "")" }
    }

    func testReturnDoesNothingWithoutAFolder() throws {
        PROJECTS_CFG.setOrcaRoot(car, nil)
        let s = try dialog()
        XCTAssertEqual(s.sheet.primaryButton?.title, "Run Plan")
        XCTAssertEqual(s.sheet.primaryButton?.isEnabled, false, "the start is off while the reason shows")
        XCTAssertTrue(texts(try XCTUnwrap(s.sheet.contentView)).contains("Choose an Orca workspace folder for CAR first."))
        _ = s.sheet.performKeyEquivalent(with: key(36, "\r"))
        XCTAssertNotNil(StartDialog.open, "the dialog stays open")
        XCTAssertTrue(sent.calls.isEmpty)
    }
}
