import Foundation

/// The result of `ConfigFile.save`: the bytes on disk, and the key paths that came from another process.
struct ConfigSave: Equatable {
    var data: Data
    var took: [String]
}

/// The bytes of `config.json` that this app read or wrote last. `saveConfig` and the watcher share it.
/// A save merges the edits that another process made since then.
final class ConfigFile: @unchecked Sendable {
    static let shared = ConfigFile(path: CONFIG_PATH)

    let path: String
    private let read: (String) -> Data?
    private let write: (Data, String) throws -> Void
    private let lock = NSLock()
    private var _last: Data?
    private var _broken: String?
    private var _pending: [ConfigMerge.Override] = []

    init(path: String,
         read: @escaping (String) -> Data? = { FileManager.default.contents(atPath: $0) },
         write: @escaping (Data, String) throws -> Void = { try $0.write(to: URL(fileURLWithPath: $1), options: .atomic) }) {
        self.path = path
        self.read = read
        self.write = write
    }

    var last: Data? { lock.withLock { _last } }
    /// The reason that the file cannot be used. While it is set, `save` writes nothing.
    var broken: String? { lock.withLock { _broken } }

    func noteRead(_ data: Data) { lock.withLock { _last = data } }

    /// Keeps the values that `file` has at `paths` in each later save, in place of the values in memory.
    /// A part that needs a restart uses this, so that the value survives until the next start.
    /// An empty list ends it.
    func setPending(_ paths: [[String]], from file: Data?) {
        lock.withLock { _pending = ConfigMerge.overrides(paths, from: file) }
    }

    func markBroken(_ reason: String?) { lock.withLock { _broken = reason } }

    /// The bytes of the file when they differ from the last read or write.
    func fresh() -> Data? { lock.withLock { freshLocked() } }

    private func freshLocked() -> Data? {
        guard let data = read(path), data != _last else { return nil }
        return data
    }

    /// Writes `ours`. With `merge`, the edits of another process since the last read stay in the file.
    /// Gives nil when nothing is written: the file is broken, an external edit is not valid JSON, or the write fails.
    func save(_ ours: Data, merge: Bool = true) -> ConfigSave? {
        lock.withLock {
            guard _broken == nil else { return nil }
            var out = ConfigSave(data: ours, took: [])
            if merge, let theirs = freshLocked() {
                guard let m = ConfigMerge.merged(base: _last, ours: ours, theirs: theirs) else { return nil }
                out = ConfigSave(data: m.data, took: m.took)
            }
            if !_pending.isEmpty, let data = ConfigMerge.apply(_pending, to: out.data) { out.data = data }
            do { try write(out.data, path) } catch { return nil }
            _last = out.data
            return out
        }
    }
}

/// Three-way merge of two JSON objects at two levels: the top-level keys, and each key of `projects.settings`.
/// A key that only the other process changed takes its value. In all other cases ours wins.
enum ConfigMerge {
    static func merge(base: Data?, ours: Data, theirs: Data) -> Data {
        merged(base: base, ours: ours, theirs: theirs)?.data ?? ours
    }

    /// Nil when `ours` or `theirs` is not a JSON object. `took` has the key paths that came from `theirs`.
    static func merged(base: Data?, ours: Data, theirs: Data) -> (data: Data, took: [String])? {
        guard let o = object(ours), let t = object(theirs) else { return nil }
        let b = base.flatMap(object) ?? [:]
        var out = o
        var took: [String] = []
        for key in Set(b.keys).union(o.keys).union(t.keys).sorted() {
            if key == "projects", !same(o[key], b[key]), !same(t[key], b[key]),
               let po = o[key] as? [String: Any], let pt = t[key] as? [String: Any] {
                let pb = b[key] as? [String: Any] ?? [:]
                var merged = po
                let (settings, keys) = mergeKeys(base: pb["settings"] as? [String: Any] ?? [:],
                                                 ours: po["settings"] as? [String: Any] ?? [:],
                                                 theirs: pt["settings"] as? [String: Any] ?? [:])
                if settings.isEmpty { merged["settings"] = nil } else { merged["settings"] = settings }
                took += keys.map { "projects.settings.\($0)" }
                out[key] = merged
            } else if !same(t[key], b[key]), same(o[key], b[key]) {
                out[key] = t[key]
                took.append(key)
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        return (data, took)
    }

    private static func mergeKeys(base: [String: Any], ours: [String: Any], theirs: [String: Any]) -> ([String: Any], [String]) {
        var out = ours
        var took: [String] = []
        for key in Set(base.keys).union(ours.keys).union(theirs.keys).sorted()
        where !same(theirs[key], base[key]) && same(ours[key], base[key]) {
            out[key] = theirs[key]
            took.append(key)
        }
        return (out, took)
    }

    typealias Override = (path: [String], value: Any?)

    /// The values of `paths` in `data`. A missing value is nil: the key is removed again.
    static func overrides(_ paths: [[String]], from data: Data?) -> [Override] {
        let root = data.flatMap(object) ?? [:]
        return paths.map { path in
            var node: Any? = root
            for key in path { node = (node as? [String: Any])?[key] }
            return (path, node)
        }
    }

    /// `data` with each override set. Nil when `data` is not a JSON object.
    static func apply(_ items: [Override], to data: Data) -> Data? {
        guard var root = object(data) else { return nil }
        for item in items { set(&root, item.path[...], item.value) }
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    private static func set(_ node: inout [String: Any], _ path: ArraySlice<String>, _ value: Any?) {
        guard let key = path.first else { return }
        if path.count == 1 { node[key] = value; return }
        var child = node[key] as? [String: Any] ?? [:]
        set(&child, path.dropFirst(), value)
        node[key] = child.isEmpty ? nil : child
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let a?, let b?): return (a as? NSObject)?.isEqual(b) ?? false
        default: return false
        }
    }
}

/// A part of `config.json` that a reload can change.
enum ConfigPart: Hashable {
    case shared(SettingsSection), polling, general, notifications, tabs, logs, ai, accounts, machines, relay, mode, email, autoUpdate
}

extension ConfigPart {
    /// The key in config.json of a part that a running app does not reload. nil for the other parts.
    var restartPath: [String]? {
        switch self {
        case .mode: return ["mode"]
        case .relay: return ["relay"]
        case .machines: return ["machines", "enabled"]
        default: return nil
        }
    }
}
