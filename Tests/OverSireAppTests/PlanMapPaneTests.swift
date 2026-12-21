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

    /// True when the node of the key is fully in the canvas, past the gutter and the ruler.
    private func shows(_ key: String) -> Bool {
        guard let n = map.model.node(key) else { return false }
        let c = map.canvas, t = map.transform
        let r = CGRect(x: c.minX + t.tx + n.frame.minX * t.k, y: c.minY + t.ty + n.frame.minY * t.k, width: n.frame.width * t.k, height: n.frame.height * t.k)
        return c.contains(r)
    }

    func testFindSelectsByNumberOrKey() {
        XCTAssertNotNil(map)
        XCTAssertNil(map.selected)
        XCTAssertEqual(pane.find("432"), "OVERSIRE-432", "a number is a key of the project")
        XCTAssertEqual(map.selected, "OVERSIRE-432")
        XCTAssertEqual(PlanSelection.keys["OVERSIRE"], "OVERSIRE-432")
        XCTAssertEqual(pane.find(" oversire-432 "), "OVERSIRE-432", "the key has no case")
        XCTAssertEqual(map.selected, "OVERSIRE-432")
        XCTAssertEqual(pane.find("SLING-940"), "SLING-940", "a full key also selects a node of another project")
        XCTAssertEqual(map.selected, "SLING-940")
        XCTAssertNil(pane.find("999"), "an unknown number changes nothing")
        XCTAssertNil(pane.find("CAR-1"), "an unknown key changes nothing")
        XCTAssertNil(pane.find(""), "an empty field changes nothing")
        XCTAssertEqual(map.selected, "SLING-940")
        XCTAssertEqual(PlanSelection.keys["OVERSIRE"], "SLING-940")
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
        XCTAssertEqual(map.selected, "OVERSIRE-431")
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
        XCTAssertEqual(map.selected, "OVERSIRE-436")
        XCTAssertTrue(shows(PlanMapSample.key(436)))
        XCTAssertFalse(strip?.press("OVERSIRE-999") == true)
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
