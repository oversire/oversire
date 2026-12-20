import XCTest
import OverSireCore

final class AgentLimitsBoardTests: XCTestCase {
    private static let now = ISO8601DateFormatter().date(from: "2026-12-13T09:55:00Z")!
    private let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()
    private let locale = Locale(identifier: "en_GB")
    private var now: Date { Self.now }

    private func fixture<T: Decodable>(_: T.Type, _ type: String, _ name: String, file: String = #filePath) throws -> T {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json")))
    }

    private func page() throws -> AgentAccountsPage { try fixture(AgentAccountsPage.self, "agent-accounts-page", "four") }
    private func account(_ name: String) throws -> AgentAccount { try fixture(AgentAccount.self, "agent-account", name) }

    private func board(_ p: AgentAccountsPage, sessions: [DaemonSession] = []) -> AgentLimitsBoard {
        AgentLimitsBoard(page: p, sessions: sessions, now: now, calendar: cal, locale: locale)
    }

    private func window(_ key: AgentLimitWindowKey = .weekly, used: Double = 50, level: AgentLimitLevel = .ok, reset: TimeInterval? = nil,
                        full: TimeInterval? = nil, scope: String? = nil, minutes: Int = 10080) -> AgentLimitWindow {
        AgentLimitWindow(key: key, scope: scope, minutes: minutes, usedPercent: used, resetsAt: reset.map { now.addingTimeInterval($0) },
                         level: level, fullAt: full.map { now.addingTimeInterval($0) })
    }

    private func session(_ id: String, key: String?, machine: MachineName, state: DaemonSession.State = .working,
                         account: AgentAccountID? = "codex-4b8d0e6f1a2c9e7d5b31") -> DaemonSession {
        DaemonSession(id: id, machine: machine, runtime: "oversire", harness: "claude", cwd: "/tmp", state: state, stateSince: now,
                      updatedAt: now, sources: ["wire"], key: key, account: account)
    }

    private let codex: AgentAccountID = "codex-4b8d0e6f1a2c9e7d5b31"
    private let max: AgentAccountID = "claude-7c1e9a40b25d3f8e3f2a"

    func testCardsSortByLevel() throws {
        let b = board(try page())
        XCTAssertEqual(b.cards.map(\.level), [.reached, .high, .warn, .ok])
        XCTAssertEqual(b.cards.map(\.id), ["claude-19af0c3d5e7b2a4c6d80", codex, max, "claude-e2d4f6a8c0b1d3e5f7a9"])
        var p = try page()
        p.accounts.append(try account("read-failed"))
        XCTAssertEqual(board(p).cards.last?.level, .unknown)
        XCTAssertEqual(board(p).cards.last?.note, "The last read failed: The codex app-server did not answer in 20 s. Read 33 min ago.")
        XCTAssertEqual(b.home, "mini")
        XCTAssertEqual(b.readAt, ISO8601DateFormatter().date(from: "2026-12-13T09:48:00Z"))
    }

    func testUnsupportedGoesToTheLine() throws {
        var p = try page()
        let gemini = try account("unsupported")
        p.accounts.append(gemini)
        let b = board(p)
        XCTAssertEqual(b.cards.count, 4)
        XCTAssertEqual(b.noLimitsText, "Gemini reads no limits.")
        for h in ["opencode", "cursor"] {
            var a = gemini
            a.id = AgentAccountID(rawValue: "m-" + h)
            a.harness = h
            p.accounts.append(a)
        }
        XCTAssertEqual(board(p).noLimitsText, "Gemini, OpenCode and Cursor read no limits.")
        XCTAssertNil(board(try fixture(AgentAccountsPage.self, "agent-accounts-page", "empty")).noLimitsText)
    }

    func testAnAckHoldsForTheSameLevelAndReset() throws {
        let c = try XCTUnwrap(board(try page()).cards.first { $0.id == max })
        XCTAssertEqual(c.state, .acknowledged)
        XCTAssertNil(c.openLevel)
        XCTAssertEqual(c.windows.first?.open, false)
        XCTAssertEqual(board(try page()).cards.last?.state, .quiet)
    }

    func testAHigherLevelOpensTheCardAgain() throws {
        var p = try page()
        p.accounts[0].limits!.windows[0].level = .high
        let c = try XCTUnwrap(board(p).cards.first { $0.id == max })
        XCTAssertEqual(c.state, .open)
        XCTAssertEqual(c.openLevel, .high)
    }

    func testANewResetOpensTheCardAgain() throws {
        var p = try page()
        p.acks[0].resetsAt = p.acks[0].resetsAt!.addingTimeInterval(-5 * 3600)
        XCTAssertEqual(board(p).cards.first { $0.id == max }?.state, .open)
    }

