import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

/// Apps on Macs of one group, each with a catalog, and the home daemon of the group (OVERSIRE-937).
@MainActor
final class CatalogRig {
    static let at = Date(timeIntervalSince1970: 1_793_650_000)

    final class App {
        let catalog: AgentCatalog
        var cfg = RuntimeConfig()
        var events: [(String, [String: JSONValue])] = []
        var kinds: [Event.Kind] = []
        var actors: [EventActor] = []
        var home = HomeDefs.yes
        /// False: home does not answer.
        var online = true

        init(daemon: FakeDaemon, name: String, cache: String?) {
            let client = DaemonClient(base: URL(string: "http://mini:7690")!, token: nil, http: daemon)
            weak var me: App?
            catalog = AgentCatalog(home: { me?.online == false ? .failure(.homeOffline("mini")) : .success(("mini", client)) }, cache: cache)
            me = self
            catalog.config = { [unowned self] in self.cfg }
            catalog.setConfig = { [unowned self] in self.cfg = $0 }
            catalog.machine = { name }
            catalog.now = { CatalogRig.at }
            catalog.homeDefs = { [unowned self] in self.home }
            catalog.record = { [unowned self] k, s, p, by in
                self.kinds.append(k)
                self.events.append((s, p))
                self.actors.append(by)
            }
        }
    }

    /// The home daemon, with feature agent-defs.
    let daemon: FakeDaemon
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-rig-\(UUID().uuidString)")

    init() {
        daemon = FakeDaemon(machine: "mini")
        daemon.agentDefs = []
        daemon.now = { CatalogRig.at }
    }

    /// `cache` keeps the last answer of home in a file of the rig.
    func app(_ name: String, cache: Bool = false) throws -> App {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return App(daemon: daemon, name: name, cache: cache ? root.appendingPathComponent("\(name)-home-defs.json").path : nil)
    }

    /// The home rows of the four kinds of agents and accounts: kind, summary, actor type.
    var rows: [(Event.Kind, String, ActorType)] { daemon.rows.map { ($0.kind, $0.summary, $0.actorType) } }

    /// `to` reads home, as after an event frame.
    func sync(_ from: App, _ to: App, until: @escaping () -> Bool, line: UInt = #line) async throws {
        await to.catalog.load()
        XCTAssertTrue(until(), "no sync", line: line)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}

/// The error of an async call that must throw. Fails the test when it does not throw.
@MainActor
func thrown(_ body: () async throws -> Void, line: UInt = #line) async -> Error? {
    do {
        try await body()
        XCTFail("no error", line: line)
        return nil
    } catch {
        return error
    }
}
