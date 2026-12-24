import Cocoa
import OverSireCore

// The menus of a session start. A menu at the button picks the Orca workspace or the agent.
// Then the session.start action runs with the choice as args.
struct SessionStartMenu {
    let data: AppData

    init(_ data: AppData) { self.data = data }

    /// Starts in the saved workspace of the project. Without one, a menu at `anchor` asks for it.
    /// `model` starts this one time with another model. `place` nil takes the setting of the project (OVERSIRE-1073).
    func start(_ item: Item, snap: ProjectSnapshot, at anchor: NSView, agent: String? = nil, model: String? = nil, place: SessionPlace? = nil) {
        let window = anchor.window
        shipGate(item, snap: snap, in: window) { [weak anchor] in
            guard let anchor else { return }
            self.pickRoot(snap, at: anchor, key: item.key) { root in self.run(item, root: root, agent: agent, model: model, place: place, in: window) }
        }
    }

    /// Ship on an item that is not planned (Backlog or Triage) asks first (OVERSIRE-373). `ship` runs on "Ship as is".
    /// "Plan first" opens the Plan session of the item.
    func shipGate(_ item: Item, snap: ProjectSnapshot, in window: NSWindow?, ship: @escaping () -> Void) {
        guard let state = snap.unplanned(item) else { ship(); return }
        let spec = Self.gateSpec(key: item.key, state: state)
        let agents = data.agentIndex, store = data.projectStore
        AlertConfirm.show(spec, in: window) { a in
            switch a.button {
            case 0:
                PlanStarter(agents, store: store).start(.item(item), in: snap.summary) { err in
                    if let err { AlertConfirm.tell("Plan did not start", info: err, in: window) }
                }
            case 1: ship()
            default: break
            }
        }
    }

    static func gateSpec(key: String, state: String) -> AlertConfirm.Spec {
        AlertConfirm.Spec(title: "Plan first, or ship as is?",
                          info: "\(key) is in \(state), not planned. A plan ends at the plan review in Work › Review. "
                              + "When you approve the plan, the item and its sub-items go to Todo.",
                          buttons: ["Plan first", "Ship as is", "Cancel"])
    }

