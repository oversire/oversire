import Foundation
import OverSireCore
import OverSireSync

/// The features of the home daemon, read with whoami. The agent catalog checks them before it writes a field that an old home refuses.
final class HomeFeatures {
    typealias Home = Result<(machine: String, client: DaemonClient), AgentSecrets.Failure>

    var home: () -> Home
    var now: () -> Date = Date.init
    /// The least time between two reads.
    var every: TimeInterval = 30

    private(set) var machine: String?
    private(set) var features: [String]?
    private var readAt: Date?

    init(home: @escaping () -> Home) { self.home = home }

    var defs: HomeDefs {
        guard let features else { return .unknown }
        return features.contains(DaemonInfo.agentDefs) ? .yes : .old(machine ?? "home")
    }

    /// Reads the features of the home. A read that fails keeps the last answer of the same machine.
    func refresh(force: Bool = false) async {
        if !force, let at = readAt, now().timeIntervalSince(at) < every { return }
        readAt = now()
        guard case .success(let h) = home() else { machine = nil; features = nil; return }
        let info = try? await h.client.whoami()
        if let info {
            machine = h.machine
            features = info.features ?? []
        } else if machine != h.machine {
            machine = h.machine
            features = nil
        }
    }

    /// Reads the features, then moves the local agents when the home has agent-defs and the store did sync.
    func settle(_ catalog: AgentCatalog, synced: () async -> Bool) async {
        guard await MainActor.run(body: { !catalog.config().agentsMigrated }) else { return }
        await refresh()
        guard defs == .yes, await synced() else { return }
        await MainActor.run { _ = catalog.migrateLocal() }
    }
}
