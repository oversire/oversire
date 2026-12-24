import Foundation
import OverSireCore

// The docs of this app for the mirror (OVERSIRE-526). Main thread only.

@MainActor
final class AppMirrorDocs: MirrorDocSource {
    private let store: ProjectStore
    private let projects: () -> [ProjectSummary]
    private let layers: (Layer) -> Set<Capability>
    private let trackers: () -> [String]
    private let workspaces: () -> [CatalogWorkspace]
    private let repos: () -> CatalogRepos?

    init(store: ProjectStore, projects: @escaping () -> [ProjectSummary], layers: @escaping (Layer) -> Set<Capability>,
         trackers: @escaping () -> [String], workspaces: @escaping () -> [CatalogWorkspace], repos: @escaping () -> CatalogRepos?) {
        self.store = store
        self.projects = projects
        self.layers = layers
        self.trackers = trackers
        self.workspaces = workspaces
        self.repos = repos
    }

    func catalogDoc() -> MirrorDoc {
        let list = projects().map { p in
            let tracker = store.tracker(of: p.ref)
            return CatalogProject(summary: p, capabilities: Self.sorted(tracker?.capabilities ?? []),
                                  intakeURL: (tracker as? any IntakePage)?.intakeURL(p.ref))
        }
        let caps = Dictionary(uniqueKeysWithValues: [Layer.tracker, .codeHost, .ci].map { ($0.rawValue, Self.sorted(layers($0))) })
        let catalog = ClientCatalog(projects: list, capabilities: caps, trackers: trackers(), workspaces: workspaces(), repos: repos())
        return MirrorDoc.make(.catalog, id: MirrorCodec.catalogID, catalog)
            ?? MirrorDoc(kind: .catalog, id: MirrorCodec.catalogID, v: MirrorCodec.version, at: Date(), body: .object([:]))
    }

    func settingsDoc() -> MirrorDoc {
        MirrorDoc.make(.settings, id: MirrorCodec.settingsID, homeSettings(from: currentConfig(), accounts: AccountSummary.list(ENV)))
            ?? MirrorDoc(kind: .settings, id: MirrorCodec.settingsID, v: MirrorCodec.version, at: Date(), body: .object([:]))
    }

    private static func sorted(_ s: Set<Capability>) -> [Capability] { s.sorted { $0.rawValue < $1.rawValue } }
}
