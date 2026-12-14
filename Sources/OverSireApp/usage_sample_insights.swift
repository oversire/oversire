import Foundation
import OverSireCore

// ─── Usage sample for Insights ───────────────────────────────────────────────
// Pages of the usage route for the Usage tab of Insights (OVERSIRE-895). The numbers come from the approved board: 31 days,
// 29.8B tokens, 97.3% cache reads, three models, eleven projects, five phases and six accounts. The board dollars scale to tokens.

extension UsageSample {
    private typealias Day = (opus: Double, sonnet: Double, fable: Double)

    /// Nov 14 to Dec 14 in dollars: Opus, Sonnet and Fable.
    private static let boardDays: [Day] = [
        (144, 36, 0), (58, 8, 0), (65, 8, 0), (84, 18, 0), (299, 42, 0), (508, 123, 0), (303, 87, 0), (501, 177, 0), (273, 6, 33), (123, 12, 0),
        (82, 7, 0), (343, 179, 136), (111, 30, 0), (1, 0, 0), (53, 6, 0), (112, 49, 0), (90, 5, 0), (609, 158, 0), (221, 32, 0), (478, 135, 0),
        (325, 88, 0), (188, 21, 0), (439, 87, 0), (356, 11, 0), (395, 28, 0), (267, 27, 0), (692, 58, 6), (708, 125, 0), (372, 47, 0), (565, 168, 0),
        (89, 22, 0),
    ]
    private static let boardTokens = 29_800_000_000.0
    private static var perDollar: Double { boardTokens / boardDays.reduce(0) { $0 + $1.opus + $1.sonnet + $1.fable } }

    private static let phaseWeights: [(String, Double)] = [("plan", 1351), ("specCheck", 704), ("work", 4468), ("orchestration", 4155), ("other", 152)]
    private static let projectWeights: [(String, Double)] = [
        ("trebi", 2768), ("sling", 2025), ("oversire", 1967), ("bigtimer", 1728), ("towertail", 1012), ("btd", 400), ("ocral", 250), ("fritz", 200),
        ("docs", 120), ("infra", 87), ("lab", 70), ("", 200),
    ]
    private static let accountWeights: [(String, Double)] = [
        ("claude:max", 18.2), ("claude:btd", 9.1), ("bedrock:work", 0.6), ("codex:personal", 0.4), ("openrouter:main", 0.2), ("local:models", 0.1),
    ]
    /// The fee of an account over 30 days, as the board shows it. `local:models` has no price.
    private static let accountCost: [String: Double] = ["claude:max": 200, "claude:btd": 150, "bedrock:work": 96, "codex:personal": 20, "openrouter:main": 42]
    static let insightsAccountLabels: [String: String] = [
        "claude:max": "Claude · Max", "claude:btd": "Claude · BTD", "bedrock:work": "Bedrock · Work", "codex:personal": "Codex · Personal",
        "openrouter:main": "OpenRouter", "local:models": "Local models",
    ]
    /// The names of the sample projects, items and epics, as the tracker would give them.
    static let insightsProjectNames: [String: String] = [
        "trebi": "Trebi", "sling": "Sling", "oversire": "OverSire", "bigtimer": "BigTimer", "towertail": "Towertail", "btd": "BTD", "ocral": "Ocral",
        "fritz": "Fritz", "docs": "Docs", "infra": "Infra", "lab": "Lab",
    ]
    static let insightsItemNames: [String: String] = [
        "EPIC-CLOUDALERTS": "Cloud alerts epic", "EPIC-AUTOAPPROVE": "Auto-approve epic", "OVERSIRE-839": "OVERSIRE-839 · App settings",
        "OVERSIRE-838": "OVERSIRE-838 · CLI reporter", "OVERSIRE-859": "OVERSIRE-859 · Hook approver",
    ]

    private static func insightsCounts(_ total: Int) -> TokenCounts {
        let read = Int(Double(total) * 0.973), out = total * 6 / 1000, input = total / 1000
        return TokenCounts(input: input, output: out, cacheRead: read, cacheWrite5m: total - read - out - input)
    }

