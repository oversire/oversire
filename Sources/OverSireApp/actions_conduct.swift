import Foundation
import OverSireCore
import OverSireAI
import OverSireAssistant

// The conductor run actions (OVERSIRE-1151). The runs live on the home daemon (OVERSIRE-1149): a read and a change
// of a run go to home, and the launch of a conductor goes to the daemon of its machine. The CLI has the `oversire
// conduct` commands, so each action here is a copy of a command in AppCalls.excluded.
struct ConductActions {
    let link: ActionLink
    var book: @MainActor @Sendable () -> ConductBook = { CONDUCT }
    /// The home daemon, where the runs live.
    var home: @MainActor @Sendable () async -> DaemonClient? = { await CONDUCT.home() }
    /// The daemon of a machine of the group, for the launch of a conductor.
    var machine: @MainActor @Sendable (MachineName) async -> DaemonClient? = { await CONDUCT.machine($0) }

    static let run: (String, String) = ("string", "The run id, for example r-4a44bd.")
    /// The choices of a start: the flags of `oversire conduct start`, and the scope.
    static let startArgs: JSONValue = ActionSpec.args([
        "epic": EpicActions.epic, "key": ("string", "The key of a parent item. Give an epic or a key."), "project": EpicActions.projectOptional,
        "conductor": ("string", "The harness and the model of the conductor, HARNESS[:MODEL]. Empty: the default agent of the runtime."),
        "machine": ("string", "The machine of the conductor. Default: the machine of Run sessions on."),
        "root": ("string", "The workspace root of the run. Default: the Orca workspace of the project."),
        "workers": ("string", "subagent: a native subagent of the conductor. session: an oversire worker session. Default: subagent."),
        "agent": ("string", "The OverSire agent of a session worker."),
        "slots": ("integer", "The most workers that run at the same time, 1 to 8. Default: 4."),
        "repos": ("array", "The repos of the run. Default: the repos that the specs name, else the repos of the root."),
        "workerMachines": ("array", "The other machines of the group where the run lets session workers start."),
        "gateMerge": ("string", "Gate 2 after a merge into the run branch: touched, each or off. Default: touched."),
        "finish": ("string", "What gate 3 does at the end: merge to main, or stop for you. Default: merge."),
        "finishCheck": ("array", "The extra commands of gate 3, each REPO:CMD."),
    ])
    static let noRun = "Give the run, for example r-4a44bd. With no run, one run must be open."

    var specs: [ActionSpec] { [list, status, preview, start] + ConductAction.allCases.map(act) + [openConductor] }

    private var list: ActionSpec {
        let book = book
        return ActionSpec(id: "conduct.list", title: "Conductor runs",
                          help: "Lists the open conductor runs of the home daemon: the run, the scope, the merged tickets and the workers.",
                          kind: .read, input: ActionSpec.noArgs) { _ in
            let b = await MainActor.run { book() }
            await b.refresh()
            return await MainActor.run { b.listResult() }
        }
    }

    private var status: ActionSpec {
        let book = book, home = home
        return ActionSpec(id: "conduct.status", title: "Conductor run",
                          help: "Reads one conductor run of the home daemon as JSON: the scope, the tickets, the workers, the gates, the tokens and the log. "
                          + "Give `run`, or `scope`: the key or the short id of the epic, or the key of the parent item.",
                          kind: .read, input: ActionSpec.args(["run": Self.run, "scope": ("string", "The key or the short id of the epic, or the key of the parent item.")])) { a in
            let b = await MainActor.run { book() }
            guard let id = await MainActor.run(body: { Self.pick(a, b) }) else { return .notAllowed(Self.noRun) }
            guard let c = await home() else { return .failed(ConductBook.Status.noDaemon.text ?? "") }
            do {
                let r = try await c.conductRun(id)
                await b.apply(r)
                return .ok(summary: Self.line(r), data: JSONValue(encoding: r))
            } catch ProviderError.notFound {
                return .notAllowed("The home daemon has no run \(id.rawValue).")
            } catch {
                return Self.failure(error)
            }
        }
    }