    func testRejectedWithNoWindowGivesAPseudoRow() throws {
        var a = try account("reached-rejected")
        a.level = .high
        a.limits!.windows = a.limits!.windows.map { var w = $0; w.level = .ok; return w }
        let p = AgentAccountsPage(accounts: [a], acks: [], levels: .defaults)
        let row = try XCTUnwrap(board(p).cards[0].windows.last)
        XCTAssertEqual(row.id, AgentLimitsBoard.rejectedRef)
        XCTAssertEqual(row.title, "Refused")
        XCTAssertEqual(row.resetText, "the vendor refused a call")
        XCTAssertEqual(board(p).cards[0].openLevel, .high)
        let ack = AgentAccountAck(account: a.id, window: "rejected", level: .high, by: "Sam Lee", at: now)
        let acked = board(AgentAccountsPage(accounts: [a], acks: [ack], levels: .defaults))
        XCTAssertEqual(acked.cards[0].state, .acknowledged)
        XCTAssertEqual(board(try page()).cards[0].windows.map(\.id), ["five_hour", "weekly"], "a window at reached needs no pseudo row")
    }

    func testWorstOpenAndTabLabel() throws {
        var p = try page()
        p.accounts.removeAll { $0.level == .reached }
        let b = board(p)
        XCTAssertEqual(b.worstOpen, .high)
        XCTAssertEqual(b.tabLabel, "Limits ◆")
        XCTAssertEqual(b.tabHelp, "Limits, one account is high")
        XCTAssertEqual(board(try page()).tabHelp, "Limits, 2 accounts are at warn or higher")
        let weekly = try XCTUnwrap(p.accounts.first { $0.id == codex }?.limits?.windows.last)
        p.acks.append(AgentAccountAck(account: codex, window: "weekly", level: .high, resetsAt: weekly.resetsAt, by: "Sam Lee", at: now))
        let all = board(p)
        XCTAssertNil(all.worstOpen)
        XCTAssertEqual(all.tabLabel, "Limits")
        XCTAssertEqual(all.tabHelp, "Limits")
    }

    func testTheLightMarksOnlyHighOrReached() throws {
        var p = try page()
        p.accounts = [p.accounts[0]]
        p.acks = []
        let warn = board(p)
        XCTAssertEqual(warn.worstOpen, .warn)
        XCTAssertEqual(warn.tabLabel, "Limits ▲")
        XCTAssertNil(warn.lightMark)
        XCTAssertNil(warn.lightText)
        p.accounts.append(try account("reached-rejected"))
        XCTAssertEqual(board(p).lightMark, .reached)
        XCTAssertEqual(board(p).lightText, "Claude 5 h reached")
    }

    func testSmallTabLabelMarksOnlyHighOrReached() throws {
        var p = try page()
        p.accounts = [p.accounts[0]]
        p.acks = []
        XCTAssertEqual(board(p).smallTabLabel, "Limits", "warn shows only on its card")
        p.accounts.removeAll()
        p.accounts.append(try account("codex-plus-high"))
        XCTAssertEqual(board(p).smallTabLabel, "Limits ◆")
        p.accounts.append(try account("reached-rejected"))
        XCTAssertEqual(board(p).smallTabLabel, "Limits ■")
        let all = board(p)
        p.acks = all.cards.flatMap { c in
            c.windows.filter(\.open).map { w in
                let src = p.accounts.first { $0.id == c.id }?.limits?.windows.first { $0.ref == w.id }
                return AgentAccountAck(account: c.id, window: w.id, level: w.level, resetsAt: src?.resetsAt, by: "Sam Lee", at: now)
            }
        }
        XCTAssertEqual(board(p).smallTabLabel, "Limits", "an acknowledged level shows no mark")
    }

    func testResetShortDropsTheWord() throws {
        let rows = board(try page()).cards.flatMap(\.windows)
        for r in rows {
            XCTAssertFalse(r.resetShort.hasPrefix("resets "), r.resetText)
            XCTAssertTrue(r.resetText.hasSuffix(r.resetShort), r.resetText)
        }
        XCTAssertTrue(rows.contains { $0.resetText.hasPrefix("resets ") })
    }

    func testNoNumbersLine() throws {
        var p = try page()
        XCTAssertTrue(board(p).noNumbers.isEmpty)
        XCTAssertNil(board(p).noNumbersText)
        p.accounts.append(try account("read-failed"))
        let one = board(p)
        XCTAssertEqual(one.noNumbers.count, 1)
        let c = try XCTUnwrap(one.noNumbers.first)
        XCTAssertEqual(one.noNumbersText, "No numbers: \(c.harness) (\(c.meta))")
        p.accounts.append(try account("api-key-unavailable"))
        let two = board(p)
        XCTAssertEqual(two.noNumbers.count, 2)
        XCTAssertEqual(two.noNumbersText, "No numbers: " + two.noNumbers.map { "\($0.harness) (\($0.meta))" }.joined(separator: " · "))
        XCTAssertFalse(two.noNumbersText!.contains("Gemini"), "unsupported accounts go to the other line")
    }

