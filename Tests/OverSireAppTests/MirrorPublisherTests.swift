import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

/// A home daemon that serves the mirror head and takes puts.
private final class FakeMirrorHome: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var epoch = "E1"
    private var _puts: [MirrorPut] = []
    /// The status and the body of the next puts. An empty list means 200.
    var putFailures: [(Int, String)] = []

    var puts: [MirrorPut] { lock.withLock { _puts } }

    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        func reply(_ code: Int, _ data: Data) -> (Data, HTTPURLResponse) {
            (data, HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        switch (r.httpMethod ?? "GET", r.url!.path) {
        case ("GET", "/v1/mirror"):
            return lock.withLock { reply(200, try! enc.encode(MirrorHead(epoch: epoch, head: 0, floor: 0, ready: true))) }
        case ("PUT", "/v1/mirror/docs"):
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            let put = try dec.decode(MirrorPut.self, from: r.httpBody ?? Data())
            return lock.withLock {
                if !putFailures.isEmpty {
                    let f = putFailures.removeFirst()
                    return reply(f.0, Data(f.1.utf8))
                }
                _puts.append(put)
                let head = MirrorHead(epoch: epoch, head: 0, floor: 0, ready: true)
                return reply(200, try! enc.encode(MirrorPutResult(head: head, applied: 0, same: 0)))
            }
        default:
            return reply(404, Data(#"{"error":"not found"}"#.utf8))
        }
    }
}

@MainActor
final class MirrorPublisherTests: XCTestCase {
    private func client(_ h: FakeMirrorHome, _ host: String = "mbp.test") -> DaemonClient {
        DaemonClient(base: URL(string: "http://\(host):7690")!, token: nil, http: h)
    }

    private func publisher(home: @escaping () async -> DaemonClient?, rehome: @escaping () async -> Void = {}) -> MirrorPublisher {
        MirrorPublisher(home: home, rehome: rehome, appVersion: "1.0", source: "app-1", sourceName: "mbp", debounce: 3600)
    }

    func testRegistersOneTimeForEachEpoch() async throws {
        let h = FakeMirrorHome()
        let c = client(h)
        let p = publisher(home: { c })
        p.start()
        try await p.flush()
        XCTAssertEqual(h.puts.map(\.epoch), ["E1"])
        XCTAssertEqual(h.puts[0].source, "app-1")
        XCTAssertEqual(h.puts[0].ready, true)
        XCTAssertTrue(h.puts[0].docs.isEmpty)
        try await p.flush()
        XCTAssertEqual(h.puts.count, 1)
        h.epoch = "E2"
        try await p.flush()
        XCTAssertEqual(h.puts.map(\.epoch), ["E1", "E2"])
    }

    func testNotHomeRereadsTheGroup() async throws {
        let mbp = FakeMirrorHome(), box = FakeMirrorHome()
        mbp.putFailures = [(409, #"{"error":"mbp is not home","home":"box"}"#)]
        var current = client(mbp, "mbp.test")
        var rehomed = 0
        let boxClient = client(box, "box.test")
        let p = publisher(home: { current }, rehome: { rehomed += 1; current = boxClient })
        p.start()
        try await p.flush()
        XCTAssertEqual(rehomed, 1)
        XCTAssertTrue(mbp.puts.isEmpty)
        XCTAssertEqual(box.puts.count, 1)
    }

    func testNoHomeThrowsAndRegistersLater() async throws {
        let h = FakeMirrorHome()
        var offline = true
        let c = client(h)
        let p = publisher(home: { offline ? nil : c })
        p.start()
        do { try await p.flush(); XCTFail("no home") } catch {}
        offline = false
        try await p.flush()
        XCTAssertEqual(h.puts.count, 1)
    }

    func testStopsWhenLeaseLost() async throws {
        let h = FakeMirrorHome()
        let c = client(h)
        let p = publisher(home: { c })
        p.start()
        p.stop()
        try await p.flush()
        XCTAssertTrue(h.puts.isEmpty)
        XCTAssertFalse(p.isRunning)
    }
}
