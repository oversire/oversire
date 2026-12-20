import Foundation

// ─── Agent limits board ──────────────────────────────────────────────────────
// The rules and texts of the Limits tab. Home computes the levels; the board computes only the texts
// and whether an acknowledge still holds (Decision 5).

extension AgentLimitLevel {
    /// The shape of the level. Color is never the only signal.
    public var mark: String {
        switch self {
        case .ok: "●"
        case .warn: "▲"
        case .high: "◆"
        case .reached: "■"
        case .unknown: "–"
        }
    }

    public var word: String {
        switch self {
        case .ok: "OK"
        case .warn: "Warn"
        case .high: "High"
        case .reached: "Reached"
        case .unknown: "n/a"
        }
    }

    /// Warn or higher.
    public var alerts: Bool { rank >= AgentLimitLevel.warn.rank }
}

extension AgentLimitWindow {
    /// "5 h", "Week", "Week Opus", "90 min".
    public var title: String {
        let base: String
        switch key {
        case .fiveHour: base = "5 h"
        case .daily: base = "Day"
        case .weekly: base = "Week"
        case .monthly: base = "Month"
        case .custom: base = "\(minutes) min"
        default: base = scope == nil ? key.rawValue : ""
        }
        guard let scope, !scope.isEmpty else { return base }
        let s = scope.prefix(1).uppercased() + scope.dropFirst()
        return base.isEmpty ? s : base + " " + s
    }
}

public struct AgentLimitsBoard: Hashable, Sendable {
    public enum CardState: Hashable, Sendable {
        /// No window is at Warn or higher.
        case quiet
        /// A window is at Warn or higher and no acknowledge holds for it.
        case open
        /// Each window at Warn or higher has an acknowledge.
        case acknowledged
    }

    public struct WindowRow: Hashable, Sendable, Identifiable {
        /// The window ref.
        public let id: String
        public let title: String
        public let level: AgentLimitLevel
        public let fraction: Double
        /// "82% ▲", "< 25%".
        public let percentText: String
        public let below: Bool
        public let resetText: String
        public let fullText: String?
        public let open: Bool

        /// The reset with no "resets" word, for a narrow column: "in 1 h 12 m", "Wed 19:01".
        public var resetShort: String { resetText.hasPrefix("resets ") ? String(resetText.dropFirst(7)) : resetText }
    }

    public struct SessionChip: Hashable, Sendable, Identifiable {
        public let id: String
        /// "OVERSIRE-829 · mini".
        public let label: String
        public let machine: MachineName
        public let state: DaemonSession.State
        /// "OVERSIRE-829 on mini, needs input".
        public let voice: String
    }

    public struct Card: Hashable, Sendable, Identifiable {
        public let id: AgentAccountID
        public let harness: String
        public let plan: String?
        public let meta: String
        public let metaHelp: String
        public let level: AgentLimitLevel
        public let state: CardState
        /// The highest level of the open windows. Nil when the card is not open.
        public let openLevel: AgentLimitLevel?
        public let windows: [WindowRow]
        public let sessions: [SessionChip]
        public let note: String?
        /// One sentence in words, with no glyphs, for VoiceOver.
        public let voice: String
    }

    public let cards: [Card]
    /// The harness titles of the accounts that read no limits.
    public let noLimits: [String]
    public let home: MachineName?
    /// The newest read of an account.
    public let readAt: Date?
    public let levels: AgentLimitLevels

    /// The ref of the window for a vendor refusal with no window at Warn or higher.
    public static let rejectedRef = "rejected"

    public static let empty = AgentLimitsBoard(cards: [], noLimits: [], home: nil, readAt: nil, levels: .defaults)

    private init(cards: [Card], noLimits: [String], home: MachineName?, readAt: Date?, levels: AgentLimitLevels) {
        self.cards = cards
        self.noLimits = noLimits
        self.home = home
        self.readAt = readAt
        self.levels = levels
    }