    func testLightText() throws {
        var p = try page()
        p.accounts.removeAll { $0.level == .reached }
        XCTAssertEqual(board(p).lightText, "Codex week high")
    }

    func testFullText() {
        XCTAssertEqual(AgentLimitsBoard.fullText(window(level: .warn, reset: 7200, full: 40 * 60), now: now), "full in ~40 m")
        XCTAssertEqual(AgentLimitsBoard.fullText(window(level: .warn, reset: 7200, full: 60), now: now), "full in ~5 m")
        XCTAssertEqual(AgentLimitsBoard.fullText(window(level: .high, reset: 86400, full: 6 * 3600), now: now), "full in ~6 h")
        XCTAssertEqual(AgentLimitsBoard.fullText(window(level: .high, reset: 9 * 86400, full: 3 * 86400), now: now), "full in ~3 d")
        XCTAssertNil(AgentLimitsBoard.fullText(window(level: .ok, reset: 86400, full: 6 * 3600), now: now))
        XCTAssertNil(AgentLimitsBoard.fullText(window(level: .high, reset: 3600, full: 6 * 3600), now: now))
        XCTAssertNil(AgentLimitsBoard.fullText(window(level: .high, reset: 86400), now: now))
        XCTAssertNil(AgentLimitsBoard.fullText(window(level: .reached, reset: 86400, full: 60), now: now))
    }

    func testResetText() {
        func text(_ w: AgentLimitWindow) -> String { AgentLimitsBoard.resetText(w, now: now, calendar: cal, locale: locale) }
        XCTAssertEqual(text(window(reset: 72 * 60)), "resets in 1 h 12 m")
        XCTAssertEqual(text(window(reset: 20 * 60)), "resets in 20 m")
        // 09:55Z is 10:55 in Berlin.
        XCTAssertEqual(text(window(reset: 4 * 3600 + 45 * 60)), "resets 15:40")
        // 2026-12-13 is a Sunday.
        XCTAssertEqual(text(window(reset: 5 * 86400 + 3 * 3600 + 5 * 60)), "resets Fri 14:00")
        XCTAssertEqual(text(window(reset: 30 * 86400)), "resets 12 Jan")
        XCTAssertEqual(text(window(used: 0)), "not started")
        XCTAssertEqual(text(window(used: 30)), "reset not known")
        XCTAssertEqual(text(window(used: 100, level: .reached, reset: 20 * 60)), "full · resets in 20 m")
    }

    func testMetaText() throws {
        XCTAssertEqual(AgentLimitsBoard.metaText(try account("claude-max-warn")).text, "account …3f2a · logins on mbp, mini")
        let token = AgentLimitsBoard.metaText(try account("secret-token-ok"))
        XCTAssertEqual(token.text, "token shared/reviewer")
        XCTAssertEqual(token.help, "shared/reviewer/CLAUDE_CODE_OAUTH_TOKEN")
        XCTAssertEqual(AgentLimitsBoard.metaText(try account("api-key-unavailable")).text, "login on mba")
        let work = AgentLimitsBoard.metaText(try account("reached-rejected"))
        XCTAssertEqual(work.text, "account …6d80 · login claude-work on mini")
        XCTAssertEqual(work.help, "account claude-19af0c3d5e7b2a4c6d80 · login claude-work on mini")
    }

    func testPlanText() throws {
        XCTAssertEqual(AgentLimitsBoard.planText(try account("claude-max-warn")), "Max")
        XCTAssertEqual(AgentLimitsBoard.planText(try account("codex-plus-high")), "Plus")
        XCTAssertEqual(AgentLimitsBoard.planText(try account("api-key-unavailable")), "API key")
        XCTAssertNil(AgentLimitsBoard.planText(try account("unsupported")))
    }

    func testBelowShowsTheUpperBound() throws {
        let c = try XCTUnwrap(board(try page()).cards.first { $0.id == "claude-e2d4f6a8c0b1d3e5f7a9" })
        let row = c.windows[0]
        XCTAssertEqual(row.percentText, "< 25%")
        XCTAssertTrue(row.below)
        XCTAssertEqual(row.fraction, 0.25)
        XCTAssertEqual(row.resetText, "not started")
        XCTAssertEqual(c.windows[1].percentText, "13%")
        let warn = try XCTUnwrap(board(try page()).cards.first { $0.id == max }?.windows[0])
        XCTAssertEqual(warn.percentText, "82% ▲")
    }

