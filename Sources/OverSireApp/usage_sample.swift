import Foundation
import OverSireCore

// ─── Usage sample ────────────────────────────────────────────────────────────
// Pages of the usage route for `--uishots` and the tests. The numbers come from the approved board:
// the work subagent of OVERSIRE-859 and the three epic agents (Plan, Spec check, main session).
// A parent sample uses the keys of `JourneySample`.

enum UsageSample {
    struct Agent {
        let session: String
        let subagent: String?
        let task: String?
        let type: String?
        let phase: UsagePhase
        var item: String
        let account: String
        let model: String
        let messages: Int
        let tokens: TokenCounts
        let from: Date
        let to: Date
        /// The estimated cost of the board. Nil: the sample computes it from the list price.
        var usd: Double? = nil
    }

    static let session = "aaf2f955-4c1e-4b7a-9d0e-2f6a8c1b7e30"
    static let claudeMax = "claude:max"
    static let codex = "codex:personal"
    /// The members of the sample epic. The epic agents are the sum of all members: a share is 1 of this count.
    nonisolated(unsafe) static var members = 6
    /// The parent item of the sample and its sub-items. A shot sets them to real items.
    nonisolated(unsafe) static var parent: (key: String, subs: [String]) = (JourneySample.key, JourneySample.subs)
    /// The event keys that count as the sample epic.
    nonisolated(unsafe) static var epicKeys: Set<String> = []

    static let labels: [String: String] = [claudeMax: "Claude · Max", codex: "Codex · Personal"]
    /// The defined accounts for a label table, as the accounts of home give them. The label source of a shot reads them.
    static func defined(_ labels: [String: String]) -> [AgentAccountDef] {
        labels.sorted { $0.key < $1.key }.map { id, label in
            let harness = id.split(separator: ":").first.map(String.init) ?? id
            return AgentAccountDef(id: id, label: label, harness: harness, provider: harness == "codex" ? .openai : .anthropic, login: .subscription)
        }
    }

    /// True: the pages carry the `cost` object, as a home with prices does.
    nonisolated(unsafe) static var costed = false

    private static func day(_ ago: Int, _ h: Int, _ m: Int, _ now: Date) -> Date { JourneySample.day(ago, h, m, now) }

    /// The work subagent of the brief: 52 messages, 9.5M tokens.
    static func work(item: String, now: Date) -> Agent {
        Agent(session: session, subagent: "af6f1dd3a9b2c4e8", task: "Implement OVERSIRE-859 hook approver", type: "general-purpose", phase: .work,
              item: item, account: claudeMax, model: "claude-sonnet-5-5", messages: 52,
              tokens: TokenCounts(input: 108, output: 90_560, cacheRead: 8_819_201, cacheWrite5m: 500_000, cacheWrite1h: 119_446),
              from: day(1, 20, 37, now), to: day(0, 0, 35, now), usd: 3.34)
    }

    /// The epic agents, for all members together. The base numbers are for 6 members. Each count is a multiple of 6.
    static func epicAgents(key: String, now: Date, members count: Int? = nil) -> [Agent] {
        let members = count ?? Self.members
        func scale(_ t: TokenCounts) -> TokenCounts {
            let k = members
            return TokenCounts(input: t.input / 6 * k, output: t.output / 6 * k, cacheRead: t.cacheRead / 6 * k, cacheWrite5m: t.cacheWrite5m / 6 * k,
                               cacheWrite1h: t.cacheWrite1h / 6 * k, reasoning: t.reasoning / 6 * k)
        }
        func a(_ sub: String?, _ task: String?, _ type: String?, _ phase: UsagePhase, _ n: Int, _ t: TokenCounts, _ from: Date, _ to: Date, _ usd: Double) -> Agent {
            Agent(session: session, subagent: sub, task: task, type: type, phase: phase, item: key, account: claudeMax, model: "claude-opus-5-5",
                  messages: n / 6 * members, tokens: scale(t), from: from, to: to, usd: usd * Double(members) / 6)
        }
        return [
            a(nil, nil, nil, .orchestration, 2058, TokenCounts(input: 282, output: 49_902, cacheRead: 19_761_630, cacheWrite5m: 237_378),
              day(1, 19, 40, now), day(0, 0, 35, now), 6.85),
            a("b3a1e07c5d92f468", "Plan auto-approve epic specs", "Plan", .plan, 552,
              TokenCounts(input: 186, output: 88_704, cacheRead: 16_582_674, cacheWrite5m: 274_380), day(1, 19, 48, now), day(1, 20, 2, now), 6.46),
            a("c7d2a95e1f03b684", "Check specs against code", "general-purpose", .specCheck, 690,
              TokenCounts(input: 228, output: 58_128, cacheRead: 18_715_044, cacheWrite5m: 257_010), day(1, 20, 3, now), day(1, 20, 13, now), 6.19),
        ]
    }

    static func counts(_ total: Int) -> TokenCounts {
        TokenCounts(input: total / 80_000, output: total / 200, cacheRead: total * 9 / 10, cacheWrite5m: total / 25, cacheWrite1h: total / 100)
    }