    private static func cost(_ usd: Double, provisional: Bool = false) -> UsageCost {
        UsageCost(usd: usd, listUsd: usd, provisional: provisional, unpricedTokens: 0)
    }

    private struct Part {
        var key: [String: String]
        var tokens: Int
        var usd: Double?
        var agents: Int?
    }

    static func insights(_ q: UsageQuery, now: Date) -> TokenUsagePage {
        let zone = TimeZone(identifier: q.tz ?? "") ?? .current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let since = q.since ?? now.addingTimeInterval(-30 * 86_400), until = q.until ?? now
        let today = cal.startOfDay(for: now)
        let keyFormat = DateFormatter()
        keyFormat.locale = Locale(identifier: "en_US_POSIX")
        keyFormat.timeZone = zone
        keyFormat.dateFormat = "yyyy-MM-dd"

        // The days of the range with a board entry. The last board day is today.
        var days: [(key: String, day: Day)] = []
        var d = cal.startOfDay(for: since)
        while d < until {
            let back = cal.dateComponents([.day], from: d, to: today).day ?? 0
            if back >= 0, back < boardDays.count { days.append((keyFormat.string(from: d), boardDays[boardDays.count - 1 - back])) }
            d = cal.date(byAdding: .day, value: 1, to: d) ?? until
        }
        // A project or machine filter keeps a share of the numbers.
        var f = 1.0
        if let p = q.project, let w = projectWeights.first(where: { $0.0 == p })?.1 { f = w / projectWeights.reduce(0) { $0 + $1.1 } }
        if q.machine != nil { f *= 0.6 }
        func tokens(_ usd: Double) -> Int { Int(usd * perDollar * f) }

        func spread(_ usd: Double, _ w: [(String, Double)], _ dim: String, _ extra: [String: String] = [:]) -> [Part] {
            let sum = w.reduce(0) { $0 + $1.1 }
            return w.map { Part(key: extra.merging([dim: $0.0]) { a, _ in a }, tokens: tokens(usd * $0.1 / sum), usd: usd * f * $0.1 / sum) }
        }
        let models: [String: String] = ["opus": "claude-opus-5-5", "sonnet": "claude-sonnet-5-5", "fable": "claude-fable-5-2"]
        func byModel(_ x: Day, _ extra: [String: String] = [:]) -> [Part] {
            [("opus", x.opus), ("sonnet", x.sonnet), ("fable", x.fable)].filter { $0.1 > 0 }.map {
                Part(key: extra.merging(["model": models[$0.0]!]) { a, _ in a }, tokens: tokens($0.1), usd: $0.1 * f)
            }
        }
        let usdOf: (Day) -> Double = { $0.opus + $0.sonnet + $0.fable }
        let period = days.reduce(0) { $0 + usdOf($1.day) }

        var parts: [Part] = []
        let by = q.by
        if by.isEmpty {
            parts = [Part(key: [:], tokens: tokens(period), usd: period * f)]
        } else if by.first == .day, by.count == 2 {
            for (key, x) in days {
                switch by[1] {
                case .model: parts += byModel(x, ["day": key])
                case .phase: parts += spread(usdOf(x), phaseWeights, "phase", ["day": key])
                case .project: parts += spread(usdOf(x), projectWeights, "project", ["day": key])
                case .account: parts += spread(usdOf(x), accountWeights, "account", ["day": key])
                default: break
                }
            }
        } else if by == [.model] {
            let sums: [(String, Double)] = [("opus", days.reduce(0.0) { $0 + $1.day.opus }), ("sonnet", days.reduce(0.0) { $0 + $1.day.sonnet }),
                                            ("fable", days.reduce(0.0) { $0 + $1.day.fable })]
            for (name, usd) in sums where usd > 0 { parts.append(Part(key: ["model": models[name]!], tokens: tokens(usd), usd: usd * f)) }
        } else if by == [.phase] {
            parts = spread(period, phaseWeights, "phase")
        } else if by == [.project] {
            parts = spread(period, projectWeights, "project")
            if let p = q.project { parts = parts.filter { $0.key["project"] == p } }
        } else if by == [.account] {
            parts = spread(period, accountWeights, "account")
            if q.project == nil, q.machine == nil {
                for i in parts.indices { parts[i].usd = accountCost[parts[i].key["account"] ?? ""].map { $0 * Double(days.count) / 30 } }
            }
        } else if by == [.scope] {
            parts = [Part(key: ["scope": "main"], tokens: tokens(period * 0.23), usd: nil), Part(key: ["scope": "subagent"], tokens: tokens(period * 0.77), usd: nil)]
        } else if by == [.item] || by == [.epic, .item] || by == [.epic] {
            parts = itemParts(by)
            if by == [.item] { parts = Array(parts.sorted { $0.tokens > $1.tokens }.prefix(q.limit ?? 10)) }
        }

        let model = models["opus"]!
        var groups: [TokenUsageGroup] = []
        for p in parts {
            let provisional = p.key["epic"] == "EPIC-CLOUDALERTS" && p.agents != nil
            // The local models have no price: all their tokens are unpriced.
            let tokens = insightsCounts(p.tokens)
            let c: UsageCost? = p.key["account"] == "local:models"
                ? UsageCost(usd: 0, listUsd: 0, provisional: false, unpricedTokens: tokens.total)
                : p.usd.map { cost($0, provisional: provisional) }
            groups.append(TokenUsageGroup(key: p.key, tokens: tokens, messages: max(1, p.tokens / 60_000), first: since,
                                          last: until.addingTimeInterval(-60), models: [model], agents: p.agents, cost: c))
        }
        let total = groups.reduce(TokenCounts()) { $0.adding($1.tokens) }
        let usd = groups.compactMap { $0.cost?.usd }.reduce(0, +)
        let unpriced = groups.compactMap { $0.cost?.unpricedTokens }.reduce(0, +)
        return TokenUsagePage(since: since, until: until, tz: zone.identifier, by: by.map(\.rawValue),
                              total: TokenUsageTotal(tokens: total, messages: groups.reduce(0) { $0 + $1.messages }, cost: groups.contains { $0.cost != nil } ? UsageCost(usd: usd, listUsd: usd, provisional: false, unpricedTokens: unpriced) : nil),
                              groups: groups, more: false)
    }

