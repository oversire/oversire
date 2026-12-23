import XCTest
import OverSireCore
import OverSireTestKit

final class AutomationOwnerTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { t } }
        func add(_ s: TimeInterval) { lock.withLock { t += s } }
    }

    /// Three daemons: mbp, mba and mini. home is the name of the machine that the app asks for the leases.
    /// Only an app on the home machine asks for the lease (OVERSIRE-1023). Each other app reads the holder.
    final class World: @unchecked Sendable {
        let clock = Clock()
        let mbp: FakeDaemon
        let mba: FakeDaemon
        private let other: [String: FakeDaemon]
        private let lock = NSLock()
        private var _home = "mbp"
        private var _offline: Set<String> = []
        var grouped = true

        init() {
            let g = Group(id: "g", name: "My machines", home: MachineName(rawValue: "mbp"), version: 1, members: [], devices: [], revoked: [], removed: [])
            mbp = FakeDaemon(machine: "mbp", group: g)
            mba = FakeDaemon(machine: "mba", group: g)
            other = ["mini": FakeDaemon(machine: "mini", group: g)]
            for d in daemons { d.now = { [clock] in clock.now } }
        }

        var daemons: [FakeDaemon] { [mbp, mba] + Array(other.values) }
        func daemon(_ m: String) -> FakeDaemon { m == "mbp" ? mbp : m == "mba" ? mba : other[m]! }

        var home: String { lock.withLock { _home } }
        func offline(_ m: String) { lock.withLock { _ = _offline.insert(m) } }

        /// The group moves home: the daemons know it, the app still asks the old home.
        func move(to m: String) {
            for d in daemons { d.group?.home = MachineName(rawValue: m) }
        }

        /// The home of the lease for the app on `machine`. here: the link to the home is the local link when the home is that machine.
        func appHome(_ hint: String?, here machine: String) -> LeaseHome {
            guard grouped else { return .none }
            let m = hint ?? home
            if lock.withLock({ _offline.contains(m) }) { return .unreachable(m) }
            return .member(m, DaemonClient(base: URL(string: "http://\(m):7690")!, token: nil, http: daemon(m)), here: m == machine)
        }

        /// The app on `machine`, which is the home mbp by default.
        func owner(_ device: String, _ name: String, on machine: String = "mbp", client: Bool = false) -> AutomationOwner {
            AutomationOwner(home: { [self] in self.appHome($0, here: machine) }, device: device, name: { name }, ttl: 90,
                            clock: { [clock] in clock.now }, client: client)
        }

        func posts(_ m: String = "mbp") -> [String] { daemon(m).calls.filter { $0 == "POST /v1/leases/\(AutomationOwner.leaseName)" } }
        /// The holder of the lease of a daemon, when its lease did not end.
        func holder(_ m: String) -> String? {
            daemon(m).leases[AutomationOwner.leaseName].flatMap { $0.until > clock.now ? $0.holderName : nil }
        }
    }

    private let lease = "POST /v1/leases/\(AutomationOwner.leaseName)"
    private let read = "GET /v1/leases/\(AutomationOwner.leaseName)"

    func testDaemonReadsGoesInTheURL() async throws {
        let w = World()
        let a = w.owner("app-1", "mbp")
        a.daemonReads = true   // a kept choice: the first lease has it
        a.start()
        defer { a.stop() }
        _ = await Wait.until { w.posts().count == 1 }
        a.daemonReads = false   // renews at once, long before ttl / 3
        _ = await Wait.until { w.posts().count == 2 }
        let posts = w.mbp.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.map { $0.url?.query }, ["reads=daemon", nil])
        for p in posts { XCTAssertFalse(String(decoding: try XCTUnwrap(p.httpBody), as: UTF8.self).contains("reads")) }
    }

    func testNoActionBeforeTheFirstRefresh() {
        let o = World().owner("app-1", "mbp")
        XCTAssertEqual(o.role, .paused(""))
        XCTAssertFalse(o.mayAct)
    }

    func testSoloWithNoGroup() async {
        let w = World()
        w.grouped = false
        let a = w.owner("app-1", "mbp"), b = w.owner("app-2", "mba", on: "mba")
        await a.refresh()
        await b.refresh()
        XCTAssertEqual(a.role, .solo)
        XCTAssertEqual(b.role, .solo, "with no group, each Mac owns its automations")
        XCTAssertTrue(a.mayAct)
        XCTAssertTrue(b.mayAct)
        XCTAssertTrue(w.mbp.calls.isEmpty && w.mba.calls.isEmpty, "no daemon is asked")
    }

    // OVERSIRE-1023: the app on the home Mac asks for the lease.
    func testHomeAppOwns() async {
        let w = World()
        let a = w.owner("app-1", "mbp", on: "mbp")
        await a.refresh()
        XCTAssertEqual(a.role, .owner(Lease(name: AutomationOwner.leaseName, holder: "app-1", holderName: "mbp", epoch: 1, until: w.clock.now.addingTimeInterval(90))))
        XCTAssertTrue(a.mayAct)
        XCTAssertTrue(a.leads)
        XCTAssertNil(w.mbp.body(of: lease)?["take"], "the request has no take")
    }

    // OVERSIRE-1023: an app on another Mac sends no POST. It reads the holder.
    func testAppAwayFromHomeNeverAcquires() async {
        let w = World()
        let b = w.owner("app-2", "mba", on: "mba")
        await b.refresh()
        XCTAssertEqual(b.role, .away(home: "mbp", holder: nil), "a free lease")
        XCTAssertFalse(b.mayAct)
        let a = w.owner("app-1", "mbp")
        await a.refresh()
        await b.refresh()
        XCTAssertEqual(b.role, .away(home: "mbp", holder: "mbp"))
        XCTAssertFalse(b.mayAct)
        XCTAssertFalse(b.leads)
        XCTAssertNil(b.role.lease)
        XCTAssertEqual(w.posts(), [lease], "only the home app sends the POST")
        XCTAssertEqual(w.mbp.calls.filter { $0 == read }.count, 2, "the app away from home reads the holder")
        XCTAssertTrue(w.mba.calls.isEmpty, "it asks the home, not the daemon of its Mac")
    }

    func testAwayWithNoHolderPauses() async {
        let w = World()
        let b = w.owner("app-2", "mba", on: "mba")
        await b.refresh()
        XCTAssertEqual(b.role, .away(home: "mbp", holder: nil))
        XCTAssertFalse(b.mayAct)
    }

    // A daemon before OVERSIRE-1022 answers 409 with the lease of another app on the home Mac.
    func testOtherHolderMakesTheAppObserve() async {
        let w = World()
        let a = w.owner("app-1", "mbp"), d = w.owner("app-4", "mbp")
        await a.refresh()
        await d.refresh()
        XCTAssertEqual(d.role, .away(home: "mbp", holder: "mbp"))
        XCTAssertFalse(d.mayAct)
        XCTAssertTrue(a.mayAct, "the first app keeps the lease")
        XCTAssertEqual(w.holder("mbp"), "mbp")
    }

    // The daemon refuses the lease to this app: 403 with home. The app reads the holder.
    func testRefusalMakesTheAppObserve() async {
        let w = World()
        w.mbp.leaseCallers = { $0 == "app-9" }
        let a = w.owner("app-1", "mbp"), c = w.owner("app-9", "mbp")
        await a.refresh()
        XCTAssertEqual(a.role, .away(home: "mbp", holder: nil))
        XCTAssertFalse(a.mayAct)
        XCTAssertNil(w.holder("mbp"), "the daemon keeps no lease for the refused app")
        await c.refresh()
        XCTAssertTrue(c.mayAct, "the daemon gives the lease to the allowed app")
        await a.refresh()
        XCTAssertEqual(a.role, .away(home: "mbp", holder: "mbp"))
        XCTAssertEqual(w.posts().count, 3, "each refresh of the home app asks, then reads")
        XCTAssertEqual(w.mbp.calls.filter { $0 == read }.count, 2)
    }

    func testOwnerAndOther() async {
        let w = World()
        let a = w.owner("app-1", "mbp"), b = w.owner("app-2", "mba", on: "mba")
        await a.refresh()
        await b.refresh()
        guard case .owner(let la) = a.role else { return XCTFail("\(a.role)") }
        XCTAssertEqual(la.holderName, "mbp")
        XCTAssertEqual(b.role, .away(home: "mbp", holder: "mbp"))
        XCTAssertTrue(a.mayAct)
        XCTAssertFalse(b.mayAct)
    }

    func testRenewKeepsEpochAndMayActEndsBeforeUntil() async {
        let w = World()
        let a = w.owner("app-1", "mbp")
        await a.refresh()
        w.clock.add(30)
        await a.refresh()
        XCTAssertEqual(a.role.lease?.epoch, 1)
        XCTAssertEqual(a.role.lease?.until, w.clock.now.addingTimeInterval(90))
        w.clock.add(81)
        XCTAssertFalse(a.mayAct, "no action in the last 10 s of the lease")
    }

    func testFailedRenewPastUntilPauses() async {
        let w = World()
        let a = w.owner("app-1", "mbp")
        await a.refresh()
        w.mbp.online = false
        w.clock.add(30)
        await a.refresh()
        XCTAssertTrue(a.mayAct, "a failed renew keeps a lease that has not ended")
        w.clock.add(61)
        await a.refresh()
        XCTAssertEqual(a.role, .paused("mbp"))
        XCTAssertFalse(a.mayAct)

        w.mbp.online = true
        await a.refresh()
        XCTAssertTrue(a.mayAct, "the automations start again when the home is back")
    }

    func testUnreachableHomePauses() async {
        let w = World()
        w.offline("mbp")
        let a = w.owner("app-1", "mbp"), b = w.owner("app-2", "mba", on: "mba")
        await a.refresh()
        XCTAssertEqual(a.role, .paused("mbp"))
        await b.refresh()
        XCTAssertEqual(b.role, .paused("mbp"), "an app away from home also pauses")
        XCTAssertTrue(w.mbp.calls.isEmpty && w.mba.calls.isEmpty, "an unreachable home gets no call")
    }

    // OVERSIRE-1023: no other app takes the lease after the home app gives it back.
    func testNoOtherAppTakesAfterExpiry() async {
        let w = World()
        let a = w.owner("app-1", "mbp"), b = w.owner("app-2", "mba", on: "mba")
        await a.refresh()
        await a.release()
        w.clock.add(91)
        await b.refresh()
        XCTAssertEqual(b.role, .away(home: "mbp", holder: nil))
        XCTAssertFalse(b.mayAct)
        XCTAssertNil(w.holder("mbp"), "the daemon has no holder")
        XCTAssertEqual(w.posts(), [lease], "only the home app asked")

        await a.refresh()
        XCTAssertTrue(a.mayAct, "the home app asks again and gets the lease")
    }

    // The app on the machine that becomes the home asks there. The app on the old home is away from the new home.
    func testNotHomeFollowsTheNewHome() async {
        let w = World()
        w.move(to: "mba")
        let a = w.owner("app-1", "mba", on: "mba")
        await a.refresh()
        XCTAssertTrue(a.mayAct, "this Mac is the new home")
        XCTAssertEqual(w.mba.leases[AutomationOwner.leaseName]?.holder, "app-1")
        XCTAssertNil(w.mbp.leases[AutomationOwner.leaseName])

        let b = w.owner("app-2", "mbp")
        await b.refresh()
        XCTAssertEqual(b.role, .away(home: "mba", holder: "mba"))
        XCTAssertFalse(b.mayAct)
        XCTAssertEqual(w.posts("mba"), [lease], "only the app on the new home asks there")
    }

    // The home moves while this app holds the lease. The old home names the new one. This app is away from it.
    func testNewHomeMovesTheRole() async {
        let w = World()
        let a = w.owner("app-1", "mbp")
        await a.refresh()
        XCTAssertTrue(a.mayAct)
        w.move(to: "mini")
        await a.refresh()
        XCTAssertEqual(a.role, .away(home: "mini", holder: nil))
        XCTAssertFalse(a.mayAct)
        XCTAssertFalse(a.leads)
        XCTAssertNil(w.holder("mini"), "this app does not ask the new home")
        XCTAssertTrue(w.daemon("mini").calls.contains(read), "it reads the holder on the new home")
        XCTAssertFalse(w.daemon("mini").calls.contains(lease), "it sends no POST to the new home")
    }

    func testReleaseOnSleep() async {
        let w = World()
        let a = w.owner("app-1", "mbp"), b = w.owner("app-2", "mba", on: "mba")
        await a.refresh()
        await a.release()
        XCTAssertEqual(a.role, .away(home: "mbp", holder: nil))
        XCTAssertFalse(a.mayAct)
        XCTAssertFalse(a.leads)
        await b.refresh()
        XCTAssertEqual(b.role, .away(home: "mbp", holder: nil), "no other app takes the lease")
        XCTAssertFalse(b.mayAct)
    }

    func testRenewDoesNotPost() async {
        let w = World()
        let a = w.owner("app-1", "mbp")
        let posts = Box()
        let obs = NotificationCenter.default.addObserver(forName: AutomationOwner.changed, object: a, queue: nil) { _ in posts.add() }
        defer { NotificationCenter.default.removeObserver(obs) }
        await a.refresh()
        w.clock.add(30)
        await a.refresh()
        XCTAssertEqual(posts.count, 1)
    }

    // OVERSIRE-524: a client reads the lease and never writes it.
    func testClientNeverAcquires() async {
        let w = World()
        let c = w.owner("app-3", "mba", on: "mba", client: true)
        await c.refresh()
        await c.release()
        w.clock.add(100)
        await c.refresh()
        XCTAssertFalse(w.mbp.calls.contains(lease))
        XCTAssertFalse(w.mbp.calls.contains { $0.hasPrefix("DELETE") })
        XCTAssertNil(w.mbp.leases[AutomationOwner.leaseName])
    }

    func testClientCannotAct() async {
        let w = World()
        let a = w.owner("app-1", "mbp")
        await a.refresh()
        let c = w.owner("app-3", "mba", on: "mba", client: true)
        XCTAssertFalse(c.mayAct, "no action before the first refresh")
        await c.refresh()
        XCTAssertEqual(c.role, .away(home: "mbp", holder: "mbp"))
        XCTAssertFalse(c.mayAct)
        XCTAssertFalse(c.leads)
        XCTAssertNil(c.role.lease)
        guard case .owner = a.role else { return XCTFail("\(a.role)") }
    }

    // A client on the home Mac reads the holder through its local link.
    func testClientOnTheHomeOnlyReads() async {
        let w = World()
        let a = w.owner("app-1", "mbp"), c = w.owner("app-5", "mbp", client: true)
        await a.refresh()
        await c.refresh()
        XCTAssertEqual(c.role, .away(home: "mbp", holder: "mbp"))
        XCTAssertFalse(c.mayAct)
        await c.release()
        XCTAssertEqual(w.posts(), [lease], "only the app in Full mode asks")
        XCTAssertTrue(a.mayAct, "the release of a client changes no lease")
    }

    func testClientWithNoHolder() async {
        let w = World()
        let c = w.owner("app-3", "mba", on: "mba", client: true)
        await c.refresh()
        XCTAssertEqual(c.role, .away(home: "mbp", holder: nil))
        let a = w.owner("app-1", "mbp")
        await a.refresh()
        w.clock.add(91)
        await c.refresh()
        XCTAssertEqual(c.role, .away(home: "mbp", holder: nil), "an ended lease has no holder")
    }

    func testClientKeepsItsRoleWhenHomeIsDown() async {
        let w = World()
        let a = w.owner("app-1", "mbp")
        await a.refresh()
        let c = w.owner("app-3", "mba", on: "mba", client: true)
        await c.refresh()
        w.mbp.online = false
        await c.refresh()
        XCTAssertEqual(c.role, .away(home: "mbp", holder: "mbp"), "a failed read keeps the last role")
    }

    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var count: Int { lock.withLock { n } }
        func add() { lock.withLock { n += 1 } }
    }
}
