import Foundation
import CryptoKit
import OverSireCore
import OverSireSync

// ─── Mirror publisher ────────────────────────────────────────────────────────
// The app that holds the automations lease sends its settings and its catalog to the mirror of the home daemon
// (OVERSIRE-526). It sends only the docs whose hash changed. The daemon makes all other docs.

/// The docs of the app. A doc has its hash set, or an empty hash: the publisher then computes it.
/// The publisher sets `at`.
@MainActor
protocol MirrorDocSource {
    func catalogDoc() -> MirrorDoc
    func settingsDoc() -> MirrorDoc
}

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
    static let maxDocBytes = 1 << 20

    struct NoHome: Error {}

    private let home: () async -> DaemonClient?
    private let rehome: () async -> Void
    private let docs: MirrorDocSource
    private let appVersion: String
    private let source: String
    private let sourceName: String
    private let clock: () -> Date
    private let debounce: TimeInterval

    private var running = false
    /// The kinds that changed since the last send.
    private var pending = Set<MirrorKind>()
    // The hash of the doc that the home has.
    private var known: [MirrorKind: String] = [:]
    private var epoch: String?
    private var needsAll = true
    // The home of the last full diff.
    private var base: URL?
    private var timer: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    private var failures = 0

    init(home: @escaping () async -> DaemonClient?, rehome: @escaping () async -> Void, docs: MirrorDocSource,
         appVersion: String, source: String, sourceName: String, clock: @escaping () -> Date = Date.init, debounce: TimeInterval = 2) {
        self.home = home
        self.rehome = rehome
        self.docs = docs
        self.appVersion = appVersion
        self.source = source
        self.sourceName = sourceName
        self.clock = clock
        self.debounce = debounce
    }

    var isRunning: Bool { running }

    func start() {
        guard !running else { return }
        running = true
        needsAll = true
        schedule(after: debounce)
    }

    func stop() {
        running = false
        timer?.cancel()
        timer = nil
        pending = []
        failures = 0
    }

    /// `kind` is `.catalog` or `.settings`.
    func touched(_ kind: MirrorKind) {
        guard running else { return }
        // The account summaries follow the accounts.
        pending.formUnion(kind == .catalog ? [.catalog, .settings] : [kind])
        schedule(after: debounce)
    }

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
            log.error("mirror put failed: \(String(describing: error), privacy: .public). Retry in \(Int(wait)) s.")
            schedule(after: wait)
        }
    }

    /// Sends the pending docs at once. Calls run one after the other.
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
                if needsAll || client.base != base { try await sendAll(client) } else { try await sendPending(client) }
                return
            } catch let e as StoreNotHome {
                log.info("Mirror: \(e.message, privacy: .public)")
                needsAll = true
                retries += 1
                if retries > 2 { throw e }
                await rehome()
            } catch ProviderError.vendor(let code, _) where code == "409" {
                // The mirror has a new epoch: read the index again and send what differs.
                needsAll = true
                retries += 1
                if retries > 2 { throw ProviderError.vendor(code: code, message: "The mirror keeps changing.") }
            }
        }
    }

    // MARK: Sending

    /// The first send to a home, a new epoch or a new home. Diffs the docs with the index, then sets `ready`.
    private func sendAll(_ client: DaemonClient) async throws {
        let index = try await client.mirrorIndex()
        epoch = index.epoch
        known = Dictionary(index.docs.map { ($0.kind, $0.hash) }, uniquingKeysWith: { a, _ in a })
        base = client.base
        pending = []
        needsAll = true
        try await send(client, [docs.catalogDoc(), docs.settingsDoc()], ready: true)
        needsAll = false
    }

    private func sendPending(_ client: DaemonClient) async throws {
        let p = pending
        pending = []
        var wanted: [MirrorDoc] = []
        if p.contains(.catalog) { wanted.append(docs.catalogDoc()) }
        if p.contains(.settings) { wanted.append(docs.settingsDoc()) }
        do {
            try await send(client, wanted, ready: false)
        } catch {
            pending.formUnion(p)
            throw error
        }
    }

    /// Sends the docs of `wanted` that differ from `known`. `ready` sends the flag, also when nothing differs.
    private func send(_ client: DaemonClient, _ wanted: [MirrorDoc], ready: Bool) async throws {
        let now = clock()
        var out: [MirrorDoc] = []
        var hashes: [MirrorKind: String] = [:]
        for d in wanted {
            guard let body = d.body else { continue }
            let bytes = MirrorCodec.bytes(body)
            let hash = d.hash.isEmpty ? MirrorHash.hex(bytes) : d.hash
            if known[d.kind] == hash { continue }
            if bytes.count > Self.maxDocBytes {
                log.error("mirror skips \(d.kind.rawValue, privacy: .public): \(bytes.count) bytes is over the limit")
                continue
            }
            var doc = d
            doc.hash = ""
            doc.at = now
            out.append(doc)
            hashes[d.kind] = hash
        }
        guard ready || !out.isEmpty, running, let epoch else { return }
        let res = try await client.mirrorPut(MirrorPut(epoch: epoch, source: source, sourceName: sourceName,
                                                       appVersion: appVersion, ready: ready ? true : nil, docs: out))
        log.info("mirror put docs=\(out.count) same=\(res.same) head=\(res.head.head)")
        known.merge(hashes) { _, new in new }
    }
}