    public init(page: AgentAccountsPage, sessions: [DaemonSession], now: Date, calendar: Calendar = .current, locale: Locale = .current) {
        var titles: [String] = []
        for a in page.accounts where a.error?.code == .unsupported {
            let t = Self.harnessTitle(a.harness)
            if !titles.contains(t) { titles.append(t) }
        }
        let cards = page.accounts.filter { $0.error?.code != .unsupported }.map {
            Self.card($0, acks: page.acks, sessions: sessions, now: now, calendar: calendar, locale: locale)
        }
        self.cards = cards.sorted {
            if $0.level.rank != $1.level.rank { return $0.level.rank > $1.level.rank }
            if $0.harness != $1.harness { return $0.harness < $1.harness }
            return $0.id.rawValue < $1.id.rawValue
        }
        noLimits = titles
        home = page.home
        readAt = page.accounts.map(\.readAt).max()
        levels = page.levels
    }

    // MARK: Marks

    public var worstOpen: AgentLimitLevel? { cards.compactMap(\.openLevel).max { $0.rank < $1.rank } }

    /// The mark of the menu bar light: only High or Reached.
    public var lightMark: AgentLimitLevel? {
        guard let w = worstOpen, w.rank >= AgentLimitLevel.high.rank else { return nil }
        return w
    }

    /// "Codex week high", for the label of the menu bar light.
    public var lightText: String? {
        guard let mark = lightMark, let card = cards.first(where: { $0.openLevel == mark }),
              let row = card.windows.first(where: { $0.open && $0.level == mark }) else { return nil }
        return "\(card.harness) \(row.title.lowercased()) \(mark.word.lowercased())"
    }

    public var tabLabel: String { worstOpen.map { "Limits \($0.mark)" } ?? "Limits" }

    /// The tab of the small popover: a mark only at High or Reached, as the menu bar light.
    public var smallTabLabel: String { lightMark.map { "Limits \($0.mark)" } ?? "Limits" }

    /// The cards with no window. The small popover lists them in one line.
    public var noNumbers: [Card] { cards.filter { $0.windows.isEmpty } }

    /// "No numbers: Codex (login on mbp) · Claude (token shared/claude-btd)".
    public var noNumbersText: String? {
        let c = noNumbers
        guard !c.isEmpty else { return nil }
        return "No numbers: " + c.map { "\($0.harness) (\($0.meta))" }.joined(separator: " · ")
    }

    public var tabHelp: String {
        let open = cards.filter { $0.openLevel != nil }
        switch open.count {
        case 0: return "Limits"
        case 1:
            switch open[0].openLevel {
            case .reached?: return "Limits, one account is at its limit"
            case .high?: return "Limits, one account is high"
            default: return "Limits, one account is at warn"
            }
        default: return "Limits, \(open.count) accounts are at warn or higher"
        }
    }

    /// "Gemini reads no limits.", "Gemini, OpenCode and Cursor read no limits."
    public var noLimitsText: String? {
        switch noLimits.count {
        case 0: return nil
        case 1: return "\(noLimits[0]) reads no limits."
        default: return noLimits.dropLast().joined(separator: ", ") + " and \(noLimits.last!) read no limits."
        }
    }

    // MARK: Requests

    public func ackRequest(_ id: AgentAccountID, via: String) -> AgentAccountAckRequest? {
        guard let c = cards.first(where: { $0.id == id }), let level = c.openLevel else { return nil }
        return AgentAccountAckRequest(account: id, level: level, via: via)
    }

    public func undoRequest(_ id: AgentAccountID, via: String) -> AgentAccountAckRequest? {
        guard cards.first(where: { $0.id == id })?.state == .acknowledged else { return nil }
        return AgentAccountAckRequest(account: id, undo: true, via: via)
    }

    /// No account: home acknowledges all accounts.
    public func ackAllRequest(via: String) -> AgentAccountAckRequest? {
        guard let level = worstOpen else { return nil }
        return AgentAccountAckRequest(level: level, via: via)
    }

