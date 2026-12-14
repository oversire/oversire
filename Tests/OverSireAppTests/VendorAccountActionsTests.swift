import OverSireAssistant
import OverSireCore
import XCTest
@testable import OverSireApp

/// The vendorAccount actions over a fake desk (OVERSIRE-889).
@MainActor
final class VendorAccountActionsTests: XCTestCase {
    var rig: AccountDeskRig!
    var specs: [ActionSpec] = []

    override func setUp() async throws {
        rig = AccountDeskRig()
        let desk = rig.desk
        specs = VendorAccountActions(link: ActionLink(TestAppData()), desk: { desk }).specs
    }

    private func run(_ id: String, _ args: [String: JSONValue], as caller: ActionCaller = .user) async -> ActionResult {
        guard let spec = specs.first(where: { $0.id == id }) else { XCTFail("no action \(id)"); return .failed("none") }
        return await spec.perform(ActionArgs(.object(args), caller: caller))
    }

    private let add: [String: JSONValue] = ["provider": .string("plane"), "values": .object(["workspace": .string("acme")]), "token": .string("sekret-1")]

    func testEachActionHasASpec() {
        XCTAssertEqual(specs.map(\.id), ["vendorAccount.list", "vendorAccount.check", "vendorAccount.add", "vendorAccount.remove"])
        XCTAssertEqual(specs.map(\.kind), [.read, .read, .settings, .settings])
    }

    func testAddRefusesMemberRemoteCLIAssistantAndAgent() async {
        let callers: [ActionCaller] = [.member(machine: "m2", name: "Ada"), .remoteCLI(machine: "m2", agent: nil), .remoteCLI(machine: "m2", agent: "claude s1"),
                                       .assistant(thread: "t"), .cli(agent: "claude s1")]
        for c in callers {
            let r = await run("vendorAccount.add", add, as: c)
            guard case .notAllowed = r else { XCTFail("\(c): \(r)"); continue }
            let rm = await run("vendorAccount.remove", ["account": .string("acme")], as: c)
            guard case .notAllowed = rm else { XCTFail("\(c): \(rm)"); continue }
        }
        XCTAssertTrue(rig.state.saved.isEmpty)
        XCTAssertTrue(rig.state.removed.isEmpty)
    }

    func testAddRunsForAPersonAndNeverEchoesTheToken() async {
        for caller in [ActionCaller.user, .cli(agent: nil)] {
            rig.state.accounts = []
            let r = await run("vendorAccount.add", add, as: caller)
            guard case .ok(let summary, let data, _) = r else { XCTFail("\(r)"); continue }
            XCTAssertEqual(summary, "Account plane:acme added. Connected as Ada.")
            XCTAssertEqual(data?["id"], .string("plane:acme"))
            XCTAssertFalse("\(r)".contains("sekret-1"))
        }
        XCTAssertEqual(rig.state.saved.last?.secrets, ["token": "sekret-1"])
    }

    func testAddReplaceNeedsAnAccount() async {
        let r = await run("vendorAccount.add", add.merging(["replace": .bool(true)]) { $1 })
        XCTAssertEqual(r, .notAllowed("OverSire has no account plane:acme. Run oversire vendor account ls."))
    }

    func testAddFailedProbeIsFailed() async {
        rig.state.probe = .failure(.unauthorized)
        let r = await run("vendorAccount.add", add)
        XCTAssertEqual(r, .failed("The token is not valid. Nothing was saved."))
    }

    func testAddUnknownProviderAndBadValue() async {
        let r = await run("vendorAccount.add", ["provider": .string("jira"), "values": .object([:]), "token": .string("x")])
        XCTAssertEqual(r, .notAllowed("OverSire has no provider jira. Give plane or bigtimer."))
        let r2 = await run("vendorAccount.add", ["provider": .string("plane"), "values": .object(["workspace": .int(1)]), "token": .string("x")])
        XCTAssertEqual(r2, .notAllowed("The value of workspace must be text."))
    }

    func testListAndCheck() async {
        rig.state.accounts = [AccountDeskRig.acme]
        let list = await run("vendorAccount.list", [:], as: .cli(agent: "claude s1"))
        guard case .ok(let s, let data, _) = list else { return XCTFail("\(list)") }
        XCTAssertEqual(s, "1 vendor account.")
        XCTAssertEqual(data?.array?.first?["id"], .string("plane:acme"))
        let check = await run("vendorAccount.check", ["account": .string("acme")], as: .cli(agent: "claude s1"))
        XCTAssertEqual(check.summary, "Account plane:acme is ok. Connected as Ada.")
        rig.state.probe = .failure(.unauthorized)
        let bad = await run("vendorAccount.check", ["account": .string("acme")])
        XCTAssertEqual(bad, .failed("Account acme failed: The token is not valid."))
        let none = await run("vendorAccount.check", ["account": .string("nope")])
        XCTAssertEqual(none, .notAllowed("OverSire has no account nope. Run oversire vendor account ls."))
    }

    func testRemove() async {
        rig.state.accounts = [AccountDeskRig.acme]
        let r = await run("vendorAccount.remove", ["account": .string("plane:acme")], as: .cli(agent: nil))
        XCTAssertEqual(r.summary, "Account plane:acme removed.")
        XCTAssertEqual(rig.state.removed, [AccountDeskRig.acme.account])
    }
}
