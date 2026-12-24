import CryptoKit
import Foundation
import OverSireCore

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

/// Owns the `ciJobs` docs: the jobs, the failures and the log tails of each run attempt.
/// The daemon gives them. A file keeps them.
@MainActor
final class CIJobsKeeper {
    static let maxLogLines = 40
    static let maxAttemptsPerRepo = 50
    static let keep: TimeInterval = 7 * 24 * 3600

    private let store: URL
    private let saveDelay: TimeInterval
    private var held: [String: CIJobsDoc] = [:]
    private var made: [String: MirrorDoc] = [:]
    private var saving = false

    init(store: URL, saveDelay: TimeInterval = 2) {
        self.store = store
        self.saveDelay = saveDelay
        if let data = try? Data(contentsOf: store), let list = try? MirrorCodec.decoder().decode([CIJobsDoc].self, from: data) {
            for d in list { held[Self.id(d)] = d }
        }
    }

    // MARK: Reads

    func docs(_ repos: [String]?) -> [MirrorDoc] {
        let want = repos.map(Set.init)
        return held.sorted { $0.key < $1.key }.compactMap { id, doc in
            guard want?.contains(doc.repo) ?? true else { return nil }
            if let d = made[id] { return d }
            guard let d = MirrorDoc.make(.ciJobs, id: id, doc) else { return nil }
            made[id] = d
            return d
        }
    }

    /// `attempt` nil: the newest attempt of the run.
    func doc(repo: String, run: String, attempt: Int?) -> CIJobsDoc? {
        if let attempt { return held[MirrorCodec.ciJobsID(repo: repo, run: run, attempt: attempt)] }
        return held.values.filter { $0.repo == repo && $0.run == run }.max { $0.attempt < $1.attempt }
    }

    /// The doc that holds the job.
    func doc(repo: String, job: String) -> CIJobsDoc? {
        held.values.filter { $0.repo == repo && $0.jobs.contains { $0.id == job } }.max { $0.fetchedAt < $1.fetchedAt }
    }

    /// The last `lines` lines of a log, without time stamps and group markers.
    static func tail(_ log: String, lines: Int) -> [String] {
        Array(CILog.clean(log).suffix(max(0, lines)))
    }

    /// Takes the docs that the daemon read. It makes no vendor call.
    func received(_ docs: [CIJobsDoc]) {
        guard !docs.isEmpty else { return }
        for d in docs {
            let id = Self.id(d)
            held[id] = d
            made[id] = nil
        }
        changed()
    }

    // MARK: Keeping

    /// Drops the attempts older than 7 days, and the oldest over 50 for each repo.
    func prune(now: Date) {
        var gone: [String] = []
        for (id, d) in held where now.timeIntervalSince(d.fetchedAt) > Self.keep { gone.append(id) }
        for id in gone { held[id] = nil }
        for ids in Dictionary(grouping: held.keys, by: { held[$0]!.repo }).values where ids.count > Self.maxAttemptsPerRepo {
            let old = ids.sorted { held[$0]!.fetchedAt > held[$1]!.fetchedAt }.dropFirst(Self.maxAttemptsPerRepo)
            gone += old
            old.forEach { held[$0] = nil }
        }
        guard !gone.isEmpty else { return }
        for id in gone { made[id] = nil }
        changed()
    }

    private func changed() {
        guard !saving else { return }
        saving = true
        Task { @MainActor [weak self] in
            if let delay = self?.saveDelay, delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            self?.flush()
        }
    }

    /// Writes the docs to the file at once.
    func flush() {
        saving = false
        guard let data = try? MirrorCodec.encoder().encode(held.sorted { $0.key < $1.key }.map(\.value)) else { return }
        try? FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: store, options: .atomic)
    }

    private static func id(_ d: CIJobsDoc) -> String { MirrorCodec.ciJobsID(repo: d.repo, run: d.run, attempt: d.attempt) }
}
