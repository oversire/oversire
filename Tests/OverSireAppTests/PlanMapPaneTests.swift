import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
private final class PaneHost: PlanHost {
    let data: AppData
    init(_ data: AppData) { self.data = data }
    func go(_ r: Route) {}
    func planChanged() {}
    func show(plan segment: PlanView.Segment, focus key: String?, epic: EpicID?) {}
}

@MainActor
final class PlanMapPaneTests: XCTestCase {
    /// The app, one window and the sample cost half a second the first time. They come here, so no test pays for them.
    override class func setUp() {
        _ = NSApplication.shared
        SharedWindow.instance = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 820), styleMask: [.titled], backing: .buffered, defer: true)
        _ = PlanMapSample.shared
        super.setUp()
    }

    @MainActor
    private enum SharedWindow { static var instance: NSWindow! }

    private var pane: PlanMapPane!
    private var plan: PlanModel!
    private var map: PlanMapView!
    private var strip: PlanCriticalStrip!

    override func setUp() {
        super.setUp()
        let s = PlanMapSample.shared
        plan = s.plan
        PlanSelection.keys["OVERSIRE"] = nil
        PlanSelection.many["OVERSIRE"] = nil
        PlanMapPane.views = [:]
        PlanMapPane.preset = nil
        pane = PlanMapPane(plan, controls: PlanControls(), host: PaneHost(s.data))
        map = pane.descendant { $0 is PlanMapView } as? PlanMapView
        strip = pane.descendant { $0 is PlanCriticalStrip } as? PlanCriticalStrip
        let root = SharedWindow.instance.contentView!
        root.subviews.forEach { $0.removeFromSuperview() }
        root.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.leadingAnchor.constraint(equalTo: root.leadingAnchor), pane.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pane.topAnchor.constraint(equalTo: root.topAnchor), pane.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        root.layoutSubtreeIfNeeded()
    }

    /// A mouse event of the map view at a point of that view.
    private func mouse(_ type: NSEvent.EventType, at p: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        let e = NSEvent.mouseEvent(with: type, location: map.convert(p, to: nil), modifierFlags: modifiers, timestamp: 0,
                                   windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        switch type {
        case .leftMouseDown: map.mouseDown(with: e)
        case .leftMouseDragged: map.mouseDragged(with: e)
        case .leftMouseUp: map.mouseUp(with: e)
        default: break
        }
    }

    /// A click on the node of a key, with the modifier keys of a real click.
    private func click(_ key: String, modifiers: NSEvent.ModifierFlags = []) {
        let n = map.model.node(key)!, c = map.canvas, t = map.transform
        mouse(.leftMouseDown, at: CGPoint(x: c.minX + t.tx + n.frame.midX * t.k, y: c.minY + t.ty + n.frame.midY * t.k), modifiers: modifiers)
    }

    /// A click on the canvas at a point of the map view: the mouse goes down and up at the same point.
    private func click(at p: CGPoint) {
        mouse(.leftMouseDown, at: p)
        mouse(.leftMouseUp, at: p)
    }

    private var bar: NSView? { pane.descendant { $0.identifier?.rawValue == "map-sel-bar" } }

    /// The text fields of the bar, from left to right.
    private var barTexts: [String] { bar?.subviews.first?.subviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? [] }

    /// True when the node of the key is fully in the canvas, past the gutter and the ruler.
    private func shows(_ key: String) -> Bool {
        guard let n = map.model.node(key) else { return false }
        let c = map.canvas, t = map.transform
        let r = CGRect(x: c.minX + t.tx + n.frame.minX * t.k, y: c.minY + t.ty + n.frame.minY * t.k, width: n.frame.width * t.k, height: n.frame.height * t.k)
        return c.contains(r)
    }

    func testFindSelectsByNumberOrKey() {
        XCTAssertNotNil(map)
        XCTAssertTrue(map.selection.isEmpty)
        XCTAssertEqual(pane.find("432"), "OVERSIRE-432", "a number is a key of the project")
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-432"])
        XCTAssertEqual(PlanSelection.keys["OVERSIRE"], "OVERSIRE-432")
        XCTAssertEqual(pane.find(" oversire-432 "), "OVERSIRE-432", "the key has no case")
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-432"])
        XCTAssertEqual(pane.find("SLING-940"), "SLING-940", "a full key also selects a node of another project")
        XCTAssertEqual(map.selection.keys, ["SLING-940"])
        XCTAssertNil(pane.find("999"), "an unknown number changes nothing")
        XCTAssertNil(pane.find("CAR-1"), "an unknown key changes nothing")
        XCTAssertNil(pane.find(""), "an empty field changes nothing")
        XCTAssertEqual(map.selection.keys, ["SLING-940"])
        XCTAssertEqual(PlanSelection.keys["OVERSIRE"], "SLING-940")
        // A find is a click: the selection of many keys becomes one key.
        click(PlanMapSample.key(431), modifiers: [.shift])
        click(PlanMapSample.key(432), modifiers: [.shift])
        XCTAssertEqual(map.selection.keys.count, 3)
        XCTAssertEqual(pane.find("435"), PlanMapSample.key(435))
        XCTAssertEqual(map.selection.keys, [PlanMapSample.key(435)], "the find selects only its key")
    }

    /// The found node comes into view: the canvas pans to it.
    func testFindBringsTheNodeIntoView() {
        map.transform = PlanCanvasTransform(k: 2, tx: 8, ty: 6)
        XCTAssertFalse(shows(PlanMapSample.key(436)), "at 200 percent, the end of the path is out of the canvas")
        XCTAssertEqual(pane.find("436"), "OVERSIRE-436")
        XCTAssertTrue(shows(PlanMapSample.key(436)))
        XCTAssertEqual(map.focusKey, "OVERSIRE-436", "the arrow keys continue from the found node")
    }

    /// Return in the field starts the find. The links count names the outside links.
    func testFindFieldAndLinksCount() {
        let views = pane.toolbarViews()
        let field = views.compactMap { $0 as? PlanFindField }.first
        XCTAssertNotNil(field)
        XCTAssertEqual(field?.accessibilityLabel(), "Find an item on the map")
        field?.stringValue = "431"
        XCTAssertEqual(field?.control(field!, textView: NSTextView(frame: .zero), doCommandBy: #selector(NSResponder.insertNewline(_:))), true)
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-431"])
        let links = views.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("Links ") }
        // 8 drawn edges between the items of the project, 2 links to items of other projects.
        XCTAssertEqual(links?.stringValue, "Links 8 + 2 external")
        XCTAssertEqual(links?.accessibilityLabel(),
                       "8 links between the items of this project, 2 links to items of other projects. The links through other items do not draw.")
    }

    /// The strip shows the critical path of the plan. Its click selects the key and brings the node into view.
    func testStripPicksAndCenters() {
        XCTAssertEqual(strip?.text, "◆ Critical path · 10 days · ends \(plan.date(9))")
        map.transform = PlanCanvasTransform(k: 2, tx: 8, ty: 6)
        XCTAssertTrue(strip?.press(PlanMapSample.key(436)) == true)
        XCTAssertEqual(map.selection.keys, [PlanMapSample.key(436)])
        XCTAssertTrue(shows(PlanMapSample.key(436)))
        XCTAssertFalse(strip?.press("OVERSIRE-999") == true)
        // A chip of the strip is a click: the selection of many keys becomes one key.
        click(PlanMapSample.key(431))
        click(PlanMapSample.key(432), modifiers: [.shift])
        XCTAssertEqual(map.selection.keys.count, 2)
        XCTAssertTrue(strip?.press(PlanMapSample.key(436)) == true)
        XCTAssertEqual(map.selection.keys, [PlanMapSample.key(436)])
    }

    /// The bar floats at the bottom of the map. One key shows the key and its title. Many keys show the count and the
    /// keys in map order.
    func testSelectionBarShowsOneKeyOrTheCount() {
        XCTAssertEqual(bar?.isHidden, true, "no selection, no bar")
        click(PlanMapSample.key(432))
        XCTAssertEqual(bar?.isHidden, false)
        XCTAssertEqual(barTexts, [PlanMapSample.key(432), "Sync from Mac"])
        XCTAssertEqual(bar?.accessibilityLabel(), "Selected: OVERSIRE-432, Sync from Mac")
        click(PlanMapSample.key(436))
        click(PlanMapSample.key(432), modifiers: [.shift])
        click(PlanMapSample.key(431), modifiers: [.shift])
        XCTAssertEqual(barTexts, ["3 selected", "OVERSIRE-431, OVERSIRE-432, OVERSIRE-436"], "the keys are in map order: by the start day")
        XCTAssertEqual(bar?.accessibilityLabel(), "3 selected: OVERSIRE-431, OVERSIRE-432, OVERSIRE-436")
        XCTAssertEqual(PlanSelection.many["OVERSIRE"], map.selection, "the pane keeps the selection")
        XCTAssertEqual(PlanSelection.keys["OVERSIRE"], PlanMapSample.key(431), "the anchor is the last clicked key")
        // × clears.
        let clear = bar?.descendant { $0.identifier?.rawValue == "map-sel-clear" } as? NSButton
        XCTAssertEqual(clear?.accessibilityLabel(), "Clear the selection")
        clear?.performClick(nil)
        XCTAssertTrue(map.selection.isEmpty)
        XCTAssertEqual(bar?.isHidden, true)
        XCTAssertNil(PlanSelection.keys["OVERSIRE"])
        // An item of another project names its project when OverSire does not watch it.
        click("sling-940")
        XCTAssertEqual(barTexts, ["SLING-940", "SLING · state unknown"], "a key has no case")
        XCTAssertEqual(bar?.accessibilityLabel(), "Selected: SLING-940, SLING · state unknown")
        click("TREBI-917")
        XCTAssertEqual(barTexts, ["TREBI-917", "Hub schema · item of Trebi"], "a blocker in a watched project has its title")
    }

    /// The bar shows at most 6 keys, then "+N". VoiceOver gets each key.
    func testSelectionBarShowsSixKeysThenTheRest() {
        for k in [436, 432, 433, 440, 435, 437, 431] { click(PlanMapSample.key(k), modifiers: [.shift]) }
        XCTAssertEqual(map.selection.keys.count, 7)
        XCTAssertEqual(barTexts, ["7 selected", "OVERSIRE-431, OVERSIRE-437, OVERSIRE-440, OVERSIRE-432, OVERSIRE-433, OVERSIRE-435 +1"],
                       "the same start day: the graph order, then the key order")
        XCTAssertEqual(bar?.accessibilityLabel(), "7 selected: OVERSIRE-431, OVERSIRE-437, OVERSIRE-440, OVERSIRE-432, OVERSIRE-433, OVERSIRE-435, OVERSIRE-436")
        XCTAssertNil(bar?.descendant { ["map-sel-plan", "map-sel-ship", "map-sel-together", "map-sel-queue"].contains($0.identifier?.rawValue ?? "") },
                     "the buttons of the actions come with the menu of OVERSIRE-1086")
        XCTAssertEqual(bar?.subviews.first?.subviews.filter { $0 is NSButton }.count, 1, "only × is a button")
    }

    /// "Select its chain" adds the blockers and the dependents of the key, also through other items.
    func testSelectItsChainAddsBlockersAndDependents() {
        click(PlanMapSample.key(433))
        pane.selectChain(of: PlanMapSample.key(433))
        XCTAssertEqual(map.selection.keys, Set([431, 440, 432, 433, 434, 439].map(PlanMapSample.key)), "431 and 440 block 432, which blocks 433. 434 and 439 wait on 433")
        XCTAssertEqual(map.selection.anchor, PlanMapSample.key(433), "the anchor is the clicked key")
        XCTAssertEqual(bar?.accessibilityLabel(), "6 selected: OVERSIRE-431, OVERSIRE-440, OVERSIRE-432, OVERSIRE-433, OVERSIRE-434, OVERSIRE-439")
        XCTAssertEqual(PlanSelection.many["OVERSIRE"], map.selection)
        // The chain of another key joins the selection.
        pane.selectChain(of: PlanMapSample.key(436))
        XCTAssertEqual(map.selection.keys, Set([431, 440, 432, 433, 434, 439, 435, 436].map(PlanMapSample.key)), "432 also blocks 435, which blocks 436")
        // With no selection, the chain is the selection and its first key is the anchor.
        click(at: CGPoint(x: 5, y: 5))
        XCTAssertTrue(map.selection.isEmpty)
        pane.selectChain(of: PlanMapSample.key(441))
        XCTAssertEqual(map.selection.keys, Set([440, 441].map(PlanMapSample.key)))
        XCTAssertEqual(map.selection.anchor, PlanMapSample.key(440))
    }

    /// The chip of each selected key of the critical path shows that it is selected.
    func testStripShowsEachSelectedKey() {
        click(PlanMapSample.key(432))
        click(PlanMapSample.key(436), modifiers: [.shift])
        func value(_ key: String) -> String? { (strip?.descendant { ($0 as? Chiplet)?.accessibilityLabel() == key } as? Chiplet)?.accessibilityValue() as? String }
        XCTAssertEqual(value(PlanMapSample.key(432)), "selected")
        XCTAssertEqual(value(PlanMapSample.key(436)), "selected")
        XCTAssertNil(value(PlanMapSample.key(431)), "431 is on the path, but not selected")
        map.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                           characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!)
        XCTAssertTrue(map.selection.isEmpty, "Esc clears the selection of the pane")
        XCTAssertNil(value(PlanMapSample.key(432)))
    }

    /// A node of another project has its own tip: the project, the state and its links to the items of the project.
    func testOutsideNodeShowsItsTip() {
        map.preset(.node("SLING-940"))
        let tip = pane.descendant { $0 is PlanItemTip } as? PlanItemTip
        XCTAssertEqual(tip?.content, .outside("SLING-940"))
        XCTAssertEqual(tip?.accessibilityLabel(), "SLING-940, item, SLING, state unknown")
        map.preset(.node(PlanMapSample.key(432)))
        let item = pane.descendant { $0 is PlanItemTip } as? PlanItemTip
        XCTAssertEqual(item?.content, .item("OVERSIRE-432"))
        XCTAssertTrue(item?.accessibilityLabel()?.contains("◆ critical") == true)
    }
}