    /// The items and epics of the board. Two epics with six items each and three single items.
    private static func itemParts(_ by: [UsageDimension]) -> [Part] {
        struct Epic { let key: String; let total: Int; let own: Double; let usd: Double; let agents: Int; let prefix: String }
        let epics = [Epic(key: "EPIC-CLOUDALERTS", total: 114_700_000, own: 0.52, usd: 50, agents: 10, prefix: "TREBI-7"),
                     Epic(key: "EPIC-AUTOAPPROVE", total: 118_200_000, own: 0.58, usd: 33.68, agents: 8, prefix: "OVERSIRE-80")]
        let singles: [(String, Int, Double)] = [("OVERSIRE-839", 24_700_000, 8.94), ("OVERSIRE-838", 14_800_000, 5.70), ("OVERSIRE-859", 18_900_000, 6.59)]
        var out: [Part] = []
        for e in epics {
            let own = Int(Double(e.total) * e.own), rest = e.total - own
            out.append(Part(key: by == [.epic] ? ["epic": e.key] : by == [.item] ? ["item": e.key] : ["epic": e.key, "item": e.key], tokens: by == [.epic] ? e.total : own,
                            usd: by == [.epic] ? e.usd : e.usd * e.own, agents: by == [.epic] ? e.agents : 2))
            guard by != [.epic] else { continue }
            for i in 1...6 {
                let k = e.prefix + String(i)
                out.append(Part(key: by == [.item] ? ["item": k] : ["epic": e.key, "item": k], tokens: rest / 6, usd: e.usd * (1 - e.own) / 6, agents: 1))
            }
        }
        guard by != [.epic] else { return out }
        for (k, t, u) in singles { out.append(Part(key: by == [.item] ? ["item": k] : ["epic": "", "item": k], tokens: t, usd: u, agents: 1)) }
        return out
    }
}
