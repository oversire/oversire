import OverSireCore
import XCTest
@testable import OverSireApp

/// The entries of the Map menu for one item, many items and an item of another project (OVERSIRE-1086).
final class MapMenuModelTests: XCTestCase {
    private let plan = Runbook(id: "plan", name: "Plan", steps: [])
    private let ship = Runbook(id: "ship", name: "Ship", steps: [])
    private let four = ["CAR-165", "CAR-166", "CAR-167", "CAR-168"]

    /// The menu of the project CAR, with each command of many items in the build.
    private func menu(_ selection: [String], external: Bool = false, plan: Runbook?, ship: Runbook?, tracker: String = "Plane", canPin: Bool = true,
                      live: @escaping (String) -> Bool = { _ in false }, queued: @escaping (String) -> Bool = { _ in false },
                      maxTogether: Int = MapMenuModel.maxTogether, together: Bool = true, shipMany: Bool = true, queueMany: Bool = true,
                      links: [MapLink] = []) -> [MapMenuEntry] {
        MapMenuModel.entries(selection: selection, external: external, project: "CAR", plan: plan, ship: ship, tracker: tracker, canPin: canPin, live: live,
                             queued: queued, maxTogether: maxTogether, together: together, shipMany: shipMany, queueMany: queueMany, links: links)
    }

    private func titles(_ e: [MapMenuEntry]) -> [String] { e.compactMap { $0.action == nil ? nil : $0.title } }

    /// The lines that are separators.
    private func rules(_ e: [MapMenuEntry]) -> [Int] { e.indices.filter { e[$0].action == nil } }

    private func entry(_ e: [MapMenuEntry], _ a: MapAction) -> MapMenuEntry? { e.first { $0.action?.name == a.name } }

    func testOneItemNamesTheRunbooks() {
        let e = menu(["CAR-165"], plan: plan, ship: ship)
        XCTAssertEqual(entry(e, .plan(""))?.title, "Plan (runbook Plan)")
        XCTAssertEqual(entry(e, .plan(""))?.action, .plan("CAR-165"))
        XCTAssertEqual(entry(e, .plan(""))?.help, "Runs Plan on CAR-165.")
        XCTAssertEqual(entry(e, .ship(""))?.title, "Ship (runbook Ship)")
        XCTAssertEqual(titles(e), ["Open", "Open in Plane", "Plan (runbook Plan)", "Ship (runbook Ship)", "One session…", "Add to the queue",
                                   "Pin first in the queue", "Select its chain", "Add a blocker…", "Copy key"])
        XCTAssertEqual(rules(e), [2, 8], "a line after the two Open entries and after the queue entries")
        XCTAssertTrue(e.filter { $0.action != nil }.allSatisfy(\.enabled))
        XCTAssertEqual(e.map { $0.key }, ["", "", "", "", "", "", "", "", "", "", "", "c"])
        XCTAssertEqual(entry(e, .openInTracker(""))?.action, .openInTracker("CAR-165"))
        XCTAssertEqual(entry(e, .oneSession(""))?.action, .oneSession("CAR-165"))
        XCTAssertEqual(entry(e, .addBlocker(""))?.action, .addBlocker("CAR-165"))
        XCTAssertEqual(entry(e, .addToQueue([]))?.action, .addToQueue(["CAR-165"]), "one item takes the same path as many items")
        XCTAssertEqual(entry(e, .selectChains([]))?.action, .selectChains(["CAR-165"]))
    }

    func testTheTrackerNamesTheOpenEntry() {
        let e = menu(["CAR-165"], plan: plan, ship: ship, tracker: "Jira")
        XCTAssertEqual(e[1].title, "Open in Jira")
        XCTAssertEqual(e[1].help, "Opens the item in Jira. ⌥ and a double-click does the same.")
    }

    func testNoPlanRunbookTurnsPlanOff() {
        let e = menu(["CAR-165"], plan: nil, ship: nil)
        XCTAssertEqual(entry(e, .plan(""))?.enabled, false)
        XCTAssertEqual(entry(e, .plan(""))?.help, "Pick a Plan runbook in the project settings")
        XCTAssertEqual(entry(e, .plan(""))?.title, "Plan (no runbook)")
        XCTAssertEqual(entry(e, .ship(""))?.enabled, false)
        XCTAssertEqual(entry(e, .ship(""))?.help, "Pick a Ship runbook in the project settings")
        XCTAssertEqual(entry(e, .oneSession(""))?.enabled, true, "One session needs no runbook")
    }

