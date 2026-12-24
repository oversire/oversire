import AppKit
import OverSireCore
import OverSireSync
import OverSireTestKit
import RuntimeDaemon
import XCTest
@testable import OverSireApp

@MainActor
private final class MenuHost: PlanHost {
    let data: AppData
    var routes: [Route] = []
    init(_ data: AppData) { self.data = data }
    func go(_ r: Route) { routes.append(r) }
    func planChanged() {}
    func show(plan segment: PlanView.Segment, focus key: String?, epic: EpicID?) {}
}

private final class Keys: CredentialKeeping, @unchecked Sendable {
    func get(_ key: String) -> String? { "t" }
    func set(_ key: String, _ value: String) {}
}

/// The words of the map for VoiceOver.
private let mapWords = "Dependency map. Arrow keys move between items. Tab goes to the next item. Return opens an item. "
    + "Space adds it to the selection or removes it. Shift click and Shift drag select many items. Escape clears the selection. "
    + "Plus and minus zoom. Zero fits the map. Shift F10 shows a menu of actions."

/// The menu of the Map (OVERSIRE-1086): the view opens it at a node, and `MapMenu` runs the entries.
@MainActor
final class MapMenuTests: XCTestCase {
    private enum SharedWindow { static var instance: NSWindow! }

    private var win: NSWindow!
    private var plan: PlanModel!
    private var map: PlanMapView!
    private var host: MenuHost!
    private var menu: MapMenu!
    private var saved: ProjectsConfig?
    private var savedMachines: MachineHub?
    private var hub: MachineHub?
    private var daemon: FakeDaemon?
    private final class Sent: @unchecked Sendable { var calls: [MemberCallRequest] = [] }
    private var sent: Sent?
    private var savedForward: (@Sendable (MemberCallRequest) async throws -> AppCallResult)?

    /// The app, one window and the sample cost half a second the first time. They come here, so no test pays for them.
    override class func setUp() {
        _ = NSApplication.shared
        SharedWindow.instance = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        _ = PlanMapSample.shared
        super.setUp()
    }

    override func setUp() {
        super.setUp()
        plan = PlanMapSample.shared.plan
        PlanSelection.keys["OVERSIRE"] = nil
        PlanSelection.many["OVERSIRE"] = nil
        PlanMapPane.views = [:]
        PlanMapPane.preset = nil
        host = MenuHost(PlanMapSample.shared.data)
        map = Self.mapView(plan)
        win = SharedWindow.instance
        win.contentView!.subviews.forEach { $0.removeFromSuperview() }
        win.contentView!.addSubview(map)
        map.frame = NSRect(x: 0, y: 0, width: 1100, height: 700)
        menu = MapMenu(host: host, snap: plan.snap, graph: plan.graph, schedule: plan.schedule)
        menu.anchor = map
        menu.selection = { [weak map] in map?.selection ?? MapSelection() }
        menu.onSelect = { [weak map] in map?.selection = $0 }
    }

    override func tearDown() {
        PageToast.current?.dismiss()
        MachineSheets.open?.dismiss()
        StartDialog.open?.close()
        if let w = win.attachedSheet { win.endSheet(w) }
        MapMany.planTogether = nil
        MapMany.shipInOrder = nil
        MapMany.addToQueue = nil
        if let saved {
            ENV.machines = savedMachines
            PROJECTS_CFG = saved
            RUNBOOKS.set([])
            host.data.actions.forward = savedForward
        }
        self.saved = nil
        hub = nil
        daemon = nil
        sent = nil
        super.tearDown()
    }

    /// The view on the plan, at 100 percent, with the origin of the content at the origin of the canvas.
    private static func mapView(_ plan: PlanModel) -> PlanMapView {
        let layout = PlanMapLayout.build(plan.graph, schedule: plan.schedule, grouping: .epicLanes)
        let model = PlanMapModel.build(layout, graph: plan.graph, schedule: plan.schedule, signals: plan.signals, label: { PlanMapModel.spoken($0, plan: plan) })
        return PlanMapView(model, plan: plan, transform: .identity)
    }

    private func center(_ key: String) -> CGPoint {
        let n = map.model.node(key)!, t = map.transform, c = map.canvas
        return CGPoint(x: c.minX + t.tx + n.frame.midX * t.k, y: c.minY + t.ty + n.frame.midY * t.k)
    }

