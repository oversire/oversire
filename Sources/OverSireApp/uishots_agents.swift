import Cocoa
import OverSireCore

// The Settings › Agents scenes of --uishots (OVERSIRE-888). The catalog is the temp store of the run: no real store, no daemon.
extension UIShots {
    /// settings-agents, -edit (claude-max) and -import (banner and sheet); settings-accounts and -edit (Z.ai); settings-queue.
    static let agentScenes: Set<String> = ["settings-agents", "settings-agents-edit", "settings-agents-import", "settings-accounts", "settings-accounts-edit",
                                           "settings-queue"]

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

    /// The scenes shoot the main window.
    func agentsScene(_ scene: String, in w: AppWindow) {
        MainActor.assumeIsolated {
            let imported = scene == "settings-accounts-edit"
            let c = agentCatalog
            c.homeDefs = { .yes }
            c.now = { Date().addingTimeInterval(-86400) }
            c.machine = { "mbp" }
            seedAgentsTab(c, imported: imported)
            let calls = AgentCalls(importer: { _ in throw NoDaemon.shot }, check: { _ in throw NoDaemon.shot },
                                   test: { _ in throw NoDaemon.shot })
            AgentCalls.shared = calls
            ImportScan.shared.seed(UIShots.importPlan(imported: imported))
            AgentKeyCache.keys = [
                AgentSecretKey(scope: AgentSecrets.accountScope, agent: "claude:zai", key: "ANTHROPIC_AUTH_TOKEN", setAt: Date()),
            ]
            AgentKeyCache.at = Date().addingTimeInterval(3600)
            LIMITS.set(page: AgentAccountsPage(accounts: [], acks: [], levels: .defaults, home: "mini"), sessions: [], status: .ok, frozen: true)
            w.router.go(.settings(.general))
            switch scene {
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

    private func seedAgentsTab(_ c: AgentCatalog, imported: Bool) {
        for a in c.agents { c.remove(a.name, scope: a.scope) }
        for a in c.accounts.accounts { try? c.accounts.remove(a.id) }
        try? c.accounts.save(AgentAccountDef(id: "claude:personal", harness: "claude", provider: .anthropic, login: .subscription))
        try? c.accounts.save(AgentAccountDef(id: "codex:personal", harness: "codex", provider: .openai, login: .subscription))
        if imported {
            try? c.accounts.save(AgentAccountDef(id: "claude:zai", label: "Z.ai", harness: "claude", provider: .zai, login: .apiKey, secretKey: "ANTHROPIC_AUTH_TOKEN",
                                                 baseUrl: "https://api.z.ai/api/anthropic",
                                                 models: ["opus": "GLM-5.3", "sonnet": "GLM-5.3", "haiku": "GLM-5.3-Air"],
                                                 env: [EnvVar(key: "API_TIMEOUT_MS", value: "3000000"),
                                                       EnvVar(key: "CLAUDE_CODE_AUTO_COMPACT_WINDOW", value: "4000000")], importedFrom: "claudez"))
        }
        let skip = AgentMode.skip
        let me = "claude:personal"
        try? c.save(AgentDef(name: "claude", cli: "claude", account: me, mode: skip), scope: .shared)
        try? c.save(AgentDef(name: "claude-max", cli: "claude", account: me, model: "opus", effort: "max", mode: skip), scope: .shared)
        try? c.save(AgentDef(name: "clause-sonnet", cli: "claude", account: me, model: "sonnet", effort: "high", mode: skip), scope: .shared)
        try? c.save(AgentDef(name: "claude-btd", cli: "claude", mode: skip), scope: .shared)
        try? c.save(AgentDef(name: "intake", cli: "claude", account: me, mode: .plan), scope: .shared)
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
            ImportScan.shared.reset()
            LIMITS.set(page: nil, sessions: [], status: .idle)
            AgentKeyCache.keys = nil
            AgentKeyCache.at = nil
            AgentCalls.shared = AgentCalls(importer: { try await MachinesController.shared.local.importAgentAccounts($0) },
                                           check: { try await MachinesController.shared.local.checkAgentAccount($0) },
                                           test: { try await MachinesController.shared.local.testAgent($0) })
        }
    }
}
