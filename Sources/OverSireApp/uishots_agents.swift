import Cocoa
import OverSireCore

// The Settings › Agents scenes of --uishots (OVERSIRE-888). The catalog is the temp store of the run: no real store, no daemon.
extension UIShots {
    /// settings-agents, -edit (claude-max), -import (banner and sheet) and -offline (home does not answer); settings-accounts and -edit (Z.ai);
    /// settings-queue; settings-prices and -idle (the fold open); settings-pacing, -old (the home has no pace) and -info (scrolled to the info cards) (OVERSIRE-1146).
    static let agentScenes: Set<String> = ["settings-agents", "settings-agents-edit", "settings-agents-import", "settings-agents-offline",
                                           "settings-accounts", "settings-accounts-edit",
                                           "settings-queue", "settings-prices", "settings-prices-card", "settings-prices-new-date", "settings-prices-unpriced",
                                           "settings-prices-idle", "settings-pacing", "settings-pacing-old", "settings-pacing-info"]

    /// The scripts of the board. A fake path and no value: a plan holds names and env keys only.
    static func importPlan(imported: Bool = false) -> [ImportScript] {
        let zai = "https://api.z.ai/api/anthropic"
        func oauth(_ n: String, agent: String? = nil) -> ImportScript {
            ImportScript(script: "claude-\(n)", path: "~/bin/claude-\(n)", account: "claude:\(n)", provider: .anthropic, login: .oauth,
                         secretKey: "CLAUDE_CODE_OAUTH_TOKEN", agent: agent, usedBy: agent.map { [$0] } ?? [])
        }
        return [
            oauth("btd", agent: "claude-btd"), oauth("ocral"), oauth("sling"),
            ImportScript(script: "claudez", path: "~/bin/claudez", account: "claude:zai", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN",
                         baseUrl: zai, models: ["opus": "GLM-5.3", "sonnet": "GLM-5.3", "haiku": "GLM-5.3-Air"],
                         envKeys: ["API_TIMEOUT_MS", "CLAUDE_CODE_AUTO_COMPACT_WINDOW"], agent: imported ? nil : "glm", exists: imported),
            ImportScript(script: "claudezf", path: "~/bin/claudezf", account: "claude:zai", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN",
                         baseUrl: zai, skipped: "Same file as claudez."),
        ]
    }

    private enum NoDaemon: Error { case shot }

    /// The page of the board in the contract fixtures, with one more idle account so that the empty rows fold, and no second Z.ai account (the import folds it).
    /// The fixture has the Mac login row of claude. Nil when the file is missing.
    static func pricesBoard(file: String = #filePath) -> PricesPage? {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Contract/fixtures/prices-page/board.json")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), var page = try? dec.decode(PricesPage.self, from: data) else { return nil }
        page.accounts.removeAll { $0.account == "claude:zai-2" }
        for i in page.unpriced.indices { page.unpriced[i].accounts.removeAll { $0 == "claude:zai-2" } }
        if var sling = page.accounts.first(where: { $0.account == "claude:ocral" }) {
            sling.account = "claude:sling"
            sling.label = "Claude · Sling"
            sling.pricing.account = "claude:sling"
            page.accounts.append(sling)
        }
        for name in ["claude", "clause-sonnet"] {
            guard var v = page.agents.first(where: { $0.agent == "claude-max" }) else { break }
            v.agent = name
            if name == "claude" { v.model = nil; v.row = nil }
            page.agents.append(v)
        }
        page.unpriced = page.unpriced.filter { $0.model == "gpt-5.5-codex" }
        return page
    }

