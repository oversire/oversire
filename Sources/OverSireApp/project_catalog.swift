import Foundation
import OverSireCore

// The projects of each tracker account, for the pickers. The home daemon reads them and sends the catalog.

final class ProjectCatalog {
    static let changed = Notification.Name("ProjectCatalogChanged")

    private var status: [String: OwnerFetch] = [:]
    private var ticket: [String: Int] = [:]
    private var lookedUp = Set<String>()
    /// The catalog of the home daemon.
    var mirrored: ClientCatalog? { didSet { notify() } }
    /// Asks the home daemon to read the projects of a workspace, or of all (nil). `done` gets the failure text or nil, on the main thread.
    var forwardRefresh: ((_ workspace: String?, _ done: @escaping (String?) -> Void) -> Void)?

    var workspaces: [String] { mirrored?.workspaces?.map(\.id) ?? [] }
    var refreshing: Bool { status.values.contains { if case .loading = $0 { return true }; return false } }

    func projects(of slug: String) -> [ProjectSummary] { mirrored?.workspaces?.first { $0.id == slug }?.projects ?? [] }

    func fetch(_ slug: String) -> OwnerFetch {
        if let s = status[slug], !s.isIdle { return s }
        return mirrored?.workspaces?.first { $0.id == slug }?.error.map(OwnerFetch.failed) ?? .idle
    }

    /// The tracked projects. The daemon resolves the picks, and the app sorts its rows.
    func resolve(_ cfg: ProjectsConfig) -> [ProjectSummary] { cfg.sorted(mirrored?.projects.map(\.summary) ?? []) }

    /// The tracked project that holds the key of `p`, when it is another project.
    func holder(of p: ProjectSummary, in cfg: ProjectsConfig) -> ProjectSummary? {
        resolve(cfg).first { $0.identifier.uppercased() == p.identifier.uppercased() && $0.ref != p.ref }
    }

    /// The open project with this key ("MCPQ") in any workspace.
    func project(key: String) -> ProjectSummary? {
        workspaces.lazy.flatMap { self.projects(of: $0) }.first { !$0.closed && $0.identifier.uppercased() == key.uppercased() }
    }

    /// Refreshes all workspaces once for a key that OverSire does not track. A new project then shows at once.
    /// False when the key was looked up before.
    func lookUp(_ key: String) -> Bool {
        guard lookedUp.insert(key.uppercased()).inserted else { return false }
        refresh(nil)
        return true
    }

    // The daemon reads. The new list comes with the catalog doc. A new request replaces one that still runs.
    func refresh(_ slug: String?) {
        guard let forwardRefresh else { return }
        let targets = slug.map { [$0] } ?? workspaces
        let tickets = Dictionary(uniqueKeysWithValues: targets.map { w -> (String, Int) in
            let n = (ticket[w] ?? 0) + 1
            ticket[w] = n
            status[w] = .loading
            return (w, n)
        })
        notify()
        forwardRefresh(slug) { [weak self] failure in
            guard let self else { return }
            for (w, n) in tickets where self.ticket[w] == n { self.status[w] = failure.map(OwnerFetch.failed) ?? .idle }
            self.notify()
        }
    }

    private func notify() { NotificationCenter.default.post(name: ProjectCatalog.changed, object: self) }
}
