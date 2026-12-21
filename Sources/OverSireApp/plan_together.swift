import AppKit
import OverSireCore

/// Plan N together (OVERSIRE-1088): one interactive session for many items of one project. The agent of step 1 of the Plan
/// runbook of the project plans each item, in map order. The start key `plan:A+B+C` holds the plan review of each item
/// (OVERSIRE-1087). The session is a pane of the tab of the epic of the items, else of an own tab.
struct PlanTogetherRequest: Equatable {
    var keys: [String]              // the map order, upper case
    var project: ProjectSummary
    var runbook: String             // the Plan runbook id
    var step: String                // the id of step 1
    var agent: String               // the resolved agent name
    var fallback: Bool              // true when OVERSIRE-1080 runs the default agent
    var prompt: String
    var paneTitle: String           // "Plan · CAR-165 +3"
    var tab: LaunchTab              // the tab of the epic of the keys, else an own tab
    var startKey: String            // StartKey.plan(keys)
    var root: String
    var launch: AgentLaunch         // the agent as the start sends it

    /// "plan-car-165-4". One key: the name of the Plan session of the item, "plan-car-165".
    var name: String { Self.name(keys) }

    /// The keys as one line: "CAR-165, CAR-166, CAR-167 and CAR-168".
    var keyList: String { SessionPrompt.and(keys) }

    /// True when the pane opens in the tab of the epic of the keys.
    var inEpicTab: Bool { tab.key.hasPrefix("epic:") }

    /// The toast after the start: what runs, and where.
    var toast: String { Self.toast(paneTitle: paneTitle, epic: inEpicTab ? tab.title : nil, count: keys.count) }

    static func name(_ keys: [String]) -> String {
        guard let first = keys.first else { return "plan" }
        return "plan-" + first.lowercased() + (keys.count == 1 ? "" : "-\(keys.count)")
    }

    /// "Plan · CAR-165 +3". One key: "Plan · CAR-165".
    static func paneTitle(_ keys: [String]) -> String {
        guard let first = keys.first else { return "Plan" }
        return keys.count == 1 ? "Plan · \(first)" : "Plan · \(first) +\(keys.count - 1)"
    }

    /// `epic` nil: the pane opens in an own tab.
    static func toast(paneTitle: String, epic: String?, count: Int) -> String {
        let place = epic.map { "runs in the tab of epic \($0)" } ?? "runs in its own tab \(paneTitle)"
        return "\(paneTitle) \(place). One session plans \(count) item\(count == 1 ? "" : "s"); each plan comes to Work › Review."
    }
}

enum PlanTogetherError: Error, LocalizedError, Equatable {
    case empty
    case tooMany(Int)
    case notInProject(String)
    case live(String)
    case noPlanRunbook(String)
    case noRoot(String)
    case noRuntime
    case badCommand(String)
    case launch(String)

    /// One short sentence.
    var message: String {
        switch self {
        case .empty: return "Give at least one item key."
        case .tooMany(let n): return "Plan together takes at most \(n) items. Give fewer keys."
        case .notInProject(let k): return "\(k) is not an item of the same project."
        case .live(let k): return "\(k) has a live session. Stop it, or leave it out."
        case .noPlanRunbook(let p): return "\(p) has no Plan runbook. Set Plan with in the project settings."
        case .noRoot(let p): return SessionStartError.noRoot(p).errorDescription ?? ""
        case .noRuntime: return SessionStartError.noRuntime.errorDescription ?? ""
        case .badCommand(let e): return SessionStartError.badCommand(e).errorDescription ?? ""
        case .launch(let m): return "The session did not start: \(m)"
        }
    }

    var errorDescription: String? { message }
}

struct PlanTogetherStarter {
    static let maxItems = 20

    let agents: AgentIndex
    let store: ProjectStore
    var root: (ProjectSummary) -> String? = { PROJECTS_CFG.orcaRoot($0) }
    var cfg: () -> ProjectsConfig = { PROJECTS_CFG }
    var events: EventDesk = EVENTS

    init(_ agents: AgentIndex, store: ProjectStore) {
        self.agents = agents
        self.store = store
    }

    /// The Plan session of the key when one is open (PlanStarter.session). A session that ended does not count.
    private func open(_ key: String) -> AgentSession? {
        PlanStarter(agents, store: store).session(key).flatMap { $0.phase == .done ? nil : $0 }
    }