    /// A mouse event of the map view at a point of that view.
    private func mouse(_ type: NSEvent.EventType, at p: CGPoint, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: map.convert(p, to: nil), modifierFlags: modifiers, timestamp: 0, windowNumber: win.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
    }

    private func click(_ key: String, modifiers: NSEvent.ModifierFlags = []) {
        map.mouseDown(with: mouse(.leftMouseDown, at: center(key), modifiers: modifiers))
    }

    /// ⇧ clicks on each key after the first.
    private func select(_ keys: [String]) {
        for (i, k) in keys.enumerated() { click(k, modifiers: i == 0 ? [] : [.shift]) }
    }

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        map.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: win.windowNumber,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
    }

    /// The VoiceOver button of a node.
    private func element(_ key: String) -> NSAccessibilityElement? {
        let groups = (map.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        return groups.flatMap { $0.accessibilityChildren() ?? [] }.compactMap { $0 as? NSAccessibilityElement }.first { $0.accessibilityLabel()?.hasPrefix(key + ",") == true }
    }

    private var tracker: String { ENV.trackerName(plan.snap.summary.ref.account) }

    // MARK: The view opens the menu

    func testRightClickOnAnUnselectedNodeSelectsIt() {
        click("OVERSIRE-432")
        var got: [(MapSelection, String, CGPoint)] = []
        map.onMenu = { got.append(($0, $1, $2)) }
        let p = center("OVERSIRE-433")
        XCTAssertNil(map.menu(for: mouse(.rightMouseDown, at: p)), "the pane pops the menu up, so AppKit gets no menu")
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-433"], "a right-click on a node that is not selected selects only that node")
        XCTAssertEqual(map.selection.anchor, "OVERSIRE-433")
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got[0].1, "OVERSIRE-433")
        XCTAssertEqual(got[0].2, p, "the menu opens at the pointer")
        XCTAssertEqual(got[0].0, map.selection, "the menu gets the new selection")
        XCTAssertEqual(map.focusKey, "OVERSIRE-433", "the keys go on from the node")
        XCTAssertTrue(win.firstResponder === map)
    }

    func testRightClickOnASelectedNodeKeepsTheSelection() {
        select(["OVERSIRE-432", "OVERSIRE-436", "OVERSIRE-431"])
        var got: [String] = []
        map.onMenu = { _, k, _ in got.append(k) }
        _ = map.menu(for: mouse(.rightMouseDown, at: center("OVERSIRE-436")))
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-432", "OVERSIRE-436", "OVERSIRE-431"], "the selection of many keys stays")
        XCTAssertEqual(map.selection.anchor, "OVERSIRE-431", "the anchor stays")
        XCTAssertEqual(got, ["OVERSIRE-436"])
    }

    func testRightClickOnEmptySpaceOpensNoMenu() {
        click("OVERSIRE-432")
        var calls = 0
        map.onMenu = { _, _, _ in calls += 1 }
        XCTAssertNil(map.menu(for: mouse(.rightMouseDown, at: CGPoint(x: 5, y: 5))))
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-432"])
        XCTAssertEqual(map.focusKey, "OVERSIRE-432")
    }

    /// A ⌃ click on a node changes no selection: the menu selects, as a right-click does.
    func testControlClickKeepsASelectionOfManyKeys() {
        select(["OVERSIRE-432", "OVERSIRE-436"])
        var got: [String] = []
        map.onMenu = { _, k, _ in got.append(k) }
        let e = mouse(.leftMouseDown, at: center("OVERSIRE-436"), modifiers: [.control])
        map.mouseDown(with: e)
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-432", "OVERSIRE-436"], "the click alone changes nothing")
        XCTAssertTrue(got.isEmpty, "the menu comes from menu(for:), which AppKit calls after the click")
        _ = map.menu(for: e)
        XCTAssertEqual(got, ["OVERSIRE-436"])
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-432", "OVERSIRE-436"])
    }

    func testShiftF10OpensTheMenuAtTheFocusedNode() {
        click("OVERSIRE-432")
        var got: [(String, CGPoint)] = []
        map.onMenu = { _, k, p in got.append((k, p)) }
        map.focusKey = "OVERSIRE-433"
        key(109)
        XCTAssertTrue(got.isEmpty, "F10 alone does nothing")
        key(109, [.shift])
        XCTAssertEqual(got.map(\.0), ["OVERSIRE-433"])
        let r = map.rect(of: "OVERSIRE-433")
        XCTAssertEqual(got[0].1, CGPoint(x: r.maxX - 10, y: r.maxY - 4), "the menu opens at the bottom right of the node")
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-433"], "the focused node that is not selected becomes the selection")
        // A focused node in a selection of many keys keeps the selection.
        select(["OVERSIRE-432", "OVERSIRE-436"])
        map.focusKey = "OVERSIRE-436"
        key(110)
        XCTAssertEqual(got.count, 2, "the context menu key does the same")
        XCTAssertEqual(got[1].0, "OVERSIRE-436")
        XCTAssertEqual(map.selection.keys, ["OVERSIRE-432", "OVERSIRE-436"])
        // With no keyboard place, the key goes on.
        map.focusKey = nil
        key(109, [.shift])
        XCTAssertEqual(got.count, 2)
    }

    func testCopyKeysWritesTheMapOrder() throws {
        let pasteboard = try XCTUnwrap(NSPasteboard(name: NSPasteboard.Name("MapMenuTests.copy")))
        menu.pasteboard = pasteboard
        map.onCopyKeys = { [weak self, weak map] keys in
            if let self, let map { self.menu.perform(.copyKeys(keys), anchor: map) }
        }
        select(["OVERSIRE-436", "OVERSIRE-432", "OVERSIRE-431"])
        let c = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: win.windowNumber, context: nil,
                                 characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
        XCTAssertTrue(win.makeFirstResponder(nil))
        XCTAssertFalse(map.performKeyEquivalent(with: c), "the map must have the key focus")
        XCTAssertTrue(win.makeFirstResponder(map))
        XCTAssertTrue(map.performKeyEquivalent(with: c))
        XCTAssertEqual(pasteboard.string(forType: .string), "OVERSIRE-431 OVERSIRE-432 OVERSIRE-436", "the keys are in map order, separated by spaces")
        XCTAssertEqual(PageToast.current?.text, "Copied OVERSIRE-431 OVERSIRE-432 OVERSIRE-436")
        // With no selected key, the command goes on.
        key(53)
        XCTAssertTrue(map.selection.isEmpty)
        XCTAssertFalse(map.performKeyEquivalent(with: c))
        XCTAssertEqual(pasteboard.string(forType: .string), "OVERSIRE-431 OVERSIRE-432 OVERSIRE-436", "the pasteboard does not change")
    }

    /// VoiceOver: the menu action of a node opens the menu. The press only selects, so the menu has "Open".
    func testAccessibilityShowsTheMenuAtANode() throws {
        select(["OVERSIRE-432", "OVERSIRE-436"])
        var got: [(MapSelection, String)] = []
        map.onMenu = { s, k, _ in got.append((s, k)) }
        let blocker = try XCTUnwrap(element("OVERSIRE-433"))
        XCTAssertTrue(blocker.accessibilityPerformShowMenu())
        let dependent = try XCTUnwrap(element("OVERSIRE-436"))
        XCTAssertTrue(dependent.accessibilityPerformShowMenu())
        XCTAssertEqual(got.map(\.1), ["OVERSIRE-433", "OVERSIRE-436"])
        XCTAssertEqual(got[0].0.keys, ["OVERSIRE-433"], "a node that is not selected becomes the selection")
        XCTAssertEqual(got[1].0.keys, ["OVERSIRE-436"], "a selected node keeps the selection")
        XCTAssertEqual(map.accessibilityLabel(), mapWords)
    }

    // MARK: The entries and the native menu

    func testTheNativeMenuListsTheEntries() {
        click("OVERSIRE-432")
        let m = menu.menu(for: map.selection, external: false)
        XCTAssertFalse(m.autoenablesItems, "the entries say themselves when they are off")
        XCTAssertTrue(m.delegate === menu)
        XCTAssertEqual(m.items.compactMap { $0.identifier?.rawValue },
                       ["map-menu-open", "map-menu-openInTracker", "map-menu-plan", "map-menu-ship", "map-menu-oneSession", "map-menu-pin",
                        "map-menu-selectChains", "map-menu-addBlocker", "map-menu-copyKeys"], "no feature for many items, no queue entry")
        XCTAssertEqual(m.items.map(\.title), ["Open", "Open in \(tracker)", "", "Plan (runbook Plan)", "Ship (runbook Ship)", "One session…",
                                              "Pin first in the queue", "", "Select its chain", "Add a blocker…", "Copy key"])
        XCTAssertTrue(m.items.filter { $0.identifier != nil }.allSatisfy(\.isEnabled), "the default config has the Plan and Ship runbooks")
        let copy = m.items.first { $0.identifier?.rawValue == "map-menu-copyKeys" }!
        XCTAssertEqual(copy.keyEquivalent, "c")
        XCTAssertEqual(copy.keyEquivalentModifierMask, .command)
        XCTAssertEqual(m.items.first { $0.identifier?.rawValue == "map-menu-addBlocker" }?.toolTip,
                       "Asks for a key of any project of the tracker workspace. OVERSIRE-432 waits for that item.")
    }

    func testTheMenuOfManyItemsShowsEscAndRunsAnEntry() throws {
        MapMany.planTogether = { keys, _, _, _ in XCTAssertEqual(keys, ["OVERSIRE-431", "OVERSIRE-432", "OVERSIRE-436"]) }
        MapMany.shipInOrder = { _, _, _ in }
        MapMany.addToQueue = { _, _, _ in }
        select(["OVERSIRE-436", "OVERSIRE-432", "OVERSIRE-431"])
        let m = menu.menu(for: map.selection, external: false)
        XCTAssertEqual(m.items.compactMap { $0.title }, ["Plan 3 together", "Ship 3 in map order", "Add 3 to the queue (in map order)", "Pin first in the queue", "",
                                                         "Select their chains", "Copy keys", "Clear the selection"])
        XCTAssertEqual(m.items.first { $0.identifier?.rawValue == "map-menu-planTogether" }?.isEnabled, true)
        XCTAssertEqual(m.items.first { $0.identifier?.rawValue == "map-menu-clear" }?.keyEquivalent, "\u{1b}", "Esc shows on Clear")
        let pin = try XCTUnwrap(m.items.first { $0.identifier?.rawValue == "map-menu-pin" })
        XCTAssertEqual(pin.toolTip, "Pins OVERSIRE-431 to the top of the queue of OVERSIRE.")
        // An item runs its action through the menu.
        let chain = try XCTUnwrap(m.items.first { $0.identifier?.rawValue == "map-menu-selectChains" })
        _ = NSApp.sendAction(chain.action!, to: chain.target, from: chain)
        XCTAssertEqual(map.selection.keys, Set([431, 440, 432, 433, 434, 439, 435, 436].map(PlanMapSample.key)), "the three keys and their chains")
        let clear = try XCTUnwrap(m.items.first { $0.identifier?.rawValue == "map-menu-clear" })
        _ = NSApp.sendAction(clear.action!, to: clear.target, from: clear)
        XCTAssertTrue(map.selection.isEmpty, "Clear the selection empties the selection")
    }

    func testTheExternalMenuLinksTheEntriesToTheGraph() {
        click("TREBI-917")
        let m = menu.menu(for: map.selection, external: true)
        XCTAssertEqual(m.items.compactMap { $0.identifier?.rawValue }, ["map-menu-open", "map-menu-openInTracker", "map-menu-selectChains", "map-menu-removeLink", "map-menu-copyKeys"])
        XCTAssertEqual(m.items.first { $0.identifier?.rawValue == "map-menu-removeLink" }?.title, "Remove the link", "433 waits for TREBI-917")
        // "Remove the link" asks first.
        var asked: [String] = []
        menu.confirmRemove = { info, window, _ in
            asked.append(info)
            XCTAssertTrue(window === self.win)
        }
        menu.perform(.removeLink(from: "OVERSIRE-433", to: "TREBI-917"), anchor: map)
        XCTAssertEqual(asked, ["OVERSIRE-433 no longer waits for TREBI-917."])
        // A dependent of another project has its own link: 441 unblocks SLING-940.
        click("SLING-940")
        let dependent = menu.menu(for: map.selection, external: true)
        XCTAssertEqual(dependent.items.first { $0.identifier?.rawValue == "map-menu-removeLink" }?.toolTip, "SLING-940 no longer waits for OVERSIRE-441.")
    }

    func testSelectChainsAddsTheChain() {
        click("OVERSIRE-433")
        menu.perform(.selectChains(["OVERSIRE-433"]), anchor: map)
        XCTAssertEqual(map.selection.keys, Set([431, 440, 432, 433, 434, 439].map(PlanMapSample.key)), "431 and 440 block 432, which blocks 433. 434 and 439 wait on 433")
        XCTAssertEqual(map.selection.anchor, PlanMapSample.key(433), "the anchor is the clicked key")
        // The chain of an item of another project is the item and the chains of the items of the project that link to it.
        menu.perform(.selectChains(["TREBI-917"]), anchor: map)
        XCTAssertEqual(map.selection.keys, Set([431, 440, 432, 433, 434, 439].map(PlanMapSample.key) + ["TREBI-917"]))
        // Many keys: each chain joins.
        key(53)
        XCTAssertTrue(map.selection.isEmpty)
        menu.perform(.selectChains([PlanMapSample.key(436), PlanMapSample.key(433)]), anchor: map)
        XCTAssertEqual(map.selection.keys, Set([431, 440, 432, 433, 434, 439, 435, 436].map(PlanMapSample.key)))
        menu.perform(.clear, anchor: map)
        XCTAssertTrue(map.selection.isEmpty)
    }

    func testOpenGoesToTheItemPage() {
        menu.perform(.open("OVERSIRE-432"), anchor: map)
        XCTAssertEqual(host.routes, [.item("OVERSIRE-432", .overview)])
        menu.perform(.open("TREBI-917"), anchor: map)
        XCTAssertEqual(host.routes.last, .item("TREBI-917", .overview), "an item of another watched project opens too")
    }

    func testTheCommandsOfManyItemsCallTheirHandlers() {
        var got: [[String]] = [], projects: [String] = [], snaps: [String] = [], windows: [NSWindow?] = []
        MapMany.planTogether = { keys, p, snap, w in got.append(keys); projects.append(p.identifier); snaps.append(snap.summary.identifier); windows.append(w) }
        MapMany.shipInOrder = { keys, p, w in got.append(["ship"] + keys); projects.append(p.identifier); windows.append(w) }
        MapMany.addToQueue = { keys, p, w in got.append(["queue"] + keys); projects.append(p.identifier); windows.append(w) }
        let keys = ["OVERSIRE-431", "OVERSIRE-432"]
        for a in [MapAction.planTogether(keys), .shipInOrder(keys), .addToQueue(keys), .addToQueue([keys[0]])] { menu.perform(a, anchor: map) }
        XCTAssertEqual(got, [keys, ["ship"] + keys, ["queue"] + keys, ["queue", keys[0]]], "the keys are in upper case, in map order, with one path for one item")
        XCTAssertEqual(projects, ["OVERSIRE", "OVERSIRE", "OVERSIRE", "OVERSIRE"], "the project of the map")
        XCTAssertEqual(snaps, ["OVERSIRE"], "Plan N together gets the snapshot too")
        XCTAssertEqual(windows.count, 4)
        XCTAssertTrue(windows.allSatisfy { $0 === win })
        // With the handlers, the entries show and are on.
        var s = MapSelection()
        s.click("OVERSIRE-432", extend: false)
        s.click("OVERSIRE-431", extend: true)
        XCTAssertEqual(menu.entries(for: s, external: false).compactMap { $0.action?.name }, ["planTogether", "shipInOrder", "addToQueue", "pin", "selectChains", "copyKeys", "clear"])
        s.click("OVERSIRE-431", extend: false)
        XCTAssertEqual(menu.entries(for: s, external: false).compactMap { $0.action?.name },
                       ["open", "openInTracker", "plan", "ship", "oneSession", "addToQueue", "pin", "selectChains", "addBlocker", "copyKeys"])
    }

    // MARK: The entries of one item

    func testPlanRunsThePlanRunbookOfTheProject() async throws {
        try await useDaemon()
        menu.perform(.plan("OVERSIRE-431"), anchor: map)
        let sent = try XCTUnwrap(sent)
        let started = await Wait.until { !sent.calls.isEmpty }
        XCTAssertTrue(started, "the daemon got the start")
        XCTAssertEqual(sent.calls.map(\.action), ["runbook.start"])
        XCTAssertEqual(sent.calls.first?.args, .object(["key": .string("OVERSIRE-431"), "id": .string("plan")]), "the Plan runbook of the project")
        let shown = await Wait.until { await MainActor.run { PageToast.current?.text == "Plan runs on OVERSIRE-431" } }
        XCTAssertTrue(shown, "the start shows a toast")
        let toast = try XCTUnwrap(PageToast.current)
        XCTAssertEqual(toast.button?.title, "Open")
        toast.button?.onClick?()
        XCTAssertEqual(host.routes, [.item("OVERSIRE-431", .runbook)], "Open goes to the Runbook tab of the item")
        XCTAssertTrue(PageToast.current == nil, "the toast goes after its action")
    }

    func testShipRunsTheShipRunbookOfTheProject() async throws {
        try await useDaemon()
        menu.perform(.ship("OVERSIRE-431"), anchor: map)
        let sent = try XCTUnwrap(sent)
        let started = await Wait.until { !sent.calls.isEmpty }
        XCTAssertTrue(started, "the daemon got the start")
        XCTAssertEqual(sent.calls.first?.args, .object(["key": .string("OVERSIRE-431"), "id": .string("ship")]), "the Ship runbook of the project")
        let shown = await Wait.until { await MainActor.run { PageToast.current?.text == "Ship runs on OVERSIRE-431" } }
        XCTAssertTrue(shown, "the start shows a toast")
    }

    func testOneSessionOpensTheStartDialog() {
        menu.perform(.oneSession("OVERSIRE-432"), anchor: map)
        let dialog = StartDialog.open
        XCTAssertEqual(dialog?.model.run, .one)
        XCTAssertEqual(dialog?.model.paneTitle.hasPrefix("OVERSIRE-432"), true)
        dialog?.close()
        XCTAssertNil(StartDialog.open)
    }

    func testAddABlockerOpensASheetThatListsTheOpenItems() throws {
        let item = try XCTUnwrap(plan.snap.items.first { $0.key == "OVERSIRE-433" })
        var got: [String] = []
        MapBlockerSheet.present(over: win, item: item, snap: plan.snap, graph: plan.graph) { got.append($0) }
        let sheet = MachineSheets.open
        XCTAssertEqual(sheet?.title, "Add a blocker to OVERSIRE-433")
        let field = sheet?.contentView?.descendant { ($0 as? NSTextField)?.isEditable == true } as? NSTextField
        XCTAssertEqual(field?.accessibilityLabel(), "Blocker key")
        XCTAssertEqual(sheet?.primaryButton?.isEnabled, false, "Add needs a key")
        let table = sheet?.contentView?.descendant { $0 is NSTableView } as? NSTableView
        XCTAssertEqual(table?.numberOfRows, 11, "the open items of the project, with no item that is a blocker of 433")
        XCTAssertEqual((table?.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField)?.stringValue, "OVERSIRE-431 · Store schema")
        field?.stringValue = "sling-940"
        field?.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(table?.numberOfRows, 0, "a key of another project is not in the list, but Add is on")
        XCTAssertEqual(sheet?.primaryButton?.isEnabled, true)
        sheet?.primaryButton?.onClick?()
        XCTAssertEqual(got, ["SLING-940"], "Add gives the key in upper case")
        XCTAssertNil(MachineSheets.open, "the sheet closes")
    }

    func testAddABlockerRunsTheRelationAction() async throws {
        let rig = try await EpicRig()
        let calls = ForwardCalls()
        rig.d.actions.forward = calls.forward
        let host = MenuHost(rig.d)
        let menu = try await rigMenu(rig, host: host)
        menu.perform(.addBlocker(rig.items[1].key), anchor: map)
        let sheet = MachineSheets.open
        XCTAssertEqual(sheet?.title, "Add a blocker to FAKE-2")
        let table = sheet?.contentView?.descendant { $0 is NSTableView } as? NSTableView
        XCTAssertEqual(table?.numberOfRows, 2, "FAKE-1 and FAKE-3 are open. FAKE-2 is the item itself")
        table?.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let field = sheet?.contentView?.descendant { ($0 as? NSTextField)?.isEditable == true } as? NSTextField
        XCTAssertEqual(field?.stringValue, "FAKE-1", "a click on an item puts its key in the field")
        sheet?.primaryButton?.onClick?()
        _ = await Wait.until { !calls.actions.isEmpty }
        XCTAssertEqual(calls.actions, ["item.relate"])
        XCTAssertEqual(calls.args, [.object(["key": .string("FAKE-2"), "kind": .string("blockedBy"), "other": .string("FAKE-1")])], "FAKE-2 waits for FAKE-1")
    }

    func testRemoveLinkAsksThenRemovesTheRelation() async throws {
        let rig = try await EpicRig()
        let calls = ForwardCalls()
        rig.d.actions.forward = calls.forward
        let host = MenuHost(rig.d)
        let menu = try await rigMenu(rig, host: host)
        // Cancel: the relation stays.
        menu.confirmRemove = { info, window, yes in
            XCTAssertEqual(info, "FAKE-2 no longer waits for FAKE-1.")
            XCTAssertTrue(window === self.win)
        }
        menu.perform(.removeLink(from: rig.items[1].key, to: rig.items[0].key), anchor: map)
        // Remove: the daemon gets the removal.
        menu.confirmRemove = { _, _, yes in yes() }
        menu.perform(.removeLink(from: rig.items[1].key, to: rig.items[0].key), anchor: map)
        _ = await Wait.until { !calls.actions.isEmpty }
        XCTAssertEqual(calls.args, [.object(["key": .string("FAKE-2"), "kind": .string("blockedBy"), "other": .string("FAKE-1"), "remove": .bool(true)])])
    }

    func testPinPutsTheFirstKeyAtTheTopOfTheQueue() async throws {
        let rig = try await EpicRig()
        let calls = ForwardCalls()
        rig.d.actions.forward = calls.forward
        let host = MenuHost(rig.d)
        let menu = try await rigMenu(rig, host: host)
        menu.perform(.pin([rig.items[0].key, rig.items[1].key]), anchor: map)
        _ = await Wait.until { !calls.actions.isEmpty }
        XCTAssertEqual(calls.actions, ["queue.pin"])
        XCTAssertEqual(calls.args, [.object(["key": .string(rig.items[0].key), "off": .bool(false)])], "the first key in map order goes to the top")
    }

    // MARK: Rigs

    /// The daemon of this Mac runs the sessions (as StartDialogTests). The map is the anchor of the starts.
    private func useDaemon() async throws {
        saved = PROJECTS_CFG
        savedMachines = ENV.machines
        var cfg = ProjectsConfig()
        cfg.setOrcaRoot(plan.snap.summary, "/src/oversire")
        PROJECTS_CFG = cfg
        let fake = FakeDaemon()
        var info = fake.info
        info.features = [DaemonInfo.launchTabs]
        fake.info = info
        let hub = MachineHub(local: DaemonClient(base: DaemonClient.loopback, token: nil, http: fake), keychain: Keys(), http: fake, cache: nil)
        hub.config = { MachinesConfig() }
        hub.pause = { _ in await Task.yield() }
        hub.use([MachineLink(machine: "mba", base: DaemonClient.loopback, token: nil, local: true)])
        ENV.machines = hub
        daemon = fake
        self.hub = hub
        let sent = Sent()
        self.sent = sent
        savedForward = host.data.actions.forward
        host.data.actions.forward = { r in
            sent.calls.append(r)
            return AppCallResult(id: "m", status: .ok, summary: "")
        }
        try await hub.runtime("mba")?.refresh()
    }

    /// A menu on the project of a rig with a fake tracker: the relation and queue actions reach the tracker.
    /// `host` must live as long as the menu: the menu holds it weakly.
    private func rigMenu(_ rig: EpicRig, host: MenuHost) async throws -> MapMenu {
        let snap = try XCTUnwrap(rig.d.projectStore.snapshot("FAKE"))
        let relations = await MainActor.run { rig.d.projectStore.relations.byKey }
        let graph = PlanGraph.build(snap, epics: snap.epics ?? [], relations: relations, signals: PlanSignals(), today: Date(), scope: .project)
        let menu = MapMenu(host: host, snap: snap, graph: graph, schedule: nil)
        menu.anchor = map
        return menu
    }
}
