import XCTest
@testable import OverSireCore

final class RegistryTests: XCTestCase {
    func descriptor(_ id: ProviderID, _ layer: Layer) -> ProviderDescriptor {
        ProviderDescriptor(id: id, layer: layer, displayName: id.rawValue, symbol: "circle",
                           fields: [ConfigField(key: "token", label: "Token", kind: .secret)], auth: [.token])
    }

    func testRegisterKeepsTheOrderByLayer() {
        let r = ProviderRegistry()
        r.register(descriptor("tracker-a", .tracker))
        r.register(descriptor("ci-a", .ci))
        r.register(descriptor("tracker-b", .tracker))
        XCTAssertEqual(r.descriptors(.tracker).map(\.id), ["tracker-a", "tracker-b"])
        XCTAssertEqual(r.descriptors(.ci).map(\.id), ["ci-a"])
        XCTAssertTrue(r.descriptors(.runtime).isEmpty)
    }

    func testDescriptorEpicFieldsDefaultEmpty() {
        let d = descriptor("tracker-a", .tracker)
        XCTAssertEqual(d.epicFields, [])
        XCTAssertNil(d.epicNoun)
        let m = ProviderDescriptor(id: "m", layer: .tracker, displayName: "M", symbol: "x", fields: [], auth: [],
                                   epicFields: [.goal, .targetDate], epicNoun: "module")
        XCTAssertEqual(m.epicFields, [.goal, .targetDate])
        XCTAssertEqual(m.epicNoun, "module")
    }

    func testReplaceKeepsOrder() {
        let r = ProviderRegistry()
        r.register(descriptor("a", .tracker))
        r.register(descriptor("b", .tracker))
        r.register(ProviderDescriptor(id: "a", layer: .tracker, displayName: "A2", symbol: "x", fields: [], auth: []))
        XCTAssertEqual(r.descriptors(.tracker).map(\.displayName), ["A2", "b"])
    }

    func testAccountConfigRoundTrip() throws {
        let c = AccountConfig(account: AccountID(provider: "plane", id: "ocral"), values: ["host": "https://api.plane.so"],
                              secretKeys: ["PLANE_TOKEN_ocral"])
        let data = try JSONEncoder().encode(c)
        XCTAssertEqual(try JSONDecoder().decode(AccountConfig.self, from: data), c)
    }

    func testProviderEventRoundTrip() throws {
        let acct = AccountID(provider: "github-actions", id: "oversire")
        let repo = RepoRef(account: acct, path: "oversire/oversire", url: URL(string: "https://github.com/oversire/oversire")!)
        let e = ProviderEvent(id: "d-1", provider: "github-actions", account: acct, kind: .run, action: "completed",
                              subject: .run(RunRef(account: acct, repo: repo, id: "42")), at: Date(timeIntervalSince1970: 1_700_000_000),
                              summary: EventSummary(title: "ci", conclusion: "failure"))
        XCTAssertEqual(try JSONDecoder().decode(ProviderEvent.self, from: JSONEncoder().encode(e)), e)
    }
}
