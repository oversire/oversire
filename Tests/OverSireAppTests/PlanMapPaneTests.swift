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

    /// The buttons of the bar, from left to right.
    private var barButtons: [NSButton] { bar?.subviews.first?.subviews.compactMap { $0 as? NSButton } ?? [] }

    /// The titles of the buttons of the bar. × is an icon button with no title of its own.
    private var barTitles: [String] { barButtons.compactMap { ($0 as? ActionButton)?.title } }

    /// A pane on a host that lives as long as the pane: the pane holds its host weakly.
    private func hostedPane() -> (PlanMapPane, PaneHost) {
        let host = PaneHost(PlanMapSample.shared.data)
        let p = PlanMapPane(plan, controls: PlanControls(), host: host)
        let root = SharedWindow.instance.contentView!
        root.subviews.forEach { $0.removeFromSuperview() }
        root.addSubview(p)
        NSLayoutConstraint.activate([
            p.leadingAnchor.constraint(equalTo: root.leadingAnchor), p.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            p.topAnchor.constraint(equalTo: root.topAnchor), p.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        root.layoutSubtreeIfNeeded()
        return (p, host)
    }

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
        XCTAssertEqual(barButtons.compactMap { $0.identifier?.rawValue }, ["map-sel-clear"], "with no command for many items in the build, the bar has only ×")
    }

    /// The bar shows the buttons of the menu (OVERSIRE-1086). A button shows only when its entry is on.
    func testSelectionBarShowsTheButtonsOfTheMenu() {
        func ids() -> [String] { barButtons.compactMap { $0.identifier?.rawValue } }
        // The pane holds its host weakly, and the buttons run through the host: keep the host.
        let (kept, host) = hostedPane()
        defer { withExtendedLifetime(host) {} }
        pane = kept
        map = pane.descendant { $0 is PlanMapView } as? PlanMapView
        click(PlanMapSample.key(436))
        XCTAssertEqual(ids(), ["map-sel-open", "map-sel-plan", "map-sel-ship", "map-sel-clear"])
        XCTAssertEqual(barTitles, ["Open", "Plan", "Ship"])
        XCTAssertEqual(barButtons.first { $0.identifier?.rawValue == "map-sel-open" }?.accessibilityLabel(), "Open: Opens the item page.")
        XCTAssertEqual(barButtons.first { $0.identifier?.rawValue == "map-sel-ship" }?.toolTip, "Runs the Ship runbook of the project.")
        // With no command for many items in the build, a selection of many keys has no button.
        click(PlanMapSample.key(432), modifiers: [.shift])
        XCTAssertEqual(ids(), ["map-sel-clear"])
        XCTAssertEqual(barTitles, [])
        // With the commands, the bar shows them.
        var planned: [[String]] = []
        MapMany.planTogether = { keys, _, _, _ in planned.append(keys) }
        MapMany.shipInOrder = { _, _, _ in }
        MapMany.addToQueue = { _, _, _ in }
        defer { MapMany.planTogether = nil; MapMany.shipInOrder = nil; MapMany.addToQueue = nil }
        click(PlanMapSample.key(431), modifiers: [.shift])
        XCTAssertEqual(ids(), ["map-sel-together", "map-sel-ship", "map-sel-queue", "map-sel-clear"])
        XCTAssertEqual(barTitles, ["Plan 3 together", "Ship 3 in map order", "Add 3 to the queue"])
        XCTAssertEqual(barButtons.first { $0.identifier?.rawValue == "map-sel-together" }?.accessibilityLabel(),
                       "Plan 3 together: One session plans the items together.")
        (barButtons.first { $0.identifier?.rawValue == "map-sel-together" } as? ActionButton)?.onClick?()
        XCTAssertEqual(planned, [[PlanMapSample.key(431), PlanMapSample.key(432), PlanMapSample.key(436)]], "the keys are in map order")
        // An item of another project has Open only.
        click("sling-940")
        XCTAssertEqual(ids(), ["map-sel-open", "map-sel-clear"])
    }

    /// For `--uishots`: the menu of the selection as a plain view at the node. It lists the entries of the menu.
    func testMenuPreviewListsTheEntriesOfTheMenu() throws {
        /// The titles of the entries of a preview, from top to bottom.
        func titles(_ v: MapMenuPreview) -> [String] { v.subviews.first?.subviews.compactMap { $0.accessibilityLabel() } ?? [] }
        let tracker = ENV.trackerName(plan.snap.summary.ref.account)
        click(PlanMapSample.key(432))
        let v = pane.showMenuPreview(at: PlanMapSample.key(432))
        XCTAssertEqual(v.accessibilityLabel(), "Map menu")
        XCTAssertEqual(titles(v), ["Open", "Open in \(tracker)", "Plan (runbook Plan)", "Ship (runbook Ship)", "One session…",
                                   "Pin first in the queue", "Select its chain", "Add a blocker…", "Copy key"])
        XCTAssertEqual(v.frame.width, MapMenuPreview.minWidth, "a narrow menu takes the least width")
        // It sits at the bottom right of the node and stays in the canvas, above the bar.
        let r = map.convert(map.rect(of: PlanMapSample.key(432)), to: pane)
        let box = try XCTUnwrap(map.superview).frame
        let bar = try XCTUnwrap(self.bar).convert(self.bar!.bounds, to: pane)
        let c = CGRect(x: box.minX + 4, y: box.minY + 4, width: box.width - 8, height: bar.minY - 8 - box.minY - 4)
        XCTAssertEqual(v.frame.minX, min(max(c.minX, r.maxX + 4), max(c.minX, c.maxX - v.frame.width)))
        XCTAssertEqual(v.frame.minY, min(max(c.minY, r.maxY - 4), max(c.minY, c.maxY - v.frame.height)))
        XCTAssertTrue(c.contains(v.frame), "the preview covers neither the strip, nor the bar, nor the legend")
        // An item of another project gets its own menu.
        click("SLING-940")
        XCTAssertEqual(titles(pane.showMenuPreview(at: "SLING-940")), ["Open", "Open in \(tracker)", "Select its chain", "Remove the link", "Copy key"])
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
