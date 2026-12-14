import XCTest
@testable import OverSireCore

/// The derived start command of an agent (OVERSIRE-882). The fixtures agent-command/ are shared with cli/wire.
final class AgentCommandTests: XCTestCase {
    func testDerivedFixtures() throws {
        struct Case: Decodable { var def: AgentDef; var command: String }
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contract/fixtures/agent-command")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 6)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        for name in names {
            let c = try dec.decode(Case.self, from: Data(contentsOf: dir.appendingPathComponent(name)))
            XCTAssertEqual(AgentCommand.derived(c.def).template, c.command, name)
            XCTAssertNoThrow(try AgentCommand.derived(c.def).validate(), name)
        }
    }

    func testModeFlags() {
        XCTAssertEqual(AgentCommand.modeFlags(harness: "claude", mode: .skip), ["--dangerously-skip-permissions"])
        XCTAssertEqual(AgentCommand.modeFlags(harness: "codex", mode: .ask), ["--ask-for-approval", "on-request"])
        XCTAssertNil(AgentCommand.modeFlags(harness: "codex", mode: .plan))
        XCTAssertNil(AgentCommand.modeFlags(harness: "pi", mode: .skip))
        XCTAssertNil(AgentCommand.modeFlags(harness: "claude", mode: "later"))
    }

    func testAMissingModeAddsNoFlag() {
        let d = AgentDef(name: "c", cli: "codex", mode: .plan, flags: ["--search"])
        XCTAssertEqual(AgentCommand.derived(d).template, "codex --search")
    }

    func testFlagProblems() {
        XCTAssertTrue(AgentCommand.flagProblems(["--verbose", "--add-dir ../docs"]).isEmpty)
        XCTAssertEqual(AgentCommand.flagProblems(["--a; rm x"]).count, 1)
        XCTAssertEqual(AgentCommand.flagProblems(["$(x)"]).count, 1)
        XCTAssertEqual(AgentCommand.flagProblems(["a\nb"]).count, 1)
        XCTAssertEqual(AgentCommand.flagProblems([""]).count, 1)
        XCTAssertEqual(AgentCommand.flagProblems([String(repeating: "x", count: 201)]).count, 1)
        XCTAssertEqual(AgentCommand.flagProblems(Array(repeating: "-v", count: 21)).count, 1)
    }

    func testAgentDefKeepsTheNewFields() throws {
        let d = AgentDef(name: "a", cli: "claude", account: "claude:btd", mode: .plan, flags: ["-v"], updatedAt: Date(timeIntervalSince1970: 1))
        let back = try JSONDecoder().decode(AgentDef.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back, d)
        var other = d
        other.flags = nil
        XCTAssertFalse(d.sameDefinition(as: other))
    }
}
