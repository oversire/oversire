import XCTest
import OverSireCore
@testable import OverSireAI

final class EnhancePromptTests: XCTestCase {
    func testOldTemplateGetsTheKind() {
        let saved = "You enhance a new intake item. Do not change files. Be short.\n{{text}}"
        let migrated = EnhancePrompt.migrate(saved)
        XCTAssertEqual(migrated, "You enhance {{kind}}. Do not change files. Be short.\n{{text}}")
        XCTAssertEqual(EnhancePrompt.migrate(migrated), migrated)
    }

    func testWorkerTemplateBecomesTheDefault() {
        let saved = "You enhance a new intake item. Do not change files.\n5. Then send worker_done with the outcome succeeded.\n{{text}}"
        XCTAssertEqual(EnhancePrompt.migrate(saved), EnhancePrompt.template)
        XCTAssertTrue(EnhancePrompt.template.contains(EnhanceResult.fence))
    }

    func testEachVerdictParses() throws {
        for v in EnhanceResult.Verdict.allCases {
            let r = try XCTUnwrap(EnhanceResult.parse(#"{"verdict":"\#(v.rawValue)","description":"d"}"#), v.rawValue)
            XCTAssertEqual(r.verdict, v)
        }
        XCTAssertEqual(EnhanceResult.Verdict.offVision.word, "Off vision")
        XCTAssertEqual(EnhanceResult.Verdict.notReproduced.word, "Not reproduced")
    }

    func testFullResult() throws {
        let body = """
            I read the sync code. The result:
            {"verdict":"vague","description":"## Goal\\nSync labels.","priority":"high","labels":["sync","bug"],
             "relations":[{"kind":"blocked_by","key":"TREBI-4","reason":"needs the new API"},{"kind":"duplicate","key":"TREBI-2","reason":"same"},{"kind":"blocks","key":""}],
             "findings":["No steps","Two stores"]}
            """
        let r = try XCTUnwrap(EnhanceResult.parse(body))
        XCTAssertEqual(r.verdict, .vague)
        XCTAssertEqual(r.description, "## Goal\nSync labels.")
        XCTAssertEqual(r.priority, "high")
        XCTAssertEqual(r.labels, ["sync", "bug"])
        XCTAssertEqual(r.relations.map(\.key), ["TREBI-4", "TREBI-2"], "a relation with no key drops")
        XCTAssertEqual(r.relations.first?.relationKind, .blockedBy)
        XCTAssertNil(r.duplicateOf?.relationKind)
        XCTAssertEqual(r.duplicateOf?.key, "TREBI-2")
        XCTAssertEqual(r.findings, ["No steps", "Two stores"])
        XCTAssertNil(EnhanceResult.parse(#"{"verdict":"clear","priority":"none"}"#)?.priority, "none is no priority")
    }

    func testBadJSONGivesNoResult() {
        XCTAssertNil(EnhanceResult.parse("I could not finish. {\"verdict\": \"clear\", \"description\": "))
        XCTAssertNil(EnhanceResult.parse(#"{"verdict":"maybe"}"#), "an unknown verdict is no result")
        XCTAssertNil(EnhanceResult.parse("Plain text only."))
    }

    func testResultBlockOfTheLastMessage() throws {
        let msg = """
            I read the sync code.

            ```swift
            let x = 1
            ```

            ```oversire-result
            {"verdict":"vague","description":"## Goal\\nSync.","priority":"high"}
            ```
            """
        let r = try XCTUnwrap(EnhanceResult.parse(lastMessage: msg))
        XCTAssertEqual(r.verdict, .vague)
        XCTAssertEqual(r.description, "## Goal\nSync.")
        XCTAssertEqual(r.priority, "high")
    }

    func testLastResultBlockWins() throws {
        let msg = """
            ```oversire-result
            {"verdict":"vague","description":"first"}
            ```
            Then I found more.
            ````oversire-result
            {"verdict":"clear","description":"second"}
            ````
            """
        XCTAssertEqual(EnhanceResult.parse(lastMessage: msg)?.description, "second")
    }

    func testNoResultBlockGivesNoResult() {
        XCTAssertNil(EnhanceResult.parse(lastMessage: #"{"verdict":"clear","description":"bare"}"#), "a bare object is not a block")
        XCTAssertNil(EnhanceResult.parse(lastMessage: "```json\n{\"verdict\":\"clear\"}\n```"), "another info string")
        XCTAssertNil(EnhanceResult.parse(lastMessage: "```oversire-result\n{\"verdict\":\"clear\"\n```"), "bad JSON")
        XCTAssertNil(EnhanceResult.parse(lastMessage: "```oversire-result\n{\"verdict\":\"clear\"}"), "no closing fence")
    }

    func testOriginalNoteIsKept() {
        let r = EnhanceResult(verdict: .clear, description: "## Goal\nSync.")
        XCTAssertEqual(r.description(keeping: " fix sync \n"), "## Goal\nSync.\n\n## Original note\n\nfix sync")
        let kept = EnhanceResult(verdict: .clear, description: "## Goal\n\n## Original note\n\nfix sync")
        XCTAssertEqual(kept.description(keeping: "fix sync"), "## Goal\n\n## Original note\n\nfix sync", "the agent kept it")
        XCTAssertEqual(EnhanceResult(verdict: .clear, description: "").description(keeping: ""), "## Original note\n\n(no description)")
    }
}
