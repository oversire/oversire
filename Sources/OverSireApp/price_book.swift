import Foundation
import OverSireCore
import OverSireSync

/// The rate cards, the account prices and the costs, from the home daemon (OVERSIRE-902).
/// The app never calculates a cost: it shows the views of home. The book is empty when home has no feature `prices`.
/// It reads on open, after each save and on a `price.changed` event.
@MainActor
final class PriceBook {
    nonisolated static let changed = Notification.Name("PriceBook.changed")

    enum Status: Equatable {
        case idle, loading, ok, noDaemon
        case homeOffline(String)
        /// Home has no feature `prices`.
        case oldHome(String)
        case failed(String)

        var text: String? {
            switch self {
            case .idle, .loading, .ok: return nil
            case .noDaemon: return "Prices need the OverSire daemon. Set it up in Settings › Machines."
            case .homeOffline(let m): return "The home daemon on \(m) does not answer."
            case .oldHome(let m): return "The home daemon on \(m) has no prices yet. Update oversire on \(m)."
            case .failed(let t): return t
            }
        }
    }

    struct Refusal: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    /// The least time between two reads that a page build asks for.
    static let every: TimeInterval = 30

    var home: () -> LimitsBook.Home
    var clock: () -> Date = Date.init

    private(set) var page: PricesPage?
    private(set) var status: Status = .idle
    private var frozen = false
    private var busy = false
    private var again = false
    private var triedAt: Date?

    init(home: @escaping () -> LimitsBook.Home = { .noDaemon }) { self.home = home }

    var error: String? { status.text }
    /// The tab shows only when home keeps prices.
    var available: Bool { page != nil }

    // MARK: Reads

    func load() async {
        guard !frozen else { return }
        if busy {
            again = true
            return
        }
        busy = true
        defer { busy = false }
        repeat {
            again = false
            await read()
        } while again
    }

    func refreshSoon() { Task { await load() } }

    /// A page build calls it: it reads when the last read is old.
    func refreshIfDue() {
        guard !frozen, !busy, triedAt.map({ clock().timeIntervalSince($0) >= Self.every }) ?? true else { return }
        refreshSoon()
    }

    func received(_ e: Event) { if e.kind == .priceChanged { refreshSoon() } }

    private func read() async {
        triedAt = clock()
        switch home() {
        case .noDaemon:
            page = nil
            status = .noDaemon
        case .offline(let m):
            status = .homeOffline(m)
        case .ok(let m, let c):
            if page == nil { status = .loading }
            do {
                if page == nil, !(try await c.whoami()).has(DaemonInfo.prices) {
                    status = .oldHome(m)
                } else {
                    page = try await c.prices()
                    status = .ok
                }
            } catch ProviderError.notFound {
                page = nil
                status = .oldHome(m)
            } catch ProviderError.transport {
                status = .homeOffline(m)
            } catch {
                status = .failed(DaemonClient.reason(error))
            }
        }
        post()
    }

    // MARK: Changes

    @discardableResult
    func save(_ c: RateCard, import imported: Bool = false) async throws -> RateCardView {
        let client = try client()
        return try await changing { try await client.putRateCard(c, import: imported) }
    }

    func remove(card: String) async throws {
        let client = try client()
        try await changing { try await client.removeRateCard(card) }
    }

    @discardableResult
    func save(_ p: AccountPricing) async throws -> AccountPriceView {
        let client = try client()
        return try await changing { try await client.putAccountPrice(p) }
    }

    /// A change reads the page again. A 409 means the record changed on home: the next edit starts from the new page.
    private func changing<T>(_ run: () async throws -> T) async throws -> T {
        do {
            let r = try await run()
            await load()
            return r
        } catch {
            if case ProviderError.vendor("409", _) = error { await load() }
            throw error
        }
    }

    /// The text of a failed change. A 409 on a put means that home has a newer record.
    nonisolated static func why(_ e: Error, put: Bool = true) -> String {
        if put, case ProviderError.vendor("409", let text) = e {
            return (text.isEmpty ? "The price changed on home." : text) + " OverSire read the prices again. Edit once more."
        }
        return DaemonClient.reason(e)
    }

    private func client() throws -> DaemonClient {
        switch home() {
        case .ok(_, let c): return c
        case .noDaemon: throw Refusal(text: Status.noDaemon.text!)
        case .offline(let m): throw Refusal(text: Status.homeOffline(m).text!)
        }
    }

    // MARK: Views

    func agentPrice(_ name: String) -> AgentPriceView? { page?.agents.first { $0.agent == name } }
    func accountPrice(_ id: String) -> AccountPriceView? { page?.accounts.first { $0.account == id } }
    func card(_ id: String) -> RateCardView? { page?.cards.first { $0.card.id == id } }

    /// For tests and `--uishots`. A frozen book does not read.
    func set(page: PricesPage?, status: Status = .ok, frozen: Bool = false) {
        self.page = page
        self.status = page == nil && status == .ok ? .idle : status
        self.frozen = frozen
        triedAt = clock()
        post()
    }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: self) }
}

@MainActor let PRICES = PriceBook()
