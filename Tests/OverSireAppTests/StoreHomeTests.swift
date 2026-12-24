import XCTest
import OverSireCore
import OverSireSync
@testable import OverSireApp

final class StoreHomeTests: XCTestCase {
    let cloud = CloudLink(base: URL(string: "https://hub.test")!, token: "tok", device: "D1")
    let mba = MachineLink(machine: "mba", base: DaemonClient.loopback, token: nil, local: true)
    let mbp = MachineLink(machine: "mbp", base: URL(string: "http://mbp.tail:7690")!, token: "osd1.APP1.secret", local: false)

    func group(home: String, cloud: Group.Cloud? = nil) -> Group {
        let at = Date(timeIntervalSince1970: 0)
        return Group(id: "g1", name: "My machines", home: MachineName(rawValue: home), version: 1,
                     members: ["mba", "mbp"].map { GroupMember(machine: MachineName(rawValue: $0), host: "\($0).tail", addrs: [], port: 7690, roles: ["serve"], joinedAt: at) },
                     devices: [], cloud: cloud)
    }

    func testTable() {
        let me = "app-1", new = [DaemonInfo.actions], old: [String] = []
        let rows: [(String, Group?, CloudLink?, [MachineLink], [String]?, StoreHome)] = [
            ("paired cloud, no group", nil, cloud, [], nil, .cloud(cloud)),
            ("no group", nil, nil, [mba], nil, .local(device: me)),
            ("group with cloud, this Mac not paired", group(home: "mbp", cloud: .init(hub: "https://hub.test", account: "a")), nil, [mba, mbp], new,
             .local(device: me)),
            ("home with actions, paired", group(home: "mbp"), cloud, [mba, mbp], new, .member(mbp, device: me)),
            ("this Mac is home: loopback", group(home: "mba"), nil, [mba, mbp], new, .member(mba, device: me)),
            ("old home, paired", group(home: "mbp"), cloud, [mba, mbp], old, .cloud(cloud)),
            ("old home, not paired", group(home: "mbp"), nil, [mba, mbp], old, .member(mbp, device: me)),
            ("home offline", group(home: "mbp"), cloud, [mba], new, .local(device: me)),
            ("home not read", group(home: "mbp"), cloud, [mba, mbp], nil, .local(device: me)),
        ]
        for (name, g, c, links, features, want) in rows {
            XCTAssertEqual(storeHome(group: g, cloud: c, links: links, features: features, device: me), want, name)
        }
    }

    func testReplicas() {
        XCTAssertEqual(StoreHome.cloud(cloud).replica(http: URLSessionTransport(), group: nil)?.id, SyncedStore.cloudReplica)
        XCTAssertEqual(StoreHome.member(mbp, device: "a").replica(http: URLSessionTransport(), group: "g1")?.id, "member:g1/mbp")
        XCTAssertNil(StoreHome.local(device: "a").replica(http: URLSessionTransport(), group: "g1"))
        XCTAssertEqual(StoreHome.cloud(cloud).identity, "D1")
        XCTAssertEqual(StoreHome.local(device: "a").identity, "a")
    }

    func testTheIdentityIsChosenOneTime() {
        let joined = RelayConfig(enabled: true, deviceID: "D1")
        let rows: [(String, AppMode, RelayConfig, String)] = [
            ("Full mode with a sign-in", .full, joined, "D1"),
            ("Full mode with live updates off", .full, RelayConfig(enabled: false, deviceID: "D1"), AppEnvironment.appDevice),
            ("Client mode with an old sign-in", .client, joined, AppEnvironment.appDevice),
        ]
        for (name, mode, relay, want) in rows {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let first = StoreWrites(store: LocalStore(dir: dir))
            first.open(mode: mode, relay: relay)
            XCTAssertEqual((first.store as? SyncedStore)?.device, want, name)
            // A sign-out, a new sign-in or another mode does not change the choice.
            for later in [RelayConfig(), RelayConfig(enabled: true, deviceID: "D2")] {
                let next = StoreWrites(store: LocalStore(dir: dir))
                next.open(mode: .full, relay: later)
                XCTAssertEqual(next.device, want, name)
            }
        }
    }

    func testMirrorHomeIsLoopbackOnHome() {
        let leases = LeaseDirectory(http: URLSessionTransport())
        XCTAssertNil(leases.homeClient(), "before the first read of the group")
        _ = leases.update(read: true, group: group(home: "mba"), links: [mba, mbp], live: ["mba", "mbp"])
        XCTAssertEqual(leases.homeClient()?.base, DaemonClient.loopback)
        _ = leases.update(read: true, group: group(home: "mbp"), links: [mba, mbp], live: ["mba", "mbp"])
        XCTAssertEqual(leases.homeClient()?.base, mbp.base)
        _ = leases.update(read: true, group: group(home: "mbp"), links: [mba], live: ["mba"])
        XCTAssertNil(leases.homeClient(), "the home has no link")
        _ = leases.update(read: true, group: nil, links: [mba], live: ["mba"])
        XCTAssertNil(leases.homeClient(), "no group, no home")
    }
}
