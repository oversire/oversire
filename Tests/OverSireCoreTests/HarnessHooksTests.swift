import XCTest
import OverSireCore

final class HarnessHooksTests: XCTestCase {
    func testUnknownProblemDecodes() throws {
        let json = #"{"name":"claude","hooks":"installed","problem":"later-value"}"#
        let h = try JSONDecoder().decode(HarnessHooks.self, from: Data(json.utf8))
        XCTAssertEqual(h.problem?.rawValue, "later-value")
        XCTAssertNil(h.exe)
        XCTAssertNil(h.lastCall)
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        XCTAssertEqual(String(decoding: try enc.encode(h), as: UTF8.self), #"{"hooks":"installed","name":"claude","problem":"later-value"}"#)
    }
}