    func testManyItemsGiveTheManyEntriesInOrder() {
        let e = menu(four, plan: plan, ship: ship)
        XCTAssertEqual(titles(e), ["Plan 4 together", "Ship 4 in map order", "Add 4 to the queue (in map order)", "Pin first in the queue",
                                   "Select their chains", "Copy keys", "Clear the selection"])
        XCTAssertEqual(rules(e), [4])
        XCTAssertEqual(entry(e, .planTogether([]))?.action, .planTogether(four), "the keys are in map order")
        XCTAssertEqual(entry(e, .planTogether([]))?.help, "One session plans the 4 items together.")
        XCTAssertEqual(entry(e, .shipInOrder([]))?.action, .shipInOrder(four))
        XCTAssertEqual(entry(e, .shipInOrder([]))?.help, "4 groups, one for each item, in map order.")
        XCTAssertEqual(entry(e, .addToQueue([]))?.action, .addToQueue(four))
        XCTAssertEqual(entry(e, .addToQueue([]))?.help, "The items go into the queue in map order.")
        XCTAssertEqual(entry(e, .pin([]))?.action, .pin(["CAR-165"]), "the first key in map order")
        XCTAssertEqual(entry(e, .pin([]))?.help, "Pins CAR-165 to the top of the queue of CAR.")
        XCTAssertEqual(entry(e, .selectChains([]))?.action, .selectChains(four))
        XCTAssertEqual(entry(e, .copyKeys([]))?.action, .copyKeys(four))
        XCTAssertEqual(entry(e, .copyKeys([]))?.key, "c")
        XCTAssertEqual(entry(e, .clear)?.action, .clear)
        XCTAssertEqual(entry(e, .clear)?.key, "esc")
        XCTAssertTrue(e.filter { $0.action != nil }.allSatisfy(\.enabled))
    }

    func testPlanTogetherIsOffAboveTheLimit() {
        let many = (1...21).map { "CAR-\($0)" }
        let e = menu(many, plan: plan, ship: ship)
        XCTAssertEqual(entry(e, .planTogether([]))?.title, "Plan 21 together")
        XCTAssertEqual(entry(e, .planTogether([]))?.enabled, false)
        XCTAssertEqual(entry(e, .planTogether([]))?.help, "Plan at most 20 items together. Deselect some items.")
        XCTAssertEqual(entry(menu(Array(many.prefix(20)), plan: plan, ship: ship), .planTogether([]))?.enabled, true, "20 is the limit")
        XCTAssertEqual(entry(menu(many, plan: plan, ship: ship, maxTogether: 30), .planTogether([]))?.enabled, true, "the limit is a parameter")
        // One item of the project is not enough to plan together.
        let one = menu(["CAR-165", "SLING-40"], plan: plan, ship: ship)
        XCTAssertEqual(entry(one, .planTogether([]))?.enabled, false)
        XCTAssertEqual(entry(one, .planTogether([]))?.help, "Select two items of CAR or more.")
        XCTAssertTrue(entry(one, .shipInOrder([]))?.enabled == true, "Ship and Add take one item")
    }

    func testPlanTogetherIsOffWithALiveSession() {
        let e = menu(four, plan: plan, ship: ship, live: { $0 == "CAR-166" })
        XCTAssertEqual(entry(e, .planTogether([]))?.enabled, false)
        XCTAssertEqual(entry(e, .planTogether([]))?.help, "CAR-166 has a live session")
        XCTAssertTrue(entry(e, .shipInOrder([]))?.enabled == true, "a live session does not stop Ship")
        XCTAssertTrue(entry(e, .addToQueue([]))?.enabled == true)
        XCTAssertTrue(entry(menu(four, plan: plan, ship: ship, live: { $0 == "CAR-999" }), .planTogether([]))?.enabled == true)
    }

