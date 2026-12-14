import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class TimelineTokenMarkTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private typealias F = UsageFigures
    private var seq: Int64 = 0

    override func tearDown() {
        USAGE.reads = true
        USAGE.clear()
        JOURNAL.seed("ENG-1", [])
        super.tearDown()
    }

    private func tokens(_ total: Int) -> JSONValue { UsageSample.json(TokenCounts(cacheRead: total)) }

    private func row(_ kind: OverSireCore.Event.Kind, session: String? = "aaf2f955", agent: String? = nil, total: Int? = nil, payload: [String: JSONValue] = [:],
                     item: String = "ENG-1") -> OverSireCore.Event {
        var p = payload
        if let total { p["tokens"] = tokens(total) }
        if let agent { p["agentId"] = .string(agent) }
        seq += 1
        let d = EventDraft(id: "e\(seq)", at: t0.addingTimeInterval(Double(seq)), kind: kind, item: item, machine: "mba", session: session, actorType: .agent,
                           actor: "claude", via: "daemon", summary: kind.rawValue, payload: p.isEmpty ? nil : p)
        return OverSireCore.Event(seq: seq, seenAt: t0, draft: d)
    }

    private func page(_ groups: [TokenUsageGroup]) -> TokenUsagePage {
        TokenUsagePage(since: t0, until: t0, tz: "UTC", by: ["session", "subagent", "item"],
                       total: TokenUsageTotal(tokens: groups.reduce(TokenCounts()) { $0.adding($1.tokens) }, messages: groups.count), groups: groups, more: false)
    }

    private func group(session: String, sub: String, total: Int, phase: UsagePhase) -> TokenUsageGroup {
        TokenUsageGroup(key: ["session": session, "subagent": sub, "item": "ENG-1"], tokens: TokenCounts(cacheRead: total), messages: 52, first: t0,
                        last: t0.addingTimeInterval(60), models: ["claude-sonnet-5-5"], subagentType: "general-purpose", subagentTask: "Implement", phase: phase)
    }

    func testEventTokensDecode() {
        let five = row(.turnEnded, payload: ["tokens": .object(["input": .int(1), "output": .int(2), "cacheRead": .int(3), "cacheWrite5m": .int(4), "cacheWrite1h": .int(5)])])
        XCTAssertEqual(five.tokens, TokenCounts(input: 1, output: 2, cacheRead: 3, cacheWrite5m: 4, cacheWrite1h: 5, reasoning: 0))
        let zero = row(.turnEnded, payload: ["tokens": UsageSample.json(TokenCounts())])
        XCTAssertNil(zero.tokens)
        XCTAssertNil(row(.turnEnded).tokens)
    }

    func testAgentTimeOfAnEndedRow() {
        let ms: JSONValue = .object(["model": .int(1), "machine": .int(2), "remote": .int(3), "you": .int(4), "tool": .int(5)])
        XCTAssertEqual(row(.turnEnded, payload: ["time": ms]).agentTime, AgentTimeSplit(model: 1, machine: 2, remote: 3, you: 4, tool: 5))
        XCTAssertEqual(row(.subagentEnded, payload: ["time": .object(["you": .int(7)])]).agentTime?.you, 7)
        let zero: JSONValue = .object(["model": .int(0), "machine": .int(0), "remote": .int(0), "you": .int(0), "tool": .int(0)])
        XCTAssertNil(row(.sessionEnded, payload: ["time": zero]).agentTime)
        XCTAssertNil(row(.turnEnded).agentTime)
    }

    func testUsageKey() {
        XCTAssertEqual(row(.subagentEnded, session: "s1", agent: "a1").usageKey?.subagent, "a1")
        XCTAssertEqual(row(.subagentEnded, session: "s1", agent: "a1").usageKey?.session, "s1")
        XCTAssertNil(row(.turnEnded, session: "s1").usageKey?.subagent)
        XCTAssertNil(row(.gitCommit).usageKey)
        XCTAssertNil(row(.turnEnded, session: nil).usageKey)
    }

    func testMarkFromPayload() {
        let m = F.mark(row(.subagentEnded, session: "aaf2f955", agent: "af6f1dd", total: 9_529_315), page: nil, labels: UsageLabels())
        XCTAssertEqual(m?.text, "9.5M tok")
        XCTAssertNil(m?.phase)
        XCTAssertEqual(m?.spoken, "9.5 million tokens")
    }

    func testMarkWithBook() {
        let e = row(.subagentEnded, session: "aaf2f955", agent: "af6f1dd", total: 9_529_315)
        let p = page([group(session: "aaf2f955", sub: "af6f1dd", total: 9_529_315, phase: .work)])
        let plain = F.mark(e, page: p, labels: UsageLabels())
        XCTAssertEqual(plain?.phase, .work)
        XCTAssertEqual(plain?.focus, "usage-agent:aaf2f955:af6f1dd")
        XCTAssertEqual(plain?.text, "9.5M tok")
        let priced = F.mark(e, page: p, labels: UsageLabels(cost: { _ in .priced(3.34) }))
        XCTAssertEqual(priced?.text, "9.5M tok · $3.34")
        XCTAssertEqual(priced?.spoken, "9.5 million tokens, 3 dollars 34 est.")
        let other = page([group(session: "aaf2f955", sub: "other", total: 5, phase: .plan)])
        XCTAssertNil(F.mark(e, page: other, labels: UsageLabels())?.phase)
    }

    func testTurnMarkHasNoCost() {
        let e = row(.turnEnded, session: "aaf2f955", total: 40_000)
        let p = page([group(session: "aaf2f955", sub: "", total: 19_000_000, phase: .orchestration)])
        let m = F.mark(e, page: p, labels: UsageLabels(cost: { _ in .priced(6.59) }))
        XCTAssertEqual(m?.text, "40K tok")
        XCTAssertEqual(m?.phase, .orchestration)
        XCTAssertEqual(m?.focus, "usage-agent:aaf2f955:main")
    }

    func testNoTokensNoMark() {
        XCTAssertNil(F.mark(row(.gitCommit), page: nil, labels: UsageLabels()))
        XCTAssertNil(F.mark(row(.turnEnded), page: nil, labels: UsageLabels()))
    }

    func testSoFarCountsEachTokenOnce() {
        let rows = [row(.turnEnded, session: "s1", total: 100), row(.subagentEnded, session: "s1", agent: "a", total: 50), row(.sessionEnded, session: "s1", total: 160),
                    row(.turnEnded, session: "s2", total: 10), row(.subagentEnded, session: "s2", agent: "b", total: 5)]
        XCTAssertEqual(F.soFar(rows, page: nil), 160 + 15)
    }

    func testSoFarPrefersPage() {
        let p = page([group(session: "s1", sub: "a", total: 777, phase: .work)])
        XCTAssertEqual(F.soFar([row(.turnEnded, total: 5)], page: p), 777)
    }

    func testNoTokensNoHeader() {
        XCTAssertNil(F.soFar([row(.turnEnded), row(.gitCommit)], page: nil))
    }

    // MARK: Page

    private func find<T: NSView>(_ v: NSView, _ match: (T) -> Bool = { _ in true }) -> T? {
        if let t = v as? T, match(t) { return t }
        for s in v.subviews { if let f: T = find(s, match) { return f } }
        return nil
    }

    private func timeline(_ rows: [OverSireCore.Event]) -> (ItemPage, Router) {
        let item = Item(id: "1", key: "ENG-1", title: "Item 1", url: "https://plane.example/ENG-1", statusOptionId: "p", fields: [:], assignees: [], labels: [],
                        author: "ada", updatedBy: "ada", updatedAt: t0, activityAt: t0, commentCount: 0, lastComment: nil, mentionsMe: false, body: "")
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ProjectRef(workspace: "acme", id: "w"), identifier: "ENG", title: "Board", url: "", closed: false),
                                   statusOptions: [StatusOption(id: "p", name: "In progress", color: "#F59E0B", group: "started")], items: [item], fetchedAt: Date(), me: "ada")
        let data = TestAppData()
        data.projectStore.seed(snap)
        USAGE.reads = false
        JOURNAL.seed("ENG-1", rows)
        let router = Router()
        let p = ItemPage(.item("ENG-1", .activity), data: data, router: router)
        _ = p.view
        return (p, router)
    }

    func testChipOpensUsage() throws {
        let (p, router) = timeline([row(.subagentEnded, session: "aaf2f955", agent: "af6f1dd", total: 9_529_315)])
        let list = try XCTUnwrap(p.sections()?.flatMap(\.rows).first { $0.id == "tl-rows" }).make()
        let chip: TokenChip = try XCTUnwrap(find(list))
        XCTAssertEqual(chip.accessibilityLabel(), "Token usage: 9.5 million tokens. Open Usage")
        XCTAssertEqual(chip.accessibilityRole(), .button)
        XCTAssertTrue(chip.acceptsFirstResponder)
        chip.onClick?()
        XCTAssertEqual(router.current, .item("ENG-1", .usage))
        XCTAssertEqual(p.pendingFocus, "usage-agent:aaf2f955:af6f1dd")
    }

    func testHeaderLineOpensUsage() throws {
        let (p, router) = timeline([row(.turnEnded, session: "s1", total: 18_900_000)])
        let head = try XCTUnwrap(p.sections()?.flatMap(\.rows).first { $0.id == "timeline-usage" }).make()
        XCTAssertEqual(head.accessibilityLabel(), "18.9 million tokens so far. Open Usage")
        let open: ActionButton = try XCTUnwrap(find(head) { $0.title == "Open Usage ›" })
        open.performClick(nil)
        XCTAssertEqual(router.current, .item("ENG-1", .usage))
    }

    func testRowsWithoutTokensHaveNoHeaderAndNoChip() throws {
        let (p, _) = timeline([row(.turnEnded, session: "s1")])
        let rows = try XCTUnwrap(p.sections()?.flatMap(\.rows))
        XCTAssertNil(rows.first { $0.id == "timeline-usage" })
        let list = try XCTUnwrap(rows.first { $0.id == "tl-rows" }).make()
        XCTAssertNil(find(list) { (_: TokenChip) in true })
    }
}
