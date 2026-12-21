import Foundation
import OverSireCore
import OverSireAssistant

// The project actions. The north star is the vision entry of the project memory.
struct ProjectActions {
    let link: ActionLink
    /// The undo stack of the runbooks. project.setRunbooks goes through it, so Undo reverts the four values.
    var undo = RUNBOOK_UNDO

    /// The raw artifact target of the `to` arg of project.setArtifacts: a target, nil for none, or nil when the value is none of these.
    /// Invalid: bare `claude`, an empty name, or an uppercase name.
    static func artifactTargetArg(_ to: String) -> (valid: Bool, target: String?) {
        if to == "none" { return (true, nil) }
        if to == "mac" { return (true, to) }
        return (to.hasPrefix("claude:") && ArtifactTargetKind(to) != nil, to)
    }

    var specs: [ActionSpec] {
        let link = link, undo = undo
        return [
            ActionSpec(id: "project.northStar", title: "North star", help: "Gives the north star of a project: one short text about the goal of the work.",
                       kind: .read, input: ActionSpec.args(["project": EpicActions.project], required: ["project"])) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard let v = d.memory.vision(of: snap.summary.ref) else {
                        done(.ok(summary: "\(snap.summary.identifier) has no north star.")); return
                    }
                    done(.ok(summary: v.text, data: .object(["text": .string(v.text)])))
                }
            },
            ActionSpec(id: "project.statuses", title: "Statuses", help: "Lists the statuses of a project with their group and category. Returns [{id, name, group, category, color}].",
                       kind: .read, input: ActionSpec.args(["project": EpicActions.project], required: ["project"])) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    let rows = snap.statusOptions.map { o -> JSONValue in
                        var r: [String: JSONValue] = ["id": .string(o.id), "name": .string(o.name), "category": .string(o.category.rawValue), "color": .string(o.color)]
                        if let g = o.group { r["group"] = .string(g) }
                        return .object(r)
                    }
                    done(.ok(summary: "\(rows.count) statuses in \(snap.summary.identifier).", data: .array(rows)))
                }
            },
            ActionSpec(id: "project.labels", title: "Labels", help: "Lists the labels of a project. Returns [{id, name, color}].",
                       kind: .read, input: ActionSpec.args(["project": EpicActions.project], required: ["project"]), capability: .labels) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard d.projectStore.has(.labels, in: snap) else { done(ActionLink.unsupported(snap, "labels")); return }
                    d.projectStore.labels(projectKey: snap.summary.ref.storeKey) { r in
                        switch r {
                        case .failure(let e): done(.failed(e.message))
                        case .success(let list):
                            let rows = list.map { JSONValue.object(["id": .string($0.id), "name": .string($0.name), "color": .string($0.color)]) }
                            done(.ok(summary: "\(rows.count) labels in \(snap.summary.identifier).", data: .array(rows)))
                        }
                    }
                }
            },
            ActionSpec(id: "project.people", title: "Project people", help: "Lists the tracker members of a project. Use the ids or names with item.assign. Returns [{id, name, me}].",
                       kind: .read, input: ActionSpec.args(["project": EpicActions.project], required: ["project"])) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard d.projectStore.tracker(of: snap.summary.ref) is any MemberListing else {
                        done(.notAllowed("\(ENV.trackerName(snap.summary.ref.account)) has no member list.")); return
                    }
                    d.projectStore.options(projectKey: snap.summary.ref.storeKey) { options in
                        let rows = options.members.map { JSONValue.object(["id": .string($0.id), "name": .string($0.name), "me": .bool($0.id == snap.meId)]) }
                        done(.ok(summary: "\(rows.count) people in \(snap.summary.identifier).", data: .array(rows)))
                    }
                }
            },
            ActionSpec(id: "project.setNorthStar", title: "Set north star", help: "Sets the north star of a project: 1 to \(MemoryDraft.maxText) characters.",
                       kind: .change, input: ActionSpec.args(["project": EpicActions.project, "text": ("string", "The north star text.")],
                                                              required: ["project", "text"])) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    let text: String
                    do { text = try ProjectMemory.clean(a.string("text") ?? "") } catch {
                        if case ProjectMemory.SaveError.tooLong(let n) = error {
                            done(.failed("A north star has at most \(MemoryDraft.maxText) characters. This one has \(n).")); return
                        }
                        done(.failed("\(error)")); return
                    }
                    guard !text.isEmpty else { done(.notAllowed("Give a text.")); return }
                    do { try d.memory.saveVision(text, of: snap.summary.ref) } catch { done(.failed("\(error)")); return }
                    let ident = snap.summary.identifier
                    d.projectStore.events.action(.projectNorthStarSet, item: nil, project: ident, verb: "north-star",
                                                 "North star of \(ident) set (\(text.count) characters)",
                                                 payload: ["project": .string(ident), "length": .int(text.count)],
                                                 actorType: a.caller.actor.type, actor: a.caller.actor.name, via: a.caller.actor.via)
                    done(.ok(summary: "The north star of \(ident) is set."))
                }
            },
            ActionSpec(id: "project.updateSettings", title: "Update project settings",
                       help: "Changes the settings of a project in its tracker: name, description, logo, lead, default assignee, visibility, features or new labels.",
                       kind: .change,
                       input: ActionSpec.args(["project": EpicActions.project, "patch": ("object", "The change: ProjectSettingsPatch. A missing key stays as it is. A null clears the logo, the lead or the default assignee.")],
                                              required: ["project", "patch"]),
                       capability: .projectSettingsEdit) { a in
                await link.run { d, done in
                    let store = d.projectStore
                    guard let snap = store.snapshot(a.string("project") ?? "") else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard let v = a["patch"], let patch = try? MirrorCodec.value(ProjectSettingsPatch.self, from: v) else {
                        done(.notAllowed("Give a change.")); return
                    }
                    guard !patch.isEmpty else { done(.notAllowed("Give a change.")); return }
                    let ref = snap.summary.ref, name = ENV.trackerName(ref.account)
                    guard let t = store.tracker(of: ref) as? any ProjectSettingsEditing else { done(ActionLink.unsupported(snap, "project settings editing")); return }
                    if let field = patch.fields.sorted(by: { $0.rawValue < $1.rawValue }).first(where: { !t.editableSettings.contains($0) }) {
                        done(.notAllowed("\(name) cannot change \(field.label.lowercased()).")); return
                    }
                    let fields = patch.fields.map(\.rawValue).sorted()
                    CallPriority.task(.user) {
                        let r = await Result(awaiting: { try await t.update(ref, patch) })
                        DispatchQueue.main.async {
                            if case .failure(let e) = r { done(.failed(e.message)); return }
                            let ident = snap.summary.identifier
                            store.events.action(.projectSettingsChanged, item: nil, project: ident, verb: "settings",
                                                "Settings of \(ident) changed: \(fields.joined(separator: ", "))",
                                                payload: ["project": .string(ident), "fields": .array(fields.map(JSONValue.string))],
                                                actorType: a.caller.actor.type, actor: a.caller.actor.name, via: a.caller.actor.via)
                            store.refresh([ref.storeKey], force: true) { _ in }
                            done(.ok(summary: "Changed \(fields.joined(separator: ", ")) of \(ident) in \(name)."))
                        }
                    }
                }
            },
            ActionSpec(id: "project.review", title: "Review setting",
                       help: "Gives where the code of a project is reviewed: in OverSire or as a pull request. Give `project`, or `key` and `dirs` (folders) to find the project. "
                           + "Returns {project, mode, effective, detected, root, repos, merge, shipMerges, cleanup, line}.",
                       kind: .read,
                       input: ActionSpec.args(["project": ("string", "The project identifier. Optional."), "key": ("string", "An item key, for example OVERSIRE-12."),
                                               "dirs": ("array", "Folders of the caller. The workspace folder that holds one of them picks the project.")])) { a in
                await link.run { d, done in
                    guard let p = ProjectMatch.forReview(project: a.string("project"), key: a.string("key"), dirs: a.list("dirs"), config: PROJECTS_CFG,
                                                         projects: d.projectStore.tracked) else {
                        let at = a.string("project") ?? a.list("dirs").first ?? a.string("key") ?? "here"
                        done(.failed("No project matches \(at). Pass --project.")); return
                    }
                    let first = PROJECTS_CFG.review(of: p)
                    CallPriority.task(.user) {
                        let defaults = await ReviewDefaults.read(first)
                        DispatchQueue.main.async {
                            let r = PROJECTS_CFG.review(of: p, githubDefaults: defaults)
                            guard let data = ProjectActions.reviewData(r) else { done(.failed("The review setting did not encode.")); return }
                            done(.ok(summary: r.line, data: data))
                        }
                    }
                }
            },
            ActionSpec(id: "project.setReview", title: "Set the review setting",
                       help: "Changes where the code of a project is reviewed. A missing arg stays as it is. Returns the new review setting, as project.review does.",
                       kind: .change,
                       input: ActionSpec.args(["project": EpicActions.project, "mode": ("string", "auto, local or pr."),
                                               "bases": ("object", "The base branch of each repo: folder name to branch. An empty branch clears the base."),
                                               "merge": ("string", "squash, merge or rebase."), "shipMerges": ("boolean", "True: an agent merges the pull request when CI passes."),
                                               "landMerges": ("boolean", "The old name of shipMerges. Read for one release."),
                                               "cleanup": ("boolean", "True: remove the worktree group after the merge.")], required: ["project"])) { a in
                await link.run { d, done in
                    guard let p = d.projectStore.snapshot(a.string("project") ?? "")?.summary else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    var change = ReviewChange()
                    if let m = a.string("mode") {
                        guard let v = ReviewModeChoice(rawValue: m) else { done(.failed("mode is auto, local or pr.")); return }
                        change.mode = v
                    }
                    if let m = a.string("merge") {
                        guard let v = MergeMethod(rawValue: m) else { done(.failed("merge is squash, merge or rebase.")); return }
                        change.merge = v
                    }
                    if let v = a["bases"] {
                        guard let o = v.object, o.values.allSatisfy({ $0.string != nil }) else { done(.failed("bases maps a folder name to a branch.")); return }
                        change.bases = o.mapValues { $0.string ?? "" }
                    }
                    change.shipMerges = a.bool("shipMerges") ?? a.bool("landMerges")
                    change.cleanup = a.bool("cleanup")
                    guard !change.isEmpty else { done(.notAllowed("Give a change.")); return }
                    change.save(project: p, events: d.projectStore.events, actor: a.caller.actor)
                    let r = PROJECTS_CFG.review(of: p)
                    guard let data = ProjectActions.reviewData(r) else { done(.failed("The review setting did not encode.")); return }
                    done(.ok(summary: r.line, data: data))
                }
            },
            ActionSpec(id: "project.artifacts", title: "Artifact target",
                       help: "Gives where the new artifacts of a project go. Returns {project, target, label}: the raw target (mac or claude:<name>; null is This Mac) and its title.",
                       kind: .read,
                       input: ActionSpec.args(["project": EpicActions.project], required: ["project"])) { a in
                await link.run { d, done in
                    guard let p = d.projectStore.snapshot(a.string("project") ?? "")?.summary else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    let target = PROJECTS_CFG.artifactTarget(p.identifier)?.raw
                    let label = ArtifactTargetText.title(target, accounts: d.agentCatalog.accounts.accounts)
                    done(.ok(summary: "New artifacts of \(p.identifier) go to \(label).",
                             data: .object(["project": .string(p.identifier), "target": target.map(JSONValue.string) ?? .null, "label": .string(label)])))
                }
            },
            ActionSpec(id: "project.setArtifacts", title: "Set the artifact target",
                       help: "Changes where the new artifacts of a project go: mac, claude:<name> (a defined account of Claude of home); none goes back to This Mac. "
                           + "The old artifacts stay: run oversire artifact move to move them. Returns {project, target, label}, as project.artifacts does.",
                       kind: .change,
                       input: ActionSpec.args(["project": EpicActions.project, "to": ("string", "mac, claude:<name> or none.")], required: ["project", "to"])) { a in
                await link.run { d, done in
                    guard let p = d.projectStore.snapshot(a.string("project") ?? "")?.summary else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard let to = a.string("to") else { done(.failed("to is mac, claude:<name> or none.")); return }
                    let arg = ProjectActions.artifactTargetArg(to)
                    guard arg.valid else { done(.failed("to is mac, claude:<name> or none.")); return }
                    let target = arg.target
                    let accounts = d.agentCatalog.accounts.accounts
                    let label = ArtifactMoveConfirm.set(project: p.identifier, to: target, accounts: accounts, events: d.projectStore.events, actor: a.caller.actor)
                    let data: JSONValue = .object(["project": .string(p.identifier), "target": target.map(JSONValue.string) ?? .null, "label": .string(label)])
                    guard let raw = target else {
                        done(.ok(summary: "New artifacts of \(p.identifier) go to This Mac.", data: data)); return
                    }
                    done(.ok(summary: "New artifacts of \(p.identifier) go to \(label). Run oversire artifact move --project \(p.identifier) --to \(raw) to move the old ones.", data: data))
                }
            },
            ActionSpec(id: "project.links", title: "Project links",
                       help: "Gives the Links card of a project: the GitHub links, the workspace folder and the branch template. Give `project`, or `key` and `dirs` (folders) to find the project. "
                           + "Returns {project, github, root, branchTemplate, missing}. missing lists the repos of the workspace folder that no link covers.",
                       kind: .read,
                       input: ActionSpec.args(["project": ("string", "The project identifier. Optional."), "key": ("string", "An item key, for example OVERSIRE-12."),
                                               "dirs": ("array", "Folders of the caller. The workspace folder that holds one of them picks the project.")])) { a in
                await link.run { d, done in
                    guard let p = ProjectMatch.forReview(project: a.string("project"), key: a.string("key"), dirs: a.list("dirs"), config: PROJECTS_CFG,
                                                         projects: d.projectStore.tracked) else {
                        let at = a.string("project") ?? a.list("dirs").first ?? a.string("key") ?? "here"
                        done(.failed("No project matches \(at). Pass --project.")); return
                    }
                    let r = PROJECTS_CFG.links(of: p)
                    guard let data = try? JSONValue.encoded(r) else { done(.failed("The links did not encode.")); return }
                    done(.ok(summary: r.line, data: data))
                }
            },
            ActionSpec(id: "project.setLinks", title: "Set the project links",
                       help: "Changes the Links card of a project. A missing arg stays as it is. Returns the new links, as project.links does.",
                       kind: .change,
                       input: ActionSpec.args(["project": EpicActions.project, "add": ("array", "GitHub links to add: an org or owner/repo."),
                                               "remove": ("array", "GitHub links to remove."), "set": ("array", "Replaces all GitHub links. Not with add or remove."),
                                               "root": ("string", "The workspace folder, an absolute path. An empty string clears it."),
                                               "branchTemplate": ("string", "The branch name template. An empty string clears it.")], required: ["project"])) { a in
                await link.run { d, done in
                    guard let p = d.projectStore.snapshot(a.string("project") ?? "")?.summary else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    var change = LinksChange()
                    change.add = a.list("add")
                    change.remove = a.list("remove")
                    if a["set"] != nil { change.set = a.list("set") }
                    if let r = a.string("root") { change.root = .some(r.isEmpty ? nil : r) }
                    if let t = a.string("branchTemplate") { change.branchTemplate = .some(t.isEmpty ? nil : t) }
                    guard !change.isEmpty else { done(.notAllowed("Give a change.")); return }
                    do {
                        try change.save(project: p, events: d.projectStore.events, actor: a.caller.actor)
                    } catch let e as LinksChangeError {
                        switch e {
                        case .invalid(let x): done(.failed("\(x) is not an org or owner/repo."))
                        case .notALink(let x, let have):
                            done(.notAllowed("\(p.identifier) has no GitHub link \(x). Links: \(have.isEmpty ? "none" : have.joined(separator: ", "))."))
                        case .setWithAddOrRemove: done(.notAllowed("Give set, or add and remove. Not both."))
                        case .rootNotAbsolute(let r): done(.failed("The workspace folder \(r) is not an absolute path."))
                        }
                        return
                    } catch { done(.failed(error.localizedDescription)); return }
                    let r = PROJECTS_CFG.links(of: p)
                    guard let data = try? JSONValue.encoded(r) else { done(.failed("The links did not encode.")); return }
                    done(.ok(summary: r.line, data: data))
                }
            },
            // OVERSIRE-1073, OVERSIRE-1077
            ActionSpec(id: "project.sessions", title: "Sessions open in",
                        help: "Gives where the sessions of a project open, and with which agent and model. `openIn` tab: each session is a pane of the tab of its epic, "
                            + "else of its parent item, else of the item, in the main workspace `root`; the code goes to the group `group`. workspace: an own Orca workspace for each item. "
                            + "`agent` is the agent of the sessions, or null for the default agent of the app; `model` is its model, or null for the default of the agent. "
                            + "Give `project`, or `key` and `dirs` (folders) to find the project. Returns {project, openIn, root, group, agent, model}.",
                        kind: .read,
                        input: ActionSpec.args(["project": ("string", "The project identifier. Optional."), "key": ("string", "An item key, for example OVERSIRE-12."),
                                                "dirs": ("array", "Folders of the caller. The workspace folder that holds one of them picks the project.")])) { a in
                await link.run { d, done in
                    guard let p = ProjectMatch.forReview(project: a.string("project"), key: a.string("key"), dirs: a.list("dirs"), config: PROJECTS_CFG,
                                                         projects: d.projectStore.tracked) else {
                        let at = a.string("project") ?? a.list("dirs").first ?? a.string("key") ?? "here"
                        done(.failed("No project matches \(at). Pass --project.")); return
                    }
                    ProjectActions.sessionsAnswer(p, done)
                }
            },
            ActionSpec(id: "project.setSessions", title: "Set where sessions open",
                        help: "Changes the sessions of a project: `openIn` tab (a pane of a tab of the main workspace) or workspace (an own Orca workspace for each item); "
                            + "`agent` (an agent name, or `orca:<id>` for an agent kind of Orca; empty: the default agent of the app); "
                            + "`model` (the model of that agent; empty: the default of the agent). A missing arg stays. Returns the setting, as project.sessions does.",
                        kind: .change,
                        input: ActionSpec.args(["project": EpicActions.project, "openIn": ("string", "tab or workspace."),
                                                "agent": ("string", "The agent of the sessions: an agent name, or orca:<id> for an agent kind of Orca. Empty: the default agent of the app."),
                                                "model": ("string", "The model of that agent. Empty: the default of the agent.")], required: ["project"])) { a in
                await link.run { d, done in
                    guard let p = d.projectStore.snapshot(a.string("project") ?? "")?.summary else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard ["openIn", "agent", "model"].contains(where: { a[$0] != nil }) else { done(.notAllowed("Give a change.")); return }
                    var change = SessionsChange()
                    if let raw = a.string("openIn") {
                        guard let place = SessionPlace(rawValue: raw.lowercased()) else { done(.failed("openIn is tab or workspace.")); return }
                        change.openIn = place
                    }
                    if let raw = a.string("agent") {
                        let name = raw.trimmingCharacters(in: .whitespaces)
                        if !name.isEmpty {
                            let agents = ProjectActions.agentNames()
                            guard agents.contains(name) else { done(.notAllowed("There is no agent \(name). The agents: \(agents.joined(separator: ", ")).")); return }
                        }
                        change.agent = .some(name.isEmpty ? nil : name)
                    }
                    if let raw = a.string("model") {
                        let m = raw.trimmingCharacters(in: .whitespaces)
                        change.model = .some(m.isEmpty ? nil : m)
                    }
                    try? change.save(project: p, events: d.projectStore.events, actor: a.caller.actor)
                    ProjectActions.sessionsAnswer(p, done)
                }
            },
            // OVERSIRE-1079
            ActionSpec(id: "project.runbooks", title: "Project runbooks",
                        help: "Gives the runbooks of a project: `plan` and `ship` (the runbooks that plan and ship an item), `noSpec` (plan: an item with no spec is planned "
                            + "first; hold: it waits) and `agent` (the agent of one session). Give `project`, or `dirs` (folders) to find the project. "
                            + "Returns {project, plan, ship, noSpec, agent}. No plan, ship or agent is the default of the app.",
                        kind: .read,
                        input: ActionSpec.args(["project": ("string", "The project identifier. Optional."),
                                                "dirs": ("array", "Folders of the caller. The workspace folder that holds one of them picks the project.")])) { a in
                await link.run { d, done in
                    guard let p = ProjectMatch.forReview(project: a.string("project"), key: nil, dirs: a.list("dirs"), config: PROJECTS_CFG,
                                                         projects: d.projectStore.tracked) else {
                        let at = a.string("project") ?? a.list("dirs").first ?? "here"
                        done(.failed("No project matches \(at). Pass --project.")); return
                    }
                    ProjectActions.answer(p, done)
                }
            },
            ActionSpec(id: "project.setRunbooks", title: "Set the project runbooks",
                        help: "Changes the runbooks of a project. A missing arg stays. `plan` and `ship`: a runbook id, or \"\" for the default of the app. "
                            + "`noSpec`: plan or hold. `agent`: an agent name, or \"\" for the default agent of the app. Returns the new runbooks, as project.runbooks does.",
                        kind: .change,
                        input: ActionSpec.args(["project": EpicActions.project,
                                                "plan": ("string", "The runbook that plans an item. Empty: the runbook Plan."),
                                                "ship": ("string", "The runbook that ships an item. Empty: the runbook Ship."),
                                                "noSpec": ("string", "plan: an item with no spec is planned first. hold: it waits."),
                                                "agent": ("string", "The agent of one session. Empty: the default agent of the app.")], required: ["project"])) { a in
                await link.run { d, done in
                    guard let p = d.projectStore.snapshot(a.string("project") ?? "")?.summary else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard ["plan", "ship", "noSpec", "agent"].contains(where: { a[$0] != nil }) else { done(.notAllowed("Give a change.")); return }
                    let key = p.identifier
                    var l = PROJECTS_CFG.local(key)
                    var fields: [String] = []
                    func set<T: Equatable>(_ field: String, _ kp: WritableKeyPath<ProjectLocalSettings, T?>, _ v: T?) {
                        if l[keyPath: kp] != v { l[keyPath: kp] = v; fields.append(field) }
                    }
                    let roles: [(field: String, arg: String, kp: WritableKeyPath<ProjectLocalSettings, String?>)] = [
                        ("planRunbook", "plan", \.planRunbook), ("shipRunbook", "ship", \.runbook),
                    ]
                    for r in roles where a[r.arg] != nil {
                        guard let id = a.string(r.arg) else { done(.failed("\(r.arg) is a runbook id, or \"\" for the default.")); return }
                        if id.isEmpty { set(r.field, r.kp, nil); continue }
                        guard let b = PROJECTS_CFG.runtime.runbook(id.lowercased()) else { done(RunbookActions.unknown(id)); return }
                        set(r.field, r.kp, b.id)
                    }
                    if a["noSpec"] != nil {
                        guard let rule = NoSpecRule(rawValue: a.string("noSpec") ?? "") else { done(.failed("noSpec is plan or hold.")); return }
                        set("noSpec", \.noSpec, rule)
                    }
                    if a["agent"] != nil {
                        guard let name = a.string("agent") else { done(.failed("agent is an agent name, or \"\" for the default.")); return }
                        if name.isEmpty {
                            set("agent", \.agent, nil)
                        } else {
                            let agents = ProjectActions.agentNames()
                            guard agents.contains(name) else { done(.notAllowed("There is no agent \(name). The agents: \(agents.joined(separator: ", ")).")); return }
                            set("agent", \.agent, name)
                        }
                    }
                    guard !fields.isEmpty else { ProjectActions.answer(p, done); return }
                    undo.change("Runbooks of \(key)") { $0.setLocal(key, l) }
                    d.projectStore.events.action(.projectSettingsChanged, item: nil, project: key, verb: "settings",
                                                 "Settings of \(key) changed: \(fields.joined(separator: ", "))",
                                                 payload: ["project": .string(key), "fields": .array(fields.map(JSONValue.string))],
                                                 actorType: a.caller.actor.type, actor: a.caller.actor.name, via: a.caller.actor.via)
                    ProjectActions.answer(p, done)
                }
            },
            ActionSpec(id: "project.addLabel", title: "Add label", help: "Makes a label in the tracker project. Returns {id}.", kind: .change,
                       input: ActionSpec.args(["project": EpicActions.project, "name": ("string", "The label name."), "color": ("string", "The color, for example #3B82F6.")],
                                              required: ["project", "name", "color"]),
                       capability: .labels) { a in
                await link.run { d, done in
                    let store = d.projectStore
                    guard let snap = store.snapshot(a.string("project") ?? "") else {
                        done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return
                    }
                    guard let name = a.string("name")?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { done(.notAllowed("Give a name.")); return }
                    let ref = snap.summary.ref
                    guard let t = store.tracker(of: ref) as? any LabelManaging, store.has(.labels, in: snap) else { done(ActionLink.unsupported(snap, "labels")); return }
                    let color = a.string("color") ?? "#3B82F6"
                    CallPriority.task(.user) {
                        let r = await Result(awaiting: { try await t.createLabel(name, color: color, in: ref) })
                        DispatchQueue.main.async {
                            switch r {
                            case .failure(let e): done(.failed(e.message))
                            case .success(let id):
                                let ident = snap.summary.identifier
                                store.events.action(.projectSettingsChanged, item: nil, project: ident, verb: "settings",
                                                    "Settings of \(ident) changed: labels",
                                                    payload: ["project": .string(ident), "fields": .array([.string("labels")]), "label": .string(name)],
                                                    actorType: a.caller.actor.type, actor: a.caller.actor.name, via: a.caller.actor.via)
                                done(.ok(summary: "Label \(name) is in \(ident).", data: .object(["id": .string(id)])))
                            }
                        }
                    }
                }
            },
            ActionSpec(id: "project.catalogRefresh", title: "Refresh the project list",
                       help: "Fetches the projects of a tracker workspace again. A client app uses it for the picker of Track a project.", kind: .change,
                       input: ActionSpec.args(["workspace": ("string", "The tracker account id. Leave out to fetch all workspaces.")])) { a in
                await link.run { d, done in
                    let catalog = d.projectCatalog
                    let workspace = a.string("workspace")
                    if let workspace, !catalog.workspaces.contains(workspace) { done(.notAllowed("No workspace \(workspace).")); return }
                    let targets = workspace.map { [$0] } ?? catalog.workspaces
                    final class Token { var observer: Any? }
                    let token = Token()
                    token.observer = NotificationCenter.default.addObserver(forName: ProjectCatalog.changed, object: catalog, queue: .main) { _ in
                        var loading = false, failure: String?
                        for w in targets {
                            switch catalog.fetch(w) {
                            case .loading: loading = true
                            case .failed(let m): failure = failure ?? m
                            case .idle: break
                            }
                        }
                        guard !loading else { return }
                        token.observer.map(NotificationCenter.default.removeObserver)
                        token.observer = nil
                        done(failure.map(ActionResult.failed) ?? .ok(summary: "Fetched \(targets.count) workspace\(targets.count == 1 ? "" : "s")."))
                    }
                    if let workspace { catalog.refresh(workspace, force: true) } else { catalog.refreshAll(force: true) }
                }
            },
        ]
    }

    /// The agents that `project.setRunbooks` and `project.setSessions` take for `agent`: the Start menu, then the Orca agents (OVERSIRE-1077).
    static func agentNames() -> [String] {
        let menu = PROJECTS_CFG.runtime.startAgents
        return menu + PROJECTS_CFG.runtime.runbookAgents.subtracting(menu).sorted()
    }

    /// Reads the answer of project.review or project.setReview. It ignores landMerges.
    static func review(from data: JSONValue) -> ProjectReview? {
        try? MirrorCodec.value(ProjectReview.self, from: data)
    }

    /// The answer of project.review and project.setReview. It also carries the old key landMerges for one release
    /// (OVERSIRE-789), so that an older CLI reads the setting.
    static func reviewData(_ r: ProjectReview) -> JSONValue? {
        guard case .object(var o)? = try? JSONValue.encoded(r) else { return nil }
        o["landMerges"] = .bool(r.shipMerges)
        return .object(o)
    }

    /// The answer of project.runbooks and project.setRunbooks: the runbooks of the project as JSON, with their text.
    static func answer(_ p: ProjectSummary, _ done: @escaping (ActionResult) -> Void) {
        let r = PROJECTS_CFG.runbooks(of: p)
        guard let data = try? JSONValue.encoded(r) else { done(.failed("The runbooks did not encode.")); return }
        done(.ok(summary: r.line, data: data))
    }
}

extension ProjectRunbooks {
    /// The text of the project.runbooks and project.setRunbooks results.
    var line: String {
        func name(_ id: String?) -> String { id.flatMap { PROJECTS_CFG.runtime.runbook($0)?.name } ?? "no runbook" }
        let rule = NoSpecRule(rawValue: noSpec) == .hold ? "hold it" : "plan it first"
        return "\(project) plans with \(name(plan)) and ships with \(name(ship)). An item with no spec: \(rule)."
    }
}
