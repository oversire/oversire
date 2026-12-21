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
    private var data: TestAppData!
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
        data = s.data
        plan = s.plan
        PlanSelection.keys["ENG"] = nil
        PlanSelection.many["ENG"] = nil
        PlanMapPane.views = [:]
        PlanMapPane.preset = nil
        map = Self.mapView(plan)
        map.onSelection = { [weak map] in map?.selection = $0 }
        win = SharedWindow.instance
        win.contentView!.subviews.forEach { $0.removeFromSuperview() }
        win.contentView!.addSubview(map)
        map.frame = NSRect(x: 0, y: 0, width: 1100, height: 700)
    }

    /// The view on the plan, at 100 percent, with the origin of the content at the origin of the canvas.
    private static func mapView(_ plan: PlanModel) -> PlanMapView {
        let layout = PlanMapLayout.build(plan.graph, schedule: plan.schedule, grouping: .epicLanes)
        let model = PlanMapModel.build(layout, graph: plan.graph, schedule: plan.schedule, signals: plan.signals, label: { PlanMapModel.spoken($0, plan: plan) })
        return PlanMapView(model, plan: plan, transform: .identity)
    }

    /// The frame of the node of a key, in the points of the view.
    private func rect(_ key: String, in map: PlanMapView? = nil) -> CGRect {
        let m = map ?? self.map as PlanMapView, n = m.model.node(key)!, t = m.transform, c = m.canvas
        return CGRect(x: c.minX + t.tx + n.frame.minX * t.k, y: c.minY + t.ty + n.frame.minY * t.k, width: n.frame.width * t.k, height: n.frame.height * t.k)
    }

    private func center(_ key: String, in map: PlanMapView? = nil) -> CGPoint {
        let r = rect(key, in: map)
        return CGPoint(x: r.midX, y: r.midY)
    }

    /// A mouse event at a point of a map view. The point is in the points of that view.
    private func mouse(_ type: NSEvent.EventType, at p: CGPoint, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = [],
                       in map: PlanMapView? = nil) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: (map ?? self.map).convert(p, to: nil), modifierFlags: modifiers, timestamp: 0,
                           windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 0)!
    }

    private func click(_ key: String, modifiers: NSEvent.ModifierFlags = [], count: Int = 1, in map: PlanMapView? = nil) {
        (map ?? self.map).mouseDown(with: mouse(.leftMouseDown, at: center(key, in: map), clickCount: count, modifiers: modifiers, in: map))
    }

    private func key(_ code: UInt16) {
        map.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
    }

    func testDoubleClickOpensTheItem() {
        var opened: [String] = []
        map.onOpen = { opened.append("\($0) \($1)") }
        click("ENG-2")
        XCTAssertTrue(opened.isEmpty, "a click only selects")
        XCTAssertEqual(map.selection.keys, ["ENG-2"])
        click("ENG-2", count: 2)
        XCTAssertEqual(opened, ["ENG-2 false"])
    }

    func testOptionDoubleClickOpensTheTracker() {
        var opened: [String] = []
        map.onOpen = { opened.append("\($0) \($1)") }
        click("ENG-3", modifiers: [.option], count: 2)
        XCTAssertEqual(opened, ["ENG-3 true"])
    }

    func testReturnOpensTheFocusedNode() {
        var opened: [String] = []
        map.onOpen = { k, _ in opened.append(k) }
        map.focusKey = "ENG-3"
        key(36)
        XCTAssertEqual(opened, ["ENG-3"])
        XCTAssertEqual(map.selection.keys, ["ENG-3"], "Return selects only the focused node")
        key(76)
        XCTAssertEqual(opened, ["ENG-3", "ENG-3"], "the Enter key does the same")
    }

    func testSpaceTogglesTheFocusedItem() {
        var opened: [String] = []
        map.onOpen = { k, _ in opened.append(k) }
        map.focusKey = "ENG-1"
        key(49)
        XCTAssertEqual(map.selection.keys, ["ENG-1"], "Space selects the focused node and does not open it")
        key(49)
        XCTAssertTrue(map.selection.keys.isEmpty, "Space removes the focused node")
        XCTAssertTrue(opened.isEmpty)
        key(48)                                                  // Tab: the place goes to the next item, ENG-4
        XCTAssertEqual(map.focusKey, "ENG-4")
        key(49)
        XCTAssertEqual(map.selection.keys, ["ENG-4"])
    }

    func testShiftClickAddsAndEscClears() {
        var got: [MapSelection] = []
        map.onSelection = { got.append($0) }
        click("ENG-1")
        click("ENG-2", modifiers: [.shift])
        XCTAssertEqual(got.map { $0.keys.sorted() }, [["ENG-1"], ["ENG-1", "ENG-2"]], "⇧ click adds the item")
        XCTAssertEqual(got.last?.anchor, "ENG-2")
        click("ENG-2", modifiers: [.command])
        XCTAssertEqual(map.selection.keys, ["ENG-1"], "⌘ click removes the item again")
        XCTAssertEqual(map.selection.anchor, "ENG-1", "the anchor is the key that stays")
        click("ENG-3", modifiers: [.shift, .option])
        XCTAssertEqual(map.selection.keys, ["ENG-1", "ENG-3"])
        XCTAssertEqual(got.count, 4)
        var clears = 0
        map.onHover = { target, _ in if target == nil { clears += 1 } }
        key(53)
        XCTAssertTrue(map.selection.keys.isEmpty, "Esc clears the selection")
        XCTAssertEqual(got.last, MapSelection(), "Esc tells the new selection")
        XCTAssertEqual(clears, 1, "Esc also closes the tip")
    }

    func testDragRectangleAddsTheNodesInside() {
        var got: [MapSelection] = []
        map.onSelection = { got.append($0) }
        let a = rect("ENG-1"), b = rect("ENG-4")
        let from = CGPoint(x: a.minX - 10, y: a.minY - 6), to = CGPoint(x: a.maxX + 16, y: b.maxY + 8)
        XCTAssertTrue(map.canvas.contains(from), "the drag starts on the canvas")
        map.mouseDown(with: mouse(.leftMouseDown, at: from, modifiers: [.shift]))
        XCTAssertTrue(got.isEmpty, "the down selects nothing")
        map.mouseDragged(with: mouse(.leftMouseDragged, at: to))
        XCTAssertEqual(map.rubberBand, CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y), "the rectangle draws while the pointer moves")
        XCTAssertEqual(map.transform, .identity, "a ⇧ drag does not pan")
        XCTAssertTrue(got.isEmpty, "the keys come when the pointer goes up")
        map.mouseUp(with: mouse(.leftMouseUp, at: to))
        XCTAssertEqual(got.map { $0.keys.sorted() }, [["ENG-1", "ENG-4"]], "the two nodes of the first day are in the rectangle")
        XCTAssertNil(map.rubberBand, "the rectangle goes after the drag")
        XCTAssertEqual(map.selection.anchor, "ENG-1", "the first key of the rectangle is the anchor")
        // A second rectangle adds its nodes to the selection.
        let wide = CGPoint(x: rect("ENG-2").maxX + 2, y: to.y)
        map.mouseDown(with: mouse(.leftMouseDown, at: from, modifiers: [.shift]))
        map.mouseDragged(with: mouse(.leftMouseDragged, at: wide))
        map.mouseUp(with: mouse(.leftMouseUp, at: wide))
        XCTAssertEqual(map.selection.keys, ["ENG-1", "ENG-2", "ENG-4"])
        XCTAssertEqual(map.selection.anchor, "ENG-1", "the anchor stays")
        XCTAssertEqual(got.count, 2)
    }

    /// A ⇧ drag that touches no node changes nothing.
    func testEmptyRectangleChangesNothing() {
        var got: [MapSelection] = []
        map.onSelection = { got.append($0) }
        click("ENG-3")
        let p = CGPoint(x: 900, y: 400)
        map.mouseDown(with: mouse(.leftMouseDown, at: p, modifiers: [.shift]))
        map.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: 950, y: 440)))
        XCTAssertEqual(map.selection.keys, ["ENG-3"], "a rectangle with no node adds nothing and clears nothing")
        XCTAssertEqual(got.count, 1)
        XCTAssertNil(map.rubberBand)
    }

    /// A click on the canvas clears the selection. The down alone does not clear it, so a pan can follow.
    func testClickOnTheCanvasClearsButAPanDoesNot() {
        var got: [MapSelection] = []
        map.onSelection = { got.append($0) }
        click("ENG-2")
        click("ENG-3", modifiers: [.shift])
        let p = CGPoint(x: 900, y: 400)
        map.mouseDown(with: mouse(.leftMouseDown, at: p))
        XCTAssertEqual(map.selection.keys, ["ENG-2", "ENG-3"])
        map.mouseUp(with: mouse(.leftMouseUp, at: p))
        XCTAssertTrue(map.selection.keys.isEmpty, "a click on the canvas with no modifier clears")
        XCTAssertEqual(got.last, MapSelection())
        click("ENG-2")
        let far = CGPoint(x: p.x - 60, y: p.y + 20)
        map.mouseDown(with: mouse(.leftMouseDown, at: p))
        map.mouseDragged(with: mouse(.leftMouseDragged, at: far))
        map.mouseUp(with: mouse(.leftMouseUp, at: far))
        XCTAssertEqual(map.selection.keys, ["ENG-2"], "a pan keeps the selection")
        XCTAssertNotEqual(map.transform, .identity, "the drag pans")
        map.mouseDown(with: mouse(.leftMouseDown, at: p, modifiers: [.command]))
        map.mouseUp(with: mouse(.leftMouseUp, at: p, modifiers: [.command]))
        XCTAssertEqual(map.selection.keys, ["ENG-2"], "a ⌘ click on the canvas does not clear")
    }

    /// The selection stays when the pane builds again. The Map keeps it by project, and `keys` holds its anchor.
    func testSelectionSurvivesABuild() {
        let first = pane(plan, host: MapHost(data))
        let map1 = first.descendant { $0 is PlanMapView } as! PlanMapView
        click("ENG-1", in: map1)
        click("ENG-2", modifiers: [.shift], in: map1)
        click("ENG-4", modifiers: [.shift], in: map1)
        click("ENG-4", modifiers: [.shift], in: map1)
        XCTAssertEqual(PlanSelection.many["ENG"]?.keys, ["ENG-1", "ENG-2"])
        XCTAssertEqual(PlanSelection.keys["ENG"], "ENG-2", "the anchor is the selection of the Timeline")
        // A key that leaves the map goes from the selection.
        PlanSelection.many["ENG"]?.click("ENG-9", extend: true)
        let second = pane(plan, host: MapHost(data))
        let map2 = second.descendant { $0 is PlanMapView } as! PlanMapView
        XCTAssertEqual(map2.selection.keys, ["ENG-1", "ENG-2"], "the new pane starts with the selection")
        XCTAssertEqual(map2.selection.anchor, "ENG-2")
        XCTAssertEqual(PlanSelection.many["ENG"]?.keys, ["ENG-1", "ENG-2"], "ENG-9 is not on the map")
        XCTAssertEqual(map2.becomeFirstResponder(), true)
        XCTAssertEqual(map2.focusKey, "ENG-2", "the keyboard starts at the anchor")
        let bar = second.descendant { $0.identifier?.rawValue == "map-sel-bar" }
        XCTAssertEqual(bar?.isHidden, false)
        XCTAssertEqual(bar?.accessibilityLabel(), "2 selected: ENG-1, ENG-2", "the keys are in map order")
    }

    /// With no selection of many keys, the Map takes the key that the Timeline selected.
    func testTheMapTakesTheKeyOfTheTimeline() {
        PlanSelection.keys["ENG"] = "ENG-4"
        let p = pane(plan, host: MapHost(data))
        let m = p.descendant { $0 is PlanMapView } as! PlanMapView
        XCTAssertEqual(m.selection.keys, ["ENG-4"])
        XCTAssertEqual(PlanSelection.many["ENG"]?.keys, ["ENG-4"])
    }

    /// VoiceOver: the press of a node is a click, and a selected node says that it is selected.
    func testAccessibilityPressSelectsAndSelectedIsAValue() {
        var opened: [String] = []
        map.onOpen = { k, _ in opened.append(k) }
        click("ENG-1")
        func element(_ key: String) -> NSAccessibilityElement? {
            let groups = (map.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
            return groups.first?.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }.first { $0.accessibilityLabel()?.hasPrefix(key + ",") == true }
        }
        XCTAssertEqual(element("ENG-1")?.isAccessibilitySelected(), true)
        XCTAssertEqual(element("ENG-2")?.isAccessibilitySelected(), false)
        XCTAssertEqual(element("ENG-2")?.accessibilityPerformPress(), true)
        XCTAssertTrue(opened.isEmpty, "the press selects. It does not open")
        XCTAssertEqual(map.selection.keys, ["ENG-2"], "the press is a click with no modifier")
        XCTAssertEqual(element("ENG-2")?.isAccessibilitySelected(), true)
        XCTAssertEqual(element("ENG-1")?.isAccessibilitySelected(), false)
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

    /// A pane on the plan, in the window of the tests, laid out.
    private func pane(_ plan: PlanModel, host: PlanHost) -> PlanMapPane {
        let pane = PlanMapPane(plan, controls: PlanControls(), host: host)
        let root = win.contentView!
        root.subviews.forEach { $0.removeFromSuperview() }
        root.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.leadingAnchor.constraint(equalTo: root.leadingAnchor), pane.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pane.topAnchor.constraint(equalTo: root.topAnchor), pane.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        root.layoutSubtreeIfNeeded()
        return pane
    }
}
