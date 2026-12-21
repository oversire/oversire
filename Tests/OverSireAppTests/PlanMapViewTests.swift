import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
private final class MapHost: PlanHost {
    let data: AppData
    init(_ data: AppData) { self.data = data }
    func go(_ r: Route) {}
    func planChanged() {}
    func show(plan segment: PlanView.Segment, focus key: String?, epic: EpicID?) {}
}

@MainActor
final class PlanMapViewTests: XCTestCase {
    private static let today = Date(timeIntervalSince1970: 1_800_000_000)
    private static let ref = ProjectRef(workspace: "w", id: "p")
    private static let todo = StatusOption(id: "todo", name: "Todo", color: "", group: "unstarted")

    private var win: NSWindow!
    private var plan: PlanModel!
    private var map: PlanMapView!

    /// The app and one window cost half a second the first time. They come here, so no test pays for them.
    override class func setUp() {
        _ = NSApplication.shared
        SharedWindow.instance = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        super.setUp()
    }

    @MainActor
    private enum SharedWindow { static var instance: NSWindow! }

    /// ENG-1 → ENG-2 → ENG-3, each 2 days. ENG-4 takes 2 days and waits on nothing, so it has slack.
    private static func sample() -> (data: TestAppData, snap: ProjectSnapshot, plan: PlanModel) {
        let d = TestAppData()
        let today = Self.today, ref = Self.ref, todo = Self.todo
        func item(_ n: Int) -> Item {
            Item(id: "i\(n)", key: "ENG-\(n)", title: "Item \(n)", url: "https://plane/ENG-\(n)", statusOptionId: todo.id, fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: today, activityAt: today, commentCount: 0, lastComment: nil, mentionsMe: false,
                 epicId: EpicID(rawValue: "e1"))
        }
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "ENG", title: "Board", url: "", closed: false),
                                   statusOptions: [todo], items: (1...4).map(item), fetchedAt: today,
                                   epics: [Epic(id: EpicID(rawValue: "e1"), title: "Epic", state: .active, url: "u", project: ref)])
        d.projectStore.seed(snap)
        for n in 1...4 { d.projectStore.relations.seed("ENG-\(n)", (n == 2 || n == 3) ? [ItemRelation(kind: .blockedBy, item: item(n - 1).ref(in: ref)!)] : []) }
        return (d, snap, PlanModel.build(data: d, snap: snap, controls: PlanControls(), today: today))
    }

    override func setUp() {
        let s = Self.sample()
        plan = s.plan
        let layout = PlanMapLayout.build(plan.graph, schedule: plan.schedule, grouping: .epicLanes)
        let model = PlanMapModel.build(layout, graph: plan.graph, schedule: plan.schedule, signals: plan.signals, label: { PlanMapModel.spoken($0, plan: plan) })
        map = PlanMapView(model, plan: plan, transform: .identity)
        map.onSelect = { [weak map] k in map?.selected = k }
        win = SharedWindow.instance
        win.contentView!.subviews.forEach { $0.removeFromSuperview() }
        win.contentView!.addSubview(map)
        map.frame = NSRect(x: 0, y: 0, width: 1100, height: 700)
    }

    /// The middle of the node of a key, in the points of the view.
    private func center(_ key: String) -> CGPoint {
        let n = map.model.node(key)!, t = map.transform, c = map.canvas
        return CGPoint(x: c.minX + t.tx + n.frame.midX * t.k, y: c.minY + t.ty + n.frame.midY * t.k)
    }

    private func mouseDown(at p: CGPoint, clickCount: Int, modifiers: NSEvent.ModifierFlags = []) {
        let e = NSEvent.mouseEvent(with: .leftMouseDown, location: map.convert(p, to: nil), modifierFlags: modifiers, timestamp: 0,
                                   windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 0)!
        map.mouseDown(with: e)
    }

    private func key(_ code: UInt16) {
        map.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
    }

    func testDoubleClickOpensTheItem() {
        var opened: [String] = []
        map.onOpen = { opened.append("\($0) \($1)") }
        mouseDown(at: center("ENG-2"), clickCount: 1)
        XCTAssertTrue(opened.isEmpty, "a click only selects")
        XCTAssertEqual(map.selected, "ENG-2")
        mouseDown(at: center("ENG-2"), clickCount: 2)
        XCTAssertEqual(opened, ["ENG-2 false"])
    }

    func testOptionDoubleClickOpensTheTracker() {
        var opened: [String] = []
        map.onOpen = { opened.append("\($0) \($1)") }
        mouseDown(at: center("ENG-3"), clickCount: 2, modifiers: [.option])
        XCTAssertEqual(opened, ["ENG-3 true"])
    }

    func testReturnOpensTheFocusedNode() {
        var opened: [String] = []
        map.onOpen = { k, _ in opened.append(k) }
        map.focusKey = "ENG-3"
        key(36)
        XCTAssertEqual(opened, ["ENG-3"])
        key(49)
        XCTAssertEqual(map.selected, "ENG-3", "Space selects the focused node and does not open it")
        XCTAssertEqual(opened.count, 1)
    }

    func testZeroKeyFits() {
        map.transform = PlanCanvasTransform(k: 2.5, tx: -300, ty: -80)
        key(29)
        XCTAssertEqual(map.transform, PlanCanvasTransform.fit(content: map.model.size, in: map.canvas.size))
    }

    /// The canvas view takes part in Auto Layout, so it fills the page that holds it. With autoresizing masks it
    /// would pull the page to the size of its own frame.
    func testCanvasViewFillsThePageThatHoldsIt() {
        XCTAssertFalse(map.translatesAutoresizingMaskIntoConstraints)
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 959, height: 600))
        page.addSubview(map)
        NSLayoutConstraint.activate([
            map.leadingAnchor.constraint(equalTo: page.leadingAnchor), map.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            map.topAnchor.constraint(equalTo: page.topAnchor), map.bottomAnchor.constraint(equalTo: page.bottomAnchor),
        ])
        page.layoutSubtreeIfNeeded()
        XCTAssertEqual(map.frame, NSRect(x: 0, y: 0, width: 959, height: 600))
        XCTAssertEqual(map.canvas, NSRect(x: 176, y: 26, width: 959 - 176, height: 600 - 26), "the gutter is 176 points and the ruler 26")
    }

    /// The VoiceOver label of a key on the map.
    func testAccessibilityLabelHasKeyStateAndSlack() {
        let groups = (map.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        XCTAssertEqual(groups.count, 1, "one group for the lane")
        XCTAssertEqual(groups.first?.accessibilityLabel(), "Epic, 4 open, 3 critical")
        let labels = (groups.first?.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        XCTAssertEqual(labels, [
            "ENG-1, Item 1, ready, \(plan.date(0)) to \(plan.date(1)), critical",
            "ENG-4, Item 4, ready, \(plan.date(0)) to \(plan.date(1)), slack 4 days",
            "ENG-2, Item 2, waits for 1, \(plan.date(2)) to \(plan.date(3)), critical",
            "ENG-3, Item 3, waits for 2, \(plan.date(4)) to \(plan.date(5)), critical",
        ], "lane order: day, then row")
    }
}