    private var preview: ActionSpec {
        let link = link, home = home
        return ActionSpec(id: "conduct.preview", title: "Plan a run",
                          help: "Plans a run of an epic or of a parent item on the home daemon, and starts nothing: the slots that the pace allows now, "
                          + "the forecast and the problems. The scope and the repos come from the tracker and from the specs of the tickets.",
                          kind: .read, input: Self.startArgs, capability: .epics) { a in
            let built: Result<ConductStart, ActionError> = await link.main(.failure(ActionError("The app is closing."))) { d, done in
                done(Self.makeStart(a, d))
            }
            guard case .success(let s) = built else { return Self.refusal(built) }
            guard let c = await home() else { return .failed(ConductBook.Status.noDaemon.text ?? "") }
            do {
                let p = try await c.previewRun(s)
                return .ok(summary: (p.lines ?? [Self.line(p.run)]).joined(separator: "\n"), data: JSONValue(encoding: p))
            } catch {
                return Self.failure(error)
            }
        }
    }

    private var start: ActionSpec {
        let link = link, book = book, home = home, machine = machine
        return ActionSpec(id: "conduct.start", title: "Start run",
                          help: "Starts a conductor run of an epic or of a parent item: the daemon of the conductor machine starts the conductor session, "
                          + "and the conductor runs the start. It refuses a scope with an open run, and a start whose plan has a problem (conduct.preview).",
                          kind: .change, input: Self.startArgs, capability: .epics) { a in
            typealias Picked = (start: ConductStart, open: ConductRun?)
            let picked: Result<Picked, ActionError> = await link.main(.failure(ActionError("The app is closing."))) { d, done in
                switch Self.makeStart(a, d) {
                case .failure(let e): done(.failure(e))
                case .success(let s): done(MainActor.assumeIsolated { () -> Result<Picked, ActionError> in
                    .success((start: s, open: book().open(scope: s.scope.item)))
                })
                }
            }
            guard case .success(let p) = picked else { return Self.refusal(picked) }
            if let open = p.open { return .notAllowed("\(Self.name(p.start.scope)) has an open run \(open.id.rawValue).") }
            guard let h = await home(), let c = await machine(p.start.machine) else { return .failed(ConductBook.Status.noDaemon.text ?? "") }
            do {
                // A launch cannot be undone: the plan must be clean.
                if let problem = try await h.previewRun(p.start).problems?.first { return .notAllowed(problem) }
                let l = try await c.launchRun(p.start)
                return .ok(summary: "The conductor starts on \(l.machine.rawValue) as \(l.key).", data: JSONValue(encoding: l))
            } catch {
                return Self.failure(error)
            }
        }
    }

    private func act(_ action: ConductAction) -> ActionSpec {
        let book = book, home = home
        let (title, help, kind): (String, String, ActionKind) = switch action {
        case .pause: ("Pause run", "Pauses the conductor run. No new worker starts. The workers that run go on.", .change)
        case .resume: ("Resume run", "Resumes a paused conductor run.", .change)
        case .stop: ("Stop run", "Stops the conductor run for good. The run branch and the worktree groups stay.", .outward)
        }
        return ActionSpec(id: "conduct.\(action.rawValue)", title: title, help: help, kind: kind, input: ActionSpec.args(["run": Self.run], required: ["run"])) { a in
            let b = await MainActor.run { book() }
            guard let id = await MainActor.run(body: { Self.pick(a, b) }) else { return .notAllowed(Self.noRun) }
            if let r = await MainActor.run(body: { b.run(id) }), !r.state.isOpen { return .notAllowed("\(id.rawValue) is \(r.state.rawValue).") }
            guard let c = await home() else { return .failed(ConductBook.Status.noDaemon.text ?? "") }
            do {
                let r = try await c.act(action, on: id)
                await b.apply(r)
                return .ok(summary: Self.line(r), data: JSONValue(encoding: r))
            } catch ProviderError.notFound {
                return .notAllowed("The home daemon has no run \(id.rawValue).")
            } catch {
                return Self.failure(error)
            }
        }
    }

