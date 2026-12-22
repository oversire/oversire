import Cocoa
import OverSireCore

// The agent limits scenes of --uishots (OVERSIRE-844). The book is frozen: it makes no network call.
extension UIShots {
    /// limits-mixed, -acked, -empty, -nodaemon and -oldhome: the Limits tab. settings-limits: the Levels row.
    /// small-limits-mixed, -acked and -nodaemon: the Limits tab of the small popover (OVERSIRE-855).
    /// limits-pace and limits-pace-off: the Limits tab with the four accounts of the canvas "Limits with pace" (OVERSIRE-1146).
    /// limits-pace-end: the same tab scrolled to its footer.
    static let limitScenes: Set<String> = ["limits-mixed", "limits-acked", "limits-empty", "limits-nodaemon", "limits-oldhome", "settings-limits",
                                           "small-limits-mixed", "small-limits-acked", "small-limits-nodaemon", "limits-pace", "limits-pace-off", "limits-pace-end"]

    /// The value of TABS.limits before the first limits scene.
    private static var savedLimitsTab: Bool??

    /// Returns the window of the panel, else nil.
    func limitsScene(_ scene: String, in w: AppWindow) -> NSWindow? {
        let small = scene.hasPrefix("small-")
        let scene = small ? String(scene.dropFirst(6)) : scene
        return MainActor.assumeIsolated {
            if UIShots.savedLimitsTab == nil { UIShots.savedLimitsTab = .some(TABS.limits) }
            TABS.limits = true
            let status: LimitsBook.Status
            switch scene {
            case "limits-nodaemon": status = .noDaemon
            case "limits-oldhome": status = .oldHome("devbox")
            default: status = .ok
            }
            let pace = scene.hasPrefix("limits-pace")
            LIMITS.set(page: UIShots.limitsPage(scene), pace: UIShots.pacePage(scene), sessions: pace ? UIShots.paceSessions() : UIShots.limitsSessions(),
                       status: status, frozen: true)
            LIMITS.held = { [:] }
            if pace {
                // Autopilot is on in two projects, as on the canvas: the footer of the popover shows "Pause all ▾". Two starts wait for the pace while it is on.
                pilot.mayAct = { false }
                let s = Self.shotSwitches(false, at: Date())
                pilot.seed(records: s.records, items: s.items, global: nil)
                if scene != "limits-pace-off" { LIMITS.held = { [UIShots.glmAccount: 1, UIShots.maxAccount: 1] } }
            }
            if scene == "settings-limits" {
                w.router.go(.settings(.general))
                w.router.go(SettingsAnchor.limits.route)
                return nil
            }
            if small {
                GlanceVC.tab = .limits
                let g = NSWindow(contentRect: NSRect(origin: NSPoint(x: 1360, y: 200), size: GlanceVC.size), styleMask: [.borderless],
                                 backing: .buffered, defer: false)
                g.appearance = NSApp.appearance
                g.contentViewController = GlanceVC(data: self) { w.router.go($0) }
                g.orderFrontRegardless()
                return g
            }
            let vc = TabVC(grouped: [], prGrouped: [], updated: Date(), loading: false, tab: .limits, repo: nil)
            // The layer colors resolve at build time, as in makeTabVC.
            NSApp.withPinnedAppearance { _ = vc.view }
            if scene == "limits-pace-end" { vc.rebuildContent(reveal: "limits-pace-footer") }
            let g = NSWindow(contentRect: NSRect(x: 1360, y: 120, width: POP_W, height: vc.view.frame.height), styleMask: [.borderless],
                             backing: .buffered, defer: false)
            g.appearance = NSApp.appearance
            g.contentViewController = vc
            g.setContentSize(NSSize(width: POP_W, height: vc.view.frame.height))
            g.orderFrontRegardless()
            return g
        }
    }

    /// Puts the book and the tab setting back after a limits scene.
    func endLimits() {
        MainActor.assumeIsolated {
            if let saved = UIShots.savedLimitsTab { TABS.limits = saved }
            UIShots.savedLimitsTab = nil
            LIMITS.set(page: nil, sessions: [], status: .idle)
            LIMITS.held = { [:] }
            GlanceVC.tab = .now
        }
    }

