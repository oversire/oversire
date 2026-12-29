import Foundation
import Security

// The link to the home daemon: its address, the credential, the socket and the calls (OVERSIRE-1205).

struct Home: Equatable, Sendable {
    var machine: String
    var api: URL
    var token: String?
    var pages: URL
}

/// Where a URL opens.
enum Place: Equatable { case page(URL), browser, refuse }

extension Home {
    /// Only the `/ui/` pages of the home are pages of OverSire. A scheme that is not known never opens.
    func place(_ url: URL) -> Place {
        func origin(_ url: URL) -> [String?] {
            let scheme = url.scheme?.lowercased()
            return [scheme, url.host?.lowercased(), "\(url.port ?? (scheme == "https" ? 443 : 80))"]
        }
        let path = url.standardized.path
        if origin(url) == origin(pages), path == "/ui" || path.hasPrefix("/ui/") { return .page(url) }
        switch url.scheme?.lowercased() {
        case "oversire", "cateye": return page(link: url).map(Place.page) ?? .refuse
        case "http", "https", "mailto": return .browser
        default: return .refuse
        }
    }

    /// A page that the shim itself names.
    func ui(_ path: String) -> URL { URL(string: "\(pages.absoluteString)/ui/\(path)")! }

    /// The page of a saved path. Nil for each text that `place` does not call a page.
    func page(saved path: String) -> URL? {
        guard path.hasPrefix("/"), let url = URL(string: pages.absoluteString + path), case .page = place(url) else { return nil }
        return url
    }

    /// The page of a route. Nil for a text that is not a route (link.json), so no text leaves `/ui/`.
    func page(route: String, focus: String? = nil) -> URL? {
        var path = route
        let focus = focus.flatMap { $0.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\-]{0,99}/) == nil ? nil : $0 }
        // For settings, the row is a part of the path.
        if let focus, path.lowercased().hasPrefix("settings") { path += "/\(focus)" }
        guard path.count <= 256, path.wholeMatch(of: /[A-Za-z]+(\/[A-Za-z0-9][A-Za-z0-9._:\-]{0,99}){0,4}/) != nil else { return nil }
        guard let focus, !path.lowercased().hasPrefix("settings") else { return ui(path) }
        return ui("\(path)?focus=\(focus)")
    }

    /// The page of an `oversire://` or `cateye://` link. The web knows the old path names.
    func page(link: URL) -> URL? {
        guard let scheme = link.scheme?.lowercased(), ["oversire", "cateye"].contains(scheme) else { return nil }
        let parts = link.absoluteString.dropFirst(scheme.count + 1).split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let path = (parts.first?.prefix { $0 != "?" }.split(separator: "/").joined(separator: "/")).flatMap(\.removingPercentEncoding)
        guard let path else { return nil }
        if path.isEmpty { return ui("") }
        return page(route: path, focus: parts.count > 1 ? String(parts[1]).removingPercentEncoding : nil)
    }
}

enum HomeState: Equatable, Sendable {
    case connecting(String), live(Home), offline(String), unpaired, old(String), refused(String)

    var home: Home? { if case .live(let home) = self { return home }; return nil }
}

enum HomeEvent: Equatable, Sendable {
    case state(HomeState), light(StatusLight), notice(ShimNotice), removed([String]), open(OpenRoute), openNotices([ShimNotice])
}

struct HomeError: LocalizedError, Equatable {
    var status: Int
    var text: String
    var errorDescription: String? { text }
}

protocol HomeSocket: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    var closeCode: Int { get }
    func close()
}

/// The HTTP requests and the WebSocket. The one network seam.
protocol HomeTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    func socket(_ request: URLRequest) -> any HomeSocket
}

protocol SecretStoring: Sendable {
    func get(_ key: String) -> String?
    func set(_ key: String, _ value: String)
    func delete(_ key: String)
}

