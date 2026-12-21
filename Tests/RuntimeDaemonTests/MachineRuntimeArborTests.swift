import Foundation
import OverSireCore
import OverSireTestKit
import XCTest
@testable import RuntimeDaemon

/// The Arbor address of a machine comes from the whoami of its daemon (OVERSIRE-1063).
final class MachineRuntimeArborTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var at: Date
        init(_ at: Date = Date(timeIntervalSince1970: 1_792_400_000)) { self.at = at }
    }

    private func daemon(_ machine: String, arbor: ArborInfo?) -> FakeDaemon {
        let d = FakeDaemon(machine: machine)
        d.info.arbor = arbor
        return d
    }

    private let running = ArborInfo(state: .running, version: "0.3.0", loopback: "http://127.0.0.1:7691",
                                    tailnet: "http://mbp.tail1234.ts.net:7691")

    func testWhoamiWithArborGivesTheBase() async {
        let d = daemon("mbp", arbor: running)
        let rt = MachineRuntime(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: "t", http: d))
        let out = await rt.arbor()
        XCTAssertEqual(out.base, ArborBase(machine: "mbp", url: URL(string: "http://mbp.tail1234.ts.net:7691")!))
        XCTAssertNil(out.refusal)
        XCTAssertEqual(d.calls.filter { $0 == "GET /v1/whoami" }.count, 1)
    }

    func testASecondCallIn60SecondsDoesNotCallWhoami() async {
        let d = daemon("mbp", arbor: running)
        let clock = Clock()
        let rt = MachineRuntime(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: "t", http: d),
                                now: { clock.at }, pause: { _ in })
        _ = await rt.arbor()
        XCTAssertEqual(d.calls.filter { $0 == "GET /v1/whoami" }.count, 1)
        clock.at = clock.at.addingTimeInterval(30)
        _ = await rt.arbor()
        XCTAssertEqual(d.calls.filter { $0 == "GET /v1/whoami" }.count, 1)
        clock.at = clock.at.addingTimeInterval(31)
        _ = await rt.arbor()
        XCTAssertEqual(d.calls.filter { $0 == "GET /v1/whoami" }.count, 2)
    }

    func testAnOldDaemonGivesTheUpdateRefusal() async {
        let d = daemon("mbp", arbor: nil)
        let rt = MachineRuntime(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: "t", http: d))
        let out = await rt.arbor()
        XCTAssertNil(out.base)
        XCTAssertEqual(out.refusal, "Update oversire on mbp to use Arbor.")
    }

    func testALocalRuntimeUsesLoopback() async {
        let d = daemon("mbp", arbor: running)
        let clock = Clock()
        let rt = LocalMachineRuntime(machine: "mbp", client: DaemonClient(base: DaemonClient.loopback, token: nil, http: d),
                                     now: { clock.at }, pause: { _ in })
        let out = await rt.arbor()
        XCTAssertEqual(out.base, ArborBase(machine: "mbp", url: URL(string: "http://127.0.0.1:7691")!))
        XCTAssertNil(out.refusal)
    }

    func testAFailedWhoamiGivesTheLastValue() async {
        let d = daemon("mbp", arbor: running)
        let clock = Clock()
        let rt = MachineRuntime(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: "t", http: d),
                                now: { clock.at }, pause: { _ in })
        _ = await rt.arbor()
        d.online = false
        clock.at = clock.at.addingTimeInterval(120)
        let out = await rt.arbor()
        XCTAssertEqual(out.base, ArborBase(machine: "mbp", url: URL(string: "http://mbp.tail1234.ts.net:7691")!))
        XCTAssertNil(out.refusal)
    }

    func testAFailedFirstWhoamiTellsTheDaemonDoesNotAnswer() async {
        let d = daemon("mbp", arbor: running)
        d.online = false
        let rt = MachineRuntime(machine: "mbp", client: DaemonClient(base: URL(string: "http://mbp:7690")!, token: "t", http: d))
        let out = await rt.arbor()
        XCTAssertNil(out.base)
        XCTAssertEqual(out.refusal, "The daemon on mbp does not answer.")
    }
}
