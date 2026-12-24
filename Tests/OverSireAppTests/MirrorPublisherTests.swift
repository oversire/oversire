import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

/// A home daemon that serves the index and takes puts.
private final class FakeMirrorHome: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var epoch = "E1"
    var index: [MirrorIndex.Entry] = []
    private var _puts: [MirrorPut] = []
    private var _indexReads = 0
    /// The status and the body of the next puts. An empty list means 200.
    var putFailures: [(Int, String)] = []

    var puts: [MirrorPut] { lock.withLock { _puts } }
    var indexReads: Int { lock.withLock { _indexReads } }

    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        func reply(_ code: Int, _ data: Data) -> (Data, HTTPURLResponse) {
            (data, HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        switch (r.httpMethod ?? "GET", r.url!.path) {
        case ("GET", "/v1/mirror/index"):
            return lock.withLock {
                _indexReads += 1
                return reply(200, try! enc.encode(MirrorIndex(epoch: epoch, head: 0, docs: index)))
            }
        case ("PUT", "/v1/mirror/docs"):
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            let put = try dec.decode(MirrorPut.self, from: r.httpBody ?? Data())
            return lock.withLock {
                if !putFailures.isEmpty {
                    let f = putFailures.removeFirst()
                    return reply(f.0, Data(f.1.utf8))
                }
                guard put.epoch == epoch else { return reply(409, Data(#"{"error":"The mirror changed. Send all again.","epoch":"\#(epoch)"}"#.utf8)) }
                _puts.append(put)
                let head = MirrorHead(epoch: epoch, head: Int64(_puts.count), floor: 0, ready: put.ready == true)
                return reply(200, try! enc.encode(MirrorPutResult(head: head, applied: put.docs.count, same: 0)))
            }
        default:
            return reply(404, Data(#"{"error":"not found"}"#.utf8))
        }
    }
}

private struct Body: Codable, Equatable {
    var n: Int
    var name = ""
}

/// Docs that the test sets.
@MainActor
private final class FakeDocs: MirrorDocSource {
    var catalog = MirrorDoc.make(.catalog, id: "home", Body(n: 0))!
    var settings = MirrorDoc.make(.settings, id: "home", Body(n: 0))!

    func catalogDoc() -> MirrorDoc { catalog }
    func settingsDoc() -> MirrorDoc { settings }
}

@MainActor
final class MirrorPublisherTests: XCTestCase {
    private func client(_ h: FakeMirrorHome, _ host: String = "mbp.test") -> DaemonClient {
        DaemonClient(base: URL(string: "http://\(host):7690")!, token: nil, http: h)
    }

    private func doc(_ kind: MirrorKind, _ n: Int) -> MirrorDoc { MirrorDoc.make(kind, id: "home", Body(n: n))! }

    private func publisher(_ docs: FakeDocs, home: @escaping () async -> DaemonClient?,
                           rehome: @escaping () async -> Void = {}) -> MirrorPublisher {
        MirrorPublisher(home: home, rehome: rehome, docs: docs, appVersion: "1.0", source: "app-1", sourceName: "mbp",
                        clock: { Date(timeIntervalSince1970: 1_000_000) }, debounce: 3600)
    }

    private func started(_ docs: FakeDocs, _ h: FakeMirrorHome) async throws -> MirrorPublisher {
        let c = client(h)
        let p = publisher(docs, home: { c })
        p.start()
        try await p.flush()
        return p
    }

    func testFirstSyncSendsBothThenReady() async throws {
        let h = FakeMirrorHome()
        // The docs of the daemon get no tombstone.
        h.index = [MirrorIndex.Entry(kind: .item, id: "ocral/p1/i1", hash: "x"), MirrorIndex.Entry(kind: .runs, id: "o/r", hash: "y")]
        _ = try await started(FakeDocs(), h)
        XCTAssertEqual(h.puts.count, 1)
        XCTAssertEqual(h.puts[0].docs.map(\.kind), [.catalog, .settings])
        XCTAssertEqual(h.puts[0].ready, true)
        XCTAssertEqual(h.puts[0].epoch, "E1")
        XCTAssertEqual(h.puts[0].source, "app-1")
        XCTAssertTrue(h.puts[0].docs.allSatisfy { $0.hash.isEmpty && $0.seq == 0 && $0.v == 1 && $0.deleted != true })
    }

    func testOnlyAChangedDocGoes() async throws {
        let docs = FakeDocs()
        let h = FakeMirrorHome()
        let p = try await started(docs, h)
        p.touched(.settings)
        try await p.flush()
        XCTAssertEqual(h.puts.count, 1)
        docs.settings = doc(.settings, 2)
        p.touched(.settings)
        try await p.flush()
        XCTAssertEqual(h.puts.last?.docs.map(\.kind), [.settings])
        XCTAssertNil(h.puts.last?.ready, "only the first full send sets ready")
        // A change of the catalog can change the account summaries of the settings.
        docs.catalog = doc(.catalog, 3)
        docs.settings = doc(.settings, 3)
        p.touched(.catalog)
        try await p.flush()
        XCTAssertEqual(h.puts.last?.docs.map(\.kind), [.catalog, .settings])
    }

    func testFullSyncWithNothingToSendStillSetsReady() async throws {
        let docs = FakeDocs()
        let h = FakeMirrorHome()
        h.index = [MirrorIndex.Entry(kind: .catalog, id: "home", hash: docs.catalog.hash),
                   MirrorIndex.Entry(kind: .settings, id: "home", hash: docs.settings.hash)]
        _ = try await started(docs, h)
        XCTAssertEqual(h.puts.count, 1)
        XCTAssertTrue(h.puts[0].docs.isEmpty)
        XCTAssertEqual(h.puts[0].ready, true)
    }

    func testEpochConflictResends() async throws {
        let docs = FakeDocs()
        let h = FakeMirrorHome()
        let p = try await started(docs, h)
        XCTAssertEqual(h.indexReads, 1)
        // The daemon starts a new epoch with no docs.
        h.epoch = "E2"
        docs.settings = doc(.settings, 5)
        p.touched(.settings)
        try await p.flush()
        XCTAssertEqual(h.indexReads, 2, "the 409 makes a new index read")
        let last = try XCTUnwrap(h.puts.last)
        XCTAssertEqual(last.epoch, "E2")
        XCTAssertEqual(last.docs.map(\.kind), [.catalog, .settings], "a full diff, not only the touched doc")
        XCTAssertEqual(last.ready, true)
    }

    func testNotHomeRereadsTheGroup() async throws {
        let docs = FakeDocs()
        let mbp = FakeMirrorHome(), box = FakeMirrorHome()
        mbp.putFailures = [(409, #"{"error":"mbp is not home","home":"box"}"#)]
        var current = client(mbp, "mbp.test")
        var rehomed = 0
        let boxClient = client(box, "box.test")
        let p = publisher(docs, home: { current }, rehome: { rehomed += 1; current = boxClient })
        p.start()
        try await p.flush()
        XCTAssertEqual(rehomed, 1)
        XCTAssertTrue(mbp.puts.isEmpty)
        XCTAssertEqual(box.indexReads, 1, "the new home gets its own full diff")
        XCTAssertEqual(box.puts.count, 1)
        XCTAssertEqual(box.puts[0].ready, true)
        XCTAssertEqual(box.puts[0].docs.map(\.kind), [.catalog, .settings])
    }

    func testStopsWhenLeaseLost() async throws {
        let docs = FakeDocs()
        let h = FakeMirrorHome()
        let p = try await started(docs, h)
        let before = h.puts.count
        p.stop()
        docs.settings = doc(.settings, 1)
        p.touched(.settings)
        try await p.flush()
        XCTAssertEqual(h.puts.count, before)
        XCTAssertFalse(p.isRunning)
    }

    func testNoHomeThrowsAndKeepsThePending() async throws {
        let docs = FakeDocs()
        let h = FakeMirrorHome()
        var offline = false
        let c = client(h)
        let p = publisher(docs, home: { offline ? nil : c })
        p.start()
        try await p.flush()
        docs.settings = doc(.settings, 1)
        p.touched(.settings)
        offline = true
        do { try await p.flush(); XCTFail("no home") } catch {}
        offline = false
        try await p.flush()
        XCTAssertEqual(h.puts.last?.docs.map(\.kind), [.settings])
    }
}
