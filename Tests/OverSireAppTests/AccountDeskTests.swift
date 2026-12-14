import OverSireCore
import OverSireSync
import OverSireTestKit
import TrackerBigTimer
import XCTest
@testable import OverSireApp

/// The vendor account logic of Settings › Accounts and sync, with a fake world (OVERSIRE-889).
@MainActor
final class AccountDeskTests: XCTestCase {
    typealias State = AccountDeskRig.State
    var rig: AccountDeskRig!
    var state: State { rig.state }
    var desk: AccountDesk { rig.desk }
    var events: EventDesk { rig.events }
    let acme = AccountDeskRig.acme

    override func setUp() async throws { rig = AccountDeskRig() }

    private func draft(_ provider: ProviderID = "plane", _ values: [String: String] = ["workspace": "acme"], token: String? = "tok",
                       replace: Bool = false, replacing: AccountID? = nil) -> VendorAccountDraft {
        VendorAccountDraft(provider: provider, values: values, secrets: token.map { ["token": $0] } ?? [:], replace: replace, replacing: replacing)
    }

    private func rows() async -> [EventDraft] { await rig.rows() }

    private static let contract = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Contract")

    func testAddProbesThenSaves() async throws {
        let r = await desk.add(draft(), actor: .user)
        XCTAssertEqual(try r.get().user, "Ada")
        XCTAssertEqual(state.saved.count, 1)
        XCTAssertEqual(state.saved[0].account.account, AccountID(provider: "plane", id: "acme"))
        XCTAssertEqual(state.saved[0].secrets, ["token": "tok"])
        XCTAssertEqual(state.changed, 1)
        let all = await rows()
        XCTAssertEqual(all.count, 1)
        let row = try XCTUnwrap(all.first)
        XCTAssertEqual(row.kind, .accountChanged)
        XCTAssertEqual(row.payload?["scope"], .string("vendor"))
        XCTAssertEqual(row.payload?["account"], .string("plane:acme"))
        XCTAssertEqual(row.payload?["provider"], .string("plane"))
        XCTAssertEqual(row.payload?["action"], .string("created"))
        XCTAssertEqual(row.payload?["secret"], .bool(true))
        XCTAssertEqual(row.payload?["fields"], .array([.string("workspace")]))
        let json = String(decoding: try JSONEncoder().encode(row), as: UTF8.self)
        XCTAssertFalse(json.contains("\"tok\""), "no token in the row")
        let catalog = try EventCatalog.load(contract: Self.contract)
        XCTAssertEqual(catalog.problems(row), [])
    }

    func testAddFailedProbeSavesNothing() async {
        state.probe = .failure(.unauthorized)
        let r = await desk.add(draft(), actor: .user)
        XCTAssertEqual(r.failureValue, .probe(.unauthorized))
        XCTAssertTrue(state.saved.isEmpty)
        let all = await rows()
        XCTAssertTrue(all.isEmpty)
        XCTAssertTrue(desk.probes.isEmpty)
    }

    func testAddMissingFieldNamesTheLabel() async {
        let r = await desk.add(draft("plane", [:]), actor: .user)
        XCTAssertEqual(r.failureValue, .missing(["Workspace"]))
        let r2 = await desk.add(draft(token: nil), actor: .user)
        XCTAssertEqual(r2.failureValue, .missing(["API token"]))
        XCTAssertTrue(state.saved.isEmpty)
    }

    func testAddBadURL() async {
        let r = await desk.add(draft(.bigtimer, ["server": "ftp://x"]), actor: .user)
        XCTAssertEqual(r.failureValue, .badURL("Server URL"))
        XCTAssertEqual(AccountDeskError.badURL("Server URL").message, "Server URL must start with https:// or http://")
    }

    func testAddCutsTheTrailingSlash() async throws {
        let r = try await desk.add(draft(.bigtimer, ["server": "https://bt.example.com:8443/"]), actor: .user).get()
        XCTAssertEqual(r.id, "bigtimer:bt.example.com:8443")
        XCTAssertEqual(state.saved[0].account.values["server"], "https://bt.example.com:8443")
    }

    func testAddUnknownField() async {
        let r = await desk.add(draft("plane", ["workspace": "acme", "token": "x"]), actor: .user)
        XCTAssertEqual(r.failureValue, .unknownField("token", known: ["workspace", "host"]))
    }

    func testAddExistsNeedsReplace() async throws {
        state.accounts = [acme]
        let r = await desk.add(draft(), actor: .user)
        XCTAssertEqual(r.failureValue, .exists("plane:acme"))
        XCTAssertTrue(state.saved.isEmpty)
        _ = try await desk.add(draft(replace: true), actor: .user).get()
        XCTAssertEqual(state.saved.count, 1)
        let all = await rows()
        XCTAssertEqual(all.map { $0.payload?["action"] }, [.string("saved")])
    }

    func testReplaceNeedsAnAccount() async {
        let r = await desk.add(draft(replace: true), actor: .user)
        XCTAssertEqual(r.failureValue, .notFound("plane:acme"))
        XCTAssertTrue(state.saved.isEmpty)
    }

    func testEditKeepsTheStoredToken() async throws {
        state.accounts = [acme]
        state.secrets.set("PLANE_TOKEN_acme", "old")
        _ = try await desk.add(draft("plane", ["workspace": "acme2"], token: nil, replace: true, replacing: acme.account), actor: .user).get()
        XCTAssertEqual(state.saved[0].secrets, ["token": "old"], "an empty secret keeps the stored one")
        XCTAssertEqual(state.saved[0].replacing, acme.account)
        let all = await rows()
        XCTAssertEqual(all.first?.payload?["secret"], .bool(false))
    }