    func testAddToQueueCountsOnlyNewKeys() {
        let e = menu(four, plan: plan, ship: ship, queued: { ["CAR-167", "CAR-168"].contains($0) })
        XCTAssertEqual(entry(e, .addToQueue([]))?.title, "Add 2 to the queue (2 are in it)")
        XCTAssertEqual(entry(e, .addToQueue([]))?.action, .addToQueue(["CAR-165", "CAR-166"]))
        XCTAssertEqual(entry(e, .addToQueue([]))?.help, "The items go into the queue in map order. 2 are in the queue already.")
        XCTAssertEqual(entry(menu(four, plan: plan, ship: ship, queued: { $0 == "CAR-168" }), .addToQueue([]))?.title, "Add 3 to the queue (1 is in it)")
        XCTAssertEqual(entry(menu(four, plan: plan, ship: ship, queued: { $0 == "CAR-168" }), .addToQueue([]))?.help,
                       "The items go into the queue in map order. 1 is in the queue already.")
    }

    func testAllQueuedTurnsAddOff() {
        let e = menu(four, plan: plan, ship: ship, queued: { _ in true })
        XCTAssertEqual(entry(e, .addToQueue([]))?.enabled, false)
        XCTAssertEqual(entry(e, .addToQueue([]))?.title, "Add to the queue (all 4 are in it)")
        XCTAssertEqual(entry(e, .addToQueue([]))?.help, "All 4 items are in the queue.")
        let one = menu(["CAR-165"], plan: plan, ship: ship, queued: { _ in true })
        XCTAssertEqual(entry(one, .addToQueue([]))?.enabled, false)
        XCTAssertEqual(entry(one, .addToQueue([]))?.title, "Add to the queue")
        XCTAssertEqual(entry(one, .addToQueue([]))?.help, "CAR-165 is in the queue.")
    }

    func testPinShowsOnlyWhenTheQueueCanPin() {
        for s in [four, ["CAR-165"]] {
            XCTAssertNil(entry(menu(s, plan: plan, ship: ship, canPin: false), .pin([])))
            XCTAssertNotNil(entry(menu(s, plan: plan, ship: ship, canPin: true), .pin([])))
        }
    }

    func testExternalItemHasTheShortMenu() {
        let e = menu(["SLING-40"], external: true, plan: plan, ship: ship, links: [MapLink(from: "CAR-173", to: "SLING-40")])
        XCTAssertEqual(titles(e), ["Open", "Open in Plane", "Select its chain", "Remove the link", "Copy key"])
        XCTAssertEqual(rules(e), [2])
        XCTAssertEqual(entry(e, .open(""))?.action, .open("SLING-40"))
        XCTAssertEqual(entry(e, .openInTracker(""))?.action, .openInTracker("SLING-40"))
        XCTAssertEqual(entry(e, .selectChains([]))?.action, .selectChains(["SLING-40"]))
        XCTAssertEqual(entry(e, .removeLink(from: "", to: ""))?.action, .removeLink(from: "CAR-173", to: "SLING-40"))
        XCTAssertEqual(entry(e, .removeLink(from: "", to: ""))?.help, "CAR-173 no longer waits for SLING-40.")
        XCTAssertEqual(entry(e, .copyKeys([]))?.action, .copyKeys(["SLING-40"]))
        XCTAssertEqual(entry(e, .copyKeys([]))?.key, "c")
        for name in ["plan", "ship", "oneSession", "addToQueue", "pin", "addBlocker", "planTogether", "clear"] {
            XCTAssertNil(e.first { $0.action?.name == name }, "an item of another project has no entry \(name)")
        }
    }

    /// An item of another project can block one item of the project and wait for another. Each link gets its entry.
    func testExternalItemListsEachLink() {
        let e = menu(["SLING-40"], external: true, plan: plan, ship: ship,
                     links: [MapLink(from: "CAR-173", to: "SLING-40"), MapLink(from: "SLING-40", to: "CAR-176")])
        let removes = e.filter { $0.action?.name == "removeLink" }
        XCTAssertEqual(removes.map(\.title), ["Remove the link to CAR-173", "Remove the link to CAR-176"])
        XCTAssertEqual(removes.map(\.action), [.removeLink(from: "CAR-173", to: "SLING-40"), .removeLink(from: "SLING-40", to: "CAR-176")])
        XCTAssertEqual(removes.map(\.help), ["CAR-173 no longer waits for SLING-40.", "SLING-40 no longer waits for CAR-176."])
    }

