import XCTest
import OverSireCore

/// The daemon writes the mirror bodies that the app writes. `cli` compares its bodies with the same fixtures.
final class MirrorBodyFixtureTests: XCTestCase {
    func testBodiesRoundTrip() throws {
        // The prefix of a fixture name → the type of the body.
        let types: [(String, any Codable.Type)] = [
            ("activity-", ActivityEntry.self), ("ci-jobs-", CIJobsDoc.self), ("item-", Item.self),
            ("project-", ProjectSnapshot.self), ("prs-", MirrorPRs.self), ("runs-", MirrorRuns.self),
        ]
        func body<T: Codable>(_: T.Type, _ json: JSONValue) throws -> JSONValue {
            try MirrorCodec.body(MirrorCodec.value(T.self, from: json))
        }
        let dir = ContractTests.root.appendingPathComponent("fixtures/mirror-body")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertFalse(names.isEmpty)
        for name in names {
            let type = try XCTUnwrap(types.first { name.hasPrefix($0.0) }?.1, "no type for \(name)")
            let json = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: dir.appendingPathComponent(name)))
            XCTAssertEqual(try body(type, json), json, name)
        }
    }
}
