import Cocoa
import OverSireAI
import OverSireCore
import RuntimeDaemon

// Settings › Agents › Agents: the default agent, the table of agents, the env for all agents and the prompts (OVERSIRE-888).
extension SettingsPage {
    var agentsEnv: AgentsEnv {
        // "Show in Orca" needs Orca on this Mac.
        let local = data.agentIndex.canReveal
        return AgentsEnv(catalog: data.agentCatalog, secrets: data.agentSecrets, places: data.agentPlaces, keys: AgentKeyCache.keys,
                         window: { [weak self] in self?.view.window }, open: { [weak self] in self?.go($0) },
                         orca: local ? { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Orca.app")) } : nil)
    }

    func agentsTab(_ b: NSStackView) {
        let env = agentsEnv
        AgentKeyCache.load(data.agentSecrets)
        ImportScan.shared.scanIfDue(env.calls)
        homeDefsWatch(b)
        movedAgentsNote(b)
        // The warnings of the table follow the agent kinds that Orca lists (OVERSIRE-1077).
        b.addArrangedSubview(AlertsWatch(OrcaAgentBook.changed) { [weak self] in self?.reloadWhenIdle() })
        orcaStatus(b)
        if !ImportScan.shared.pending.isEmpty, !ImportScan.shared.failed {
            b.addFull(ImportBanner(plan: ImportScan.shared.pending, env: env))
        }
        newSessions(b)
        let r = PROJECTS_CFG.runtime
        // The agent kinds of Orca (OVERSIRE-1077) tell which base CLIs Orca does not list.
        OrcaAgentBook.shared.refresh()
        let input = AgentsTableModel.Input(agents: data.agentCatalog.agents, accounts: data.agentCatalog.accounts.accounts, defaultAgent: r.agent,
                                           intakeAgent: r.intakeAgent, runbooks: r.runbooks, machine: data.agentPlaces.this,
                                           modelNames: modelNames, plan: ImportScan.shared.plan, keys: AgentKeyCache.keys,
                                           prices: PRICES.page, orcaAgents: OrcaAgentBook.shared.agents(), orcaMachine: OrcaAgentBook.shared.machine)
        let table = AgentsSection(env: env, input: input)
        table.identifier = SettingsAnchor.agentsList.id
        b.addFull(table)
        allAgentsEnv(b, env)
        prompts(b)
    }

    /// The notes of the move of the agents of this Mac (OVERSIRE-1282). A banner shows 4 lines, so each note has its own.
    private func movedAgentsNote(_ b: NSStackView) {
        let catalog = data.agentCatalog
        for line in catalog.config().localAgentsNote {
            let close = ActionButton("Close") {
                var cfg = catalog.config()
                cfg.localAgentsNote.removeAll { $0 == line }
                catalog.setConfig(cfg)
                catalog.post()
            }
            b.addFull(Banner(.info, title: "Agent moved", body: line, actions: [close]))
        }
    }

    // A model id to its name, from the lists of the harnesses.
    private var modelNames: [String: String] {
        var out: [String: String] = [:]
        for list in AgentModelBook.shared.lists.values {
            for m in list.models { if let n = m.name, n != m.id { out[m.id] = n } }
        }
        return out
    }

    /// Reads home when the last read is old, and builds again when the agents change. A failed read shows a banner.
    func homeDefsWatch(_ b: NSStackView) {
        let catalog = data.agentCatalog
        catalog.refreshIfDue()
        b.addArrangedSubview(AlertsWatch(AgentCatalog.changed) { [weak self] in self?.reloadWhenIdle() })
        guard let text = catalog.status.text else { return }
        let copy = catalog.readAt.map { "The list is the copy of home from \(MachinesModel.ago($0, now: Date()))." } ?? "OverSire has no copy of the list."
        b.addFull(Banner(.warning, title: "OverSire cannot read the agents and the accounts from home.", body: "\(text) \(copy)",
                         actions: [ActionButton("Machines ›") { [weak self] in self?.go(.settings(.machines)) }]))
    }

    // Only when OverSire cannot reach the sessions machine. The project settings page has the workspace of each project.
    private func orcaStatus(_ b: NSStackView) {
        guard data.agentIndex.ready == nil else { return }
        b.addFull(Banner(.warning, title: "OverSire cannot reach the machine that runs the agent sessions.",
                         body: "Sessions run on \(MACHINES.sessions ?? "this Mac"). Install the OverSire daemon there, or pick another machine.",
                         actions: [ActionButton("Machines ›") { [weak self] in self?.go(.settings(.machines)) }]))
    }

    private func newSessions(_ b: NSStackView) {
        let r = PROJECTS_CFG.runtime
        let agents = r.agents
        let agent = PopUp(agents, selected: agents.firstIndex(of: r.agent) ?? 0, label: "Default agent") { i in
            PROJECTS_CFG.runtime.agent = agents[i]
            saveConfig()
        }
        let prompt = TextInput(r.prompt, placeholder: RuntimeConfig.defaultPrompt, label: "Prompt", mono: true, lines: 2) { v in
            PROJECTS_CFG.runtime.prompt = v.trimmingCharacters(in: .whitespacesAndNewlines)
            saveConfig()
        }
        b.addFull(section(.sessions, [
            FieldRow("Default agent", note: "A project can choose another.", agent),
            FieldRow("Prompt", note: "{url} {group} {key} {title}", prompt),
        ]))
    }

    private func allAgentsEnv(_ b: NSStackView, _ env: AgentsEnv) {
        let c = Card(title: "Env for all agents", padding: 12)
        c.add(NSTextField.text("Each agent gets these rows. The env of an agent wins on the same key. A value takes {name}, {KEY}, {key} and {title}.",
                               size: 11.5, color: Palette.dim, lines: 2))
        let ops = AgentUI.secretOps(places: env.places, keys: env.keys, scope: env.secrets.scope(.shared), agent: AgentDef.allAgents,
                                    set: { k, v in try await env.secrets.set(AgentDef.allAgents, scope: .shared, key: k, value: v) },
                                    remove: { k in try await env.secrets.remove(AgentDef.allAgents, scope: .shared, key: k) },
                                    failed: { [weak self] what, e in AlertConfirm.tell("OverSire could not \(what) the secret", info: e.localizedDescription, in: self?.view.window) })
        let catalog = env.catalog
        c.add(EnvEditor(agent: AgentDef.allAgents, env: catalog.allEnv, secrets: ops,
                        noSecrets: AgentSecrets.Failure.noHome.localizedDescription) { [weak self] rows in
            let errors = AgentEnv.errors(rows)
            guard errors.isEmpty else { throw CatalogError.env(errors) }
            Task { @MainActor in
                do { try await catalog.saveAllEnv(rows) } catch {
                    AlertConfirm.tell("OverSire could not save the env for all agents", info: error.localizedDescription, in: self?.view.window)
                }
            }
        })
        b.addFull(c)
    }

    private func prompts(_ b: NSStackView) {
        let c = Card(title: "Prompts", padding: 12)
        let r = PROJECTS_CFG.runtime
        promptEditor(c, "Snap basket prompt", value: r.snapPrompt, initial: SnapTicket.defaultPrompt,
                     help: "The first message of the agent after Send. {key} ticket key · {item} item id · {intake} intake id · "
                         + "{count} shot count · {workspace} · {project} · {dir} folder of the images.") { PROJECTS_CFG.runtime.snapPrompt = $0 }
        promptEditor(c, "New session prompt (intake)", value: r.sessionIntakePrompt, initial: SessionPrompt.intakeDefault,
                     help: "The first message of a new session with an intake item. {text} the prompt · {key} item key · {item} item id · "
                         + "{intake} intake id · {workspace} · {project}. With no files, the lines with {item} drop.") { PROJECTS_CFG.runtime.sessionIntakePrompt = $0 }
        promptEditor(c, "New session prompt (files)", value: r.sessionFilesPrompt, initial: SessionPrompt.filesDefault,
                     help: "The first message of a new session with files and no item. {text} the prompt · {paths} the file paths on the sessions machine, "
                         + "one on each line. With no files, the prompt goes as typed.") { PROJECTS_CFG.runtime.sessionFilesPrompt = $0 }
        promptEditor(c, "Plan prompt", value: r.refinePrompt, initial: SessionPrompt.refineDefault,
                     help: "The first message of Plan on a work item. Plan on an intake item uses the intake prompt above. "
                         + "{text} title and description · {key} item key · {item} item id · {workspace} · {project}. "
                         + "With no files, the lines with {item} drop.") { PROJECTS_CFG.runtime.refinePrompt = $0 }
        b.addFull(c)
    }

    // A prompt template with Reset. An empty text gives the default again.
    private func promptEditor(_ card: Card, _ title: String, value: String, initial: String, help: String, set: @escaping (String) -> Void) {
        let reset = ActionButton("Reset", style: .link) { [weak self] in
            set(initial)
            saveConfig()
            self?.reload()
        }
        reset.isEnabled = value != initial
        reset.setAccessibilityLabel("Reset the \(title.lowercased())")
        card.add(NSStackView(h: [NSTextField.text(title, size: 12.5, weight: .semibold), Spacer(), reset], spacing: 8))
        let prompt = SnapNoteView(placeholder: initial)
        prompt.text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        prompt.string = value
        prompt.text.setAccessibilityLabel(title)
        prompt.onChange = { t in
            set(t.isEmpty ? initial : t)
            saveConfig()
        }
        prompt.heightAnchor.constraint(equalToConstant: 96).isActive = true
        card.add(prompt)
        card.add(NSTextField.text(help, size: 11.5, color: Palette.dim, lines: 2))
    }
}
