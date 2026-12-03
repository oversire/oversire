import XCTest
import OverSireCore
@testable import OverSireAI

final class VerifyPromptsTests: XCTestCase {
    func testParseRankDropsUnknownIDs() throws {
        let reply = """
        ```json
        {"findings":[{"id":"x","rank":1,"why":"No.","fix":"item"},
                     {"id":"b","rank":3,"why":"B costs less.","fix":"item","steps":["a",""]},
                     {"id":"a","rank":2,"why":"A hangs.","fix":"workOrder","fixShape":"timeout","diff":"--- a\\n+++ b"}]}
        ```
        """
        let got = try XCTUnwrap(VerifyPrompts.parseRank(reply, ids: ["a", "b"]))
        XCTAssertEqual(got.map(\.id), ["a", "b"])
        XCTAssertEqual(got.map(\.rank), [1, 2])
        XCTAssertEqual(got[0].fixShape, .timeout)
        XCTAssertEqual(got[0].diff, "--- a\n+++ b")
        XCTAssertEqual(got[1].steps, ["a"])
        XCTAssertNil(got[1].fixShape)
    }

    func testParseRankKeepsTwoSentences() throws {
        let reply = #"{"findings":[{"id":"a","rank":1,"why":"One is v1.2 here. Two!\nThree. Four.","fix":"item"}]}"#
        XCTAssertEqual(try XCTUnwrap(VerifyPrompts.parseRank(reply, ids: ["a"])).first?.why, "One is v1.2 here. Two!")
    }

    func testParseRankRefusesNonJSON() {
        XCTAssertNil(VerifyPrompts.parseRank("I rank a first.", ids: ["a"]))
        XCTAssertNil(VerifyPrompts.parseRank(#"{"order":["a"]}"#, ids: ["a"]))
        XCTAssertEqual(VerifyPrompts.parseRank(#"{"findings":[{"id":"a","rank":1,"why":"x","fix":"magic"}]}"#, ids: ["a"]), [])
    }

    func testParseNote() {
        XCTAssertEqual(VerifyPrompts.parseNote("- Minutes went up 2.2x.\n\n* The trebi-ui release hung twice.\n"),
                       "Minutes went up 2.2x.\nThe trebi-ui release hung twice.")
        XCTAssertNil(VerifyPrompts.parseNote("  \n"))
    }

    func testPromptsRender() throws {
        let rank = try AITaskKind.findingRank.prompt(VerifyPrompts.rankInput(findings: ["f1: A"], facts: ["4,699 min"]))
        XCTAssertTrue(rank.user.contains("f1: A"))
        XCTAssertTrue(rank.user.contains("4,699 min"))
        let note = try AITaskKind.ciNote.prompt(VerifyPrompts.noteInput(current: ["a"], previous: [], findings: []))
        XCTAssertFalse(note.user.contains("Top findings"))
        XCTAssertTrue(note.user.contains("No data."))
    }
}
