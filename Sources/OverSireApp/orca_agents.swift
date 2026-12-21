import Foundation
import OverSireCore

// ─── Orca agents (OVERSIRE-1077) ─────────────────────────────────────────────
// An agent kind that Orca detects has the name `orca:<id>` in the app, for example `orca:opencode`.
// The name does not collide with an OverSire agent of the same name. The app reads the kinds through the daemon.

enum OrcaAgentName {
    static let prefix = "orca:"

    static func name(_ id: String) -> String { prefix + id }

    /// The Orca id of an agent name of the app. nil: the name is not an Orca agent.
    static func id(_ name: String) -> String? {
        guard name.hasPrefix(prefix) else { return nil }
        let id = String(name.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }

    /// "opencode (Orca)".
    static func label(_ id: String) -> String { "\(id) (Orca)" }
}

/// The agent kinds that Orca detects on the sessions machine. The pickers show them under "From Orca", and the
/// Agents table warns when Orca does not list a base CLI of OverSire.
/// A list stays 10 minutes, as the daemon keeps its own. No list (Orca is off, or the daemon lists no kinds) gives no warning.
/// Use it on the main thread.
final class OrcaAgentBook {
    static let shared = OrcaAgentBook()
    static let changed = Notification.Name("OrcaAgentBook.changed")
    static let maxAge: TimeInterval = 600

    struct List: Equatable {
        var agents: [RuntimeAgent]
        /// Why the list is empty, as the daemon says.
        var reason: String?
        var at: Date
    }

    private var lists: [String: List] = [:]      // machine → its list
    private var reading: Set<String> = []
    private var failed: [String: Date] = [:]     // machine → when its last read failed
    private let runtime: () -> (any RuntimeAgentListing)?
    private let now: () -> Date
    var onChange: (() -> Void)?

    init(runtime: @escaping () -> (any RuntimeAgentListing)? = { ENV.runtime as? any RuntimeAgentListing }, now: @escaping () -> Date = Date.init) {
        self.runtime = runtime
        self.now = now
    }

    /// The machine that runs the sessions, or "".
    var machine: String { runtime()?.account.id ?? "" }

    /// UI shots and tests set the list of a machine with no call. nil removes the list.
    func seed(_ agents: [RuntimeAgent]?, machine m: String? = nil, reason: String? = nil) {
        let m = m ?? machine
        lists[m] = agents.map { List(agents: $0, reason: reason, at: now()) }
        failed[m] = nil
    }

    /// The Orca agents of a machine. Nil: no list. Nil machine: the sessions machine.
    func agents(machine m: String? = nil) -> [RuntimeAgent]? { lists[m ?? machine]?.agents }

    /// The Orca agents of a machine that show under "From Orca": the kinds that no agent of OverSire starts with a model
    /// (`RuntimeConfig.startsWithModel`). An agent of OverSire with the same name wins, so a picker does not list the kind twice.
    func pickable(machine m: String? = nil, config: RuntimeConfig) -> [RuntimeAgent] {
        (agents(machine: m) ?? []).filter { !RuntimeConfig.startsWithModel($0.id, added: config.addedAgents) }
    }

    /// True when Orca lists agents on the sessions machine, and the list does not hold the base CLI.
    func missing(_ cli: String) -> Bool {
        guard let list = agents(), !list.isEmpty else { return false }
        return !list.contains { $0.id == cli }
    }

    /// Reads the list of the sessions machine from the daemon. A read in flight, a fresh list or a fresh failure needs no new read.
    func refresh(force: Bool = false) {
        guard let rt = runtime() else { return }
        let m = rt.account.id
        guard !reading.contains(m) else { return }
        let now = self.now
        let fresh = { (at: Date) in now().timeIntervalSince(at) < Self.maxAge }
        if !force, lists[m].map({ fresh($0.at) }) ?? false { return }
        if !force, failed[m].map(fresh) ?? false { return }
        reading.insert(m)
        Task { [weak self] in
            let r = await Result(awaiting: { try await rt.runtimeAgents() })
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reading.remove(m)
                switch r {
                case .success(let agents):
                    self.lists[m] = List(agents: agents, at: self.now())
                    self.failed[m] = nil
                    self.changed()
                case .failure:
                    // Orca is off, or the daemon does not list kinds: try again after maxAge.
                    self.failed[m] = self.now()
                }
            }
        }
    }

    private func changed() {
        onChange?()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}
