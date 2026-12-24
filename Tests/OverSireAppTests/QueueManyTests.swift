import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The Map menu handlers that put many items in the queue (OVERSIRE-1089).
@MainActor
final class QueueManyTests: XCTestCase {
    private var saved = PROJECTS_CFG
    private var window: NSWindow!

    override func setUp() async throws {
        saved = PROJECTS_CFG
        PROJECTS_CFG = ProjectsConfig()
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView()
    }

    override func tearDown() {
        PageToast.current?.dismiss()
        MapMany.shipInOrder = nil
        MapMany.addToQueue = nil
        PROJECTS_CFG = saved
        window = nil
        super.tearDown()
    }

    /// Data with CAR-1 to CAR-4. "Ship with" of CAR is the runbook car-ship.
    private func rig() -> (d: TestAppData, project: ProjectSummary) {
        let d = TestAppData()
        let project = ProjectSummary(ref: ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "CAR"),
                                     identifier: "CAR", title: "Carromator", url: "", closed: false)
        let items = (1...4).map { n in
            Item(id: "i\(n)", key: "CAR-\(n)", title: "Item \(n)", url: "", statusOptionId: "t", fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        d.projectStore.seed(ProjectSnapshot(summary: project, statusOptions: [StatusOption(id: "t", name: "Todo", color: "", group: "unstarted")],
                                            items: items, fetchedAt: Date()))
        PROJECTS_CFG.runtime.runbooks.append(Runbook(id: "car-ship", name: "Ship CAR", steps: []))
        PROJECTS_CFG.setRunbook("car-ship", for: "CAR")
        return (d, project)
    }

    /// The handlers as main.swift sets them.
    private func install(_ d: TestAppData, ship: Bool = true, tell: @escaping (String, String, NSWindow?) -> Void = { _, _, _ in }) {
        QueueMany.installMenuHandlers(actions: { d.actions }, runbook: { p in ship ? PROJECTS_CFG.runbook(for: p.identifier, use: .ship) : nil }, tell: tell)
    }

    func testHandlersAddTheKeysWithTheirRunbook() async throws {
        final class Sent: @unchecked Sendable { var calls: [MemberCallRequest] = [] }
        let (d, project) = rig()
        let sent = Sent()
        d.actions.forward = { r in
            sent.calls.append(r)
            return AppCallResult(id: "m", status: .ok, summary: "", data: .object(["added": r.args["keys"] ?? .null]))
        }
        install(d)
        try XCTUnwrap(MapMany.shipInOrder)(["CAR-2", "CAR-1", "CAR-3"], project, window)
        await until("the toast") { PageToast.current?.text == "3 items are in the queue of CAR with Ship CAR, in map order." }
        XCTAssertEqual(PageToast.current?.button?.title, "Open queue")
        try XCTUnwrap(MapMany.addToQueue)(["CAR-4", "CAR-1"], project, window)
        await until("the toast") { PageToast.current?.text == "2 items are in the queue of CAR, in map order." }
        XCTAssertEqual(sent.calls.map(\.action), ["queue.add", "queue.add"])
        XCTAssertEqual(sent.calls.map { $0.args["keys"]?.array?.compactMap(\.string) }, [["CAR-2", "CAR-1", "CAR-3"], ["CAR-4", "CAR-1"]], "the keys in map order")
        XCTAssertEqual(sent.calls.map { $0.args["runbook"]?.string }, ["car-ship", nil], "one session, also when the project has a Ship runbook")
    }

    func testNoShipRunbookShowsAnAlert() throws {
        let (d, project) = rig()
        var told: [(title: String, info: String)] = []
        d.actions.forward = { r in
            XCTFail("nothing is added: \(r.action)")
            return AppCallResult(id: "m", status: .ok, summary: "")
        }
        install(d, ship: false, tell: { title, info, w in
            XCTAssertTrue(w === self.window, "the alert is a sheet of the window")
            told.append((title, info))
        })
        try XCTUnwrap(MapMany.shipInOrder)(["CAR-1"], project, window)
        XCTAssertEqual(told.map(\.title), ["Ship in map order"])
        XCTAssertEqual(told.map(\.info), ["Pick a Ship runbook in the project settings first."])
        XCTAssertNil(PageToast.current)
    }

    func testToastNamesTheSkippedKeys() {
        let data: JSONValue = .object(["added": .array([.string("CAR-1"), .string("CAR-2"), .string("CAR-3")]), "queued": .array([.string("CAR-4")]),
                                       "unknown": .array([.string("CAR-9")])])
        XCTAssertEqual(QueueMany.toast(data, summary: "", project: "CAR", runbook: "Ship"),
                       "3 items are in the queue of CAR with Ship, in map order. 1 was in the queue already. 1 is not a loaded item.")
        XCTAssertEqual(QueueMany.toast(.object(["added": .array([.string("CAR-1")])]), summary: "", project: "CAR", runbook: nil),
                       "1 item is in the queue of CAR, in map order.")
        XCTAssertEqual(QueueMany.toast(nil, summary: "CAR-1 is in the queue.", project: "CAR", runbook: nil), "CAR-1 is in the queue.",
                       "no added key: the line of the action")
    }
}
