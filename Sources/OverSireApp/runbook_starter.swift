import Foundation
import OverSireCore
import RuntimeDaemon

/// Starts a runbook run on the sessions machine. The run keeps a copy of the runbook and of the resolved agents.
struct RunbookStarter {
    var runtime: () -> (any RunbookRunning)? = { ENV.runtime as? any RunbookRunning }
    var root: (ProjectSummary) -> String? = { PROJECTS_CFG.orcaRoot($0) }
    var cfg: () -> ProjectsConfig = { PROJECTS_CFG }
    /// A daemon with no feature launch-tabs: the run opens in an own workspace, and the user gets a note.
    var noteNoTabs: (String) -> Void = SessionTab.noTabsNote

    /// The body of the start. Each agent of the steps resolves as a Work start of the item: the command name is the item key.
    /// An unknown agent does not refuse the start (OVERSIRE-1080): the daemon runs the default agent under the unknown name.
    /// `place` nil takes the setting of the project. With `snap`, the place tab names the tab of the epic, the parent item or the item.
    /// The daemon makes the title of each step pane. Plan has no work dir: its steps read the repo in place.
    /// `origin` marks the automatic starts, as "autopilot": the daemon paces them.
    func request(_ book: Runbook, item: Item, in summary: ProjectSummary, at step: String? = nil, place: SessionPlace? = nil,
                 snap: ProjectSnapshot? = nil, origin: String? = nil) throws -> RunbookStart {
        guard let repo = root(summary), !repo.isEmpty else { throw SessionStartError.noRoot(summary.identifier) }
        let rt = cfg().runtime
        let errors = book.validate(agents: rt.runbookAgents, fallback: rt.agent).errors
        guard errors.isEmpty else { throw RunbookRefusal(message: "\(book.name) has problems.", problems: errors) }
        var agents: [String: AgentLaunchSpec] = [:]
        for name in Set(book.steps.map(\.agent)) { agents[name] = try spec(rt.runbookAgent(name).name, key: item.key, title: item.title) }
        let ref = ItemRef(project: summary.ref, id: item.id, key: item.key, url: URL(string: item.url) ?? URL(string: "about:blank")!)
        var s = RunbookStart(item: ref, title: item.title, repo: repo, runbook: book, agents: agents, startAt: step, origin: origin)
        if let snap, (place ?? cfg().sessionPlace(summary.identifier)) == .tab {
            s.place = .tab
            s.tab = SessionTab.of(item, in: snap)
            if book.id != Runbook.planID { s.workDir = cfg().workDir(root: repo, binding: nil, key: item.key) }
        }
        return s
    }

    /// One agent as a start of the item resolves it. A step patch of a run uses it too.
    /// An agent kind of Orca starts itself (OVERSIRE-1077), so the spec has no command.
    func spec(_ name: String, key: String, title: String) throws -> AgentLaunchSpec {
        let rt = cfg().runtime
        let project = key.split(separator: "-").dropLast().joined(separator: "-")
        let l = rt.launch(name, name: key, key: key, title: title).withArtifactAccount(cfg().artifactTarget(project)?.raw)
        if OrcaAgentName.id(name) != nil { return l.spec(command: nil) }
        let command: String
        do { command = try rt.command(for: name).resolve(name: key, key: key, title: title) } catch {
            throw SessionStartError.badCommand(String(describing: error))
        }
        return l.spec(command: command)
    }

    func start(_ book: Runbook, item: Item, in summary: ProjectSummary, at step: String? = nil, place: SessionPlace? = nil,
               snap: ProjectSnapshot? = nil, origin: String? = nil) async throws -> RunbookRun {
        let s = try request(book, item: item, in: summary, at: step, place: place, snap: snap, origin: origin)
        guard let rt = runtime() else { throw SessionStartError.noRuntime }
        guard rt.capabilities.contains(.runbooks) else { throw SessionStartError.noRunbooks }
        // An unknown agent runs the default agent, so the machine check takes the resolved names.
        for name in Set(book.steps.map(\.agent)).sorted() {
            let agent = cfg().runtime.runbookAgent(name).name
            if let why = cfg().runtime.launch(agent, name: item.key, key: item.key, title: item.title).refusal(on: rt.account.id) {
                throw SessionStartError.runsOn(why)
            }
        }
        let run: RunbookRun
        do {
            run = try await rt.startRunbook(s)
        } catch ProviderError.vendor(MachineRuntime.noLaunchTabs, _) where s.place == .tab {
            // An old daemon: the run opens in an own workspace, and the user gets a note.
            await MainActor.run { noteNoTabs(rt.account.id) }
            var own = s
            own.place = nil
            own.tab = nil
            own.workDir = nil
            run = try await rt.startRunbook(own)
        }
        await MainActor.run { RUNBOOKS.apply(run) }
        return run
    }
}
