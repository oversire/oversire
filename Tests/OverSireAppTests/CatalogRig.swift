import XCTest
import OverSireCore
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

/// Apps with a store each, joined by a fake hub, and a catalog for each app.
@MainActor
final class CatalogRig {
    static let at = Date(timeIntervalSince1970: 1_793_650_000)

    final class App {
        let store: SyncedStore
        let writes: StoreWrites
        let catalog: AgentCatalog
        var cfg = RuntimeConfig()
        var events: [(String, [String: JSONValue])] = []
        var kinds: [Event.Kind] = []
        var actors: [EventActor] = []
        var home = HomeDefs.yes

        init(store: SyncedStore, name: String) {
            self.store = store
            writes = StoreWrites(store: store)
            catalog = AgentCatalog(writes: writes)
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

    let hub = FakeStoreHub()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-rig-\(UUID().uuidString)")

    func app(_ name: String) throws -> App {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = SyncedStore(local: LocalStore(dir: dir.appendingPathComponent("store")), replication: hub.replication(), device: name,
                                dir: dir.appendingPathComponent("sync"), cursors: CursorStore(url: dir.appendingPathComponent("cursors.json")),
                                autoSync: false)
        return App(store: store, name: name)
    }

    /// Waits for the queued writes, sends them, and reads them in `to` as the watch of a remote change does.
    func sync(_ from: App, _ to: App, until: @escaping () -> Bool) async throws {
        for _ in 0..<100 {
            await from.store.sync()
            await to.store.sync()
            to.writes.changed(AgentDef.collection)
            to.writes.changed(AgentAccountDef.collection)
            if until() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("no sync")
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}
