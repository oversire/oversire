import XCTest

@testable import OverSireShim

/// A home daemon, and the other machines of the group, with no network.
final class FakeHome: HomeTransport, @unchecked Sendable {
    static let local = "http://127.0.0.1:7690"
    static let mbp = "http://100.0.0.1:7690"

    private let lock = NSLock()
    private var routes: [String: (Int, String)] = [:]
    private var sent: [URLRequest] = []
    private var sockets: [FakeSocket] = []

    var requests: [URLRequest] { lock.withLock { sent } }
    var socket: FakeSocket? { lock.withLock { sockets.last } }

    func on(_ base: String, _ path: String, _ body: String, status: Int = 200, method: String = "GET") {
        lock.withLock { routes["\(method) \(base)\(path)"] = (status, body) }
    }

    /// A daemon that answers as `machine`, a member of group g1 whose home is `home`.
    func daemon(_ base: String, machine: String, home: String = "mbp", web: String? = nil) {
        on(base, "/v1/whoami", #"{"machine":"\#(machine)","home":"\#(home)","group":"g1","listen":{"web":\#(web.map { "\"\($0)\"" } ?? "null")}}"#)
        on(base, "/v1/group", Self.group(home: home))
    }

    /// A home that is ready for a link.
    func ready(_ base: String, machine: String = "mbp") {
        daemon(base, machine: machine, home: machine)
        on(base, "/v1/status-light", #"{"state":"passing","badge":"check","pulse":false,"dot":false,"problem":false,"verifyWait":false,"limit":"","shots":0,"label":"All runs pass"}"#)
    }

    static func group(home: String, version: Int = 2) -> String {
        """
        {"id":"g1","home":"\(home)","version":\(version),"members":[
          {"machine":"mbp","host":"mbp","addrs":["100.0.0.1"],"port":7690},
          {"machine":"mini","host":"mini","addrs":["100.0.0.2"],"port":7690}]}
        """
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let base = "http://\(url.host!):\(url.port!)"
        let (status, body): (Int, String) = try lock.withLock {
            sent.append(request)
            if let route = routes["\(request.httpMethod ?? "GET") \(base)\(url.path)"] { return route }
            guard routes.keys.contains(where: { $0.contains(base) }) else { throw URLError(.cannotConnectToHost) }
            return (404, #"{"error":"not found"}"#)
        }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func socket(_ request: URLRequest) -> any HomeSocket {
        let socket = FakeSocket()
        lock.withLock { sockets.append(socket) }
        return socket
    }
}

final class FakeSocket: HomeSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private var code = 0
    private let incoming: AsyncThrowingStream<String, Error>
    private let feed: AsyncThrowingStream<String, Error>.Continuation
    private var reader: AsyncThrowingStream<String, Error>.Iterator

    init() {
        (incoming, feed) = AsyncThrowingStream.makeStream()
        reader = incoming.makeAsyncIterator()
    }

    var sent: [String] { lock.withLock { texts } }
    var closeCode: Int { lock.withLock { code } }

    func push(_ frame: String) { feed.yield(frame) }

    func drop(_ closeCode: Int = 0) {
        lock.withLock { code = closeCode }
        feed.finish(throwing: URLError(.networkConnectionLost))
    }

    func send(_ text: String) async throws { lock.withLock { texts.append(text) } }

    func receive() async throws -> String {
        guard let text = try await reader.next() else { throw URLError(.cancelled) }
        return text
    }

    func close() { feed.finish(throwing: URLError(.cancelled)) }
}

final class FakeSecrets: SecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String]

    init(_ items: [String: String] = [:]) { self.items = items }

    func get(_ key: String) -> String? { lock.withLock { items[key] } }
    func set(_ key: String, _ value: String) { lock.withLock { items[key] = value } }
    func delete(_ key: String) { lock.withLock { items[key] = nil } }
}

/// A pause that ends only when its task is cancelled, so no retry and no ping runs.
@Sendable
func never(_: TimeInterval) async throws {
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    defer { continuation.finish() }
    for await _ in stream {}
    try Task.checkCancellation()
}

extension XCTestCase {
    /// A folder that goes away with the test.
    func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// A link to the fake home, with its own defaults. `groupFile` is the file that the app left.
    func homeLink(_ home: FakeHome, secrets: FakeSecrets = FakeSecrets(), groupFile: String? = nil,
                  pause: @escaping @Sendable (TimeInterval) async throws -> Void = never) throws -> HomeLink {
        let dir = try scratch()
        if let groupFile {
            try Data(groupFile.utf8).write(to: dir.appendingPathComponent("machines-group.json"))
        }
        let suite = "shim-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let link = HomeLink(transport: home, secrets: secrets, defaults: defaults, configDir: dir, thisMachine: "mba", pause: pause)
        addTeardownBlock {
            await link.sleep()
            UserDefaults().removePersistentDomain(forName: suite)
        }
        return link
    }

    /// Reads events up to the first one that matches.
    func events(_ link: HomeLink, until match: @escaping @Sendable (HomeEvent) -> Bool,
                file: StaticString = #filePath, line: UInt = #line) async -> [HomeEvent] {
        let found = expectation(description: "event")
        let reader = Task {
            var seen: [HomeEvent] = []
            for await event in link.events {
                seen.append(event)
                if match(event) { found.fulfill(); break }
            }
            return seen
        }
        if await XCTWaiter().fulfillment(of: [found], timeout: 2) != .completed {
            XCTFail("the event did not come", file: file, line: line)
            reader.cancel()
        }
        return await reader.value
    }

    /// Reads events up to the first state that is not `connecting`.
    func settled(_ link: HomeLink, file: StaticString = #filePath, line: UInt = #line) async -> HomeState? {
        let seen = await events(link, until: {
            if case .state(let state) = $0, case .connecting = state { return false }
            if case .state = $0 { return true }
            return false
        }, file: file, line: line)
        if case .state(let state) = seen.last { return state }
        return nil
    }
}
