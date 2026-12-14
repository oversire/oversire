import OverSireCore
import OverSireSync
import OverSireTestKit
import TrackerBigTimer
import XCTest
@testable import OverSireApp

/// A fake world for AccountDesk. No Keychain, no network.
@MainActor
final class AccountDeskRig {
    actor Outlet: EventOutlet {
        var rows: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { rows += drafts }
        func link(_ links: [ItemLink]) async {}
    }

    final class Memory: SecretReader, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        func secret(_ key: String) -> String? { lock.withLock { values[key] } }
        func set(_ key: String, _ v: String) { lock.withLock { values[key] = v } }
    }

    struct Stub: Provider {
        let id: ProviderID
        let account: AccountID
        let name: Result<String, ProviderError>
        var capabilities: Set<Capability> { [] }
        var pollPolicy: PollPolicy { PollPolicy(minInterval: .seconds(1), requestsPerHour: 3600) }
        func probe() async throws -> Identity { Identity(person: PersonRef(id: "u", name: try name.get())) }
        func poll(since: Cursor?) async throws -> EventPage { EventPage(events: [], cursor: Cursor(rawValue: "0")) }
    }

    /// The state that the fake world reads and writes.
    final class State: @unchecked Sendable {
        var accounts: [AccountConfig] = []
        var client = false
        var probe: Result<String, ProviderError> = .success("Ada")
        var saved: [(account: AccountConfig, secrets: [String: String], replacing: AccountID?)] = []
        var removed: [AccountID] = []
        var changed = 0
        var projects: [(identifier: String, account: AccountID)] = []
        let secrets = Memory()
    }

    let registry = AppEnvironment().registry
    let outlet = Outlet()
    let state = State()
    let events: EventDesk
    let desk: AccountDesk

    static let acme = AccountConfig(account: AccountID(provider: "plane", id: "acme"), values: ["workspace": "acme"], secretKeys: ["PLANE_TOKEN_acme"])

    init() {
        let events = EventDesk(outlet: outlet)
        events.machine = { "mbp" }
        events.email = { "me@example.com" }
        self.events = events
        let state = state, registry = registry
        desk = AccountDesk(world: .init(
            isClient: { state.client },
            home: { "mini" },
            accounts: { state.accounts },
            descriptors: { Layer.allCases.flatMap { registry.descriptors($0) } },
            descriptor: { registry.descriptor($0) },
            secrets: { state.secrets },
            make: { d, c, secrets in
                guard secrets.secret(c.secretKeys.first ?? "")?.isEmpty == false else { throw ProviderError.unauthorized }
                let id = d.id == .bigtimer ? BigTimerTracker.account(forServer: c.values["server"] ?? "") ?? "?" : c.values["workspace"] ?? "?"
                return Stub(id: d.id, account: AccountID(provider: d.id, id: id), name: state.probe)
            },
            provider: { a in state.accounts.contains { $0.account == a } ? Stub(id: a.provider, account: a, name: state.probe) : nil },
            error: { _ in nil },
            save: { c, s, r in
                state.saved.append((c, s, r))
                state.accounts.removeAll { $0.account == c.account || $0.account == r }
                state.accounts.append(c)
            },
            remove: { a in
                state.removed.append(a)
                state.accounts.removeAll { $0.account == a }
            },
            projects: { state.projects },
            liveFeed: { _ in nil },
            changed: { state.changed += 1 },
            events: { events }))
    }

    /// The rows after the sends end.
    func rows() async -> [EventDraft] {
        await events.settled()
        return await outlet.rows
    }
}
