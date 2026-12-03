import XCTest
import OverSireCore
@testable import OverSireAI

/// Each prompt renders the same text as the Swift prompt code before the move to Contract/prompts.
/// Golden/prompts.json holds that text. OVERSIRE_WRITE_GOLDEN=1 writes the file again.
final class PromptGoldenTests: XCTestCase {
    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/prompts.json")

    struct Rendered: Codable, Equatable {
        var system: String
        var user: String
        var maxTokens: Int?
    }

    static let size = ProjectField(id: "FS", name: "Size", options: [StatusOption(id: "o1", name: "S", color: "GRAY"),
                                                                     StatusOption(id: "o2", name: "L", color: "GRAY")])

    static let cases: [(String, AITaskKind, AIInput)] = [
        ("ping", .ping, AIInput(text: "ping")),
        ("draft-full", .draft, DraftContext(projects: [("acme/1", "Board"), ("ocral/w1", "Fritz Tasks")], fields: [size])
            .input(body: "the note\nwith two lines", extra: "  Be brief.\n")),
        ("draft-bare", .draft, DraftContext().input(body: "n", extra: "")),
        ("draft-fields", .draft, DraftContext(fields: [size]).input(body: "n", extra: "   ")),
        ("draft-projects", .draft, DraftContext(projects: [("acme/1", "Board")]).input(body: "n", extra: "x")),
        ("tidy", .tidy, AIInput(text: "fix the  thing\n- a", context: ["extra": ""])),
        ("tidy-extra", .tidy, AIInput(text: "body", context: ["extra": "Use British English."])),
        ("status", .status, AgentPrompts.statusInput(
            key: "D-5", title: "Retry", status: "In Progress", description: "Add a retry.",
            digest: SessionDigest(harness: .claude, sessionId: "s1", source: .file, turns: 5,
                                  earlier: [.init(prompt: "start\nnow", closing: "Read the code."), .init(prompt: "go", closing: "x", interrupted: true)],
                                  last: [.init(prompt: "ship", text: "Shipped v2.", tools: 3), .init(prompt: "?", text: "Test it on the Mac.", tools: 0)]),
            screen: "", state: "done", idleMinutes: 2, ci: "passed", pr: "#12 open", previous: "Ships the retry.")),
        ("status-decisions", .status, AgentPrompts.statusInput(
            key: "D-7", title: "Plan", status: "Todo", description: "", digest: nil, screen: "", state: "done", idleMinutes: 3,
            ci: "none", pr: "none", previous: "The plan waits.", decisions: ["Tue 10:05: You approved the plan", "x\ny"])),
        ("status-screen-only", .status, AgentPrompts.statusInput(
            key: "D-6", title: "T", status: "Todo", description: "", digest: nil, screen: "⏺ Building…",
            state: "working", idleMinutes: 11, ci: "none", pr: "none", previous: "")),
        ("order", .order, AgentPrompts.orderInput([QueueEntry(key: "P-1", title: "One", added: .distantPast),
                                                   QueueEntry(key: "P-2", title: "Two", added: .distantPast)],
                                                  bodies: ["P-1": String(repeating: "b", count: 700)])),
        ("order-vision", .order, AgentPrompts.orderInput([QueueEntry(key: "P-1", title: "One", added: .distantPast),
                                                          QueueEntry(key: "P-2", title: "Two", added: .distantPast)],
                                                         bodies: ["P-2": "body"], vision: "Small and native.", blockers: ["P-1": ["P-2"]])),
        ("session-summary", .sessionSummary, AgentPrompts.sessionInput(key: "K-1", title: "Title", transcript: "> hi\nok")),
        ("item-summary", .itemSummary, AgentPrompts.summaryInput(key: "K-1", title: "Title", body: "Line one.\n\n- a")),
        ("item-summary-long", .itemSummary, AgentPrompts.summaryInput(key: "K-2", title: "T", body: String(repeating: "x", count: 24_010))),
        ("question", .question, AgentPrompts.questionInput(transcript: "t", question: "Why?")),
        ("failure-reason", .failureReason, CIPrompts.failureInput(workflow: "CI", number: 9, branch: "main", sha: "abcdef12345",
                                                                  commit: "Fix", job: "build", files: ["a.swift", "b.swift"],
                                                                  errors: ["error: x"], tail: ["a", "b"])),
        ("failure-reason-no-files", .failureReason, CIPrompts.failureInput(workflow: "Release", number: 1, branch: "v1", sha: "12",
                                                                           commit: "Tag", job: "sign", files: [], errors: [], tail: [])),
        ("digest", .digest, CIPrompts.digestInput(facts: ["2 PRs wait for review", "CI on main is green"])),
        ("groom", .groom, GroomPrompt.input(project: "OVERSIRE", file: "/tmp/oversire/groom/items.jsonl", scope: .all, staleDays: 14,
                                            vision: "Small and native.", note: "142 items. Skipped: OVERSIRE-311.")),
        ("finding-rank", .findingRank, VerifyPrompts.rankInput(findings: ["f-1 · trebi-ai/trebi-ui · noTimeout · 2,552 min\nRelease runs hang"],
                                                               facts: ["CI minutes: 4,699 (last week 2,091)"])),
        ("ci-note", .ciNote, VerifyPrompts.noteInput(current: ["CI minutes: 4,699"], previous: ["CI minutes: 2,091"], findings: ["Release runs hang"])),
        ("ci-note-bare", .ciNote, VerifyPrompts.noteInput(current: ["CI minutes: 4"], previous: [], findings: [])),
        ("groom-intake", .groom, GroomPrompt.input(project: "TREBI", file: "f.jsonl", scope: .intake, staleDays: 7)),
        ("test-map-draft", .testMap, TestMapPrompts.input(
            outline: TestMapOutline(repo: "fritz/site", paths: ["Makefile", "api/main.py", "docs/a.md"], dirs: [], manifests: ["Makefile"],
                                    ciCommands: ["make test"]),
            current: nil, graphs: [], suspects: [], mode: .draft)),
        ("test-map-check", .testMap, TestMapPrompts.input(
            outline: TestMapOutline(repo: "a/b", paths: ["Package.swift", "Sources/Core/A.swift"], dirs: [], manifests: ["Package.swift"]),
            current: TestMap(repo: "a/b", revision: 2, state: .active, suites: [TestMapSuite(id: "swiftpm:.", kind: .swiftpm, root: ".",
                             rules: [TestMapRule(glob: "docs/**", target: .none, source: .default)])], updatedAt: .distantPast),
            graphs: [TestGraph(repo: "a/b", suite: "swiftpm:.", kind: .swiftpm, version: 1, manifest: "m",
                               units: [TestGraphUnit(name: "CoreTests", reads: [TestRead(path: "Sources/Core", deep: true)])], builtAt: .distantPast)],
            suspects: [TestSuspect(suite: "swiftpm:.", unit: "CoreTests", run: "vr_1", at: Date(timeIntervalSince1970: 0))], mode: .check)),
    ]

    func testPromptsMatchTheGolden() throws {
        var got: [String: Rendered] = [:]
        for (name, kind, input) in Self.cases {
            let p = try kind.prompt(input)
            got[name] = Rendered(system: p.system, user: p.user, maxTokens: p.maxTokens)
        }
        if ProcessInfo.processInfo.environment["OVERSIRE_WRITE_GOLDEN"] == "1" {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try enc.encode(got).write(to: Self.file)
            return
        }
        let want = try JSONDecoder().decode([String: Rendered].self, from: Data(contentsOf: Self.file))
        XCTAssertEqual(Set(got.keys), Set(want.keys))
        for (name, w) in want.sorted(by: { $0.key < $1.key }) {
            XCTAssertEqual(got[name]?.system, w.system, "\(name) system")
            XCTAssertEqual(got[name]?.user, w.user, "\(name) user")
            XCTAssertEqual(got[name]?.maxTokens, w.maxTokens, "\(name) maxTokens")
        }
    }
}