    func testKeysOfAnotherProjectAreLeftOut() {
        let e = menu(["CAR-165", "CAR-166", "SLING-40"], plan: plan, ship: ship)
        XCTAssertEqual(entry(e, .planTogether([]))?.title, "Plan 2 together (1 of SLING is left out)")
        XCTAssertEqual(entry(e, .planTogether([]))?.action, .planTogether(["CAR-165", "CAR-166"]))
        XCTAssertEqual(entry(e, .shipInOrder([]))?.title, "Ship 2 in map order (1 of SLING is left out)")
        XCTAssertEqual(entry(e, .shipInOrder([]))?.action, .shipInOrder(["CAR-165", "CAR-166"]))
        XCTAssertEqual(entry(e, .addToQueue([]))?.title, "Add 2 to the queue (1 of SLING is left out)")
        XCTAssertEqual(entry(e, .addToQueue([]))?.action, .addToQueue(["CAR-165", "CAR-166"]))
        XCTAssertEqual(entry(e, .pin([]))?.action, .pin(["CAR-165"]))
        XCTAssertEqual(entry(e, .copyKeys([]))?.action, .copyKeys(["CAR-165", "CAR-166", "SLING-40"]), "Copy keys copies each selected key")
        XCTAssertEqual(entry(e, .selectChains([]))?.action, .selectChains(["CAR-165", "CAR-166", "SLING-40"]))
        XCTAssertEqual(entry(e, .clear)?.action, .clear)
        // Two items of other projects: a queued key of another project changes no count.
        let two = menu(["CAR-165", "SLING-40", "TREBI-12"], plan: plan, ship: ship, queued: { $0 == "SLING-40" })
        XCTAssertEqual(entry(two, .planTogether([]))?.title, "Plan 1 together (2 of SLING, TREBI are left out)")
        XCTAssertEqual(entry(two, .addToQueue([]))?.title, "Add 1 to the queue (2 of SLING, TREBI are left out)")
        XCTAssertEqual(entry(two, .addToQueue([]))?.help, "The items go into the queue in map order.")
        // No key of the project: the commands are off and Pin has no key.
        let none = menu(["SLING-40", "TREBI-12"], plan: plan, ship: ship)
        XCTAssertEqual(entry(none, .planTogether([]))?.title, "Plan 0 together (2 of SLING, TREBI are left out)")
        XCTAssertEqual(entry(none, .planTogether([]))?.enabled, false)
        XCTAssertEqual(entry(none, .shipInOrder([]))?.title, "Ship 0 in map order (2 of SLING, TREBI are left out)")
        XCTAssertEqual(entry(none, .shipInOrder([]))?.enabled, false)
        XCTAssertEqual(entry(none, .addToQueue([]))?.enabled, false)
        XCTAssertEqual(entry(none, .addToQueue([]))?.help, "Select an item of CAR.")
        XCTAssertNil(entry(none, .pin([])))
        XCTAssertEqual(entry(none, .selectChains([]))?.enabled, true)
    }

    /// A build without the features of OVERSIRE-1088 and OVERSIRE-1089 shows no dead entry.
    func testTheCommandsOfManyItemsNeedTheirFeature() {
        let e = menu(four, plan: plan, ship: ship, together: false, shipMany: false, queueMany: false)
        XCTAssertEqual(titles(e), ["Pin first in the queue", "Select their chains", "Copy keys", "Clear the selection"])
        XCTAssertEqual(rules(e), [1])
        let one = menu(["CAR-165"], plan: plan, ship: ship, queueMany: false)
        XCTAssertNil(entry(one, .addToQueue([])))
        XCTAssertEqual(rules(one), [2, 7], "the queue entry leaves, with its line")
    }

    func testNoSelectionGivesNoEntry() {
        XCTAssertTrue(menu([], plan: plan, ship: ship).isEmpty)
    }

    func testProjectOfAKey() {
        XCTAssertEqual(MapMenuModel.project(of: "oversire-432"), "OVERSIRE")
        XCTAssertEqual(MapMenuModel.project(of: "CAR-166"), "CAR")
        XCTAssertEqual(MapMenuModel.project(of: "CAR"), "CAR")
    }

    func testActionNamesAndKeys() {
        XCTAssertEqual(MapAction.openInTracker("A").name, "openInTracker")
        XCTAssertEqual(MapAction.removeLink(from: "A", to: "B").keys, ["A", "B"])
        XCTAssertEqual(MapAction.pin(["A", "B"]).keys, ["A", "B"])
        XCTAssertEqual(MapAction.clear.keys, [])
        XCTAssertEqual(MapAction.planTogether(["A"]), MapAction.planTogether(["A"]))
        XCTAssertNotEqual(MapAction.planTogether(["A"]), .planTogether(["B"]))
    }
}