    /// The data of the approved artboard, with home devbox. Nil for the scenes with no home answer.
    static func limitsPage(_ scene: String, now: Date = Date()) -> AgentAccountsPage? {
        guard scene != "limits-nodaemon", scene != "limits-oldhome" else { return nil }
        if scene.hasPrefix("limits-pace") { return paceAccounts(now: now) }
        let read = now.addingTimeInterval(-40)
        let at = { (s: Double) in now.addingTimeInterval(s) }
        let h = 3600.0, d = 86400.0
        let unsupported = ["gemini", "opencode", "cursor"].map {
            AgentAccount(id: AgentAccountID(rawValue: "acc-\($0)"), harness: $0, login: .subscription, origins: [.login(machine: "mbp", home: "user")],
                         machines: ["mbp"], level: .unknown, readAt: read, source: .probe, error: AgentAccountError(code: .unsupported))
        }
        if scene == "limits-empty" { return AgentAccountsPage(accounts: unsupported, acks: [], levels: .defaults, home: "devbox") }

        let codexWeek = AgentLimitWindow(key: .weekly, minutes: 10080, usedPercent: 93, resetsAt: at(3 * d + 2 * h), level: .high, fullAt: at(6 * h))
        let codex = AgentAccount(id: "acct-codex-91c0", harness: "codex", login: .subscription, plan: "plus",
                                 origins: [.login(machine: "mbp", home: "user")], machines: ["mbp"],
                                 limits: AgentLimits(rejected: false, windows: [
                                     AgentLimitWindow(key: .fiveHour, minutes: 300, usedPercent: 23, resetsAt: at(3 * h), level: .ok),
                                     codexWeek,
                                 ]), level: .high, readAt: read, source: .session)
        let maxFive = AgentLimitWindow(key: .fiveHour, minutes: 300, usedPercent: 82, resetsAt: at(72 * 60), level: .warn, fullAt: at(40 * 60))
        let claudeMax = AgentAccount(id: "acct-claude-3f2a", harness: "claude", login: .subscription, plan: "max",
                               origins: [.login(machine: "mbp", home: "user"), .login(machine: "mini", home: "user")], machines: ["mbp", "mini"],
                               limits: AgentLimits(rejected: false, windows: [
                                   maxFive,
                                   AgentLimitWindow(key: .weekly, minutes: 10080, usedPercent: 64, resetsAt: at(4 * d), level: .ok),
                                   AgentLimitWindow(key: .weekly, scope: "opus", minutes: 10080, usedPercent: 41, resetsAt: at(4 * d), level: .ok),
                               ]), level: .warn, readAt: read, source: .session)
        let pro = AgentAccount(id: "acct-claude-pro-77e1", harness: "claude", login: .token, plan: "pro",
                               origins: [.secret(scope: "shared", agent: "reviewer", key: "CLAUDE_CODE_OAUTH_TOKEN")], machines: [],
                               limits: AgentLimits(rejected: false, windows: [
                                   AgentLimitWindow(key: .fiveHour, minutes: 300, usedPercent: 0, below: 25, level: .ok),
                                   AgentLimitWindow(key: .weekly, minutes: 10080, usedPercent: 12, resetsAt: at(5 * d), level: .ok),
                               ]), level: .ok, readAt: read.addingTimeInterval(-120), source: .probe)
        let grok = AgentAccount(id: "acct-grok-0b4d", harness: "grok", login: .apiKey, origins: [.login(machine: "mini", home: "user")],
                                machines: ["mini"], level: .unknown, readAt: read, source: .session,
                                error: AgentAccountError(code: .unavailable))
        var acks: [AgentAccountAck] = []
        if scene == "limits-acked" {
            acks = [
                AgentAccountAck(account: codex.id, window: codexWeek.ref, level: .high, resetsAt: codexWeek.resetsAt, by: "app@mbp", at: at(-10 * 60)),
                AgentAccountAck(account: claudeMax.id, window: maxFive.ref, level: .warn, resetsAt: maxFive.resetsAt, by: "app@mbp", at: at(-5 * 60)),
            ]
        }
        return AgentAccountsPage(accounts: [grok, pro, claudeMax, codex] + unsupported, acks: acks, levels: .defaults, home: "devbox")
    }

