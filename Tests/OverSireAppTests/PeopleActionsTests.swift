import XCTest
import OverSireCore
import OverSireSync
import OverSireAI
import OverSireTestKit
@testable import OverSireApp

/// The machine and finding actions.
final class PeopleActionsTests: XCTestCase {
    // MARK: Machines

    private let now = Date()

    @MainActor
    private func machines(_ local: FakeDaemon) -> MachinesController {
        let m = MachinesController.shared
        let seen = now.addingTimeInterval(-7200)
        let members = [GroupMember(machine: "studio", host: "studio", addrs: [], port: 7690, roles: ["serve"], joinedAt: seen, lastSeen: now),
                       GroupMember(machine: "mbp", host: "mbp", addrs: [], port: 7690, roles: ["serve"], joinedAt: seen, lastSeen: seen)]
        var s = MachinesSnapshot()
        s.info = DaemonInfo(machine: "studio", version: "0.4.0", contract: 1, roles: ["serve"], runtimes: ["orca"], harnesses: [],
                            listen: .init(loopback: "127.0.0.1:7690", tailscale: nil))
        s.group = Group(id: "g", name: "My machines", home: "studio", version: 1, members: members, devices: [])
        m.use(s)
        m.local = DaemonClient(base: DaemonClient.loopback, token: nil, http: local)
        return m
    }

    @MainActor
    func testOfflineMachineTellsWhy() async {
        let saved = MachinesController.shared.snapshot
        defer { MachinesController.shared.use(saved) }
        _ = machines(FakeDaemon(machine: "studio"))
        let r = await TestAppData().actions.run("machine.sessions", ActionArgs(.object(["machine": .string("mbp")])))
        guard case .ok(let summary, _) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(summary.hasPrefix("mbp is offline. Last seen"), summary)
        let other = await TestAppData().actions.run("machine.sessions", ActionArgs(.object(["machine": .string("nope")])))
        XCTAssertEqual(other.summary, "nope is not in the group.")
    }

    @MainActor
    func testSessionsOfThisMac() async {
        let saved = MachinesController.shared.snapshot
        defer { MachinesController.shared.use(saved) }
        let d = FakeDaemon(machine: "studio")
        d.sessions = [DaemonSession(id: "cli:1", machine: "studio", runtime: "cli", harness: "claude", cwd: "/src", state: .working,
                                    stateSince: now, updatedAt: now, sources: ["hook"])]
        _ = machines(d)
        let r = await TestAppData().actions.run("machine.sessions", ActionArgs(.object(["machine": .string("studio")])))
        guard case .ok(let summary, let data?) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(summary, "1 session.")
        XCTAssertEqual(data.array?.first?["id"]?.string, "cli:1")
    }

    func testOutwardMachineToolsAsk() {
        let a = TestAppData().actions
        XCTAssertEqual(a.spec("session.ask")?.kind, .outward)
        XCTAssertEqual(a.spec("order.start")?.kind, .outward)
        XCTAssertEqual(a.spec("session.read")?.kind, .read)
        XCTAssertEqual(a.spec("people.list")?.kind, .read)
    }

    // MARK: Findings

    func testFindingActionsKinds() async throws {
        let rig = try await EpicRig(items: 0, epics: [], tracking: false)
        let specs = Dictionary(uniqueKeysWithValues: FindingActions(link: ActionLink(rig.d), client: { nil }).specs.map { ($0.id, $0) })
        XCTAssertEqual(specs.keys.sorted(), FindingActions.ids.sorted())
        XCTAssertEqual(specs["finding.list"]?.kind, .read)
        XCTAssertEqual(specs["finding.get"]?.kind, .read)
        XCTAssertEqual(specs["finding.fix"]?.kind, .outward)
        XCTAssertEqual(specs["finding.ignore"]?.kind, .change)
    }

    func testFindingIgnoreNeedsReason() async throws {
        let rig = try await EpicRig(items: 0, epics: [], tracking: false)
        let spec = FindingActions(link: ActionLink(rig.d), client: { nil }).specs.first { $0.id == "finding.ignore" }!
        let r = await spec.perform!(ActionArgs(.object(["id": .string("f1"), "reason": .string("  ")]), caller: .cli(agent: "claude s1")))
        XCTAssertEqual(r, .notAllowed("Give the reason."))
        let days = await spec.perform!(ActionArgs(.object(["id": .string("f1"), "reason": .string("Known."), "days": .int(7)])))
        XCTAssertEqual(days, .notAllowed("`days` must be 30, or none for always."))
    }
}
