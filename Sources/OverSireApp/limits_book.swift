import Foundation
import OverSireCore
import OverSireSync

/// The agent accounts of the group, from the home daemon (OVERSIRE-844). The Limits tab, the tab label and the menu bar light read it.
/// It reads on open, each 60 s while the tab shows, each 5 min while it does not, and on a `limits` event.
@MainActor
final class LimitsBook {
    nonisolated static let changed = Notification.Name("LimitsBook.changed")
    static let warnSteps = [60, 70, 80]
    static let highSteps = [85, 90, 95]

    enum Home {
        case ok(machine: String, client: DaemonClient)
        case noDaemon
        case offline(String)
    }

    enum Status: Equatable {
        case idle, loading, ok, noDaemon
        case homeOffline(String)
        /// The home has no agent accounts route yet.
        case oldHome(String)
        case failed(String)

        /// The text for a state with no data, or nil.
        var text: String? {
            switch self {
            case .idle, .loading, .ok: return nil
            case .noDaemon: return "Limits need the OverSire daemon. Set it up in Settings › Machines."
            case .homeOffline(let m): return "The home daemon on \(m) does not answer."
            case .oldHome(let m): return "The home daemon on \(m) has no agent limits yet. Update oversire on \(m)."
            case .failed(let t): return t
            }
        }
    }

    var home: () -> Home
    var sessions: () async -> [DaemonSession]
    /// The channel of a change, for example app@mbp.
    var via: () -> String
    /// True when the Mac is paired with a daemon. The tab shows by default then.
    var paired: () -> Bool

    private(set) var page: AgentAccountsPage?
    /// The pace of the accounts (OVERSIRE-1144). Nil on an old home.
    private(set) var pace: PacePage?
    private(set) var status: Status = .idle
    /// The last good read.
    private(set) var loadedAt: Date?
    private(set) var busy = false
    private(set) var board: AgentLimitsBoard = .empty
    /// The text of the last failed change.
    private(set) var lastError: String?
    private(set) var visible = false

    private let clock: () -> Date
    private let bus: ChangeBus
    private let calendar: Calendar
    private let locale: Locale
    private var timer: Timer?
    private var frozen = false
    private var triedAt: Date?
    private var pending: Bool?
    private var live: [DaemonSession] = []

    init(home: @escaping () -> Home = { .noDaemon }, sessions: @escaping () async -> [DaemonSession] = { [] },
         via: @escaping () -> String = { "app" }, paired: @escaping () -> Bool = { false }, clock: @escaping () -> Date = Date.init,
         bus: ChangeBus = .shared, calendar: Calendar = .current, locale: Locale = .current) {
        self.home = home
        self.sessions = sessions
        self.via = via
        self.paired = paired
        self.clock = clock
        self.bus = bus
        self.calendar = calendar
        self.locale = locale
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        refreshSoon()
    }

    private func tick() {
        if !frozen, due(now: clock()) { refreshSoon() }
    }

    /// True with no read, or when the last read is 60 s old while the tab shows, or 300 s old while it does not.
    func due(now: Date) -> Bool {
        guard let at = triedAt else { return true }
        return now.timeIntervalSince(at) >= (visible ? 60 : 300)
    }

    /// `force` asks home to read the limits again. A call while a read runs gives one more read after it.
    func refresh(force: Bool = false) async {
        guard !frozen else { return }
        if busy {
            pending = (pending ?? false) || force
            return
        }
        busy = true
        defer { busy = false }
        var force = force
        while true {
            await read(force: force)
            guard let again = pending else { break }
            pending = nil
            force = again
        }
    }

