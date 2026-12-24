import Foundation
import OverSireCore
import OverSireSync

// The shared settings of the home daemon (OVERSIRE-529, OVERSIRE-1253). They come from the mirror and sit over the config.
// A change to a shared section goes to the daemon as `settings.patch`. A conflict puts back the home value.

final class ClientSettings: @unchecked Sendable {
    enum SaveState: Equatable {
        case idle, saving, conflict
        case failed(String)
    }

    typealias Call = @Sendable (MemberCallRequest) async throws -> AppCallResult

    static let shared = ClientSettings()

    /// Sends a call to the home daemon. Set when the app connects.
    var call: Call?
    /// The name of the source Mac, for the texts.
    var sourceName: @Sendable () -> String = { "home" }
    /// Runs after a patch that worked. The client pulls the mirror then.
    var sent: @Sendable () -> Void = {}
    /// Runs after each change of the state or of the home value. It is called on any thread.
    var changed: @Sendable () -> Void = { ChangeBus.shared.post(.config(.event)) }
    var cached: () -> JSONValue? = { MirrorCache(dir: MIRROR_DIR).settings() }
    var current: () -> HomeSettings = { homeSettings(from: currentConfig()) }
    /// The values of config.json. A save asks before it writes the file.
    var saved: () -> HomeSettings = {
        let file = FileManager.default.contents(atPath: CONFIG_PATH).flatMap { try? JSONDecoder().decode(AppConfig.self, from: $0) }
        return homeSettings(from: file ?? AppConfig(repos: []))
    }
    var adopt: (HomeSettings) -> Void = { h in
        var c = currentConfig()
        apply(h, to: &c)
        adoptShared(c)
    }
    /// The config.json of the home Mac holds all values. A client does not write the shared ones.
    var isHome: () -> Bool = { MODE == .full }
    var keep: () -> Void = { saveConfig(send: false) }

    private let lock = NSLock()
    private var _home: HomeSettings?
    private var _state = SaveState.idle
    private var _held = Set<SettingsSection>()
    private var _flying = Set<SettingsSection>()

    /// The last settings of the home Mac.
    var home: HomeSettings? { lock.withLock { _home } }
    var state: SaveState { lock.withLock { _state } }
    /// The accounts of the home Mac, for Settings › Accounts and sync.
    var accounts: [AccountSummary] { home?.accounts ?? [] }

    /// Forgets all. For tests and for a home move.
    func reset() {
        lock.withLock {
            _home = nil
            _state = .idle
            _held = []
            _flying = []
        }
    }

    /// Sets the home value and the state, for the shots.
    func seed(_ h: HomeSettings?, state: SaveState) {
        lock.withLock {
            _home = h
            _state = state
        }
    }

    /// Lays the cached home settings over a config. The local sections stay.
    func overlay(_ c: inout AppConfig) {
        guard let body = cached(), let h = Self.decode(body) else { return }
        lock.withLock { _home = h }
        apply(h, to: &c)
    }

    private static func decode(_ body: JSONValue) -> HomeSettings? {
        guard let h = try? MirrorCodec.value(HomeSettings.self, from: body), h.v <= HomeSettings.version else { return nil }
        return h
    }

    /// A new home value from the mirror. A section with a change that is not saved yet keeps the local value.
    /// A section with no hash has no value on the daemon: the home Mac keeps its own and sends it.
    func received(_ body: JSONValue) {
        guard let h = Self.decode(body) else { return }
        let unset = isHome() ? Set(SettingsSection.allCases.filter { h.hashes[$0.rawValue] == nil }) : []
        let (keep, first) = lock.withLock { () -> (Set<SettingsSection>, Bool) in
            let first = _home == nil
            _home = h
            if _held.isEmpty, case .failed = _state { _state = .idle }
            return (_held.union(unset), first)
        }
        var merged = h
        if !keep.isEmpty {
            let mine = current()
            for s in keep { merged = merged.adopting(s, from: mine) }
        }
        // The changes from before the first doc go now.
        let late = first && lock.withLock { () -> Bool in
            _held.formIntersection(merged.changed(since: h))
            return !_held.isEmpty
        }
        take(merged)
        changed()
        if late || !unset.isEmpty { sync() }
    }

    private func take(_ h: HomeSettings) {
        adopt(h)
        if isHome() { keep() }
    }

    /// Sends each shared section that differs from the home value. Called at each save, before config.json changes.
    func sync() {
        guard let home else {
            // The daemon gave no doc yet. The changes of this save wait for it.
            let list = current().changed(since: saved())
            lock.withLock { _held.formUnion(list) }
            return
        }
        guard let call else { return }
        let now = current()
        let todo = lock.withLock { () -> [SettingsSection] in
            let list = now.changed(since: home).filter { !_flying.contains($0) }
            _flying.formUnion(list)
            _held.formUnion(list)
            if !list.isEmpty { _state = .saving }
            return list
        }
        guard !todo.isEmpty else { return }
        changed()
        for s in todo {
            // With no value on the daemon, the doc shows the default. The daemon checks the hash of what it shows.
            let base = home.hashes[s.rawValue] ?? HomeSettings.hash(home.value(s))
            let value = now.value(s)
            Task { await self.send(s, value, base: base, now: now, call: call) }
        }
    }

    /// The user taps "Try again". The held sections go again.
    func retry() {
        lock.withLock { if case .failed = _state { _state = .idle } }
        sync()
    }

    /// The user closed the conflict banner.
    func dismiss() {
        lock.withLock { _state = .idle }
        changed()
    }

    static func noAnswer(_ name: String) -> String { "\(name) did not answer. Try again." }

    private enum End {
        case saved, conflict
        case failed(String)
    }

    private func send(_ s: SettingsSection, _ value: JSONValue, base: String, now: HomeSettings, call: Call) async {
        let req = MemberCallRequest(action: "settings.patch", args: .object(["section": .string(s.rawValue), "value": value, "baseHash": .string(base)]))
        let end: End
        do {
            let r = try await call(req)
            switch r.status {
            case .ok: end = .saved
            case .failed where r.data?["conflict"]?.bool == true: end = .conflict
            case .failed, .notAllowed: end = .failed(r.summary)
            }
        } catch let e as ProviderError {
            if case .transport = e { end = .failed(Self.noAnswer(sourceName())) } else { end = .failed(e.message) }
        } catch {
            end = .failed(Self.noAnswer(sourceName()))
        }
        await MainActor.run { finish(s, end, now: now) }
    }

    private func finish(_ s: SettingsSection, _ end: End, now: HomeSettings) {
        let known = lock.withLock { () -> HomeSettings? in
            _flying.remove(s)
            switch end {
            case .saved:
                _held.remove(s)
                _home = _home?.adopting(s, from: now)
                if _flying.isEmpty, _state == .saving { _state = .idle }
            case .conflict:
                _held.remove(s)
                _state = .conflict
            case .failed(let text):
                _state = .failed(text)
            }
            return _home
        }
        switch end {
        case .saved:
            sent()
            sync()
        case .conflict:
            if let known { take(current().adopting(s, from: known)) }
            sent()
        case .failed: break
        }
        changed()
    }
}
