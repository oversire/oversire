import XCTest
import Network
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

extension NWListener {
    /// Starts on `queue` and gives the port.
    fileprivate func open(on queue: DispatchQueue) async -> Int {
        let ready = AsyncStream<Void> { cont in
            stateUpdateHandler = { if case .ready = $0 { cont.yield(); cont.finish() } }
        }
        start(queue: queue)
        for await _ in ready { break }
        return Int(port!.rawValue)
    }
}

/// A real HTTP server on loopback: "/slow" answers after 2 s, each other path at once.
private final class SlowServer: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "slow-server")
    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.withLock { n += 1 } }
        var value: Int { lock.withLock { n } }
    }

    private let tally = Tally()

    /// The number of slow requests that the server has received.
    var slowSeen: Int { tally.value }

    init() throws {
        let tally = tally
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [queue, tally] c in
            c.start(queue: queue)
            c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let head = String(decoding: data ?? Data(), as: UTF8.self)
                let slow = head.hasPrefix("GET /slow")
                if slow { tally.add() }
                queue.asyncAfter(deadline: .now() + (slow ? 2 : 0)) {
                    let reply = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\n{}"
                    c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
                }
            }
        }
    }

    deinit { listener.cancel() }
}

/// A real WebSocket server on loopback. It sends "call" at once after the open, before it answers a ping.
private final class EagerSocketServer: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "eager-socket-server")

    init() throws {
        let p = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        p.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: p, on: .any)
        listener.newConnectionHandler = { [queue] c in
            c.stateUpdateHandler = {
                guard case .ready = $0 else { return }
                let text = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
                c.send(content: Data("call".utf8), contentContext: text, completion: .contentProcessed { _ in c.receiveMessage { _, _, _, _ in } })
            }
            c.start(queue: queue)
        }
    }

    deinit { listener.cancel() }
}

final class DaemonTransportTests: XCTestCase {
    func testSessionsKeepSixteenConnections() {
        XCTAssertEqual(DaemonTransport.session().configuration.httpMaximumConnectionsPerHost, 16)
    }

    /// The bug of OVERSIRE-426: slow calls took all connections, and a fast call timed out in the queue.
    func testSlowCallsDoNotDelayAFastCall() async throws {
        let server = try SlowServer()
        let port = await server.listener.open(on: server.queue)
        let t = DaemonTransport()
        func request(_ path: String, timeout: TimeInterval) -> URLRequest {
            URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: timeout)
        }
        // 8 slow calls on each session: more than the 6 connections of URLSession.shared.
        let slow = Task {
            try await withThrowingTaskGroup(of: Void.self) { g in
                for i in 0..<16 { g.addTask { _ = try await t.send(request("/slow", timeout: i < 8 ? 5 : 30)) } }
                try await g.waitForAll()
            }
        }
        let seen = await Wait.until(timeout: .seconds(5)) { server.slowSeen == 16 }
        XCTAssertTrue(seen, "the slow calls hold the connections")
        let t0 = Date()
        let (_, resp) = try await t.send(request("/fast", timeout: 5))
        XCTAssertEqual(resp.statusCode, 200)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1, "the fast call waited for a connection")
        slow.cancel()
    }

    /// OVERSIRE-1299: an app call that waited for the app came before the pong, and the connect did not return.
    func testSocketConnectsWhenAFrameComesFirst() async throws {
        let server = try EagerSocketServer()
        let port = await server.listener.open(on: server.queue)
        let read = expectation(description: "the first frame")
        let task = Task {
            let c = try await URLSessionWebSockets.daemon.connect(URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/v1/connect")!))
            defer { c.close() }
            let first = try await c.receive()
            XCTAssertEqual(first, "call")
            read.fulfill()
        }
        defer { task.cancel() }
        await fulfillment(of: [read], timeout: 5)
    }

    func testSocketFailsWhenTheServerRefusesTheOpen() async throws {
        let server = try SlowServer()
        let port = await server.listener.open(on: server.queue)
        do {
            _ = try await URLSessionWebSockets.daemon.connect(URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/v1/connect")!))
            XCTFail("the socket opened")
        } catch is ProviderError {}
    }

    func testLongTimeoutGoesOnTheLongSession() async throws {
        final class Count: HTTPTransport, HTTPStreaming, @unchecked Sendable {
            var n = 0
            func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
                n += 1
                return (Data(), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            func stream(_ r: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
                n += 1
                return (HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, AsyncThrowingStream { $0.finish() })
            }
        }
        let short = Count(), long = Count()
        let t = DaemonTransport(short: short, long: long)
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: t)
        _ = try? await c.sessions()
        _ = try? await c.workspaces()
        _ = try? await c.ask(session: "s", text: "hi")
        XCTAssertEqual(short.n, 1)
        XCTAssertEqual(long.n, 2)
    }

    func testMemberCallGoesOnTheLongSession() async {
        final class Count: HTTPTransport, HTTPStreaming, @unchecked Sendable {
            var n = 0
            func stream(_ r: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
                (HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, AsyncThrowingStream { $0.finish() })
            }
            func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
                n += 1
                return (Data(#"{"id":"m-1","status":"ok","summary":"done"}"#.utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let short = Count(), long = Count()
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: DaemonTransport(short: short, long: long))
        let r = try? await c.memberCall(MemberCallRequest(action: "item.setStatus", args: .object(["key": .string("A-1")])))
        XCTAssertEqual(r?.status, .ok)
        XCTAssertEqual(DaemonClient.memberCallTimeout, 65)
        XCTAssertEqual(short.n, 0)
        XCTAssertEqual(long.n, 1)
    }

    func testMemberCallErrorsKeepTheDaemonText() {
        XCTAssertEqual(DaemonClient.refusal(503, Data(#"{"error":"The OverSire app on mbp is not open."}"#.utf8)),
                       .vendor(code: "503", message: "The OverSire app on mbp is not open."))
        XCTAssertEqual(DaemonClient.refusal(403, Data(#"{"error":"Only apps call."}"#.utf8)), .vendor(code: "forbidden", message: "Only apps call."))
    }
}