    func testAddRefusesGitHub() async {
        let r = await desk.add(draft("github", ["owner": "x"]), actor: .user)
        XCTAssertEqual(r.failureValue, .repoProvider("GitHub"))
        let r2 = await desk.add(draft("nope"), actor: .user)
        XCTAssertEqual(r2.failureValue, .unknownProvider("nope", known: ["plane", "bigtimer"]))
        XCTAssertEqual(r2.failureValue?.message, "OverSire has no provider nope. Give plane or bigtimer.")
    }

    func testAddRefusesOnClient() async {
        state.client = true
        let r = await desk.add(draft(), actor: .user)
        XCTAssertEqual(r.failureValue, .client(home: "mini"))
        XCTAssertEqual(r.failureValue?.message, "This Mac is a client. Run it on the home Mac mini.")
        XCTAssertTrue(state.saved.isEmpty)
    }

    func testRemoveWritesRow() async throws {
        state.accounts = [acme]
        let r = try await desk.remove("acme", actor: .user).get()
        XCTAssertEqual(r.id, "plane:acme")
        XCTAssertEqual(state.removed, [acme.account])
        XCTAssertEqual(state.changed, 1)
        let all = await rows()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].kind, .accountRemoved)
        XCTAssertEqual(all[0].payload?["scope"], .string("vendor"))
        XCTAssertEqual(all[0].payload?["account"], .string("plane:acme"))
        let catalog = try EventCatalog.load(contract: Self.contract)
        XCTAssertEqual(catalog.problems(all[0]), [])
    }

    func testRemoveRefusesGitHub() async {
        state.accounts = [AccountConfig(account: AccountID(provider: "github", id: "flarco"), values: ["owner": "flarco"])]
        let r = await desk.remove("github:flarco", actor: .user)
        XCTAssertEqual(r.failureValue, .repoProvider("GitHub"))
        XCTAssertTrue(state.removed.isEmpty)
    }

    func testRemoveRefusesOnClient() async {
        state.accounts = [acme]
        state.client = true
        let r = await desk.remove("acme", actor: .user)
        XCTAssertEqual(r.failureValue, .client(home: "mini"))
        XCTAssertTrue(state.removed.isEmpty)
    }

    func testMatchShortAndLong() {
        let bt = AccountConfig(account: AccountID(provider: "bigtimer", id: "bt.example.com:8443"))
        for name in ["acme", "plane:acme", "PLANE:ACME"] {
            XCTAssertEqual(try? AccountDesk.match(name, in: [acme, bt]).get(), acme, name)
        }
        XCTAssertEqual(try? AccountDesk.match("bt.example.com:8443", in: [acme, bt]).get(), bt)
        XCTAssertEqual(AccountDesk.match("nope", in: [acme]).failureValue, .unknownAccount("nope"))
    }

    func testMatchAmbiguous() {
        let other = AccountConfig(account: AccountID(provider: "bigtimer", id: "acme"))
        let r = AccountDesk.match("acme", in: [acme, other])
        XCTAssertEqual(r.failureValue, .ambiguous(["plane:acme", "bigtimer:acme"]))
        XCTAssertEqual(try? AccountDesk.match("bigtimer:acme", in: [acme, other]).get(), other)
    }

    func testRowsHaveNoSecret() async throws {
        state.accounts = [acme]
        state.secrets.set("PLANE_TOKEN_acme", "sekret-token-123")
        let all = await desk.rows()
        XCTAssertEqual(all.map(\.secret), ["set"])
        let json = String(decoding: try JSONEncoder().encode(all), as: UTF8.self)
        XCTAssertFalse(json.contains("sekret-token-123"))
    }

    func testRowsSkipDaemonAccounts() async {
        state.accounts = [acme, AccountConfig(account: AccountID(provider: .daemon, id: "mini"))]
        let all = await desk.rows()
        XCTAssertEqual(all.map(\.id), ["plane:acme"])
    }

    func testRowsShowMissingSecretAndProjects() async {
        state.accounts = [acme]
        state.projects = [("SLING", acme.account), ("OVERSIRE", acme.account), ("X", AccountID(provider: "plane", id: "other"))]
        let all = await desk.rows()
        XCTAssertEqual(all[0].secret, "missing")
        XCTAssertEqual(all[0].projects, ["OVERSIRE", "SLING"])
        XCTAssertEqual(all[0].state, "notChecked")
        XCTAssertEqual(all[0].layer, "tracker")
        XCTAssertEqual(all[0].auth, ["token"])
    }

    func testCheckKeepsProbe() async throws {
        state.accounts = [acme]
        let r = try await desk.check("plane:acme").get()
        XCTAssertEqual(r.state, "ok")
        XCTAssertEqual(desk.probes[acme.account], .success("Ada"))
        let all = await desk.rows()
        XCTAssertEqual([all[0].state, all[0].user], ["ok", "Ada"])
        let none = await rows()
        XCTAssertTrue(none.isEmpty, "a check writes no row")
    }

    func testCheckFailureShowsInRows() async {
        state.accounts = [acme]
        state.probe = .failure(.unauthorized)
        let r = await desk.check("acme")
        XCTAssertEqual(r.failureValue, .probe(.unauthorized))
        let all = await desk.rows()
        XCTAssertEqual([all[0].state, all[0].error], ["failed", "The token is not valid"])
        XCTAssertEqual(desk.probing, [])
    }

    func testCheckUnknownAccount() async {
        let r = await desk.check("nope")
        XCTAssertEqual(r.failureValue, .unknownAccount("nope"))
        XCTAssertEqual(r.failureValue?.message, "OverSire has no account nope. Run oversire vendor account ls.")
    }
}

extension Result {
    var failureValue: Failure? {
        if case .failure(let e) = self { return e }
        return nil
    }
}
