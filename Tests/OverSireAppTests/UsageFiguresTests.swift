import OverSireCore
import XCTest
@testable import OverSireApp

final class UsageFiguresTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)
    private let utc = TimeZone(identifier: "UTC")!
    private typealias F = UsageFigures

    private func queries(_ key: String = "K-1", epic: String? = nil, account: String? = nil) -> [UsageQuery] {
        F.itemQueries(key: key, created: nil, account: account, epicKey: epic, now: now, zone: utc)
    }

    /// The figures of the sample item, with or without the epic share.
    private func sample(share: Bool, labels: UsageLabels = UsageLabels()) -> F.ItemUsage {
        UsageSample.epicKeys = ["EPIC-1"]
        let q = queries(epic: share ? "EPIC-1" : nil)
        let pages = q.map { UsageSample.page($0, now: now)! }
        return F.item(key: "K-1", subs: [], byItemPhase: pages[0], bySessionItem: pages[1], bySessionAccount: pages[2],
                      epicShare: share ? (pages[4], UsageSample.members) : nil, labels: labels)
    }

    private func group(_ key: [String: String], _ t: TokenCounts, task: String? = nil, phase: UsagePhase? = nil, models: [String] = ["claude-opus-5-5"]) -> TokenUsageGroup {
        TokenUsageGroup(key: key, tokens: t, messages: 1, first: now, last: now.addingTimeInterval(60), models: models, subagentTask: task, phase: phase)
    }

    private func page(_ groups: [TokenUsageGroup]) -> TokenUsagePage {
        TokenUsagePage(since: now, until: now, tz: "UTC", by: [], total: TokenUsageTotal(tokens: groups.reduce(TokenCounts()) { $0.adding($1.tokens) }, messages: groups.count),
                       groups: groups, more: false)
    }

    func testItemQueries() {
        let q = queries(epic: "EPIC-1", account: "claude:max")
        XCTAssertEqual(q.map { $0.by.map(\.rawValue) }, [["item", "phase"], ["session", "item"], ["session", "account"], ["session", "day"], ["session", "account"]])
        XCTAssertEqual(q.prefix(4).map(\.item), ["K-1", "K-1", "K-1", "K-1"])
        XCTAssertTrue(q.prefix(4).allSatisfy(\.tree))
        XCTAssertEqual(q[3].limit, 1000, "the active days of each agent")
        XCTAssertEqual(q[4].item, "EPIC-1")
        XCTAssertFalse(q[4].tree)
        XCTAssertTrue(q.allSatisfy { $0.account == "claude:max" })
        XCTAssertEqual(queries(), F.itemQueries(key: "K-1", created: nil, account: nil, epicKey: nil, now: now.addingTimeInterval(600), zone: utc),
                       "the same all day")
        XCTAssertEqual(queries().count, 4)
    }

    func testActivity() {
        UsageSample.gap = true
        defer { UsageSample.gap = false }
        let q = queries()
        let p = q.map { UsageSample.page($0, now: now)! }
        let f = F.item(key: "K-1", subs: [], byItemPhase: p[0], bySessionItem: p[1], bySessionAccount: p[2])
        let main = try! XCTUnwrap(f.agents.first { $0.phase == .orchestration && $0.first < now.addingTimeInterval(-10 * 86_400) })
        let active = F.activity(f.agents, page: p[3])
        XCTAssertEqual(active.count, f.agents.count + 1, "the main session that works on both sides has two stretches")
        XCTAssertFalse(active.contains(DateInterval(start: main.first, end: main.last)), "not the bar of the main session")
        var more = p[3]
        more.more = true
        XCTAssertEqual(F.activity(f.agents, page: more).count, f.agents.count, "a cut page gives the bars")
        XCTAssertEqual(F.activity(f.agents, page: nil), f.agents.map { DateInterval(start: $0.first, end: $0.last) })
        let other = f.agents.filter { $0.subagent != nil }
        XCTAssertEqual(F.activity(other, page: page([])), other.map { DateInterval(start: $0.first, end: $0.last) }, "an agent with no day group gives its bar")
    }

    func testItemTiles() {
        let t = sample(share: true).tiles
        XCTAssertEqual(UsageFormat.tokens(t.tokens), "18.9M")
        XCTAssertEqual(UsageFormat.tokens(t.cacheRead), "18.0M")
        XCTAssertEqual(t.cacheReadShare, "95%")
        XCTAssertEqual(t.cacheWrite, 747_574)
        XCTAssertEqual(t.output, 123_349)
        XCTAssertEqual(t.freshInput, 224)
    }

    func testWithoutShareTheTilesHoldTheItemOnly() {
        let f = sample(share: false)
        XCTAssertEqual(f.tiles.tokens, 108 + 90_560 + 8_819_201 + 619_446)
        XCTAssertEqual(f.agents.count, 1)
        XCTAssertNil(f.agents[0].share)
    }

    func testPhaseOrderKeepsZero() {
        let f = sample(share: true)
        XCTAssertEqual(f.phases.map(\.phase), [.plan, .specCheck, .work, .review, .orchestration, .other])
        XCTAssertEqual(f.phases[3].tokens, 0)
        XCTAssertGreaterThan(f.phases[2].tokens, 9_000_000)
        XCTAssertEqual(f.phases.reduce(0) { $0 + $1.tokens }, f.tiles.tokens)
    }

    func testAgentRowsJoinAccounts() {
        let key = ["session": "s1", "subagent": "a1"]
        let big = TokenCounts(input: 1, cacheRead: 900), small = TokenCounts(input: 1, cacheRead: 100)
        let rows = F.agentRows([group(key.merging(["item": "K-1"]) { $1 }, big.adding(small), task: "Work", phase: .work)],
                               accounts: ["usage-agent:s1:a1": ["claude:max": 902, "unknown": 102]], labels: UsageLabels())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].accounts, ["claude:max", "unknown"])
        XCTAssertEqual(rows[0].id, "usage-agent:s1:a1")
    }

    func testTwoItemsOfOneAgentGiveOneRow() {
        let g1 = group(["session": "s1", "subagent": "", "item": "K-1"], TokenCounts(input: 5), phase: .work)
        let g2 = group(["session": "s1", "subagent": "", "item": "K-2"], TokenCounts(input: 7), phase: .work)
        let rows = F.agentRows([g1, g2], labels: UsageLabels())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].tokens.input, 12)
        XCTAssertEqual(rows[0].messages, 2)
        XCTAssertEqual(rows[0].item, "K-2", "the item with the most tokens")
    }

    func testAgentTitles() {
        let f = sample(share: false)
        XCTAssertEqual(f.agents[0].title, "Implement OVERSIRE-859 hook approver")
        XCTAssertEqual(f.agents[0].detail, "subagent af6f1dd · session aaf2f955")
        XCTAssertEqual(f.agents[0].type, "general-purpose")
        let main = F.agentRows([group(["session": "aaf2f955-4c1e", "subagent": ""], TokenCounts(input: 1))], labels: UsageLabels())
        XCTAssertEqual(main[0].title, "Main session aaf2f955")
        XCTAssertEqual(main[0].type, "main")
    }

    func testParentSplit() {
        let subs = [(key: "K-2", title: "Contract"), (key: "K-3", title: "Capture")]
        let a = page([group(["item": "K-1", "phase": "plan"], TokenCounts(input: 100)), group(["item": "K-2", "phase": "work"], TokenCounts(input: 300)),
                      group(["item": "K-2", "phase": "review"], TokenCounts(input: 50), models: ["gpt-5.3-codex"])])
        let rows = F.splitRows(key: "K-1", subs: subs, page: a, ownTitle: "This item (own work)", labels: UsageLabels())
        XCTAssertEqual(rows.map(\.key), ["K-1", "K-2", "K-3"])
        XCTAssertEqual(rows.map(\.own), [true, false, false])
        XCTAssertEqual(rows[0].title, "This item (own work)")
        XCTAssertEqual(rows[1].tokens, 350)
        XCTAssertEqual(rows[1].phases, [.work: 300, .review: 50])
        XCTAssertEqual(rows[1].models, ["claude-opus-5-5", "gpt-5.3-codex"])
        XCTAssertEqual(rows[2].tokens, 0)
        let none = F.item(key: "K-1", subs: [], byItemPhase: a, bySessionItem: page([]), bySessionAccount: page([]))
        XCTAssertTrue(none.split.isEmpty, "no sub-items, no split")
    }

    func testParentSampleSplit() {
        let subs = JourneySample.subs.enumerated().map { (key: $0.element, title: JourneySample.titles[$0.offset]) }
        let q = F.itemQueries(key: JourneySample.key, created: nil, account: nil, epicKey: nil, now: now, zone: utc)
        let p = q.map { UsageSample.page($0, now: now)! }
        let f = F.item(key: JourneySample.key, subs: subs, byItemPhase: p[0], bySessionItem: p[1], bySessionAccount: p[2])
        XCTAssertEqual(f.split.map(\.key), [JourneySample.key] + JourneySample.subs)
        XCTAssertEqual(f.split.reduce(0) { $0 + $1.tokens }, f.tiles.tokens)
        XCTAssertEqual(f.accounts.sorted(), ["claude:max", "codex:personal"])
    }

    func testEpicShare() {
        let f = sample(share: true)
        let shared = f.agents.filter { $0.share != nil }
        XCTAssertEqual(shared.count, 3)
        XCTAssertEqual(shared.map(\.share?.text), ["⅙", "⅙", "⅙"])
        XCTAssertEqual(shared.map(\.messages).sorted(), [92, 115, 343])
        XCTAssertEqual(shared.first { $0.phase == .plan }?.tokens.input, 31)
        XCTAssertEqual(shared.first { $0.phase == .orchestration }?.tokens.cacheRead, 3_293_605)
        XCTAssertEqual(shared.first { $0.phase == .plan }?.detail, "epic agent · ⅙ share")
        XCTAssertTrue(shared.allSatisfy { $0.id.hasSuffix(":share") }, "no id clash with the same session on the item")
        XCTAssertEqual(Set(f.agents.map(\.id)).count, f.agents.count)
        XCTAssertEqual(F.Fraction(part: 1, of: 7).text, "1/7")
        XCTAssertEqual(shared.first?.accounts, ["claude:max"])
        XCTAssertFalse(sample(share: false).agents.contains { $0.share != nil })
    }

    func testAccountLabel() {
        let plain = UsageLabels()
        XCTAssertEqual(plain.account(nil), "Unknown account")
        XCTAssertEqual(plain.account(""), "Unknown account")
        XCTAssertEqual(plain.account("unknown"), "Unknown account")
        XCTAssertEqual(plain.account("claude:max"), "claude:max")
        let named = UsageLabels(accountLabel: { $0 == "claude:max" ? "Claude · Max" : nil })
        XCTAssertEqual(named.account("claude:max"), "Claude · Max")
        XCTAssertEqual(named.account("codex:x"), "codex:x")
        XCTAssertEqual(named.account("unknown"), "Unknown account")
    }

    private func costFixture(_ name: String = "with-cost", file: String = #filePath) throws -> TokenUsagePage {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("Contract/fixtures/token-usage-page/\(name).json")))
    }

    func testCostFromGroup() throws {
        let p = try costFixture()
        let labels = UsageLabels()
        let byAccount = Dictionary(uniqueKeysWithValues: p.groups.map { ($0.key["account"] ?? "", labels.cost($0)) })
        XCTAssertEqual(byAccount["claude:personal"], .provisional(2.256273))
        XCTAssertEqual(byAccount["codex:personal"], .provisional(20))
        XCTAssertEqual(byAccount["claude:zai"], .priced(5.83488))
        XCTAssertEqual(byAccount[""], .notPriced)
        XCTAssertEqual(labels.totalCost(p), .partlyPriced(28.091153))
        XCTAssertEqual(UsageFormat.cost(byAccount["claude:personal"]!), "≈ $2.26")
        XCTAssertEqual(UsageFormat.costNote(labels.totalCost(p)), "part not priced")
    }

    func testCostObjectCases() {
        func view(_ c: UsageCost?, _ tokens: Int = 100) -> UsageCostView { UsageCostView(c, tokens: tokens) }
        XCTAssertEqual(view(nil), .absent)
        XCTAssertEqual(view(UsageCost(usd: 1, listUsd: 2, provisional: false, unpricedTokens: 0)), .priced(1))
        XCTAssertEqual(view(UsageCost(usd: 1, listUsd: 2, provisional: true, unpricedTokens: 0)), .provisional(1))
        XCTAssertEqual(view(UsageCost(usd: 0, listUsd: 0, provisional: false, unpricedTokens: 100)), .notPriced)
        XCTAssertEqual(view(UsageCost(usd: 1, listUsd: 2, provisional: false, unpricedTokens: 40)), .partlyPriced(1))
        XCTAssertEqual(view(UsageCost(usd: 1, listUsd: 2, provisional: true, unpricedTokens: 40)), .partlyPriced(1), "the missing part shows first")
        XCTAssertEqual(view(UsageCost(usd: 0, listUsd: 0, provisional: false, unpricedTokens: 0), 0), .priced(0))
    }

    func testOldHomeNoCost() {
        UsageSample.costed = false
        let f = sample(share: true)
        XCTAssertFalse(f.hasCost)
        XCTAssertEqual(f.tiles.cost, .absent)
        XCTAssertTrue(f.agents.allSatisfy { $0.cost == .absent })
        XCTAssertTrue(f.phases.allSatisfy { $0.cost == .absent })
    }

    func testSampleCostThroughTheClosures() {
        UsageSample.costed = true
        defer { UsageSample.costed = false }
        let f = sample(share: false)
        XCTAssertTrue(f.hasCost)
        XCTAssertEqual(f.tiles.cost, .provisional(3.34))
        XCTAssertEqual(f.agents[0].cost, .provisional(3.34))
        XCTAssertEqual(f.phases[2].cost, .provisional(3.34))
        XCTAssertEqual(f.phases[0].cost, .absent, "a phase with no group has no cost")
    }

    func testQueriesAskForCost() {
        XCTAssertTrue(queries(epic: "EPIC-1").allSatisfy(\.cost))
        let e = F.epicQueries(eventKey: "EPIC-1", start: nil, now: now, zone: utc)
        XCTAssertTrue(e.items.cost && e.sessions.cost)
    }

    func testDefinedLabel() {
        let max = AgentAccountDef(id: "claude:max", label: "Claude · Max", harness: "claude", provider: .anthropic, login: .subscription)
        let btd = AgentAccountDef(id: "claude:btd", harness: "claude", provider: .anthropic, login: .subscription)
        let seen = AgentAccount(id: "claude:abc123", harness: "claude", login: .subscription, origins: [], machines: [], level: .ok, readAt: now, source: .probe,
                                defined: "claude:max")
        let free = AgentAccount(id: "claude:zzz999", harness: "claude", login: .subscription, origins: [], machines: [], level: .ok, readAt: now, source: .probe)
        let source = AccountLabelSource(defined: { [max, btd] }, observed: { [seen, free] })
        let labels = UsageLabels.live(source)
        XCTAssertEqual(labels.account("claude:max"), "Claude · Max")
        XCTAssertEqual(labels.account("claude:btd"), "Claude · Btd", "no label gives the harness and the name")
        XCTAssertEqual(labels.account("claude:abc123"), "Claude · Max", "an observed id that home links to a defined account")
        XCTAssertEqual(labels.account("claude:zzz999"), "claude:zzz999", "an observed id with no defined account shows the id")
        XCTAssertEqual(labels.account("codex:none"), "codex:none")
        XCTAssertEqual(labels.account("unknown"), "Unknown account")
        XCTAssertEqual(labels.account(nil), "Unknown account")
    }

    func testLabelSignatureFollowsLabels() {
        var label: String? = "Claude · Max"
        let source = AccountLabelSource(defined: { [AgentAccountDef(id: "claude:max", label: label, harness: "claude", provider: .anthropic, login: .subscription)] })
        let before = source.signature
        XCTAssertEqual(source.signature, before)
        label = "Claude · Max 20x"
        XCTAssertNotEqual(source.signature, before)
    }

    func testCostAbsentHidesCost() {
        XCTAssertFalse(sample(share: true).hasCost)
        XCTAssertEqual(sample(share: true).tiles.cost, .absent)
    }

    func testCostCases() {
        let labels = UsageLabels(cost: { g in (g.phase ?? UsagePhase(rawValue: g.key["phase"] ?? "")) == .work ? .priced(3.34) : .absent }, totalCost: { _ in .priced(3.34) })
        let f = sample(share: false, labels: labels)
        XCTAssertTrue(f.hasCost)
        XCTAssertEqual(f.tiles.cost, .priced(3.34))
        XCTAssertEqual(f.agents[0].cost, .priced(3.34))
        XCTAssertEqual(f.phases[2].cost, .priced(3.34))

        XCTAssertEqual(UsageFormat.cost(.priced(6.59)), "$6.59")
        XCTAssertEqual(UsageFormat.cost(.provisional(50)), "≈ $50")
        XCTAssertEqual(UsageFormat.cost(.notPriced), "not priced")
        XCTAssertEqual(UsageFormat.cost(.partlyPriced(6.59)), "$6.59")
        XCTAssertEqual(UsageFormat.costNote(.partlyPriced(6.59)), "part not priced")
        XCTAssertNil(UsageFormat.costNote(.priced(1)))
        XCTAssertNil(UsageFormat.cost(.absent))
        XCTAssertEqual(UsageCostView.priced(1).adding(.notPriced), .partlyPriced(1))
        XCTAssertEqual(UsageCostView.priced(1).adding(.provisional(2)), .provisional(3))
        XCTAssertEqual(UsageCostView.absent.adding(.priced(2)), .priced(2))
        XCTAssertEqual(UsageCostView.priced(6).scaled(1.0 / 6), .priced(1))
    }

    func testSinceRule() {
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        var c = Calendar(identifier: .gregorian)
        c.timeZone = berlin
        let created = c.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 15))!
        let want = c.date(from: DateComponents(year: 2026, month: 12, day: 9))!
        XCTAssertEqual(F.since(created, now: now, zone: berlin), want)
        XCTAssertEqual(F.since(nil, now: now, zone: berlin), now.addingTimeInterval(-365 * 86_400))
    }
}