    /// The live sessions of the artboard: three items, one Enhance and one grok session.
    static func limitsSessions(now: Date = Date()) -> [DaemonSession] {
        func s(_ id: String, _ machine: MachineName, _ harness: String, _ key: String, _ state: DaemonSession.State, _ account: AgentAccountID) -> DaemonSession {
            DaemonSession(id: id, machine: machine, runtime: "oversire", harness: harness, cwd: "/Users/fritz", state: state,
                          stateSince: now.addingTimeInterval(-300), updatedAt: now, sources: ["wire"], key: key, account: account)
        }
        return [
            s("s-841", "mbp", "codex", StartKey.work("OVERSIRE-841"), .working, "acct-codex-91c0"),
            s("s-829", "mini", "claude", StartKey.work("OVERSIRE-829"), .waiting, "acct-claude-3f2a"),
            s("s-833", "mbp", "claude", StartKey.work("OVERSIRE-833"), .working, "acct-claude-3f2a"),
            s("s-enh", "mbp", "claude", StartKey.enhance("OVERSIRE-850"), .working, "acct-claude-3f2a"),
            s("s-212", "mini", "grok", StartKey.work("TREBI-212"), .working, "acct-grok-0b4d"),
        ]
    }

    // MARK: Pace (OVERSIRE-1146)

    static let glmAccount: AgentAccountID = "opencode-9c4e7a1b3d5f2ad8"
    static let maxAccount: AgentAccountID = "claude-7c1e9a40b25d3f8e3f2a"
    static let ompAccount: AgentAccountID = "omp-e3b9c4d7a1f05c62"
    static let codexAccount: AgentAccountID = "codex-4b8d0e6f1a2c9e7d5b31"

    /// The limits of the four accounts of the canvas "Limits with pace": GLM Coding Max 75% of its 5 h window, Claude Max 49% of its week,
    /// Omp 92% of its month, and Codex with no quota numbers.
    static func paceAccounts(now: Date = Date()) -> AgentAccountsPage {
        let read = now.addingTimeInterval(-40)
        let at = { (s: Double) in now.addingTimeInterval(s) }
        let h = 3600.0, d = 86400.0
        func window(_ key: AgentLimitWindowKey, _ scope: String? = nil, _ minutes: Int, _ used: Double, _ reset: Double) -> AgentLimitWindow {
            AgentLimitWindow(key: key, scope: scope, minutes: minutes, usedPercent: used, resetsAt: at(reset), level: used >= 100 ? .reached : used >= 90 ? .high : used >= 70 ? .warn : .ok)
        }
        func account(_ id: AgentAccountID, _ harness: String, _ plan: String?, _ windows: [AgentLimitWindow]) -> AgentAccount {
            AgentAccount(id: id, harness: harness, login: .subscription, plan: plan, origins: [.login(machine: "mbp", home: "user")], machines: ["mbp"],
                         limits: windows.isEmpty ? nil : AgentLimits(rejected: false, windows: windows),
                         level: windows.map(\.level).max { $0.rank < $1.rank } ?? .unknown, readAt: read, source: .session)
        }
        let accounts = [
            account(glmAccount, "opencode", "GLM Coding Max", [window(.fiveHour, nil, 300, 75, 2 * h + 39 * 60), window(.monthly, "mcp", 43200, 3.7, 15 * d)]),
            account(maxAccount, "claude", "Max", [window(.fiveHour, nil, 300, 16.4, 72 * 60), window(.weekly, nil, 10080, 49, 4 * d)]),
            account(ompAccount, "omp", "OpenCode Go", [window(.monthly, nil, 43200, 92, 6 * d), window(.weekly, nil, 10080, 9, 3 * d)]),
            account(codexAccount, "codex", "Plus", []),
        ]
        return AgentAccountsPage(accounts: accounts, acks: [], levels: .defaults, home: "mbp")
    }

