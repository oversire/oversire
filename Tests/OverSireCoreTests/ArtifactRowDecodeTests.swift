import OverSireCore
import XCTest

/// A row of the new contract, and a row that an old daemon still sends (OVERSIRE-968).
final class ArtifactRowDecodeTests: XCTestCase {
    private func decode(_ json: String) throws -> ArtifactRow {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(ArtifactRow.self, from: Data(json.utf8))
    }

    func testOldDaemonRow() throws {
        let row = try decode(#"""
        {"key":"ACME-142","name":"ui-preview","machine":"mbp","kind":"html","tier":"A","latest":3,"target":"mac",
         "copy":{"target":"mac","state":"published","version":3,"at":"2026-12-17T12:00:00Z"},
         "local":"http://127.0.0.1:7690/artifacts/0123456789abcdef0123456789abcdef","comments":0,"updatedAt":"2026-12-17T12:00:00Z"}
        """#)
        XCTAssertEqual(row.id, "acme-142.ui-preview")
        XCTAssertEqual(row.tickets, ["ACME-142"])
        XCTAssertNil(row.project)

        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        let out = try e.encode(row)
        let text = String(decoding: out, as: UTF8.self)
        XCTAssertFalse(text.contains("\"key\""), "the new contract has no key")
    }

    func testSystems() throws {
        let row = try decode(#"""
        {"id":"login-flow-7k2q","name":"login-flow","tickets":[],"machine":"mbp","latest":0,
         "target":"mac","local":"http://127.0.0.1:7690/artifacts/t","comments":0,"updatedAt":"2026-12-18T10:00:00Z",
         "systems":["acme-ds-7k2q"]}
        """#)
        XCTAssertEqual(row.systems, ["acme-ds-7k2q"])
        let plain = try decode(#"""
        {"id":"login-flow-7k2q","name":"login-flow","tickets":[],"machine":"mbp","latest":0,
         "target":"mac","local":"http://127.0.0.1:7690/artifacts/t","comments":0,"updatedAt":"2026-12-18T10:00:00Z"}
        """#)
        XCTAssertNil(plain.systems)
    }

    func testNewRowHasItsTickets() throws {
        let row = try decode(#"""
        {"id":"login-flow-7k2q","name":"login-flow","title":"Login flow","tickets":[],"machine":"mbp","latest":0,
         "target":"mac","local":"http://127.0.0.1:7690/artifacts/t","comments":0,"updatedAt":"2026-12-18T10:00:00Z"}
        """#)
        XCTAssertEqual(row.id, "login-flow-7k2q")
        XCTAssertEqual(row.tickets, [])
        XCTAssertEqual(row.title, "Login flow")
        XCTAssertNil(row.copy)
        XCTAssertNil(row.path)
        XCTAssertNil(row.kind)
    }

    /// OVERSIRE-1121: the link of a row and its state (Contract/fixtures/artifact-row/linked-queued.json).
    func testRowWithSession() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let json = try String(contentsOf: root.appendingPathComponent("Contract/fixtures/artifact-row/linked-queued.json"), encoding: .utf8)
        let row = try decode(json)
        XCTAssertEqual(row.session?.state, .queued)
        XCTAssertEqual(row.session?.session?.id, "tab-1:leaf-1")
    }

    /// A daemon before the link sends no session.
    func testRowOfAnOldDaemon() throws {
        let row = try decode(#"""
        {"id":"login-flow-7k2q","name":"login-flow","tickets":[],"machine":"mbp","latest":0,
         "target":"mac","local":"http://127.0.0.1:7690/artifacts/t","comments":0,"updatedAt":"2026-12-18T10:00:00Z"}
        """#)
        XCTAssertNil(row.session)
    }
}
