import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The cloud connection logic of Settings › Accounts and sync, with a fake world (OVERSIRE-889).
@MainActor
final class CloudControlTests: XCTestCase {
    var rig: CloudControlRig!
    var state: CloudControlRig.State { rig.state }
    var control: CloudControl { rig.control }

    override func setUp() async throws { rig = CloudControlRig() }

    private static let contract = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Contract")

    func testLoginWritesRow() async throws {
        let r = await control.login(url: "https://c.example.com", credential: "ABCD-EFGH", actor: .user)
        XCTAssertEqual(try r.get(), CloudLoginResult(url: "https://c.example.com", device: "d1", role: .client))
        XCTAssertEqual(state.connects.map(\.credential), ["ABCD-EFGH"])
        XCTAssertEqual(state.connected, 1)
        XCTAssertEqual(state.ends.map(\.ok), [true])
        let all = await rig.rows()
        XCTAssertEqual(all.count, 1)
        let row = try XCTUnwrap(all.first)
        XCTAssertEqual(row.kind, .accountChanged)
        XCTAssertEqual(row.payload?["scope"], .string("cloud"))
        XCTAssertEqual(row.payload?["account"], .string("cloud:c.example.com"))
        XCTAssertEqual(row.payload?["provider"], .string("cloud"))
        XCTAssertEqual(row.payload?["action"], .string("loggedIn"))
        XCTAssertEqual(row.payload?["device"], .string("d1"))
        let json = String(decoding: try JSONEncoder().encode(row), as: UTF8.self)
        XCTAssertFalse(json.contains("ABCD-EFGH"), "no pairing code in the row")
        XCTAssertEqual(try EventCatalog.load(contract: Self.contract).problems(row), [])
    }

    func testLoginUsesTheURLOfThisMac() async {
        state.url = "https://old.example.com"
        _ = await control.login(url: nil, credential: "tok", actor: .user)
        XCTAssertEqual(state.connects.map(\.url), ["https://old.example.com"])
    }

    func testLoginNeedsAURLAndACredential() async {
        let none = await control.login(url: nil, credential: "tok", actor: .user)
        XCTAssertEqual(none.failureValue, .noURL)
        let empty = await control.login(url: "https://c.example.com", credential: " \n", actor: .user)
        XCTAssertEqual(empty.failureValue, .noCredential)
        XCTAssertTrue(state.connects.isEmpty)
    }

    func testLoginFailureGivesMessage() async {
        let why = "The pairing code is not valid or is too old. Get a new one in the console."
        state.connect = .failure(CloudSetupFailure(message: why))
        let r = await control.login(url: "https://c.example.com", credential: "BAD", actor: .user)
        XCTAssertEqual(r.failureValue, .failed(why))
        XCTAssertEqual(r.failureValue?.message, why)
        XCTAssertEqual(state.ends.map(\.ok), [false])
        XCTAssertEqual(state.connected, 0)
        let all = await rig.rows()
        XCTAssertTrue(all.isEmpty)
    }

    func testLoginRefusesJoinedMac() async {
        state.url = "https://c.example.com"
        state.token = true
        let r = await control.login(url: "https://c.example.com", credential: "tok", actor: .user)
        XCTAssertEqual(r.failureValue, .alreadyIn("https://c.example.com"))
        XCTAssertEqual(r.failureValue?.message, "This Mac is connected to the cloud at https://c.example.com already. Run oversire cloud logout first.")
        XCTAssertTrue(state.connects.isEmpty)
    }

    func testLoginRefusesClient() async {
        state.client = true
        let r = await control.login(url: "https://c.example.com", credential: "tok", actor: .user)
        XCTAssertEqual(r.failureValue, .client(home: "mini"))
        XCTAssertEqual(r.failureValue?.message, "This Mac is a client. Run it on the home Mac mini.")
        XCTAssertTrue(state.connects.isEmpty)
    }

    func testLoginRefusesWhenBusy() async {
        state.running = "Install webhooks"
        let r = await control.login(url: "https://c.example.com", credential: "tok", actor: .user)
        XCTAssertEqual(r.failureValue, .busy("Install webhooks"))
        XCTAssertTrue(state.connects.isEmpty)
        XCTAssertTrue(state.ends.isEmpty)
    }

    func testLogoutClearsAndWritesRow() async throws {
        state.url = "https://c.example.com"
        state.device = "d1"
        state.token = true
        XCTAssertNoThrow(try control.logout(actor: .user).get())
        XCTAssertEqual(state.disconnects, 1)
        let all = await rig.rows()
        XCTAssertEqual(all.count, 1)
        let row = try XCTUnwrap(all.first)
        XCTAssertEqual(row.kind, .accountRemoved)
        XCTAssertEqual(row.payload?["scope"], .string("cloud"))
        XCTAssertEqual(row.payload?["account"], .string("cloud:c.example.com"))
        XCTAssertEqual(row.payload?["device"], .string("d1"))
        XCTAssertEqual(try EventCatalog.load(contract: Self.contract).problems(row), [])
        let again = control.logout(actor: .user)
        XCTAssertEqual(again.failureValue, .notIn)
        XCTAssertEqual(state.disconnects, 1)
    }

    func testLogoutRefusesClientAndBusy() {
        state.token = true
        state.running = "Install webhooks"
        XCTAssertEqual(control.logout(actor: .user).failureValue, .busy("Install webhooks"))
        state.client = true
        XCTAssertEqual(control.logout(actor: .user).failureValue, .client(home: "mini"))
        XCTAssertEqual(state.disconnects, 0)
    }

    func testOnNeedsLogin() {
        let r = control.setEnabled(true, actor: .user)
        XCTAssertEqual(r.failureValue, .notIn)
        XCTAssertEqual(r.failureValue?.message, "This Mac is not connected to the cloud. Run oversire cloud login.")
        XCTAssertEqual(state.starts, 0)
    }

    func testOffWritesSettingsChanged() async throws {
        state.token = true
        state.enabled = true
        XCTAssertEqual(try control.setEnabled(false, actor: .user).get(), true)
        XCTAssertFalse(state.enabled)
        XCTAssertEqual(try control.setEnabled(false, actor: .user).get(), false)
        XCTAssertEqual(state.starts, 1)
        let all = await rig.rows()
        XCTAssertEqual(all.count, 1)
        let row = try XCTUnwrap(all.first)
        XCTAssertEqual(row.kind, .settingsChanged)
        XCTAssertEqual(row.payload?["section"], .string("cloud"))
        XCTAssertEqual(row.payload?["keys"], .array([.string("enabled")]))
        XCTAssertEqual(row.payload?["from"], .string("mbp"))
        XCTAssertEqual(try EventCatalog.load(contract: Self.contract).problems(row), [])
        XCTAssertEqual(try control.setEnabled(true, actor: .user).get(), true)
        XCTAssertTrue(state.enabled)
    }

    func testOffWorksWithoutAToken() throws {
        state.enabled = true
        XCTAssertEqual(try control.setEnabled(false, actor: .user).get(), true)
    }

    func testNameIsTheHost() {
        XCTAssertEqual(CloudControl.name("https://c.example.com/x"), "cloud:c.example.com")
        XCTAssertEqual(CloudControl.name(""), "cloud")
    }
}