    /// Gives nil when the project has a saved Orca workspace. Else a menu at `anchor` asks for one.
    func pickRoot(_ snap: ProjectSnapshot, at anchor: NSView, key: String, _ done: @escaping (String?) -> Void) {
        if let root = PROJECTS_CFG.orca.roots[snap.summary.ref.storeKey], !root.isEmpty { done(nil); return }
        let agents = data.agentIndex
        agents.workspaces { [weak anchor] r in
            switch r {
            case .failure(let e):
                agents.fail(key, e.message)
                AlertConfirm.tell("OverSire cannot read the Orca workspaces", info: e.message, in: anchor?.window)
            case .success(let repos):
                let menu = NSMenu()
                menu.addItem(withTitle: "Run \(snap.summary.identifier) items in…", action: nil, keyEquivalent: "").isEnabled = false
                let guess = OrcaConfig.guess(snap.summary, repos)
                let sorted = repos.sorted { a, b in
                    if (a.path == guess) != (b.path == guess) { return a.path == guess }
                    if a.folder != b.folder { return a.folder }
                    return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                }
                for repo in sorted {
                    let mi = ClosureItem(repo.name) { done(repo.path) }
                    mi.toolTip = repo.path
                    mi.image = NSImage(systemSymbolName: repo.folder ? "folder" : "arrow.triangle.branch", accessibilityDescription: nil)
                    menu.addItem(mi)
                }
                if repos.isEmpty { menu.addItem(withTitle: "Orca has no workspaces", action: nil, keyEquivalent: "").isEnabled = false }
                // A rebuild can remove the anchor while Orca replies.
                if let anchor, anchor.window != nil {
                    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 2), in: anchor)
                } else {
                    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                }
            }
        }
    }

    // A failed start offers a retry. Other states open the terminal.
    func pill(_ item: Item, snap: ProjectSnapshot, at anchor: NSView) {
        let agents = data.agentIndex
        guard let a = agents.agent(item.key), a.phase == .failed else { data.actions.click("session.reveal", ["key": .string(item.key)], in: anchor.window); return }
        let menu = NSMenu()
        let head = NSMenuItem(title: a.message ?? "The session did not start", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        menu.addItem(.separator())
        menu.addItem(ClosureItem("Try again") { [weak anchor] in
            agents.clearFailure(item.key)
            if let anchor { self.start(item, snap: snap, at: anchor) }
        })
        if PROJECTS_CFG.orca.roots[snap.summary.ref.storeKey]?.isEmpty == false {
            menu.addItem(ClosureItem("Choose another workspace…") { [weak anchor] in
                agents.clearFailure(item.key)
                PROJECTS_CFG.orca.roots[snap.summary.ref.storeKey] = nil
                saveConfig()
                if let anchor { self.start(item, snap: snap, at: anchor) }
            })
        }
        menu.addItem(ClosureItem("Dismiss") { agents.clearFailure(item.key) })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 2), in: anchor)
    }

    /// "Start in Orca with": one start with another agent. The default does not change.
    /// `header`: false for a submenu, which has the title already.
    func agents(_ item: Item, snap: ProjectSnapshot, at anchor: NSView, header: Bool = true) -> NSMenu {
        let menu = NSMenu()
        if header { menu.addItem(withTitle: "Start in Orca with", action: nil, keyEquivalent: "").isEnabled = false }
        let d = PROJECTS_CFG.defaultAgent(item.key)
        AgentMenu.build(into: menu, picked: nil, standard: d) { [weak anchor] a in
            guard let anchor else { return }
            self.start(item, snap: snap, at: anchor, agent: a == d ? nil : a)
        }
        return menu
    }

    /// "Run a runbook": the Plan runbook of the project first, then its Ship runbook, then the other runbooks, and "Start at a step".
    /// The marks "(plans)" and "(ships)" tell the two roles of a project (OVERSIRE-1079).
    func runbooks(into menu: NSMenu, _ item: Item, snap: ProjectSnapshot, at anchor: NSView, started: @escaping () -> Void) {
        let books = PROJECTS_CFG.runtime.runbooks
        guard !books.isEmpty else { return }
        let plan = PROJECTS_CFG.runbook(for: snap.summary.identifier, use: .plan)?.id
        let ship = PROJECTS_CFG.runbook(for: snap.summary.identifier)?.id
        let sorted = books.filter { $0.id == plan } + books.filter { $0.id == ship } + books.filter { $0.id != plan && $0.id != ship }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Run a runbook", action: nil, keyEquivalent: "").isEnabled = false
        for b in sorted {
            let mark = b.id == plan ? " (plans)" : b.id == ship ? " (ships)" : ""
            let mi = ClosureItem(b.name + mark) { [weak anchor] in
                guard let anchor else { return }
                self.runbook(b, item, snap: snap, at: anchor, started: started)
            }
            mi.toolTip = b.steps.map(\.name).joined(separator: " → ")
            menu.addItem(mi)
        }
        let at = NSMenuItem(title: "Start at a step", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for b in sorted {
            let one = NSMenuItem(title: b.name, action: nil, keyEquivalent: "")
            let steps = NSMenu()
            for (i, st) in b.steps.enumerated() where i > 0 {
                steps.addItem(ClosureItem("\(i + 1). \(st.name)") { [weak anchor] in
                    guard let anchor else { return }
                    self.runbook(b, item, snap: snap, at: anchor, step: st.id, started: started)
                })
            }
            one.submenu = steps
            one.isEnabled = b.steps.count > 1
            sub.addItem(one)
        }
        at.submenu = sub
        menu.addItem(at)
    }

    /// The daemon starts a runbook on the sessions machine. Without a saved Orca workspace, a menu at `anchor` asks for it.
    /// A runbook other than Plan asks first when the item is not planned. A start at a later step does not ask.
    /// `place` nil takes the setting of the project (OVERSIRE-1073).
    func runbook(_ book: Runbook, _ item: Item, snap: ProjectSnapshot, at anchor: NSView, step: String? = nil, asked: Bool = false,
                 place: SessionPlace? = nil, started: @escaping () -> Void) {
        let window = anchor.window
        guard asked || book.id == Runbook.planID || step != nil || snap.unplanned(item) == nil else {
            shipGate(item, snap: snap, in: window) { [weak anchor] in
                guard let anchor else { return }
                self.runbook(book, item, snap: snap, at: anchor, asked: true, place: place, started: started)
            }
            return
        }
        pickRoot(snap, at: anchor, key: item.key) { root in
            var args: [String: JSONValue] = ["key": .string(item.key), "id": .string(book.id)]
            if let step { args["at"] = .string(step) }
            if let place { args["in"] = .string(place.rawValue) }
            if let root { args["root"] = .string(root) }
            let actions = self.data.actions
            Task {
                let r = await actions.daemon("runbook.start", args)
                if case .ok = r { await RUNBOOKS.refresh() }
                await MainActor.run {
                    switch r {
                    case .ok: started()
                    case .failed(let why), .notAllowed(let why): AlertConfirm.tell("\(book.name) did not start on \(item.key)", info: why, in: window)
                    }
                }
            }
        }
    }

    // A failure shows its reason: the pill alone is easy to miss. `in` is the one-time place of the start.
    private func run(_ item: Item, root: String?, agent: String?, model: String?, place: SessionPlace?, in window: NSWindow?) {
        var args: [String: JSONValue] = ["key": .string(item.key)]
        if let root { args["root"] = .string(root) }
        if let agent { args["agent"] = .string(agent) }
        if let model, !model.isEmpty { args["model"] = .string(model) }
        if let place { args["in"] = .string(place.rawValue) }
        data.actions.click("session.start", args, in: window, asked: true)
    }
}