    private var openConductor: ActionSpec {
        let book = book, machine = machine
        return ActionSpec(id: "conduct.openConductor", title: "Open conductor",
                          help: "Shows the session of the conductor of the run in its runtime, on the machine of the conductor.",
                          kind: .change, input: ActionSpec.args(["run": Self.run], required: ["run"])) { a in
            guard let r = await MainActor.run(body: {
                let b = book()
                return Self.pick(a, b).flatMap { b.run($0) }
            }) else { return .notAllowed(Self.noRun) }
            guard let session = r.conductor.session, !session.isEmpty else { return .notAllowed("\(r.id.rawValue) has no conductor session yet.") }
            guard let c = await machine(r.machine) else { return .notAllowed("The daemon of \(r.machine.rawValue) does not answer.") }
            do {
                let s = try await c.session(id: session)
                guard let ws = s.workspace, let terminal = s.terminal else { return .notAllowed("The conductor of \(r.id.rawValue) has no terminal to show.") }
                try await c.reveal(SessionRef(workspace: WorkspaceRef(account: AccountID(provider: ProviderID(rawValue: s.runtime), id: "local"), id: ws), id: terminal))
                return .ok(summary: "\(r.machine.rawValue) shows the conductor of \(r.id.rawValue).")
            } catch ProviderError.notFound {
                return .notAllowed("The daemon of \(r.machine.rawValue) has no session \(session).")
            } catch {
                return Self.failure(error)
            }
        }
    }

    // MARK: Parts

    /// The run of the `run` arg, else of the `scope` arg, else the only open run.
    @MainActor
    private static func pick(_ a: ActionArgs, _ b: ConductBook) -> ConductRunID? {
        if let id = a.string("run"), !id.isEmpty { return ConductRunID(rawValue: id) }
        if let s = a.string("scope"), !s.isEmpty { return b.open(scope: s)?.id }
        let open = b.open
        return open.count == 1 ? open[0].id : nil
    }

    /// The start that the args and the tracker give, as `conduct start` builds it: the leaves and the blockers of
    /// epic.scope, and the repos of each leaf from the headings of its spec.
    static func makeStart(_ a: ActionArgs, _ d: AppData) -> Result<ConductStart, ActionError> {
        let scope: JSONValue
        switch EpicActions.runScope(d, epic: a.string("epic") ?? "", key: a.string("key") ?? "", project: a.string("project")) {
        case .ok(_, let data?, _): scope = data
        case .notAllowed(let why), .failed(let why): return .failure(ActionError(why))
        case .ok: return .failure(ActionError("The app gave no scope."))
        }
        let loaded = scope["relations"]?["loaded"]?.int ?? 0, total = scope["relations"]?["total"]?.int ?? 0
        guard loaded >= total else { return .failure(ActionError("Relations \(loaded) of \(total) loaded: try again.")) }
        let project = scope["project"]?.string ?? ""
        guard let root = a.string("root") ?? d.projectStore.snapshot(project).flatMap({ PROJECTS_CFG.orcaRoot($0.summary) }) else {
            return .failure(ActionError("The project \(project) has no workspace root. Set it in Settings › Projects and repos."))
        }
        var known = rootRepos(root)
        if known.isEmpty {
            // The root is not on this Mac: the linked repos of the project.
            known = PROJECTS_CFG.local(project).github.compactMap { $0.split(separator: "/", maxSplits: 1).dropFirst().first.map(String.init) }
        }
        let workers = ConductWorkerKind(rawValue: a.string("workers") ?? "subagent")
        let tickets = (scope["leaves"]?.array ?? []).compactMap { leaf -> ConductWorker? in
            guard let key = leaf["key"]?.string else { return nil }
            return ConductWorker(key: key, title: leaf["title"]?.string ?? key, kind: workers, state: .open, parent: leaf["parent"]?.string,
                                 blockers: leaf["blockers"]?.array?.compactMap(\.string), external: leaf["external"]?.array?.compactMap(\.string),
                                 repos: specRepos(d.projectStore.item(key: key)?.item.body ?? "", known: known))
        }
        var repos = a.list("repos")
        if repos.isEmpty {
            repos = known.filter { r in tickets.contains { $0.repos?.contains(r) == true } }
            if repos.isEmpty { repos = known }
        }
        let (harness, model) = conductor(a.string("conductor"))
        let checks = a.list("finishCheck")
        return .success(ConductStart(
            scope: ConductScope(kind: ConductScopeKind(rawValue: scope["kind"]?.string ?? "epic"), project: project, item: scope["item"]?.string ?? "",
                                title: scope["title"]?.string ?? "", epic: scope["epic"]?.string, shortID: scope["shortId"]?.string, key: scope["key"]?.string),
            machine: MachineName(rawValue: a.string("machine") ?? d.agentPlaces.sessions), root: root, slots: a.int("slots") ?? 4, workers: workers,
            gates: ConductGates(merge: ConductMergeGate(rawValue: a.string("gateMerge") ?? "touched"), finish: ConductFinishMode(rawValue: a.string("finish") ?? "merge"),
                                extra: checks.isEmpty ? nil : checks),
            conductor: ConductConductor(harness: harness, model: model), repos: repos, agent: a.string("agent"), workerMachines: a.list("workerMachines"), tickets: tickets))
    }