    /// The `tokens` object of an event payload.
    static func json(_ t: TokenCounts) -> JSONValue {
        .object(["input": .int(t.input), "output": .int(t.output), "cacheRead": .int(t.cacheRead), "cacheWrite5m": .int(t.cacheWrite5m),
                 "cacheWrite1h": .int(t.cacheWrite1h), "reasoning": .int(t.reasoning)])
    }

    /// The main session of each item of the parent sample. `JourneySample` uses the same ids.
    static let parentSessions = ["sp": "5f1c2a77", "sa": "3e9d1b40", "sb": "7c20a5f1", "sc": "b81f6e92", "sd": "d4a07c35"]

    /// OVERSIRE-377 and its sub-items.
    static func parentAgents(now: Date, key: String = parent.key, subs: [String] = parent.subs) -> [Agent] {
        func sub(_ i: Int) -> String { subs.isEmpty ? key : subs[i % subs.count] }
        func session(_ item: String) -> String {
            let i = subs.firstIndex(of: item)
            return parentSessions[i.map { ["sa", "sb", "sc", "sd"][$0 % 4] } ?? "sp"] ?? "sp"
        }
        func a(_ item: String, _ sub: String, _ task: String, _ phase: UsagePhase, _ model: String, _ account: String, _ total: Int, _ msgs: Int,
               _ from: Date, _ to: Date, type: String = "general-purpose") -> Agent {
            Agent(session: session(item), subagent: sub, task: task, type: type, phase: phase, item: item,
                  account: account, model: model, messages: msgs, tokens: counts(total), from: from, to: to)
        }
        return [
            a(key, "a1b2c3d4e5f60718", "Plan the events table", .plan, "claude-opus-5-5", claudeMax, 1_200_000, 64, day(5, 8, 40, now), day(5, 9, 25, now), type: "Plan"),
            a(key, "9a8b7c6d5e4f3021", "Check the plan against the code", .specCheck, "claude-opus-5-5", claudeMax, 1_400_000, 48, day(5, 9, 30, now), day(5, 9, 50, now)),
            a(sub(0), "b2c3d4e5f6071829", "Write the contract and fixtures", .work, "claude-sonnet-5-5", claudeMax, 3_800_000, 41, day(5, 9, 30, now), day(5, 11, 10, now)),
            a(sub(1), "c3d4e5f607182930", "Add the events table to the daemon", .work, "claude-sonnet-5-5", claudeMax, 5_600_000, 58, day(4, 9, 40, now), day(4, 10, 40, now)),
            a(sub(1), "d4e5f60718293041", "Review the events table", .review, "claude-opus-5-5", claudeMax, 900_000, 19, day(4, 10, 45, now), day(4, 12, 0, now)),
            a(sub(2), "e5f6071829304152", "Capture rows from the hooks", .work, "gpt-5.3-codex", codex, 7_200_000, 73, day(4, 15, 0, now), day(3, 12, 30, now)),
            a(sub(2), "f1e2d3c4b5a69788", "Find the callers", .work, "claude-sonnet-5-5", claudeMax, 2_300_000, 36, day(3, 10, 5, now), day(3, 10, 40, now), type: "Explore"),
            a(sub(3), "f607182930415263", "Watch the git reflogs", .work, "claude-sonnet-5-5", claudeMax, 2_100_000, 27, day(5, 10, 0, now), day(5, 12, 0, now)),
        ]
    }

    /// The members of the sample epic of the epic tab, in order. A shot sets them to real items.
    nonisolated(unsafe) static var epicMembers: [String] = []
    /// The tokens of the work agent of each member. The 6 values are the auto-approve epic. 0: an item with no agent. A member after the sixth has no agent.
    static let memberTokens = [5_330_000, 0, 9_810_000, 9_520_000, 9_320_000, 28_240_000]

    /// Counts that add up to `total`.
    private static func exact(_ total: Int) -> TokenCounts {
        let input = total / 80_000, output = total / 200, w5 = total / 25, w1 = total / 100
        return TokenCounts(input: input, output: output, cacheRead: total - input - output - w5 - w1, cacheWrite5m: w5, cacheWrite1h: w1)
    }

    /// The epic agents (56.0M tokens for 6 members) and one work agent for each member with tokens.
    static func epicPool(eventKey: String, members: [String], now: Date) -> [Agent] {
        var pool = epicAgents(key: eventKey, now: now, members: 6)
        for (i, key) in members.enumerated() {
            let total = i < memberTokens.count ? memberTokens[i] : 0
            guard total > 0 else { continue }
            // A cost shot has one item on the Codex account, which has no price.
            let unpriced = costed && i == 4
            pool.append(Agent(session: session, subagent: String(format: "%016x", 0xa1b2_c3d4 + i * 7919), task: "Implement \(key)", type: "general-purpose",
                              phase: .work, item: key, account: unpriced ? codex : claudeMax, model: unpriced ? "gpt-5.3-codex" : "claude-sonnet-5-5",
                              messages: total / 180_000, tokens: exact(total),
                              from: day(1, 20 + i % 3, 10 * i % 60, now), to: day(0, i % 2, 35, now)))
        }
        return pool
    }

