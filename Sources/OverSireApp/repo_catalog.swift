import Foundation
import OverSireCore

enum OwnerFetch {
    case idle
    case loading
    case failed(String)

    var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }
}

func repoOwner(_ repo: String) -> String {
    String(repo.split(separator: "/").first ?? Substring(repo))
}

// The list of repos the user can pick from. The home daemon reads it and sends the catalog.
final class RepoCatalog {
    static let changed = Notification.Name("RepoCatalogChanged")

    private var status: [String: OwnerFetch] = [:]
    private var listingOwners = false
    private var ticket: [String: Int] = [:]
    private var listTicket = 0
    /// The repos of the home daemon.
    var mirrored: CatalogRepos? { didSet { notify() } }
    /// Asks the home daemon to read the repos of an owner, or of all (nil). `done` gets the failure text or nil, on the main thread.
    var forwardRefresh: ((_ owner: String?, _ done: @escaping (String?) -> Void) -> Void)?

    var user: String? { mirrored?.user }
    var authChecked: Bool { mirrored != nil }
    var owners: [CatalogRepoOwner] { mirrored?.owners ?? [] }
    var fetchedAt: Date? { owners.compactMap(\.fetchedAt).max() }
    var refreshing: Bool { listingOwners || status.values.contains { if case .loading = $0 { return true }; return false } }

    func repos(of login: String) -> [String] {
        owners.first { $0.login.caseInsensitiveCompare(login) == .orderedSame }?.repos ?? []
    }

    func fetch(_ login: String) -> OwnerFetch {
        if let s = status[login], !s.isIdle { return s }
        return owners.first { $0.login == login }?.error.map(OwnerFetch.failed) ?? .idle
    }

    // Explicit picks plus every repo of the orgs picked as a whole.
    func resolve(picked: [String], orgs: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for r in picked + orgs.flatMap({ repos(of: $0) }) where isValidRepo(r) && seen.insert(r.lowercased()).inserted {
            out.append(r)
        }
        return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func refreshAll() {
        guard !refreshing else { return }
        forward(nil)
    }

    func refresh(owner login: String) {
        if case .loading = fetch(login) { return }
        forward(login)
    }

    // The daemon reads. The new list comes with the catalog doc.
    private func forward(_ owner: String?) {
        guard let forwardRefresh else { return }
        let targets = owner.map { [$0] } ?? owners.map(\.login)
        let tickets = Dictionary(uniqueKeysWithValues: targets.map { l -> (String, Int) in
            let n = (ticket[l] ?? 0) + 1
            ticket[l] = n
            status[l] = .loading
            return (l, n)
        })
        let list = listTicket + 1
        if owner == nil { listTicket = list; listingOwners = true }
        notify()
        forwardRefresh(owner) { [weak self] failure in
            guard let self else { return }
            for (l, n) in tickets where self.ticket[l] == n { self.status[l] = failure.map(OwnerFetch.failed) ?? .idle }
            if owner == nil, self.listTicket == list { self.listingOwners = false }
            self.notify()
        }
    }

    private func notify() { NotificationCenter.default.post(name: RepoCatalog.changed, object: self) }
}