    /// The git repos in the root of a project, in the order of the folder, as `Kit.Repos` in the CLI.
    static func rootRepos(_ root: String) -> [String] {
        let fm = FileManager.default, path = (root as NSString).expandingTildeInPath
        return ((try? fm.contentsOfDirectory(atPath: path)) ?? [])
            .filter { !$0.hasPrefix(".") && fm.fileExists(atPath: (path as NSString).appendingPathComponent($0 + "/.git")) }.sorted()
    }

    /// The repos that the spec of a ticket names: the first path part of each `#### <repo>/<path>` heading of its
    /// Changes sections. A part that `known` does not have is dropped. The order is that of `known` (the rule of
    /// `conduct.SpecRepos` in the CLI).
    static func specRepos(_ markdown: String, known: [String]) -> [String] {
        var found: Set<String> = []
        var level = 0, fenced = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("```") { fenced.toggle(); continue }
            if fenced || !t.hasPrefix("#") { continue }
            let marks = t.prefix(while: { $0 == "#" }).count
            let title = t.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            if level == 0 {
                if title.hasPrefix("Changes") { level = marks }
            } else if marks <= level {
                level = 0
            } else if let repo = title.split(separator: "/", maxSplits: 1).first, title.contains("/") {
                found.insert(String(repo))
            }
        }
        return known.filter { found.contains($0) }
    }

    /// HARNESS[:MODEL].
    private static func conductor(_ text: String?) -> (harness: String?, model: String?) {
        let parts = (text ?? "").split(separator: ":", maxSplits: 1).map(String.init)
        return (parts.first.flatMap { $0.isEmpty ? nil : $0 }, parts.count > 1 ? parts[1] : nil)
    }

    /// "Epic 4a44bd", or "OVERSIRE-1097".
    static func name(_ s: ConductScope) -> String {
        s.kind == .epic ? "Epic \(s.shortID ?? s.key ?? s.epic ?? "")" : (s.key ?? s.item)
    }

    /// "epic 4a44bd", or "parent OVERSIRE-1097".
    private static func label(_ s: ConductScope) -> String {
        s.kind == .epic ? "epic \(s.shortID ?? s.key ?? s.epic ?? "")" : "parent \(s.key ?? s.item)"
    }

    /// "r-4a44bd · epic 4a44bd · 1 of 7 merged · 3 working · 2 parked".
    static func line(_ r: ConductRun) -> String {
        let t = r.tickets ?? []
        func n(_ s: ConductWorkerState) -> Int { t.filter { $0.state == s }.count }
        var parts = ["\(r.id.rawValue) · \(label(r.scope)) · \(n(.merged)) of \(t.count) merged", "\(n(.working)) working"]
        if r.state != .running { parts.append(r.state.rawValue) }
        if n(.parked) > 0 { parts.append("\(n(.parked)) parked") }
        if let why = r.reason, !why.isEmpty { parts.append(why) }
        return parts.joined(separator: " · ")
    }

    /// The answer of a failed build: the refusal of the tracker or of the args.
    private static func refusal<T>(_ built: Result<T, ActionError>) -> ActionResult {
        if case .failure(let e) = built { return .notAllowed(e.text) }
        return .failed("The app is closing.")
    }

    /// A 400, a 403 or a 409 of a daemon is a refusal of the call. The rest is a failure.
    static func failure(_ e: Error) -> ActionResult {
        if case ProviderError.vendor(let code, let text) = e, ["400", "403", "409", "forbidden"].contains(code), !text.isEmpty { return .notAllowed(text) }
        if case ProviderError.forbidden = e { return .notAllowed("The daemon refused the call.") }
        return .failed(DaemonClient.reason(e))
    }
}

extension ConductBook {
    /// The open runs of conduct.list, one line each, and the runs as JSON.
    fileprivate func listResult() -> ActionResult {
        let open = open
        let summary = open.isEmpty ? "No run is open." : "\(open.count) open run\(open.count == 1 ? "" : "s").\n" + open.map(ConductActions.line).joined(separator: "\n")
        return .ok(summary: summary, data: .array(open.compactMap { JSONValue(encoding: $0) }))
    }
}
