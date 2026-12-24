import Foundation
import OverSireCore

// ┊ OVERSIRE-700 The artifact rows of a project on each machine ┊

extension MachineHub {
    /// The artifact rows of a project on each active machine, with the client of that machine, by machine name.
    /// A machine that fails or has an old daemon answers no rows.
    @MainActor func artifacts(project: String) async -> [(client: DaemonClient, machine: String, rows: [ArtifactRow])] {
        let http = self.http
        let group = active.map { l in (client: l.local ? local : l.client(http: http), machine: l.machine) }
        return await withTaskGroup(of: (DaemonClient, String, [ArtifactRow]).self) { tasks in
            for g in group {
                tasks.addTask { (g.client, g.machine, (try? await g.client.artifacts(project: project).artifacts) ?? []) }
            }
            var all: [(client: DaemonClient, machine: String, rows: [ArtifactRow])] = []
            for await r in tasks { all.append(r) }
            return all.sorted { $0.machine < $1.machine }
        }
    }
}
