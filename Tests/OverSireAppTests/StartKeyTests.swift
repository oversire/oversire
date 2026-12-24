import XCTest
import OverSireCore
@testable import OverSireApp

/// A session key names its items (OVERSIRE-326).
final class StartKeyTests: XCTestCase {
    func testAWorkKeyNamesTheItem() {
        let g = AgentSession(phase: .working, since: Date(), card: "c1", paneKey: "tab-1:leaf-1", key: StartKey.work("oversire-2"))
        let c = Workspace(id: "c1", repo: "oversire", path: "/Users/ada/Projects/oversire", name: "oversire", comment: nil, liveTerminals: 1,
                          lastActivity: Date(), agents: [g], kind: .folder)
        XCTAssertEqual(AgentIndex.index([c], launches: [:], now: Date()).keys.sorted(), ["OVERSIRE-2"])
        XCTAssertEqual(StartKey.workItem("enhance:OVERSIRE-2"), nil)
    }

    // OVERSIRE-335: after Refine accepts the intake item, its session is not the agent of the work item.
    func testARefineKeyNamesTheIntakeItemOnly() {
        let g = AgentSession(phase: .working, since: Date(), card: "root", paneKey: "tab-1:leaf-1", key: StartKey.refine("oversire-317"))
        let c = Workspace(id: "root", repo: "oversire-workspace", path: "/Users/ada/Projects/oversire-workspace", name: "oversire-workspace", comment: nil,
                          liveTerminals: 1, lastActivity: Date(), agents: [g], kind: .folder)
        let link = AgentLink(key: "OVERSIRE-317", workspace: WorkspaceRef(account: AccountID(provider: .daemon, id: "mbp"), id: "root"), pane: "tab-1:leaf-1", at: Date())
        XCTAssertEqual(StartKey.refine("oversire-317"), "refine:OVERSIRE-317")
        XCTAssertEqual(AgentIndex.index([c], launches: [:], links: ["OVERSIRE-317": link], now: Date()).keys.sorted(), ["OVERSIRE-317"])
        let accepted = AgentIndex.index([c], launches: [:], links: ["OVERSIRE-317": link], tracked: { $0 == "OVERSIRE-317" }, now: Date())
        XCTAssertNil(accepted["OVERSIRE-317"])
        XCTAssertNil(StartKey.refineItem("work:OVERSIRE-317"))
    }

    // OVERSIRE-336: one Groom session for each project. It is not the work agent of an item.
    func testAGroomKeyNamesTheProject() {
        XCTAssertEqual(StartKey.groom("oversire"), "groom:OVERSIRE")
        let g = AgentSession(phase: .working, since: Date(), card: "root", paneKey: "tab-1:leaf-1",
                             prompt: "https://app.plane.so/ocral/browse/OVERSIRE-12/", key: StartKey.groom("OVERSIRE"))
        let c = Workspace(id: "root", repo: "oversire", path: "/Users/ada/Projects/oversire", name: "OVERSIRE-12", comment: nil,
                          liveTerminals: 1, lastActivity: Date(), agents: [g], kind: .folder)
        XCTAssertTrue(AgentIndex.index([c], launches: [:], now: Date()).isEmpty)
    }

    // OVERSIRE-1087: one Plan session owns the plan reviews of many items.
    func testPlanOfManyKeysJoinsInOrder() {
        XCTAssertEqual(StartKey.manySeparator, "+")
        XCTAssertEqual(StartKey.plan(["car-165", "CAR-166", "car-167"]), "plan:CAR-165+CAR-166+CAR-167")
        XCTAssertEqual(StartKey.plan(["car-166", "car-165"]), "plan:CAR-166+CAR-165", "the given order stays")
    }

    func testPlanOfOneKeyIsTheOldKey() {
        XCTAssertEqual(StartKey.plan(["car-165"]), StartKey.plan("car-165"))
        XCTAssertEqual(StartKey.plan(["car-165"]), "plan:CAR-165")
    }

    func testPlanItemsSplitsAndDropsEmptyParts() {
        XCTAssertEqual(StartKey.planItems("plan:CAR-165+CAR-166"), ["CAR-165", "CAR-166"])
        XCTAssertEqual(StartKey.planItems("plan:A-1++A-2"), ["A-1", "A-2"])
        XCTAssertEqual(StartKey.planItems("plan:CAR-165"), ["CAR-165"])
        XCTAssertEqual(StartKey.planItems("plan:"), [])
        XCTAssertEqual(StartKey.planItems("refine:CAR-165+CAR-166"), [], "only a plan key has many items")
        XCTAssertEqual(StartKey.planItems(""), [])
        XCTAssertEqual(StartKey.planItems(nil), [])
    }

    func testPlanItemOfManyGivesTheFirst() {
        XCTAssertEqual(StartKey.planItem("plan:CAR-165+CAR-166"), "CAR-165")
        XCTAssertEqual(StartKey.planItem("plan:CAR-165"), "CAR-165")
        XCTAssertNil(StartKey.planItem("plan:"))
        XCTAssertNil(StartKey.planItem("work:CAR-165+CAR-166"))
    }
}