    /// Checks the keys and the setup, and builds what the start sends. `keys` is the map order. The case does not matter,
    /// and a key that comes twice counts once. `why` is the reason line of the prompt; nil leaves the line out.
    func request(keys raw: [String], in snap: ProjectSnapshot, why: String?) throws -> PlanTogetherRequest {
        var seen: Set<String> = []
        let keys = raw.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !keys.isEmpty else { throw PlanTogetherError.empty }
        guard keys.count <= Self.maxItems else { throw PlanTogetherError.tooMany(Self.maxItems) }
        let summary = snap.summary
        var items: [Item] = []
        for key in keys {
            guard let item = snap.items.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) else { throw PlanTogetherError.notInProject(key) }
            guard open(key) == nil else { throw PlanTogetherError.live(key) }
            items.append(item)
        }
        let cfg = cfg()
        guard let book = cfg.runbook(for: summary.identifier, use: .plan), let step = book.steps.first else { throw PlanTogetherError.noPlanRunbook(summary.identifier) }
        guard let root = root(summary), !root.isEmpty else { throw PlanTogetherError.noRoot(summary.identifier) }
        guard agents.runtime() != nil else { throw PlanTogetherError.noRuntime }
        let rt = cfg.runtime
        let (agent, fallback) = rt.runbookAgent(step.agent)
        let name = PlanTogetherRequest.name(keys)
        let paneTitle = PlanTogetherRequest.paneTitle(keys)
        var launch = rt.launch(agent, name: name, key: keys[0], title: paneTitle).withArtifactAccount(cfg.artifactTarget(summary.identifier)?.raw)
        // An agent kind of Orca starts itself (OVERSIRE-1077), so the start sends no command.
        if OrcaAgentName.id(agent) == nil {
            do { launch.command = try rt.command(for: agent).resolve(name: name, key: keys[0], title: paneTitle) } catch {
                throw PlanTogetherError.badCommand(String(describing: error))
            }
        }
        let startKey = StartKey.plan(keys)
        let line = why?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PlanTogetherRequest(keys: keys, project: summary, runbook: book.id, step: step.id, agent: agent, fallback: fallback,
                                   prompt: SessionPrompt.planTogether(keys: items.map { (key: $0.key, title: $0.title, url: $0.url) }, project: summary.title,
                                                                      why: line?.isEmpty == false ? line : nil),
                                   paneTitle: paneTitle, tab: SessionTab.of(keys: keys, in: snap) ?? LaunchTab(key: startKey, title: paneTitle),
                                   startKey: startKey, root: root, launch: launch)
    }

    /// Opens the one session, then writes one `plan.started` row for each key. `done` gets the launch, or the reason of a failure.
    /// `by` is the caller of the start, for the rows.
    func start(_ r: PlanTogetherRequest, by actor: EventActor = .user, done: @escaping (Result<Launch, PlanTogetherError>) -> Void) {
        let name = r.name, n = r.keys.count
        agents.launch(key: r.keys[0], note: nil, root: r.root, agent: r.launch, prompt: r.prompt, title: r.paneTitle,
                      startKey: r.startKey, tab: r.tab) { res in
            switch res {
            case .failure(let e): done(.failure(.launch(e.message)))
            case .success(let l) where l.reused: done(.failure(.launch("A Plan session for these items runs already. OverSire shows that session.")))
            case .success(let l):
                for k in r.keys {
                    events.action(.planStarted, item: k, project: r.project.identifier, verb: "plan",
                                  "Plan session \(name) with \(n) item\(n == 1 ? "" : "s")",
                                  payload: ["runbook": .string(r.runbook), "keys": .array(r.keys.map(JSONValue.string)), "step": .string(r.step)],
                                  actorType: actor.type, actor: actor.name, via: actor.via)
                }
                done(.success(l))
            }
        }
    }

    /// Plan N together of the Map menu (OVERSIRE-1086). `make` gives the starter of the app, or nil when the app is closing.
    /// The toast of a start tells where the session runs. A failure shows its reason.
    static func installMenuHandler(_ make: @escaping () -> PlanTogetherStarter?) {
        MapMany.planTogether = { keys, _, snap, window in
            MainActor.assumeIsolated {
                guard let s = make() else { return }
                let r: PlanTogetherRequest
                do { r = try s.request(keys: keys, in: snap, why: nil) } catch {
                    AlertConfirm.tell("Plan did not start", info: (error as? PlanTogetherError)?.message ?? error.localizedDescription, in: window)
                    return
                }
                s.start(r) { res in
                    switch res {
                    case .failure(let e): AlertConfirm.tell("Plan did not start", info: e.message, in: window)
                    case .success(let l):
                        PageToast.show(r.toast, action: ("Open", { s.agents.reveal(card: l.card) { e in
                            MainActor.assumeIsolated { if let e { ClickToast.show("Orca cannot show the session: \(e.message)", bad: true) } }
                        } }), in: window)
                        // A note of the daemon says why an agent of Orca opened in its own tab (OVERSIRE-1077).
                        if let note = l.note { s.agents.noteLaunch(note) }
                    }
                }
            }
        }
    }
}