    // MARK: Acknowledge records

    /// Decision 5: the same account and window, a level at the same rank or higher, and the same reset.
    /// The pseudo window `rejected` has no reset to compare.
    public static func isAcknowledged(_ w: AgentLimitWindow, of account: AgentAccountID, by acks: [AgentAccountAck]) -> Bool {
        acks.contains {
            $0.account == account && $0.window == w.ref && $0.level.rank >= w.level.rank
                && (w.ref == rejectedRef || $0.resetsAt == w.resetsAt)
        }
    }

    /// Adds the records of the result, or removes them for an undo.
    public static func merge(_ acks: [AgentAccountAck], with r: AgentAccountAckResult, undo: Bool) -> [AgentAccountAck] {
        let keys = Set(r.acks.map { "\($0.account.rawValue)|\($0.window)" })
        let kept = acks.filter { !keys.contains("\($0.account.rawValue)|\($0.window)") }
        return undo ? kept : kept + r.acks
    }

    // MARK: Texts

    public static func harnessTitle(_ harness: String) -> String {
        switch harness {
        case "claude": "Claude"
        case "codex": "Codex"
        case "opencode": "OpenCode"
        case "gemini": "Gemini"
        case "cursor": "Cursor"
        case "copilot": "Copilot"
        default: harness
        }
    }

    public static func planText(_ a: AgentAccount) -> String? {
        if let p = a.plan, !p.isEmpty { return p.prefix(1).uppercased() + p.dropFirst() }
        return a.login == .apiKey ? "API key" : nil
    }

    /// "…3f2a".
    public static func shortAccount(_ id: AgentAccountID) -> String { "…" + id.rawValue.suffix(4) }

    /// "account …3f2a · logins on mbp, mini", "token shared/reviewer", "login on mini".
    public static func metaText(_ a: AgentAccount) -> (text: String, help: String) {
        if let s = a.origins.first(where: { $0.kind == .secret }) {
            let ref = [s.scope, s.agent].compactMap { $0 }.joined(separator: "/")
            return ("token \(ref)", [s.scope, s.agent, s.key].compactMap { $0 }.joined(separator: "/"))
        }
        let logins = a.origins.filter { $0.kind == .login }
        var parts = logins.compactMap { o -> String? in
            guard let m = o.machine?.rawValue else { return nil }
            guard let h = o.home, !h.isEmpty, h != "user" else { return "on \(m)" }
            return "\(h) on \(m)"
        }
        if parts.isEmpty { parts = a.machines.map { "on \($0.rawValue)" } }
        var tail = ""
        if !parts.isEmpty {
            let word = parts.count == 1 ? "login" : "logins"
            if parts.allSatisfy({ $0.hasPrefix("on ") }) {
                tail = "\(word) on " + parts.map { String($0.dropFirst(3)) }.joined(separator: ", ")
            } else {
                tail = "\(word) " + parts.joined(separator: ", ")
            }
        }
        let help = ["account \(a.id.rawValue)", tail].filter { !$0.isEmpty }.joined(separator: " · ")
        if a.login == .apiKey { return (tail.isEmpty ? "API key" : tail, help) }
        let text = ["account \(shortAccount(a.id))", tail].filter { !$0.isEmpty }.joined(separator: " · ")
        return (text, help)
    }

    public static func resetText(_ w: AgentLimitWindow, now: Date, calendar: Calendar, locale: Locale) -> String {
        resetPhrase(w, now: now, calendar: calendar, locale: locale, spoken: false)
    }

    /// Nil below Warn, at Reached, with no `fullAt`, or when the window resets first.
    public static func fullText(_ w: AgentLimitWindow, now: Date) -> String? {
        fullPhrase(w, now: now, spoken: false)
    }