    /// The pace of the same accounts. limits-pace-off has pacing off. Nil for the other scenes.
    static func pacePage(_ scene: String, now: Date = Date()) -> PacePage? {
        guard ["limits-pace", "limits-pace-off", "limits-pace-end", "settings-pacing", "settings-pacing-info"].contains(scene) else { return nil }
        let off = scene == "limits-pace-off"
        let at = { (s: Double) in now.addingTimeInterval(s) }
        let h = 3600.0, d = 86400.0
        let reserve = PaceSettings.defaults.reserve
        var settings = PaceSettings.defaults
        settings.on = !off
        func window(_ key: AgentLimitWindowKey, _ scope: String? = nil, _ minutes: Int, used: Double, line: Double, _ state: PaceLevel, reset: Double,
                    until: Double? = nil, reserveAt: Double? = nil) -> PaceWindow {
            PaceWindow(ref: AgentLimitWindow(key: key, scope: scope, minutes: minutes, usedPercent: used, level: .ok).ref, minutes: minutes, used: used, line: off ? 0 : line,
                       reserve: key == .fiveHour ? reserve.fiveHour : reserve.week, headroom: 100 - Double(reserve.week) - used, state: off ? .off : state,
                       resetsAt: at(reset), until: until.map(at), reserveAt: reserveAt.map(at))
        }
        func state(_ account: AgentAccountID, _ harness: String, _ plan: String, _ level: PaceLevel, worst: String?, line: Double, used: Double, until: Double?,
                   _ windows: [PaceWindow]) -> PaceState {
            PaceState(account: account, harness: harness, plan: plan, machines: ["mbp"], state: off ? .off : level, worst: worst, line: line, used: used,
                      headroom: 100 - line - used, until: until.map(at), wakeAt: until.map(at), since: at(-50 * 60), reserve: reserve, windows: windows)
        }
        return PacePage(settings: settings, accounts: [
            state(glmAccount, "opencode", "GLM Coding Max", .ahead, worst: "five_hour", line: 38, used: 75, until: 2 * h + 37 * 60, [
                window(.fiveHour, nil, 300, used: 75, line: 38, .ahead, reset: 2 * h + 39 * 60, until: 2 * h + 37 * 60, reserveAt: 15 * 60),
                window(.monthly, "mcp", 43200, used: 3.7, line: 80, .onPace, reset: 15 * d),
            ]),
            state(maxAccount, "claude", "Max", .ahead, worst: "weekly", line: 23, used: 49, until: 2 * d + 82 * 60, [
                window(.fiveHour, nil, 300, used: 16.4, line: 28.8, .onPace, reset: 72 * 60),
                window(.weekly, nil, 10080, used: 49, line: 23, .ahead, reset: 4 * d, until: 2 * d + 82 * 60),
            ]),
            state(ompAccount, "omp", "OpenCode Go", .atReserve, worst: "monthly", line: 72, used: 92, until: 6 * d, [
                window(.monthly, nil, 43200, used: 92, line: 72, .atReserve, reset: 6 * d, until: 6 * d),
                window(.weekly, nil, 10080, used: 9, line: 23, .onPace, reset: 3 * d),
            ]),
            state(codexAccount, "codex", "Plus", .unread, worst: nil, line: 0, used: 0, until: nil, []),
        ], home: "mbp", at: now)
    }

    /// Five workers: two on GLM Coding Max, one runbook step on Omp, two on Codex.
    static func paceSessions(now: Date = Date()) -> [DaemonSession] {
        func s(_ id: String, _ harness: String, _ key: String, _ account: AgentAccountID) -> DaemonSession {
            DaemonSession(id: id, machine: "mbp", runtime: "oversire", harness: harness, cwd: "/Users/fritz", state: .working,
                          stateSince: now.addingTimeInterval(-300), updatedAt: now, sources: ["wire"], key: key, account: account)
        }
        return [
            s("s-851", "opencode", StartKey.work("OVERSIRE-1151"), glmAccount),
            s("s-852", "opencode", StartKey.work("OVERSIRE-1152"), glmAccount),
            s("s-rb1", "omp", "runbook:rb_uishots.implement.1", ompAccount),
            s("s-841", "codex", StartKey.work("OVERSIRE-841"), codexAccount),
            s("s-842", "codex", StartKey.work("OVERSIRE-842"), codexAccount),
        ]
    }
}
