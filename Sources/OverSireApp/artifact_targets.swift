import Foundation
import OverSireCore

// ┊ OVERSIRE-700 The artifact targets of the projects: the push to the daemons and the rows of a project on each machine ┊

/// Whether the trebi CLI is on this Mac. The daemon asks the same for its Trebi copies (artifact.Trebi.Installed).
enum TrebiInstall {
    /// The lookup of an executable by name. Tests replace it.
    static var look: (String) -> String? = { name in
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + VendorCalls.searchPaths
        for dir in path where !dir.isEmpty {
            let p = (dir as NSString).expandingTildeInPath + "/" + name
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static var installed: Bool { look("trebi") != nil }
}

/// Sends the project artifact targets to each daemon of the group, as BindingPush sends the worktree bindings.
/// A daemon reads them only from this push: the targets live in the config of the app, not in the home store.
final class ArtifactTargetPush {
    static let changed = Notification.Name("ArtifactTargetPushChanged")

    private let clients: () -> [DaemonClient]
    private var sent: [URL: ArtifactTargets] = [:]
    private var pending: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    var delay: TimeInterval = 2
    /// Only the app that holds the config pushes. A client has the shared settings of home and sends nothing.
    var owner: () -> Bool = { MODE == .full }

    init(clients: @escaping () -> [DaemonClient], triggers: [Notification.Name]) {
        self.clients = clients
        observers = triggers.map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in self?.schedule() }
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func schedule() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.push() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    /// Sends to each daemon that does not have the targets now. An old daemon refuses the route: it gets a retry at the next change.
    func push(done: (() -> Void)? = nil) {
        guard owner() else { done?(); return }
        let all = PROJECTS_CFG.artifactTargets
        let due = clients().filter { sent[$0.base] != all }
        guard !due.isEmpty else { done?(); return }
        for c in due { sent[c.base] = all }
        Task { [weak self] in
            var failed: [URL] = []
            for c in due {
                do { _ = try await c.putArtifactTargets(all) } catch { failed.append(c.base) }
            }
            await MainActor.run { [failed] in
                for u in failed { self?.sent[u] = nil }
                done?()
            }
        }
    }
}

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
