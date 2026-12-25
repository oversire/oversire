import XCTest

@testable import OverSireShim

final class HomeTests: XCTestCase {
    private static let local = FakeHome.local
    private static let mbp = FakeHome.mbp

    private struct Case {
        var name: String
        var secrets: [String: String] = [:]
        var savedGroup = false
        var daemons: (FakeHome) -> Void
        var want: HomeState
        var token: String?
    }

    private static func live(_ machine: String, _ base: String, token: String?, pages: String) -> HomeState {
        .live(Home(machine: machine, api: URL(string: base)!, token: token, pages: URL(string: pages)!))
    }

    private static let paired = ["daemon.group.g1": "t1"]

    func testConnect() async throws {
        let cases = [
            Case(name: "this Mac is the home", daemons: { $0.ready(Self.local) },
                 want: Self.live("mbp", Self.local, token: nil, pages: Self.local)),
            Case(name: "a member gets a credential from its daemon", daemons: {
                $0.daemon(Self.local, machine: "mba")
                $0.on(Self.local, "/v1/group/devices", #"{"token":"t1"}"#, method: "POST")
                $0.ready(Self.mbp)
                $0.on(Self.mbp, "/v1/group/renew", #"{"token":"t2"}"#, method: "POST")
                $0.on(Self.mbp, "/v1/web/https", #"{"on":true,"url":"https://mbp.example.ts.net:7443/ui/"}"#)
            }, want: Self.live("mbp", Self.mbp, token: "t2", pages: "https://mbp.example.ts.net:7443"), token: "t2"),
            Case(name: "the group file of the app and its credential", secrets: Self.paired, savedGroup: true, daemons: {
                $0.ready(Self.mbp)
                $0.daemon(Self.mbp, machine: "mbp", web: "http://mbp.example.ts.net:7690")
            }, want: Self.live("mbp", Self.mbp, token: "t1", pages: "http://mbp.example.ts.net:7690"), token: "t1"),
            Case(name: "the home moved", secrets: Self.paired, savedGroup: true, daemons: {
                $0.daemon(Self.mbp, machine: "mbp", home: "mini")
                $0.on(Self.mbp, "/v1/group", FakeHome.group(home: "mini", version: 3))
                $0.ready("http://100.0.0.2:7690", machine: "mini")
            }, want: Self.live("mini", "http://100.0.0.2:7690", token: "t1", pages: "http://100.0.0.2:7690"), token: "t1"),
            Case(name: "no daemon and no pair", daemons: { _ in }, want: .unpaired),
            Case(name: "the home does not answer", secrets: Self.paired, savedGroup: true, daemons: { _ in },
                 want: .offline("mbp"), token: "t1"),
            Case(name: "a revoked credential", secrets: Self.paired, savedGroup: true, daemons: {
                $0.daemon(Self.mbp, machine: "mbp")
                $0.on(Self.mbp, "/v1/group", "{}", status: 401)
            }, want: .unpaired),
            Case(name: "a home with no status light", daemons: { $0.daemon(Self.local, machine: "mbp") }, want: .old("mbp")),
            Case(name: "a refused call", daemons: {
                $0.ready(Self.local)
                $0.on(Self.local, "/v1/status-light", #"{"error":"not for this device"}"#, status: 403)
            }, want: .refused("not for this device")),
        ]
        for c in cases {
            let home = FakeHome()
            c.daemons(home)
            let secrets = FakeSecrets(c.secrets)
            let link = try homeLink(home, secrets: secrets, groupFile: c.savedGroup ? FakeHome.group(home: "mbp") : nil)
            await link.start()
            let state = await settled(link)
            XCTAssertEqual(state, c.want, c.name)
            XCTAssertEqual(secrets.get("daemon.group.g1"), c.token, c.name)
            }
    }

    /// A lost link gives no state of work.
    func testLoss() async throws {
        let cases: [(name: String, lose: @Sendable (FakeHome) -> Void, want: HomeState)] = [
            ("the socket drops", { $0.socket?.drop() }, .offline("mbp")),
            ("the credential is revoked", { $0.socket?.drop(4001) }, .unpaired),
            ("the home moves", {
                $0.on(Self.local, "/v1/group", FakeHome.group(home: "mini", version: 3))
                $0.on(Self.local, "/v1/whoami", "{}", status: 500)
                $0.socket?.push(#"{"type":"group"}"#)
            }, .connecting("mini")),
        ]
        for c in cases {
            let home = FakeHome()
            home.ready(Self.local)
            let link = try homeLink(home)
            await link.start()
            _ = await events(link) { $0 == .openNotices([]) || $0.isLight }
            c.lose(home)
            let seen = await events(link) { $0 == .state(c.want) }
            XCTAssertFalse(seen.contains { $0.isLight }, c.name)
            }
    }

    /// With no `pong`, the link drops.
    func testNoPong() async throws {
        let home = FakeHome()
        home.ready(Self.local)
        let link = try homeLink(home) { if $0 != 30 && $0 != 10 { try await never($0) } }
        await link.start()
        _ = await events(link) { $0 == .state(.offline("mbp")) }
        XCTAssertEqual(home.socket?.sent.last, "ping")
    }

    func testClientState() async throws {
        let home = FakeHome()
        home.ready(Self.local)
        let link = try homeLink(home)
        await link.client(notices: true, idle: 5)
        await link.start()
        _ = await events(link) { $0.isLight }
        let first = try XCTUnwrap(home.socket?.sent.first)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any])
        XCTAssertEqual(sent as NSDictionary, ["type": "client", "notices": true, "links": true, "idle": 5] as NSDictionary)
    }

    func testPair() async throws {
        let home = FakeHome()
        home.on(Self.mbp, "/v1/group/join", #"{"group":\#(FakeHome.group(home: "mbp")),"credential":{"token":"t1"}}"#, method: "POST")
        home.ready(Self.mbp)
        let secrets = FakeSecrets()
        let link = try homeLink(home, secrets: secrets)
        try await link.pair(host: " 100.0.0.1 ", code: "abcd-1234")
        let state = await settled(link)
        XCTAssertEqual(state?.home?.machine, "mbp")
        XCTAssertEqual(secrets.get("daemon.group.g1"), "t1")
        let join = try XCTUnwrap(home.requests.first?.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: join) as? [String: String])
        XCTAssertEqual(body["code"], "ABCD-1234")
        XCTAssertEqual(body["kind"], "app")
        XCTAssertEqual(body["machine"], "mba")
    }
}

extension HomeEvent {
    var isLight: Bool { if case .light = self { return true }; return false }
}