    func testWindowTitles() {
        XCTAssertEqual(window(.fiveHour).title, "5 h")
        XCTAssertEqual(window(.daily).title, "Day")
        XCTAssertEqual(window(.weekly).title, "Week")
        XCTAssertEqual(window(.weekly, scope: "opus").title, "Week Opus")
        XCTAssertEqual(window(.monthly).title, "Month")
        XCTAssertEqual(window(.custom, minutes: 90).title, "90 min")
        XCTAssertEqual(window("burst").title, "burst")
    }

    func testLimitedChip() throws {
        let resets = now.addingTimeInterval(3 * 3600 + 49 * 60)
        var a = session("a", key: StartKey.work("OVERSIRE-829"), machine: "mini", state: .limited)
        a.limit = DaemonSession.Limit(provider: "zai-coding-plan", code: "1308", resetsAt: resets, resume: .planned,
                                      resumeAt: resets.addingTimeInterval(60), inRow: 0, cap: 3)
        var b = session("b", key: StartKey.work("OVERSIRE-830"), machine: "mbp", state: .limited)
        b.limit = DaemonSession.Limit(provider: "openai", resume: .unknownReset, inRow: 0, cap: 3)
        let c = try XCTUnwrap(board(try page(), sessions: [a, b]).cards.first { $0.id == codex })
        XCTAssertEqual(c.sessions.map(\.id), ["a", "b"])
        XCTAssertEqual(c.sessions[0].voice, "OVERSIRE-829 on mini, limited until 14:44")
        XCTAssertEqual(c.sessions[1].voice, "OVERSIRE-830 on mbp, limited, reset unknown")
    }

    func testChipsMatchTheAccount() throws {
        let list = [session("a", key: StartKey.work("OVERSIRE-829"), machine: "mini", state: .waiting),
                    session("b", key: StartKey.enhance("OVERSIRE-1"), machine: "mbp"),
                    session("c", key: nil, machine: "mba"),
                    session("d", key: StartKey.work("OVERSIRE-1"), machine: "mbp", state: .done),
                    session("e", key: StartKey.work("OVERSIRE-2"), machine: "mbp", account: max)]
        let c = try XCTUnwrap(board(try page(), sessions: list).cards.first { $0.id == codex })
        XCTAssertEqual(c.sessions.map(\.label), ["OVERSIRE-829 · mini", "Enhance · mbp", "Claude · mba"])
        XCTAssertEqual(c.sessions[0].voice, "OVERSIRE-829 on mini, needs input")
    }

    func testAckRequests() throws {
        let b = board(try page())
        XCTAssertEqual(b.ackRequest(codex, via: "app@mbp"), AgentAccountAckRequest(account: codex, level: .high, via: "app@mbp"))
        XCTAssertNil(b.ackRequest(max, via: "app@mbp"))
        XCTAssertEqual(b.undoRequest(max, via: "app@mbp"), AgentAccountAckRequest(account: max, undo: true, via: "app@mbp"))
        XCTAssertNil(b.undoRequest(codex, via: "app@mbp"))
        XCTAssertEqual(b.ackAllRequest(via: "app@mbp"), AgentAccountAckRequest(level: .reached, via: "app@mbp"))
        var p = try page()
        p.accounts = p.accounts.filter { $0.level == .ok }
        XCTAssertNil(board(p).ackAllRequest(via: "app@mbp"))
    }

    func testMergeAckResult() throws {
        let one = try fixture(AgentAccountAckResult.self, "agent-account-ack-result", "one")
        let other = AgentAccountAck(account: codex, window: "weekly", level: .high, by: "Sam Lee", at: now)
        let added = AgentLimitsBoard.merge([other], with: one, undo: false)
        XCTAssertEqual(added, [other] + one.acks)
        XCTAssertEqual(AgentLimitsBoard.merge(added, with: one, undo: false).count, 2, "the same window keeps one record")
        XCTAssertEqual(AgentLimitsBoard.merge(added, with: one, undo: true), [other])
    }

    func testVoiceHasWordsNotGlyphs() throws {
        let list = [session("a", key: StartKey.work("OVERSIRE-841"), machine: "mbp")]
        let c = try XCTUnwrap(board(try page(), sessions: list).cards.first { $0.id == codex })
        XCTAssertEqual(c.voice, "Codex Plus, account ending 5b31, High. 5 h window 23 percent, resets 13:30. "
                       + "Week window 93 percent, High, resets Tuesday 01:00, full in about 11 hours. 1 session: OVERSIRE-841 on mbp.")
        for g in ["◆", "▲", "■", "●", "…", "·", "~"] { XCTAssertFalse(c.voice.contains(g), g) }
    }
}