    /// "OVERSIRE-829 · mini".
    public static func chipLabel(_ s: DaemonSession) -> String { "\(chipName(s)) · \(s.machine.rawValue)" }

    // MARK: Build

    private static func chipName(_ s: DaemonSession) -> String {
        if let item = StartKey.workItem(s.key) ?? StartKey.refineItem(s.key) ?? StartKey.planItem(s.key) { return item }
        if s.key?.hasPrefix(StartKey.enhancePrefix) == true { return "Enhance" }
        if s.key?.hasPrefix(StartKey.groomPrefix) == true { return "Groom" }
        for t in [s.workspace, s.repo] { if let t, !t.isEmpty { return t } }
        return harnessTitle(s.harness)
    }

    private static func chip(_ s: DaemonSession, calendar: Calendar, locale: Locale) -> SessionChip {
        let state: String
        switch s.state {
        case .starting: state = "starting"
        case .waiting: state = "needs input"
        case .limited:
            if let at = s.limit?.resetsAt {
                state = "limited until " + format(at, "jmm", calendar, locale)
            } else {
                state = "limited, reset unknown"
            }
        default: state = "working"
        }
        return SessionChip(id: s.id, label: chipLabel(s), machine: s.machine, state: s.state,
                           voice: "\(chipName(s)) on \(s.machine.rawValue), \(state)")
    }

    private static func card(_ a: AgentAccount, acks: [AgentAccountAck], sessions: [DaemonSession], now: Date,
                             calendar: Calendar, locale: Locale) -> Card {
        var windows = a.limits?.windows ?? []
        if a.limits?.rejected == true, a.level.alerts, !windows.contains(where: { $0.level.alerts }) {
            windows.append(AgentLimitWindow(key: AgentLimitWindowKey(rawValue: rejectedRef), minutes: 0, usedPercent: 0, level: a.level))
        }
        let rows = windows.map { w -> WindowRow in
            let open = w.level.alerts && !isAcknowledged(w, of: a.id, by: acks)
            if w.ref == rejectedRef {
                return WindowRow(id: w.ref, title: "Refused", level: w.level, fraction: w.level == .reached ? 1 : 0, percentText: "",
                                 below: false, resetText: "the vendor refused a call", fullText: nil, open: open)
            }
            let below = w.below != nil
            let fraction = min(1, max(0, (w.below ?? w.usedPercent) / 100))
            let percent = below ? "< \(Int(w.below!.rounded()))%" : "\(Int(w.usedPercent.rounded()))%" + (w.level.alerts ? " \(w.level.mark)" : "")
            return WindowRow(id: w.ref, title: w.title, level: w.level, fraction: fraction, percentText: percent, below: below,
                             resetText: resetText(w, now: now, calendar: calendar, locale: locale), fullText: fullText(w, now: now), open: open)
        }
        let openLevel = rows.filter(\.open).map(\.level).max { $0.rank < $1.rank }
        let state: CardState = openLevel != nil ? .open : rows.contains { $0.level.alerts } ? .acknowledged : .quiet
        let live = sessions.filter { $0.account == a.id && [.starting, .working, .waiting, .limited].contains($0.state) }
        let chips = live.map { chip($0, calendar: calendar, locale: locale) }
        let note: String?
        switch a.error?.code {
        case .unavailable?: note = "This login gets no limit numbers. It pays for each token."
        case .failed?:
            var m = a.error?.message ?? "no reason"
            while m.hasSuffix(".") { m.removeLast() }
            note = "The last read failed: \(m). Read \(ago(a.readAt, now: now))."
        default: note = nil
        }
        let meta = metaText(a)
        let harness = harnessTitle(a.harness)
        let plan = planText(a)

        var voice = [harness, plan].compactMap { $0 }.joined(separator: " ")
        if a.origins.contains(where: { $0.kind == .secret }) {
            voice += ", " + meta.text
        } else if a.login != .apiKey {
            voice += ", account ending \(a.id.rawValue.suffix(4))"
        }
        voice += a.level == .unknown ? ", no level." : ", \(a.level.word)."
        if state == .acknowledged { voice += " Acknowledged." }
        for (w, r) in zip(windows, rows) {
            if w.ref == rejectedRef {
                voice += " The vendor refused a call, \(w.level.word)."
                continue
            }
            var s = " \(r.title) window " + (r.below ? "below \(Int(w.below!.rounded())) percent" : "\(Int(w.usedPercent.rounded())) percent")
            if w.level.alerts { s += ", \(w.level.word)" }
            s += ", " + resetPhrase(w, now: now, calendar: calendar, locale: locale, spoken: true)
            if let f = fullPhrase(w, now: now, spoken: true) { s += ", " + f }
            voice += s + "."
        }
        if let note { voice += " " + note }
        if !live.isEmpty {
            let names = live.map { "\(chipName($0)) on \($0.machine.rawValue)" }
            voice += " \(live.count) \(live.count == 1 ? "session" : "sessions"): " + names.joined(separator: ", ") + "."
        }
        return Card(id: a.id, harness: harness, plan: plan, meta: meta.text, metaHelp: meta.help, level: a.level, state: state,
                    openLevel: openLevel, windows: rows, sessions: chips, note: note, voice: voice)
    }

