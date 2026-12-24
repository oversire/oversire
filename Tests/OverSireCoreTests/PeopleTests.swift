import XCTest
@testable import OverSireCore

final class PeopleTests: XCTestCase {
    func testEmptyListsStayOutOfTheJSON() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        let json = String(decoding: try enc.encode(PersonDetail(id: "1", name: "Ada")), as: UTF8.self)
        XCTAssertEqual(json, #"{"id":"1","name":"Ada"}"#)
        let back = try JSONDecoder().decode(PersonDetail.self, from: Data(json.utf8))
        XCTAssertEqual(back.sources, [])
    }
}