    /// The scenes shoot the main window.
    func agentsScene(_ scene: String, in w: AppWindow) {
        MainActor.assumeIsolated {
            let imported = scene == "settings-accounts-edit"
            let c = agentCatalog
            c.homeDefs = { .yes }
            c.now = { Date().addingTimeInterval(-86400) }
            c.machine = { "mbp" }
            seedAgentsTab(c, imported: imported, prices: scene.hasPrefix("settings-prices"), offline: scene == "settings-agents-offline")
            PRICES.set(page: Self.pricesBoard(), frozen: true)
            let calls = AgentCalls(importer: { _ in throw NoDaemon.shot }, check: { _ in throw NoDaemon.shot },
                                   test: { _ in throw NoDaemon.shot })
            AgentCalls.shared = calls
            ImportScan.shared.seed(UIShots.importPlan(imported: imported))
            AgentKeyCache.keys = [
                AgentSecretKey(scope: AgentSecrets.accountScope, agent: "claude:zai", key: "ANTHROPIC_AUTH_TOKEN", setAt: Date()),
            ]
            AgentKeyCache.at = Date().addingTimeInterval(3600)
            let pacing = scene.hasPrefix("settings-pacing")
            LIMITS.set(page: pacing ? UIShots.paceAccounts() : AgentAccountsPage(accounts: [], acks: [], levels: .defaults, home: "mini"),
                       pace: UIShots.pacePage(scene), sessions: pacing ? UIShots.paceSessions() : [], status: .ok, frozen: true)
            LIMITS.held = { [:] }
            if pacing { LIMITS.held = { [UIShots.glmAccount: 1, UIShots.maxAccount: 1] } }
            w.router.go(.settings(.general))
            switch scene {
            case "settings-pacing", "settings-pacing-old":
                // settings-pacing-old: the home has the accounts but no pace route.
                w.router.go(.settings(.agents, tab: .pacing))
            case "settings-pacing-info":
                // The window is shorter than the page: scroll to the cards "How it decides" and "Quota sources".
                w.router.go(.settings(.agents, tab: .pacing))
                UIShots.scrollTo(CardGrid.self, in: w)
            case "settings-agents-edit":
                AgentDraft.current = c.agents.first { $0.name == "claude-max" }.map { AgentDraft(editing: $0) }
                w.router.go(.settings(.agents))
                UIShots.scrollTo(AgentEditor.self, in: w)
            case "settings-agents-import":
                w.router.go(.settings(.agents))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    ImportSheet(plan: ImportScan.shared.pending, env: AgentsEnv(catalog: c, secrets: self.agentSecrets, places: self.agentPlaces,
                                                                                keys: AgentKeyCache.keys, window: { w.window })).present()
                }
            case "settings-accounts":
                w.router.go(.settings(.agents, tab: .accounts))
            case "settings-accounts-edit":
                AccountDraft.current = c.accounts.account("claude:zai").map { AccountDraft(editing: $0) }
                w.router.go(.settings(.agents, tab: .accounts))
                UIShots.scrollTo(AccountEditor.self, in: w)
            case "settings-queue":
                w.router.go(.settings(.agents, tab: .queue))
            case "settings-prices", "settings-prices-unpriced":
                PricesState.account = "claude:personal"
                w.router.go(.settings(.agents, tab: .prices))
                if scene == "settings-prices-unpriced" { UIShots.scrollTo(RateCardsView.self, in: w) }
            case "settings-prices-idle":
                PricesState.account = "claude:login"
                PricesState.idleOpen = true
                w.router.go(.settings(.agents, tab: .prices))
            case "settings-prices-card":
                PricesState.account = "claude:zai"
                PricesState.card = "zai"
                w.router.go(.settings(.agents, tab: .prices))
                UIShots.scrollTo(RateCardsView.self, in: w)
            case "settings-prices-new-date":
                PricesState.account = "claude:personal"
                PricesState.card = "zai"
                w.router.go(.settings(.agents, tab: .prices))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    func find(_ v: NSView) -> RateCardsView? { (v as? RateCardsView) ?? v.subviews.lazy.compactMap(find).first }
                    w.page.map { $0.view }.flatMap(find)?.newDate()
                }
            default:
                w.router.go(.settings(.agents))
            }
        }
    }

    /// Shows the editor: the window is shorter than the page.
    private static func scrollTo<T: NSView>(_ type: T.Type, in w: AppWindow) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            func find(_ v: NSView) -> T? { (v as? T) ?? v.subviews.lazy.compactMap(find).first }
            guard let v = w.page.map({ $0.view }).flatMap(find) else { return }
            v.scrollToVisible(v.bounds)
        }
    }

    private func seedAgentsTab(_ c: AgentCatalog, imported: Bool, prices: Bool = false, offline: Bool = false) {
        var cfg = c.config()
        for a in c.local { cfg.remove(a.name) }
        c.setConfig(cfg)
        var accounts = [AgentAccountDef(id: "claude:personal", harness: "claude", provider: .anthropic, login: .subscription),
                        AgentAccountDef(id: "codex:personal", harness: "codex", provider: .openai, login: .subscription)]
        var agents: [AgentDef] = []
        if imported {
            accounts.append(AgentAccountDef(id: "claude:zai", label: "Z.ai", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN",
                                            baseUrl: "https://api.z.ai/api/anthropic",
                                            models: ["opus": "GLM-5.3", "sonnet": "GLM-5.3", "haiku": "GLM-5.3-Air"],
                                            env: [EnvVar(key: "API_TIMEOUT_MS", value: "3000000"),
                                                  EnvVar(key: "CLAUDE_CODE_AUTO_COMPACT_WINDOW", value: "4000000")], importedFrom: "claudez"))
        }
        if prices {
            for id in ["btd", "ocral", "sling"] {
                accounts.append(AgentAccountDef(id: "claude:\(id)", harness: "claude", provider: .anthropic, login: .oauth, secretKey: "CLAUDE_CODE_OAUTH_TOKEN"))
            }
            accounts.append(AgentAccountDef(id: "claude:zai", label: "Z.ai", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN",
                                            baseUrl: AgentProvider.presets[.zai]?.baseUrl))
            agents.append(AgentDef(name: "glm", cli: "claude", account: "claude:zai", mode: .skip))
            agents.append(AgentDef(name: "codex", cli: "codex", account: "codex:personal"))
        }
        let skip = AgentMode.skip
        let me = "claude:personal"
        agents += [AgentDef(name: "claude", cli: "claude", account: me, mode: skip),
                   AgentDef(name: "claude-max", cli: "claude", account: me, model: "opus", effort: "max", mode: skip),
                   AgentDef(name: "clause-sonnet", cli: "claude", account: me, model: "sonnet", effort: "high", mode: skip),
                   AgentDef(name: "claude-btd", cli: "claude", account: prices ? "claude:btd" : nil, mode: skip),
                   AgentDef(name: "intake", cli: "claude", account: me, mode: .plan)]
        let at = c.now()
        c.seed(agents: agents.map { var d = $0; d.updatedAt = at; d.updatedBy = "mbp"; return d },
               accounts: accounts.map { var a = $0; a.updatedAt = at; a.updatedBy = "mbp"; return a },
               status: offline ? .offline("mini") : .ok, readAt: offline ? Date().addingTimeInterval(-7200) : nil)
        var lists: [String: AgentModelBook.Entry] = [:]
        for cli in RuntimeConfig.baseCLIs { lists[cli] = .init(models: [], warning: nil) }
        lists["claude"] = .init(models: [AgentModel(id: "opus", name: "Opus 5.5", isDefault: true), AgentModel(id: "sonnet", name: "Sonnet 5.5"),
                                         AgentModel(id: "haiku", name: "Haiku 5.5")], warning: nil)
        AgentModelBook.shared.seed(lists)
    }

    /// Puts the drafts, the scan, the keys and the calls back after an agents scene.
    func endAgentsScenes() {
        MainActor.assumeIsolated {
            AgentDraft.current = nil
            AccountDraft.current = nil
            AgentDraft.filter = .all
            PRICES.set(page: nil, status: .idle)
            PricesState.reset()
            ImportScan.shared.reset()
            LIMITS.set(page: nil, sessions: [], status: .idle)
            LIMITS.held = { [:] }
            AgentKeyCache.keys = nil
            AgentKeyCache.at = nil
            AgentCalls.shared = AgentCalls(importer: { try await MachinesController.shared.local.importAgentAccounts($0) },
                                           check: { try await MachinesController.shared.local.checkAgentAccount($0) },
                                           test: { try await MachinesController.shared.local.testAgent($0) })
        }
    }
}
