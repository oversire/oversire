import XCTest
import OverSireCore
@testable import OverSireAI

final class GroomResultTests: XCTestCase {
    private let block = """
        {"proposals":[
          {"kind":"merge","keys":["OVERSIRE-402","OVERSIRE-398","OVERSIRE-329"],"keep":"OVERSIRE-402","title":"Row moves","reason":"Same cause.","confidence":"sure","description":"## Problem\\nThe row moves."},
          {"kind":"done","keys":["OVERSIRE-288"],"reason":"The ring shows.","evidence":["a41f9c2","PR #219"],"confidence":"sure"},
          {"kind":"obsolete","keys":["OVERSIRE-241"],"reason":"No remote Orca.","confidence":"maybe"},
          {"kind":"fold","keys":["OVERSIRE-371"],"parent":"OVERSIRE-285","reason":"Part of the terminal.","confidence":"sure"},
          {"kind":"relate","keys":["OVERSIRE-390"],"relation":{"kind":"blocked_by","key":"OVERSIRE-376"},"reason":"Same file.","confidence":"maybe"},
          {"kind":"vague","keys":["OVERSIRE-356"],"reason":"Only a title.","confidence":"sure"}
        ],"skipped":["OVERSIRE-311"],"findings":["11 groups."]}
        """

    func testResultWithAllKinds() throws {
        let r = try decode(block)
        XCTAssertEqual(r.proposals.map(\.kind), GroomResult.Kind.all)
        XCTAssertEqual(r.skipped, ["OVERSIRE-311"])
        XCTAssertEqual(r.findings, ["11 groups."])
        let merge = r.proposals[0]
        XCTAssertEqual(merge.merged, ["OVERSIRE-398", "OVERSIRE-329"])
        XCTAssertEqual(merge.closes, 2)
        XCTAssertEqual(merge.description, "## Problem\nThe row moves.")
        XCTAssertEqual(merge.id, "merge:OVERSIRE-402,OVERSIRE-398,OVERSIRE-329")
        XCTAssertEqual(r.proposals[1].evidence, ["a41f9c2", "PR #219"])
        XCTAssertEqual(r.proposals[2].confidence, .maybe)
        XCTAssertEqual(r.proposals[4].relation?.relationKind, .blockedBy)
        XCTAssertTrue(r.proposals.allSatisfy(\.isApplicable))
        XCTAssertEqual(r.proposals.map(\.closes), [2, 1, 1, 0, 0, 0])
        XCTAssertEqual(r.openAfter(142, selected: Set(r.proposals.map(\.id))), 138)
        XCTAssertEqual(r.openAfter(142, selected: [r.proposals[1].id]), 141)
    }

    func testUnknownKindStaysAndCannotApply() throws {
        let r = try decode("""
            {"proposals":[{"kind":"split","keys":["K-1"],"reason":"two features","confidence":"maybe"},
                          {"kind":"done","keys":["K-2"],"reason":"r","confidence":"very"},
                          {"keys":["K-3"]}]}
            """)
        XCTAssertEqual(r.proposals.map(\.kind.rawValue), ["split", "done"], "a line with no kind drops")
        XCTAssertFalse(r.proposals[0].isApplicable)
        XCTAssertFalse(r.proposals[0].kind.isKnown)
        XCTAssertEqual(r.proposals[1].confidence, .maybe, "an unknown confidence is maybe")
    }

    func testTheRulesOfEachKind() {
        typealias P = GroomResult.Proposal
        XCTAssertFalse(P(kind: .merge, keys: ["K-1"], keep: "K-1", reason: "").isApplicable, "one key")
        XCTAssertFalse(P(kind: .merge, keys: ["K-1", "K-2"], keep: "K-3", reason: "").isApplicable, "keep is not in keys")
        XCTAssertTrue(P(kind: .merge, keys: ["K-1", "K-2"], keep: "k-2", reason: "").isApplicable)
        XCTAssertFalse(P(kind: .fold, keys: ["K-1"], reason: "").isApplicable, "no parent")
        XCTAssertFalse(P(kind: .fold, keys: ["K-1", "K-2"], parent: "K-3", reason: "").isApplicable)
        XCTAssertFalse(P(kind: .relate, keys: ["K-1"], relation: .init(kind: "duplicate", key: "K-2"), reason: "").isApplicable)
        XCTAssertTrue(P(kind: .relate, keys: ["K-1"], relation: .init(kind: "relates_to", key: "K-2"), reason: "").isApplicable)
        XCTAssertFalse(P(kind: .done, keys: [], reason: "").isApplicable)
    }

    func testAKeyThatIsNotInTheInput() throws {
        let r = try decode(block)
        let input: Set<String> = ["OVERSIRE-402", "OVERSIRE-398", "OVERSIRE-288"]
        XCTAssertFalse(r.proposals[0].isApplicable(in: input), "OVERSIRE-329 is not in the input")
        XCTAssertTrue(r.proposals[1].isApplicable(in: input))
        XCTAssertEqual(r.proposals.count, 6, "the line stays in the result")
    }

    private func decode(_ json: String) throws -> GroomResult { try JSONDecoder().decode(GroomResult.self, from: Data(json.utf8)) }
}