    /// The page of a query of the epic tab, or nil for a query with no epic.
    static func epic(_ q: UsageQuery, now: Date) -> TokenUsagePage? {
        guard let key = q.epic else { return nil }
        return page(q, pool: epicPool(eventKey: key, members: epicMembers, now: now), now: now)
    }

    /// The page of a query of the item tab, or nil for a query that the sample does not know.
    static func page(_ q: UsageQuery, now: Date) -> TokenUsagePage? {
        guard let key = q.item?.uppercased() else { return nil }
        let pool: [Agent]
        if epicKeys.contains(key) { pool = epicAgents(key: key, now: now) }
        else if key == parent.key.uppercased(), q.tree { pool = parentAgents(now: now) }
        else { pool = [work(item: key, now: now)] }
        return page(q, pool: pool, now: now)
    }

    static func page(_ q: UsageQuery, pool: [Agent], now: Date) -> TokenUsagePage {
        let agents = pool.filter { q.account == nil || $0.account == q.account }
        struct Acc {
            var key: [String: String]
            var tokens = TokenCounts()
            var messages = 0
            var first = Date.distantFuture, last = Date.distantPast
            var models: [String] = []
            var who = Set<String>()
            var type: String?, task: String?, phase: UsagePhase?
            var cost = Cost()
        }
        var by: [String: Acc] = [:]
        var order: [String] = []
        for a in agents {
            var key: [String: String] = [:]
            for d in q.by {
                switch d {
                case .session: key["session"] = a.session; key["subagent"] = a.subagent ?? ""
                case .item: key["item"] = a.item
                case .phase: key["phase"] = a.phase.rawValue
                case .account: key["account"] = a.account
                default: break
                }
            }
            let id = key.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
            if by[id] == nil { by[id] = Acc(key: key); order.append(id) }
            by[id]!.tokens = by[id]!.tokens.adding(a.tokens)
            by[id]!.messages += a.messages
            by[id]!.first = min(by[id]!.first, a.from)
            by[id]!.last = max(by[id]!.last, a.to)
            if !by[id]!.models.contains(a.model) { by[id]!.models.append(a.model) }
            by[id]!.who.insert(a.session + (a.subagent ?? ""))
            by[id]!.cost.add(a)
            if q.by.contains(.session) { by[id]!.type = a.type; by[id]!.task = a.task; by[id]!.phase = a.phase }
        }
        let groups = order.compactMap { by[$0] }.map { a in
            TokenUsageGroup(key: a.key, tokens: a.tokens, messages: a.messages, first: a.first, last: a.last, models: a.models, agents: a.who.count,
                            subagentType: a.type, subagentTask: a.task, phase: a.phase, cost: costed ? a.cost.object : nil)
        }
        let total = agents.reduce(TokenCounts()) { $0.adding($1.tokens) }
        var all = Cost()
        agents.forEach { all.add($0) }
        var by2 = q.by.map(\.rawValue)
        if q.by.contains(.session) { by2.insert("subagent", at: by2.firstIndex(of: "session").map { $0 + 1 } ?? by2.count) }
        return TokenUsagePage(since: q.since ?? now.addingTimeInterval(-30 * 86_400), until: q.until ?? now, tz: q.tz ?? "UTC", by: by2,
                              total: TokenUsageTotal(tokens: total, messages: agents.reduce(0) { $0 + $1.messages }, cost: costed ? all.object : nil),
                              groups: groups, more: false)
    }

    /// The cost of a group, as home would sum it. A subscription (claude) is provisional: its period has not ended. The Codex account has no price.
    private struct Cost {
        var usd = 0.0, list = 0.0
        var unpriced = 0
        var provisional = false
        var models: [String] = []

        /// USD for each 1M tokens: input, output, cache read, cache write 5m, cache write 1h.
        private static func rates(_ model: String) -> [Double] { model.contains("opus") ? [5, 25, 0.5, 6.25, 10] : [3, 15, 0.3, 3.75, 6] }

        mutating func add(_ a: Agent) {
            if a.account == UsageSample.codex {
                unpriced += a.tokens.total
                if !models.contains(a.model) { models.append(a.model) }
                return
            }
            let r = Self.rates(a.model), t = a.tokens
            let l = (Double(t.input) * r[0] + Double(t.output) * r[1] + Double(t.cacheRead) * r[2] + Double(t.cacheWrite5m) * r[3] + Double(t.cacheWrite1h) * r[4]) / 1e6
            list += l
            usd += a.usd ?? l * 0.507
            provisional = true
        }

        var object: UsageCost {
            UsageCost(usd: usd, listUsd: list, provisional: provisional, unpricedTokens: unpriced, unpricedModels: models.isEmpty ? nil : models)
        }
    }

    /// An empty page for a query.
    static func empty(_ q: UsageQuery, now: Date) -> TokenUsagePage { page(q, pool: [], now: now) }
}
