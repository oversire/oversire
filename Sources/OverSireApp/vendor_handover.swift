import Foundation
import OverSireCore

// Gives the vendor accounts of this app, with the tokens, to the daemon of this Mac (OVERSIRE-1238).
// The daemon then runs the vendor commands with the app closed. No log line has a value or a token.

@MainActor
final class VendorHandover {
    struct World {
        var mode: () -> AppMode
        var configRead: () -> Bool
        /// True when the link to the local daemon is live and this Mac is the home.
        var isHome: () -> Bool
        /// `whoami` of the local daemon. Nil: no answer.
        var info: @Sendable () async -> DaemonInfo?
        var accounts: () -> [AccountConfig]
        /// The Keychain. Nil: no item, or the read failed.
        var secret: (String) -> String?
        var links: () -> [VendorProjectLink]
        var send: @Sendable (VendorAccountsSync) async throws -> VendorAccountsSyncResult
    }

    /// The content of a send, without the tokens.
    private struct Content: Equatable {
        var accounts: [AccountConfig]
        var projects: [VendorProjectLink]
    }

    /// The waits of the delayed send, the retries and the limit of `flush`. Tests replace it.
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// True after the daemon took the whole account list on the present connection.
    private(set) var accepted = false
    var onAccepted: (() -> Void)?

    private let world: World
    private var connection = 0
    private let delay: Duration
    private var info: DaemonInfo?
    private var readInfo = true
    /// The content of the last good send.
    private var sent: Content?
    private var sending: Task<Void, Never>?
    private var again = false
    private var soon: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var failures = 0
    /// The daemon answered 409: no send until the next connect or change of the home.
    private var refused = false

    init(world: World, delay: Duration = .seconds(1)) {
        self.world = world
        self.delay = delay
    }

    /// The link to the local daemon is live. The daemon can be a new one.
    func connected() {
        connection += 1
        accepted = false
        readInfo = true
        refused = false
        failures = 0
        send()
    }

    func homeChanged() {
        refused = false
        send()
    }

    /// An account or a token changed.
    func changed() {
        if soon == nil { soon = sendAfter(delay) }
    }

    func linksChanged() {
        if content() != sent { changed() }
    }

    /// Sends now and waits for the answer, 5 s at most.
    func flush() async {
        let task = send()
        await withCheckedContinuation { c in
            let once = FirstOf<Void>(c)
            let limit = Task { [pause] in
                try? await pause(.seconds(5))
                once.resume(())
            }
            Task {
                await task.value
                limit.cancel()
                once.resume(())
            }
        }
    }

    private func sendAfter(_ wait: Duration) -> Task<Void, Never> {
        Task { [weak self, pause] in
            try? await pause(wait)
            if !Task.isCancelled { self?.send() }
        }
    }

    /// One send runs at a time. A call during a send makes one more send after it.
    @discardableResult
    private func send() -> Task<Void, Never> {
        soon?.cancel()
        soon = nil
        retry?.cancel()
        if let sending {
            again = true
            return sending
        }
        let task = Task {
            repeat {
                again = false
                await attempt()
            } while again
            sending = nil
        }
        sending = task
        return task
    }

    private func attempt() async {
        guard !refused, world.mode() == .full, world.configRead(), world.isHome() else { return }
        if readInfo || info == nil {
            readInfo = false
            info = await world.info()
        }
        guard let info else { return failed("no whoami") }
        guard info.has(DaemonInfo.vendorAccounts) else { return }
        let content = content()
        let connection = connection
        do {
            let result = try await world.send(body(content))
            if connection == self.connection {
                accepted = result.refused.isEmpty
                if accepted { onAccepted?() }
            }
            sent = content
            failures = 0
            retry?.cancel()
            let ids = result.refused.map { "\($0.account.provider.rawValue):\($0.account.id)" }.joined(separator: ",")
            log.info("vendor accounts: sent \(content.accounts.count), refused [\(ids, privacy: .public)]")
        } catch ProviderError.vendor(code: "409", _) {
            refused = !again
            log.info("vendor accounts: status 409, this daemon is not home")
        } catch {
            if case .vendor(let code, _)? = error as? ProviderError { failed("status \(code)") } else { failed("no answer") }
        }
    }

    private func failed(_ status: String) {
        let waits: [Duration] = [.seconds(30), .seconds(60), .seconds(300)]
        retry?.cancel()
        retry = sendAfter(waits[min(failures, waits.count - 1)])
        failures += 1
        log.info("vendor accounts: the send failed, \(status, privacy: .public)")
    }

    private func content() -> Content {
        Content(accounts: world.accounts().filter { $0.account.provider != .daemon },
                projects: world.links().sorted { ($0.identifier, $0.account.id) < ($1.identifier, $1.account.id) })
    }

    private func body(_ content: Content) -> VendorAccountsSync {
        let accounts = content.accounts.map { c in
            // gh keeps the GitHub login: an old Keychain item does not go to the daemon.
            let token = AppEnvironment.repoProviders.contains(c.account.provider) ? nil
                : world.secret(c.secretKeys.first ?? AppEnvironment.secretKey(c.account, field: "token"))
            return VendorAccountSecret(account: c.account, values: c.values, token: token?.isEmpty == false ? token : nil)
        }
        return VendorAccountsSync(accounts: accounts, projects: content.projects.isEmpty ? nil : content.projects)
    }
}

/// Resumes once: with the first value of the job or of the timer.
final class FirstOf<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?

    init(_ c: CheckedContinuation<T, Never>) { cont = c }

    func resume(_ v: T) {
        let c: CheckedContinuation<T, Never>? = lock.withLock {
            defer { cont = nil }
            return cont
        }
        c?.resume(returning: v)
    }
}
