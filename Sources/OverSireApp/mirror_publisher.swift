import Foundation
import CryptoKit
import OverSireCore
import OverSireSync

// ─── Mirror publisher ────────────────────────────────────────────────────────
// The app that holds the automations lease registers as the source of the mirror of the home daemon (OVERSIRE-526).
// The daemon sends the clicks of the clients and the CI watches to the source app. It makes all docs.

extension MirrorDoc {
    /// A live doc of the current body version. The hash is the SHA-256 of the bytes that the daemon hashes.
    static func make<T: Encodable>(_ kind: MirrorKind, id: String, _ value: T) -> MirrorDoc? {
        guard let body = try? MirrorCodec.body(value) else { return nil }
        return MirrorDoc(kind: kind, id: id, v: MirrorCodec.version, hash: MirrorHash.hex(MirrorCodec.bytes(body)), at: Date(), body: body)
    }
}

enum MirrorHash {
    static func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

/// Main thread only.
@MainActor
final class MirrorPublisher {
    struct NoHome: Error {}

    private let home: () async -> DaemonClient?
    private let rehome: () async -> Void
    private let appVersion: String
    private let source: String
    private let sourceName: String
    private let debounce: TimeInterval

    private var running = false
    // The home and the epoch that have this app as the source.
    private var registered: (base: URL, epoch: String)?
    private var timer: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    private var failures = 0

    init(home: @escaping () async -> DaemonClient?, rehome: @escaping () async -> Void,
         appVersion: String, source: String, sourceName: String, debounce: TimeInterval = 2) {
        self.home = home
        self.rehome = rehome
        self.appVersion = appVersion
        self.source = source
        self.sourceName = sourceName
        self.debounce = debounce
    }

    var isRunning: Bool { running }

    func start() {
        guard !running else { return }
        running = true
        registered = nil
        check()
    }

    func stop() {
        running = false
        timer?.cancel()
        timer = nil
        failures = 0
    }

    /// The home or its mirror can be new.
    func check() { schedule(after: debounce) }

    private func schedule(after delay: TimeInterval) {
        guard running, timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            await self.tick()
        }
    }

    private func tick() async {
        do {
            try await flush()
            failures = 0
        } catch {
            failures += 1
            let wait = min(5 * pow(2, Double(failures - 1)), 300)
            log.error("mirror source failed: \(String(describing: error), privacy: .public). Retry in \(Int(wait)) s.")
            schedule(after: wait)
        }
    }

    /// Registers at once when the home or its epoch is new. Calls run one after the other.
    func flush() async throws {
        timer?.cancel()
        timer = nil
        let before = tail
        let run = Task { @MainActor in
            await before?.value
            try await self.drain()
        }
        tail = Task { _ = try? await run.value }
        try await run.value
    }

    private func drain() async throws {
        var retries = 0
        while running {
            guard let client = await home() else { throw NoHome() }
            guard running else { return }
            do {
                try await register(client)
                return
            } catch let e as StoreNotHome {
                log.info("Mirror: \(e.message, privacy: .public)")
                retries += 1
                if retries > 2 { throw e }
                await rehome()
            } catch ProviderError.vendor(let code, _) where code == "409" {
                // The mirror has a new epoch: read it again.
                retries += 1
                if retries > 2 { throw ProviderError.vendor(code: code, message: "The mirror keeps changing.") }
            }
        }
    }

    private func register(_ client: DaemonClient) async throws {
        let epoch = try await client.mirrorHead().epoch
        guard running, registered?.base != client.base || registered?.epoch != epoch else { return }
        _ = try await client.mirrorPut(MirrorPut(epoch: epoch, source: source, sourceName: sourceName,
                                                 appVersion: appVersion, ready: true, docs: []))
        registered = (client.base, epoch)
    }
}
