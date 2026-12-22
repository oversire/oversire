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

    private func board(_ p: AgentAccountsPage, pace: PacePage? = nil, sessions: [DaemonSession] = []) -> AgentLimitsBoard {
        AgentLimitsBoard(page: p, pace: pace, sessions: sessions, now: now, calendar: cal, locale: locale)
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

    // MARK: Pace (OVERSIRE-1146)

    private let glm: AgentAccountID = "opencode-9c4e7a1b3d5f2ad8"

    private func paceState(_ account: AgentAccountID, _ state: PaceLevel, worst: String?, line: Double = 0, used: Double = 0, until: Date? = nil,
                           windows: [PaceWindow]) -> PaceState {
        PaceState(account: account, harness: "opencode", plan: "glm-coding-max", machines: ["mbp"], state: state, worst: worst, line: line, used: used, until: until,
                  reserve: PaceReserve(fiveHour: 20, week: 10, month: 10), windows: windows)
    }

    private func paceWindow(_ key: AgentLimitWindowKey = .weekly, _ scope: String? = nil, minutes: Int = 10080, used: Double, line: Double, reserve: Int = 10,
                            _ state: PaceLevel = .onPace, reset: Date? = nil, until: Date? = nil, reserveAt: Date? = nil) -> PaceWindow {
        PaceWindow(ref: AgentLimitWindow(key: key, scope: scope, minutes: minutes, usedPercent: used, level: .ok).ref, minutes: minutes, used: used, line: line,
                   reserve: reserve, headroom: 100 - Double(reserve) - used, state: state, resetsAt: reset, until: until, reserveAt: reserveAt)
    }

    func testPaceCardTakesTheStateOfTheWorstWindow() throws {
        var p = try page()
        let i = try XCTUnwrap(p.accounts.firstIndex { $0.id == max })
        p.accounts[i].limits?.windows = [window(.fiveHour, used: 16, level: .ok, reset: 72 * 60, minutes: 300), window(.weekly, used: 49, level: .ok, reset: 4 * 86400)]
        p.accounts[i].level = .ok
        let pace = PacePage(settings: .defaults, accounts: [paceState(max, .ahead, worst: "weekly", line: 23, used: 49, windows: [
            paceWindow(.fiveHour, minutes: 300, used: 16, line: 29, reserve: 20, reset: now.addingTimeInterval(72 * 60)),
            paceWindow(.weekly, used: 49, line: 23, .ahead, reset: now.addingTimeInterval(4 * 86400)),
        ])], home: "mini", at: now)
        let c = try XCTUnwrap(board(p, pace: pace).cards.first { $0.id == max })
        XCTAssertEqual(c.pace?.mark, "▲")
        XCTAssertEqual(c.pace?.word, "Ahead")
        XCTAssertEqual(c.pace?.level, .ahead)
        XCTAssertEqual(c.pace?.worst, "weekly")
        XCTAssertEqual(c.pace?.note, "The 5 h window is on pace, but the week is 26 points ahead. No new start until the weekly pace comes back.")
        XCTAssertEqual(c.windows.map(\.paceText), ["line 29%", "line 23%"])
    }

    func testPaceOffKeepsTheLevelCard() throws {
        var p = try page()
        p.accounts.removeAll { $0.level == .reached }
        var off = PaceSettings.defaults
        off.on = false
        let states = [paceState(max, .atReserve, worst: "weekly", windows: []), paceState(codex, .ahead, worst: "weekly", windows: []),
                      paceState(glm, .unread, worst: nil, windows: [])]
        p.accounts.append(try account("secret-token-ok"))
        let on = PacePage(settings: .defaults, accounts: states, home: "mini", at: now)
        XCTAssertEqual(board(p, pace: on).cards.map(\.pace?.level), [.atReserve, .ahead, nil, nil], "the worst state first, an account with no pace last")
        XCTAssertEqual(board(p, pace: on).paceHeader, "Pacing on · keep 20% for you")
        let b = board(p, pace: PacePage(settings: off, accounts: states, home: "mini", at: now))
        XCTAssertTrue(b.cards.allSatisfy { $0.pace == nil })
        XCTAssertEqual(b.cards.map(\.id), board(p).cards.map(\.id), "the level sort stays")
        XCTAssertEqual(b.paceHeader, "Pacing off")
        XCTAssertNil(board(p).paceHeader, "an old home has no pace header")
    }

    func testPaceLineAndReserveFractions() throws {
        let a = AgentAccount(id: glm, harness: "opencode", login: .subscription, plan: "glm-coding-max", origins: [.login(machine: "mbp", home: "user")], machines: ["mbp"],
                             limits: AgentLimits(rejected: false, windows: [window(.fiveHour, used: 75, level: .warn, reset: 2 * 3600 + 39 * 60, minutes: 300),
                                                                           window(.monthly, used: 3.7, level: .ok, reset: 15 * 86400, minutes: 43200)]),
                             level: .warn, readAt: now, source: .session)
        let p = AgentAccountsPage(accounts: [a], acks: [], levels: .defaults, home: "mbp")
        let pace = PacePage(settings: .defaults, accounts: [paceState(glm, .ahead, worst: "five_hour", line: 38, used: 75, until: now.addingTimeInterval(2 * 3600 + 37 * 60), windows: [
            paceWindow(.fiveHour, minutes: 300, used: 75, line: 37.6, reserve: 20, .ahead, reset: now.addingTimeInterval(2 * 3600 + 39 * 60),
                       until: now.addingTimeInterval(2 * 3600 + 37 * 60), reserveAt: now.addingTimeInterval(15 * 60)),
            paceWindow(.monthly, minutes: 43200, used: 3.7, line: 80, reset: now.addingTimeInterval(15 * 86400)),
        ])], home: "mbp", at: now)
        let rows = try XCTUnwrap(board(p, pace: pace).cards.first?.windows)
        XCTAssertEqual(rows[0].line, 0.376)
        XCTAssertEqual(rows[0].reserveFrom, 0.8)
        XCTAssertEqual(rows[0].paceText, "line 38%")
        XCTAssertEqual(rows[1].line, 0.8)
        XCTAssertEqual(rows[1].reserveFrom, 0.9, "a month window keeps 10%")
    }

    func testPaceNoteSaysWhenStartsGoAgain() {
        // 08:48 in Berlin.
        let now = ISO8601DateFormatter().date(from: "2026-12-21T07:48:00Z")!
        let at = { (s: Double) in now.addingTimeInterval(s) }
        let s = paceState(glm, .ahead, worst: "five_hour", line: 38, used: 75, until: at(2 * 3600 + 37 * 60), windows: [
            paceWindow(.fiveHour, minutes: 300, used: 75, line: 38, reserve: 20, .ahead, reset: at(2 * 3600 + 39 * 60), until: at(2 * 3600 + 37 * 60), reserveAt: at(15 * 60)),
            paceWindow(.monthly, minutes: 43200, used: 3.7, line: 80, reset: at(15 * 86400)),
        ])
        let head = "Pace allows 38% at 08:48. No new start on this account. At this rate it reaches your reserve at about 09:03"
        XCTAssertEqual(AgentLimitsBoard.paceNote(s, settings: .defaults, workers: 2, now: now, calendar: cal, locale: locale), head + ", and its 2 workers park. Reset 11:27.")
        var hold = PaceSettings.defaults
        hold.atReserve = .hold
        XCTAssertEqual(AgentLimitsBoard.paceNote(s, settings: hold, workers: 2, now: now, calendar: cal, locale: locale), head + ". Reset 11:27.")
        XCTAssertEqual(AgentLimitsBoard.paceNote(s, settings: .defaults, workers: 0, now: now, calendar: cal, locale: locale), head + ". Reset 11:27.", "no worker, no park clause")
        let month = paceState(glm, .atReserve, worst: "monthly", used: 92, windows: [paceWindow(.monthly, minutes: 43200, used: 92, line: 72, .atReserve, reset: at(6 * 86400 - 54 * 60))])
        XCTAssertEqual(AgentLimitsBoard.paceNote(month, settings: .defaults, workers: 1, now: now, calendar: cal, locale: locale),
                       "The rest of the month is your reserve. Workers on this account park. Reset Sun 27 Dec 07:54.")
        XCTAssertEqual(AgentLimitsBoard.paceNote(month, settings: hold, workers: 1, now: now, calendar: cal, locale: locale),
                       "The rest of the month is your reserve. Running work finishes. Reset Sun 27 Dec 07:54.")
        XCTAssertEqual(AgentLimitsBoard.paceNote(paceState(glm, .unread, worst: nil, windows: []), settings: .defaults, workers: 0, now: now, calendar: cal, locale: locale),
                       "This account gives no quota. Work on it is not paced.")
        XCTAssertEqual(AgentLimitsBoard.paceNote(paceState(glm, .failed, worst: nil, windows: []), settings: .defaults, workers: 0, now: now, calendar: cal, locale: locale),
                       "OverSire cannot read this account. New automatic starts wait.")
    }

    func testPaceVoiceSaysTheStateAndTheLine() throws {
        var p = try page()
        let i = try XCTUnwrap(p.accounts.firstIndex { $0.id == max })
        p.accounts[i].limits?.windows = [window(.weekly, used: 49, level: .ok, reset: 4 * 86400)]
        p.accounts[i].level = .ok
        let until = now.addingTimeInterval(2 * 86400 + 15 * 60)
        let pace = PacePage(settings: .defaults, accounts: [paceState(max, .ahead, worst: "weekly", line: 23, used: 49, until: until, windows: [
            paceWindow(.weekly, used: 49, line: 23, reserve: 10, .ahead, reset: now.addingTimeInterval(4 * 86400), until: until),
        ])], home: "mini", at: now)
        let c = try XCTUnwrap(board(p, pace: pace).cards.first { $0.id == max })
        // The state comes first, then the windows with their line, then what the pace does: the order of the card.
        XCTAssertTrue(c.voice.contains(", OK. Ahead. Week window 49 percent,"), c.voice)
        XCTAssertTrue(c.voice.contains(". The week is 26 points ahead. No new start until the weekly pace comes back, at about Tue 11:10."), c.voice)
        XCTAssertTrue(c.voice.contains("pace line 23 percent, reserve from 90 percent."), c.voice)
        for g in ["◆", "▲", "■", "●", "…", "·", "~", "%", "‖"] { XCTAssertFalse(c.voice.contains(g), g) }
    }

    func testIsWorker() {
        let overseer = DaemonSession(id: "o", machine: "mbp", runtime: "oversire", harness: "claude", cwd: "/tmp", state: .working, stateSince: now, updatedAt: now,
                                     sources: ["wire"], key: nil, overseer: "OVERSIRE-90", account: max)
        XCTAssertTrue(AgentLimitsBoard.isWorker(overseer))
        for key in [StartKey.work("OVERSIRE-829"), "runbook:rb_1.implement.2"] {
            XCTAssertTrue(AgentLimitsBoard.isWorker(session("w", key: key, machine: "mini", account: max)), key)
        }
        for key in [nil, StartKey.enhance("OVERSIRE-1"), StartKey.plan("OVERSIRE-1"), StartKey.groom("TREBI"), "workstream:1"] as [String?] {
            XCTAssertFalse(AgentLimitsBoard.isWorker(session("u", key: key, machine: "mini", account: max)), key ?? "nil")
        }
    }
}