    private static func resetPhrase(_ w: AgentLimitWindow, now: Date, calendar: Calendar, locale: Locale, spoken: Bool) -> String {
        let text: String
        if let at = w.resetsAt {
            let left = at.timeIntervalSince(now)
            if left < 60 {
                text = "resets now"
            } else if left < 2 * 3600 {
                let mins = Int((left / 60).rounded())
                let h = mins / 60, m = mins % 60
                let hours = spoken ? "\(h) \(h == 1 ? "hour" : "hours")" : "\(h) h"
                let minutes = spoken ? "\(m) \(m == 1 ? "minute" : "minutes")" : "\(m) m"
                text = "resets in " + (h == 0 ? minutes : m == 0 ? hours : "\(hours) \(minutes)")
            } else if calendar.isDate(at, inSameDayAs: now) {
                text = "resets " + format(at, "jmm", calendar, locale)
            } else if left < 7 * 86400 {
                text = "resets " + format(at, spoken ? "EEEE" : "EEE", calendar, locale) + " " + format(at, "jmm", calendar, locale)
            } else {
                text = "resets " + format(at, spoken ? "dMMMM" : "dMMM", calendar, locale)
            }
        } else {
            text = w.usedPercent == 0 ? "not started" : "reset not known"
        }
        guard w.level == .reached else { return text }
        return (spoken ? "full, " : "full · ") + text
    }

    private static func fullPhrase(_ w: AgentLimitWindow, now: Date, spoken: Bool) -> String? {
        guard w.level.alerts, w.level != .reached, let full = w.fullAt else { return nil }
        if let reset = w.resetsAt, full >= reset { return nil }
        let left = max(0, full.timeIntervalSince(now))
        let (n, unit, word): (Int, String, String)
        if left < 3600 {
            let m = max(5, Int((left / 300).rounded()) * 5)
            (n, unit, word) = (m, "m", m == 1 ? "minute" : "minutes")
        } else if left < 48 * 3600 {
            let h = max(1, Int((left / 3600).rounded()))
            (n, unit, word) = (h, "h", h == 1 ? "hour" : "hours")
        } else {
            let d = max(1, Int((left / 86400).rounded()))
            (n, unit, word) = (d, "d", d == 1 ? "day" : "days")
        }
        return spoken ? "full in about \(n) \(word)" : "full in ~\(n) \(unit)"
    }

    private static func format(_ d: Date, _ template: String, _ calendar: Calendar, _ locale: Locale) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: d)
    }

    /// "40 s ago", "12 min ago", "3 h ago", "2 d ago".
    private static func ago(_ at: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(at)))
        if s < 60 { return "\(s) s ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }
}
