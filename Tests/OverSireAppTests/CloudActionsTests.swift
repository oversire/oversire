import OverSireAssistant
import OverSireCore
import XCTest
@testable import OverSireApp

/// The cloud actions over a fake control (OVERSIRE-889).
@MainActor
final class CloudActionsTests: XCTestCase {
    var rig: CloudControlRig!
    var specs: [ActionSpec] = []

    override func setUp() async throws {
        rig = CloudControlRig()
        let control = rig.control
        specs = CloudActions(link: ActionLink(TestAppData()), control: { control }).specs
    }

    private func run(_ id: String, _ args: [String: JSONValue], as caller: ActionCaller = .user) async -> ActionResult {
        guard let spec = specs.first(where: { $0.id == id }) else { XCTFail("no action \(id)"); return .failed("none") }
        return await spec.perform(ActionArgs(.object(args), caller: caller))
    }

    private let login: [String: JSONValue] = ["url": .string("https://c.example.com"), "credential": .string("ABCD-EFGH")]

    func testEachActionHasASpec() {
        XCTAssertEqual(specs.map(\.id), ["cloud.login", "cloud.logout", "cloud.setEnabled"])
        XCTAssertEqual(specs.map(\.kind), [.settings, .settings, .settings])
    }

    func testRefusesAgentMemberRemoteCLIAndAssistant() async {
        rig.state.token = true
        rig.state.url = "https://c.example.com"
        let callers: [ActionCaller] = [.member(machine: "m2", name: "Ada"), .remoteCLI(machine: "m2", agent: nil), .remoteCLI(machine: "m2", agent: "claude s1"),
                                       .assistant(thread: "t"), .cli(agent: "claude s1")]
        for c in callers {
            for (id, args) in [("cloud.login", login), ("cloud.logout", [:]), ("cloud.setEnabled", ["on": JSONValue.bool(false)])] {
                let r = await run(id, args, as: c)
                guard case .notAllowed = r else { XCTFail("\(id) \(c): \(r)"); continue }
            }
        }
        XCTAssertEqual(rig.state.disconnects, 0)
        XCTAssertTrue(rig.state.connects.isEmpty)
        XCTAssertTrue(rig.state.enabled == false)
    }

    func testLoginNeverEchoesTheCode() async {
        for caller in [ActionCaller.user, .cli(agent: nil)] {
            rig.state.token = false
            rig.state.url = ""
            let r = await run("cloud.login", login, as: caller)
            guard case .ok(let summary, let data, _) = r else { XCTFail("\(r)"); continue }
            XCTAssertEqual(summary, "Connected to the cloud at https://c.example.com as device d1 (client).")
            XCTAssertEqual(data?["device"], .string("d1"))
            XCTAssertFalse("\(r)".contains("ABCD-EFGH"))
        }
    }

    func testLoginFailureIsFailed() async {
        rig.state.connect = .failure(CloudSetupFailure(message: "The cloud rejected the token"))
        let r = await run("cloud.login", login)
        XCTAssertEqual(r, .failed("The cloud rejected the token"))
        rig.state.client = true
        let c = await run("cloud.login", login)
        XCTAssertEqual(c, .notAllowed("This Mac is a client. Run it on the home Mac mini."))
    }

    func testLogoutAndSwitch() async {
        rig.state.token = true
        rig.state.url = "https://c.example.com"
        rig.state.enabled = true
        let off = await run("cloud.setEnabled", ["on": .bool(false)])
        XCTAssertEqual(off.summary, "Live updates are off.")
        let again = await run("cloud.setEnabled", ["on": .bool(false)])
        XCTAssertEqual(again.summary, "Live updates were off already.")
        let missing = await run("cloud.setEnabled", [:])
        XCTAssertEqual(missing, .notAllowed("Give on: true or false."))
        let out = await run("cloud.logout", [:])
        XCTAssertEqual(out.summary, "Disconnected from the cloud. This Mac polls.")
        let none = await run("cloud.logout", [:])
        XCTAssertEqual(none, .notAllowed("This Mac is not connected to the cloud. Run oversire cloud login."))
    }
}
