import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
private final class FakePlanHost: PlanHost {
    let data: AppData
    var went: [Route] = []
    var shown: [(PlanView.Segment, String?, EpicID?)] = []

    init(_ data: AppData) { self.data = data }
    func go(_ r: Route) { went.append(r) }
    func planChanged() {}
    func show(plan segment: PlanView.Segment, focus key: String?, epic: EpicID?) { shown.append((segment, key, epic)) }
}

@MainActor
final class PlanSummaryCardTests: XCTestCase {
    private var win: NSWindow!
    private var host: FakePlanHost!
    private var view: PlanSummaryView!
    private var model: PlanModel!

    override func setUp() {
        _ = NSApplication.shared
        let d = TestAppData()
        let snap = EpicFixture.snap()
        d.projectStore.seed(snap)
        host = FakePlanHost(d)
        let controls = PlanControls()
        model = PlanModel.build(data: d, snap: snap, controls: controls)
        view = PlanSummaryView(model, controls: controls, host: host)
        win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 900), styleMask: [.titled], backing: .buffered, defer: true)
        win.contentView!.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: win.contentView!.leadingAnchor),
                                     view.trailingAnchor.constraint(equalTo: win.contentView!.trailingAnchor),
                                     view.topAnchor.constraint(equalTo: win.contentView!.topAnchor)])
        win.contentView!.layoutSubtreeIfNeeded()
    }

    private func all<V: NSView>(_ type: V.Type, in v: NSView) -> [V] {
        ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { all(type, in: $0) }
    }

    private var epic: Route { .epic(model.ident, model.summary.now[0].epic.rawValue, .overview) }

    private func card() -> EpicCard {
        let cards = all(EpicCard.self, in: view)
        XCTAssertFalse(cards.isEmpty)
        return cards[0]
    }

    private func click(_ v: NSView, at p: NSPoint) {
        let at = v.convert(p, to: nil)
        let e = NSEvent.mouseEvent(with: .leftMouseUp, location: at, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        v.mouseUp(with: e)
    }

    func testCardClickOpensTheEpic() {
        let c = card()
        click(c, at: NSPoint(x: 4, y: 4))
        XCTAssertEqual(host.went, [epic])
        XCTAssertTrue(host.shown.isEmpty)
    }

    func testShowOnMapKeepsItsOwnAction() {
        let map = all(ActionButton.self, in: card()).first { $0.title == "Show on map ›" }
        XCTAssertNotNil(map)
        map?.performClick(nil)
        XCTAssertEqual(host.shown.count, 1)
        XCTAssertEqual(host.shown.first?.0, .map)
        XCTAssertEqual(host.shown.first?.2, model.summary.now[0].epic)
        XCTAssertTrue(host.went.isEmpty)
    }

    func testTitleIsALinkToTheEpic() {
        let title = all(ActionButton.self, in: card()).first { $0.title == model.name(model.summary.now[0].epic) }
        XCTAssertNotNil(title)
        title?.performClick(nil)
        XCTAssertEqual(host.went, [epic])
    }

    func testKeyChipOpensTheItem() {
        let chip = all(Chiplet.self, in: card()).first { $0.accessibilityLabel()?.hasPrefix("Open ENG-") == true }
        XCTAssertNotNil(chip)
        let key = String(chip!.accessibilityLabel()!.dropFirst("Open ".count))
        click(chip!, at: NSPoint(x: 3, y: 3))
        XCTAssertEqual(host.went, [.item(key, .overview)], "the chip opens the item and not the epic")
        XCTAssertEqual(chip?.menu?.items.first?.title, "Copy \(key)")
    }

    func testReturnOnTheFocusedCardOpensTheEpic() {
        let c = card()
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                 characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        c.keyDown(with: e)
        XCTAssertEqual(host.went, [epic])
    }

    func testOpenEpicShowsOnHover() {
        let c = card()
        XCTAssertEqual(c.border, Palette.line)
        XCTAssertEqual(c.revealViews.first?.alphaValue, 0)
        c.reveal()
        XCTAssertEqual(c.border, Palette.acc)
        XCTAssertEqual(c.revealViews.first?.alphaValue, 1)
    }

    func testStepTextUsesTheItemTitle() {
        XCTAssertNotNil(model.graph.nodes["ENG-8"])
        XCTAssertEqual(model.stepText("ENG-8"), "Item 8")
        XCTAssertEqual(model.stepText("eng-8"), "Item 8")
    }
}