actor HomeLink {
    static let local = URL(string: "http://127.0.0.1:7690")!
    private static let knownKey = "lastHome"
    private static let revoked = 4001

    /// The last home, for a start with no daemon on this Mac.
    private struct Known: Codable {
        var machine: String
        /// This Mac was the home. With its daemon down it is not "unpaired".
        var local: Bool
        var group: DeviceGroup?
    }

    private enum Loss: Error { case unpaired, offline(String), old(String), refused(String), moved }

    private struct Reached {
        var machine: String
        var api: URL
        var token: String?
        var web: String?
        var group = ""
    }

    nonisolated let events: AsyncStream<HomeEvent>
    private let out: AsyncStream<HomeEvent>.Continuation
    private let transport: any HomeTransport
    private let secrets: any SecretStoring
    nonisolated(unsafe) private let defaults: UserDefaults
    private let thisMachine: String
    private let pause: @Sendable (TimeInterval) async throws -> Void

    private var known: Known? {
        didSet { defaults.set(try? JSONEncoder().encode(known), forKey: Self.knownKey) }
    }
    private var loop: Task<Void, Never>?
    private var socket: (any HomeSocket)?
    private var current: Home?
    /// Each stop makes the work of the loop before it stale.
    private var epoch = 0
    private var report = ClientState(notices: false, idle: 0)
    private var pong = false

    /// `configDir` is the folder of the app: its last group serves a Mac that ran the app.
    init(transport: any HomeTransport, secrets: any SecretStoring, defaults: UserDefaults, configDir: URL,
         thisMachine: String = String(ProcessInfo.processInfo.hostName.prefix { $0 != "." }),
         pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        (events, out) = AsyncStream.makeStream()
        self.transport = transport
        self.secrets = secrets
        self.defaults = defaults
        self.thisMachine = thisMachine
        self.pause = pause
        if let data = defaults.data(forKey: Self.knownKey), let saved = try? JSONDecoder().decode(Known.self, from: data) {
            known = saved
        } else if let data = try? Data(contentsOf: configDir.appendingPathComponent("machines-group.json")),
                  let group = try? JSONDecoder().decode(DeviceGroup.self, from: data) {
            known = Known(machine: group.home, local: false, group: group)
        }
    }

    // MARK: Life

    func start() { restart() }

    /// Drops the link before the Mac sleeps, so no old state stays.
    func sleep() {
        stop()
        out.yield(.state(.offline(name)))
    }

    /// Retries at once: after a wake, and when the network comes back.
    func wake() { if current == nil { restart() } }

    /// The group of the last home. An unsent shot goes only to the home of its group.
    var groupID: String { known?.group?.id ?? "" }

    private var name: String { known?.machine ?? "home" }

    private func restart() {
        stop()
        out.yield(.state(.connecting(name)))
        let epoch = self.epoch
        loop = Task { await self.run(epoch) }
    }

    private func stop() {
        epoch += 1
        loop?.cancel()
        loop = nil
        socket?.close()
        socket = nil
        current = nil
    }

    private func run(_ epoch: Int) async {
        var delay: TimeInterval = 1
        while epoch == self.epoch {
            var state: HomeState?
            do {
                let reached = try await resolve()
                guard epoch == self.epoch else { return }
                try await serve(reached, epoch)
            } catch Loss.unpaired { state = .unpaired }
            catch Loss.old(let machine) { state = .old(machine) }
            catch Loss.refused(let text) { state = .refused(text) }
            catch Loss.offline(let machine) { state = .offline(machine) }
            catch Loss.moved { state = .connecting(name) }
            catch {}
            guard epoch == self.epoch else { return }
            if current != nil { delay = 1 }
            current = nil
            socket?.close()
            socket = nil
            out.yield(.state(state ?? .offline(name)))
            do { try await pause(delay) } catch { return }
            delay = min(delay * 2, 30)
        }
    }

    // MARK: Find the home

    private func resolve() async throws -> Reached {
        if let me = try? await info(Self.local) {
            guard let group = me.group, let home = me.home, home != me.machine else {
                known = Known(machine: me.machine, local: true, group: me.group == nil ? nil : known?.group)
                return Reached(machine: me.machine, api: Self.local, group: me.group ?? "")
            }
            // This Mac is a member: its daemon gives the group, and a credential for the shim.
            known?.local = false
            if let fresh: DeviceGroup = try? await get(Self.local, "/v1/group") { keep(fresh) }
            if secrets.get(Self.key(group)) == nil,
               let data = try? await call(Self.local, "/v1/group/devices", method: "POST",
                                          body: encode(["name": "OverSire on \(thisMachine)", "kind": "app"])),
               let credential = try? JSONDecoder().decode(DeviceCredential.self, from: data) {
                secrets.set(Self.key(group), credential.token)
            }
        }
        return try await dialHome()
    }

    private func dialHome() async throws -> Reached {
        guard var group = known?.group, let token = secrets.get(Self.key(group.id)) else {
            throw known?.local == true ? Loss.offline(name) : .unpaired
        }
        // The home first, then each other member: one of them knows where the home moved.
        for machine in [group.home] + group.members.map(\.machine).filter({ $0 != group.home }) {
            guard let member = group.member(machine), let found = try await reach(member, group: group.id, token: token) else { continue }
            if found.group.version >= group.version { group = found.group }
            keep(group)
            if group.home == machine { return found.reached }
            if let home = group.member(group.home), let next = try await reach(home, group: group.id, token: token) {
                keep(next.group)
                return next.reached
            }
            break
        }
        throw Loss.offline(group.home)
    }

    /// The first address of the member that answers as this member of this group.
    private func reach(_ member: GroupMember, group id: String, token: String) async throws -> (reached: Reached, group: DeviceGroup)? {
        for url in member.dialURLs {
            guard let me = try? await info(url, token: token), me.machine == member.machine, me.group == id else { continue }
            do {
                let group: DeviceGroup = try await get(url, "/v1/group", token: token)
                return (Reached(machine: member.machine, api: url, token: token, web: me.listen?.web, group: id), group)
            } catch let error as HomeError where error.status == 401 { throw revoke(id) }
            catch let error as HomeError where error.status == 403 { throw Loss.refused(error.text) }
            catch {}
        }
        return nil
    }

    private func keep(_ group: DeviceGroup) {
        known = Known(machine: group.home, local: known?.local ?? false, group: group)
    }

    private static func key(_ group: String) -> String { "daemon.group.\(group)" }

    private func revoke(_ group: String) -> Loss {
        secrets.delete(Self.key(group))
        return .unpaired
    }

    // MARK: Socket

    private func serve(_ reached: Reached, _ epoch: Int) async throws {
        var token = reached.token
        if token != nil {
            do {
                let data = try await call(reached.api, "/v1/group/renew", method: "POST", body: Data("{}".utf8), token: token)
                token = try JSONDecoder().decode(DeviceCredential.self, from: data).token
                secrets.set(Self.key(reached.group), token!)
            } catch let error as HomeError where error.status == 401 { throw revoke(reached.group) }
            catch {}
        }
        let light: StatusLight
        do { light = try await get(reached.api, "/v1/status-light", token: token) }
        catch let error as HomeError {
            switch error.status {
            case 401: throw revoke(reached.group)
            case 403: throw Loss.refused(error.text)
            case 404: throw Loss.old(reached.machine)
            default: throw Loss.offline(reached.machine)
            }
        }
        let home = Home(machine: reached.machine, api: reached.api, token: token, pages: await pages(reached, token: token))
        let socket = transport.socket(request(home.api, "/v1/connect", token: token))
        guard epoch == self.epoch else { return socket.close() }
        self.socket = socket
        do {
            try await socket.send(encoded(report))
            guard epoch == self.epoch else { return }
            current = home
            known = Known(machine: home.machine, local: home.api == Self.local, group: known?.group)
            out.yield(.state(.live(home)))
            out.yield(.light(light))
            let ping = Task { await self.ping(socket) }
            defer { ping.cancel() }
            if let page: NoticesPage = try? await get(home.api, "/v1/notices", token: home.token), epoch == self.epoch {
                out.yield(.openNotices(page.notices))
            }
            try await follow()
            while epoch == self.epoch { try await take(await socket.receive(), epoch) }
        } catch {
            if socket.closeCode == Self.revoked { throw revoke(reached.group) }
            throw error
        }
    }

    /// Sends `ping` each 30 s. With no `pong` in 10 s, the socket is dead.
    private func ping(_ socket: any HomeSocket) async {
        var wait: TimeInterval = 30
        while true {
            do {
                try await pause(wait)
                pong = false
                try await socket.send("ping")
                try await pause(10)
            } catch {
                return
            }
            if !pong { return socket.close() }
            wait = 20
        }
    }

    private func take(_ text: String, _ epoch: Int) async throws {
        guard epoch == self.epoch else { return }
        if text == "pong" { pong = true; return }
        guard let frame = try? JSONDecoder.wire.decode(Frame.self, from: Data(text.utf8)) else { return }
        switch frame.type {
        case "statusLight": if let light = frame.light { out.yield(.light(light)) }
        case "notice": if let notice = frame.notice { out.yield(.notice(notice)) }
        case "noticeRemoved": if let ids = frame.ids { out.yield(.removed(ids)) }
        case "openRoute": if let open = frame.open { out.yield(.open(open)) }
        case "group": try await follow()
        default: break
        }
    }

    /// Reads the group again. A new home ends the link.
    private func follow() async throws {
        guard let home = current, let group: DeviceGroup = try? await get(home.api, "/v1/group", token: home.token) else { return }
        keep(group)
        if group.home != home.machine { throw Loss.moved }
    }

    /// The base of the web pages for this Mac: loopback on the home, else the HTTPS address when it is on.
    private func pages(_ reached: Reached, token: String?) async -> URL {
        if reached.api == Self.local { return Self.local }
        if let https: WebHTTPS = try? await get(reached.api, "/v1/web/https", token: token), https.on,
           var parts = https.url.flatMap({ URLComponents(string: $0) }) {
            parts.path = ""
            if let url = parts.url { return url }
        }
        return reached.web.flatMap { URL(string: $0) } ?? reached.api
    }

    // MARK: Calls

    /// Sends `client`. It goes again at each connect.
    func client(notices: Bool, idle: Int) {
        report = ClientState(notices: notices, idle: idle)
        guard current != nil, let socket else { return }
        let text = encoded(report)
        Task { try? await socket.send(text) }
    }

    func pair(host: String, code: String) async throws {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let colons = host.filter { $0 == ":" }.count
        let authority = colons > 1 ? "[\(host)]:7690" : colons == 1 ? host : "\(host):7690"
        guard !host.isEmpty, let base = URL(string: "http://\(authority)") else {
            throw HomeError(status: 0, text: "Enter the home machine and the code.")
        }
        let join = JoinRequest(code: code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), machine: thisMachine,
                               host: thisMachine, kind: "app", nonce: String(format: "%016llx", UInt64.random(in: .min ... .max)))
        let data = try await call(base, "/v1/group/join", method: "POST", body: encode(join))
        let result = try JSONDecoder().decode(JoinResult.self, from: data)
        secrets.set(Self.key(result.group.id), result.credential.token)
        known = Known(machine: result.group.home, local: false, group: result.group)
        restart()
    }

    /// Posts the call of a button. Only a POST to a path below /v1/ of the home passes.
    func press(_ press: NoticeCall, field: String?, text: String?) async throws {
        let path = press.path
        guard press.method == "POST", path.hasPrefix("/v1/"), !["?", "#", "%", "\\", "..", "//"].contains(where: { path.contains($0) }) else {
            throw HomeError(status: 0, text: "OverSire refused this button.")
        }
        let home = try linked()
        var body = press.body ?? [:]
        if let field, let text { body[field] = text }
        _ = try await call(home.api, path, method: "POST", body: encode(body), token: home.token)
    }

    /// Sends one screenshot, and gives the id of its basket.
    func upload(_ image: Data, type: String, app: String, title: String, kind: String) async throws -> String {
        let home = try linked()
        let data = try await call(home.api, "/v1/snaps/shots", method: "POST", query: [("app", app), ("title", title), ("kind", kind)],
                                  body: image, type: type, token: home.token, timeout: 60)
        struct Added: Decodable { var basket: String }
        return try JSONDecoder().decode(Added.self, from: data).basket
    }

    func popover() async throws -> Popover {
        let home = try linked()
        return try await get(home.api, "/v1/popover", token: home.token)
    }

    /// Keeps a text on the home for one read, and gives its id for the New item page.
    func handoff(_ text: String) async throws -> String {
        let home = try linked()
        let data = try await call(home.api, "/v1/handoff", method: "POST", body: encode(["text": text]), token: home.token)
        struct Ref: Decodable { var id: String }
        return try JSONDecoder().decode(Ref.self, from: data).id
    }

    private func linked() throws -> Home {
        guard let current else { throw HomeError(status: 0, text: "No connection to \(name).") }
        return current
    }

    private func info(_ base: URL, token: String? = nil) async throws -> DaemonInfo {
        try await get(base, "/v1/whoami", token: token, timeout: 3)
    }

    private func get<T: Decodable>(_ base: URL, _ path: String, token: String? = nil, timeout: TimeInterval = 10) async throws -> T {
        try JSONDecoder.wire.decode(T.self, from: try await call(base, path, token: token, timeout: timeout))
    }

    private func request(_ base: URL, _ path: String, query: [(String, String)] = [], token: String?) -> URLRequest {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.path = path
        // The daemon reads "+" as a space, so each value is encoded in full.
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        if !query.isEmpty {
            parts.percentEncodedQuery = query.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
        }
        var request = URLRequest(url: parts.url!)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func call(_ base: URL, _ path: String, method: String = "GET", query: [(String, String)] = [], body: Data? = nil,
                      type: String = "application/json", token: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        var req = request(base, path, query: query, token: token)
        req.httpMethod = method
        req.httpBody = body
        req.timeoutInterval = timeout
        if method != "GET" { req.setValue(type, forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await transport.send(req)
        guard (200..<300).contains(response.statusCode) else {
            let problem = try? JSONDecoder().decode(Problem.self, from: data)
            if response.statusCode == 409, problem?.homeUrl != nil, base == current?.api { restart() }
            throw HomeError(status: response.statusCode, text: problem?.error ?? "The daemon answers \(response.statusCode).")
        }
        return data
    }

    private func encode(_ value: some Encodable) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }
    private func encoded(_ value: some Encodable) -> String { String(decoding: encode(value), as: UTF8.self) }
}

// MARK: - System

/// URLSession that refuses each redirect, so a call never leaves the home.
struct URLSessionTransport: HomeTransport {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private struct Socket: HomeSocket {
        let task: URLSessionWebSocketTask
        func send(_ text: String) async throws { try await task.send(.string(text)) }
        func receive() async throws -> String {
            switch try await task.receive() {
            case .string(let text): return text
            case .data(let data): return String(decoding: data, as: UTF8.self)
            @unknown default: return ""
            }
        }
        var closeCode: Int { task.closeCode.rawValue }
        func close() { task.cancel(with: .goingAway, reason: nil) }
    }

    private let session: URLSession

    init(_ configuration: URLSessionConfiguration = .ephemeral) {
        session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    func socket(_ request: URLRequest) -> any HomeSocket {
        var request = request
        var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        parts.scheme = "ws"
        request.url = parts.url
        let task = session.webSocketTask(with: request)
        task.resume()
        return Socket(task: task)
    }
}

/// The Keychain items that the app also uses, so a paired Mac needs no new pair step.
struct Keychain: SecretStoring {
    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.oversire.app.cloud", kSecAttrAccount as String: key]
    }

    func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func set(_ key: String, _ value: String) {
        let data = Data(value.utf8)
        guard SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound else { return }
        var q = query(key)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    func delete(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
}
