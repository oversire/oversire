import Cocoa
import OverSireCore

// The agent limits scenes of --uishots (OVERSIRE-844). The book is frozen: it makes no network call.
extension UIShots {
    /// limits-mixed, -acked, -empty, -nodaemon and -oldhome: the Limits tab. settings-limits: the Levels row.
    /// small-limits-mixed, -acked and -nodaemon: the Limits tab of the small popover (OVERSIRE-855).
    static let limitScenes: Set<String> = ["limits-mixed", "limits-acked", "limits-empty", "limits-nodaemon", "limits-oldhome", "settings-limits",
                                           "small-limits-mixed", "small-limits-acked", "small-limits-nodaemon"]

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
            LIMITS.set(page: UIShots.limitsPage(scene), sessions: UIShots.limitsSessions(), status: status, frozen: true)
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
            GlanceVC.tab = .now
        }
    }

    /// The data of the approved artboard, with home devbox. Nil for the scenes with no home answer.
    static func limitsPage(_ scene: String, now: Date = Date()) -> AgentAccountsPage? {
        guard scene != "limits-nodaemon", scene != "limits-oldhome" else { return nil }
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
}