    private func read(force: Bool) async {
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
                let p = try await c.agentAccounts(refresh: force)
                // A read that was in flight when the book froze ends here: a frozen book does not change.
                guard !frozen else { return }
                if visible { live = await sessions() }
                page = p
                status = .ok
                loadedAt = clock()
                do {
                    let fresh = try await c.pace()
                    guard !frozen else { return }
                    pace = fresh
                } catch ProviderError.notFound {
                    guard !frozen else { return }
                    pace = nil
                } catch {
                    // Another error keeps the last pace.
                }
            } catch ProviderError.notFound {
                guard !frozen else { return }
                page = nil
                pace = nil
                status = .oldHome(m)
            } catch ProviderError.transport {
                guard !frozen else { return }
                status = .homeOffline(m)
            } catch {
                guard !frozen else { return }
                status = .failed(Self.why(error))
            }
        }
        rebuild()
    }

    func refreshSoon() { Task { await refresh() } }

    func opened() {
        visible = true
        if let at = triedAt, clock().timeIntervalSince(at) < 30 {
            Task { await readSessions() }
        } else {
            refreshSoon()
        }
    }

    func closed() { visible = false }

    /// The links of the machines changed: the home can change, and the tab can show or hide.
    func linksChanged() {
        refreshSoon()
        post()
    }

    func received(_ e: Event) {
        let section = e.kind == .settingsChanged ? e.payload?["section"]?.string : nil
        if e.kind.domain == "limits" || e.kind.domain == "pace" || section == "limits" || section == "pace" { refreshSoon() }
    }

    // MARK: Changes

    /// Each one returns the error text, or nil.
    func acknowledge(_ id: AgentAccountID) async -> String? {
        await send(board.ackRequest(id, via: via()), undo: false, none: "No open level on this account.")
    }

    func undo(_ id: AgentAccountID) async -> String? {
        await send(board.undoRequest(id, via: via()), undo: true, none: "This account has no acknowledge.")
    }

    func acknowledgeAll() async -> String? {
        await send(board.ackAllRequest(via: via()), undo: false, none: "No account is open.")
    }

    private func send(_ req: AgentAccountAckRequest?, undo: Bool, none: String) async -> String? {
        guard let req else { return fail(none) }
        let c: DaemonClient
        switch client() {
        case .success(let v): c = v
        case .failure(let m): return fail(m.text)
        }
        do {
            let r = try await c.ackAgentAccounts(req)
            if var p = page {
                p.acks = AgentLimitsBoard.merge(p.acks, with: r, undo: undo)
                page = p
            }
            lastError = nil
            rebuild()
            await refresh()
            return nil
        } catch {
            let text = fail(Self.why(error))
            // A 404 names an account or a window that home does not know now.
            if case ProviderError.vendor("404", _) = error { await refresh() }
            return text
        }
    }

    func setLevels(warnAt: Int, highAt: Int) async -> String? {
        guard warnAt < highAt else { return "Warn must be below High." }
        let c: DaemonClient
        switch client() {
        case .success(let v): c = v
        case .failure(let m): return fail(m.text)
        }
        do {
            let l = try await c.setAgentLimitLevels(AgentLimitLevels(warnAt: warnAt, highAt: highAt, via: via()))
            if var p = page {
                p.levels = AgentLimitLevels(warnAt: l.warnAt, highAt: l.highAt)
                page = p
            }
            lastError = nil
            rebuild()
            await refresh()
            return nil
        } catch {
            return fail(Self.why(error))
        }
    }

    /// The pace settings live on home (OVERSIRE-1144). `s` carries the revision that the book read. When another program changes
    /// the settings in between (409), the book reads the page again and sends one more time with the new revision.
    func setPace(_ s: PaceSettings) async -> String? {
        let c: DaemonClient
        switch client() {
        case .success(let v): c = v
        case .failure(let m): return fail(m.text)
        }
        var body = s
        body.via = via()
        for attempt in 0...1 {
            do {
                let saved = try await c.setPaceSettings(body)
                pace?.settings = saved
                lastError = nil
                rebuild()
                await refresh()
                return nil
            } catch {
                guard attempt == 0, case ProviderError.vendor("409", _) = error, let fresh = try? await c.pace(),
                      fresh.settings.revision != body.revision else { return fail(Self.why(error)) }
                pace = fresh
                body.revision = fresh.settings.revision
            }
        }
        return fail("Changed on the home daemon. Look again.")
    }

    /// The held autopilot steps of each account, from the status of the home through the agents of each account. A step counts one time.
    var held: @MainActor () -> [AgentAccountID: Int] = { [:] }

    /// The automatic work that runs now: all of it, or on one account.
    var workers: Int { live.filter(AgentLimitsBoard.isWorker).count }
    func workers(on id: AgentAccountID) -> Int { live.filter { $0.account == id && AgentLimitsBoard.isWorker($0) }.count }

    /// The steps of a PopUp. A custom value from the CLI stays in the list.
    static func steps(_ base: [Int], keeping current: Int) -> [Int] { Array(Set(base + [current])).sorted() }

    /// For tests and `--uishots`. A frozen book does not read.
    func set(page: AgentAccountsPage?, pace: PacePage? = nil, sessions: [DaemonSession], status: Status, frozen: Bool = false) {
        self.page = page
        self.pace = pace
        live = sessions
        self.status = status
        self.frozen = frozen
        if page != nil { loadedAt = clock() }
        triedAt = clock()
        rebuild()
    }

    // MARK: Private

    private struct Refusal: Error { let text: String }

    private func client() -> Result<DaemonClient, Refusal> {
        switch home() {
        case .ok(_, let c): return .success(c)
        case .noDaemon: return .failure(Refusal(text: Status.noDaemon.text!))
        case .offline(let m): return .failure(Refusal(text: Status.homeOffline(m).text!))
        }
    }

    private func fail(_ text: String) -> String {
        lastError = text
        post()
        return text
    }

    private func readSessions() async {
        guard !frozen else { return }
        live = await sessions()
        rebuild()
    }

    private func rebuild() {
        board = page.map { AgentLimitsBoard(page: $0, pace: pace, sessions: live, now: clock(), calendar: calendar, locale: locale) } ?? .empty
        post()
    }

    /// A member that is not home answers "<home> is home". Keep that text as it is.
    private static func why(_ e: Error) -> String {
        if case ProviderError.vendor("409", let text) = e, !text.isEmpty { return text }
        return DaemonClient.reason(e)
    }

    private func post() {
        bus.post(DataChange(.limits, origin: .event))
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

@MainActor let LIMITS = LimitsBook()
