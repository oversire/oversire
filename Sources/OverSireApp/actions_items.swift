import Foundation
import OverSireCore
import OverSireAI

// The tracker actions. The daemon runs an entry with no body (OVERSIRE-1264).
struct ItemActions {
    let link: ActionLink

    static let key = ("string", "The item key, for example OVERSIRE-12.")
    static let project = ("string", "The project identifier, for example OVERSIRE.")
    static let relationKinds: [RelationKind] = [.blockedBy, .blocks, .relatesTo, .duplicate]
    /// The relation kind of a word, in any case.
    static func relationKind(_ word: String) -> RelationKind? { relationKinds.first { $0.rawValue.lowercased() == word.lowercased() } }
    /// The largest file of `item.attach`, in bytes.
    static let maxAttachBytes = 10 << 20
    static let startArg = ("string", "The start day as YYYY-MM-DD. `none` or an empty text removes it.")
    static let dueArg = ("string", "The due day as YYYY-MM-DD. `none` or an empty text removes it.")
    static let estimateArg = ("string", "The estimate in the units of the tracker, for example M for Big Timer. `none` or an empty text removes it.")
    static let worktreeArg = ("string", "The worktree group folder: a path relative to the workspace root, an absolute path, or a template with {key}. Default .wt/{key}.")
    static let machineArg = ("string", "The machine that holds the folder. Default: the machine that runs the sessions.")
    static let branchArg = ("string", "The planned branch. Default: the branch template of the project.")
    static let shareArg = ("boolean", "True: the sub-item works in the group of its parent.")

    static func bindRequest(_ a: ActionArgs) -> BindRequest {
        BindRequest(worktree: a.string("worktree"), machine: a.string("machine"), branch: a.string("branch"), shareParentGroup: a.bool("shareParentGroup") == true)
    }

    /// The day as YYYY-MM-DD. `none` and an empty text give an empty text, which removes the date. A bad day gives nil.
    static func day(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.lowercased() == "none" { return "" }
        let n = t.split(separator: "-", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard t.count == 10, n.count == 3, let date = Calendar.current.date(from: DateComponents(year: n[0], month: n[1], day: n[2])) else { return nil }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return c.year == n[0] && c.month == n[1] && c.day == n[2] ? t : nil
    }

    struct Schedule {
        var startDate: String?
        var dueDate: String?
        var estimate: String?
        var isEmpty: Bool { startDate == nil && dueDate == nil && estimate == nil }
    }

    /// The `startDate`, `dueDate` and `estimate` args. A bad value or a tracker with no support gives the refusal.
    static func schedule(_ a: ActionArgs, _ d: AppData, _ snap: ProjectSnapshot) -> (Schedule, ActionResult?) {
        var out = Schedule()
        for name in ["startDate", "dueDate"] {
            guard let text = a.string(name) else { continue }
            guard let day = Self.day(text) else { return (out, .notAllowed("\(name) must be a date as YYYY-MM-DD.")) }
            guard d.projectStore.has(.dates, in: snap) else { return (out, ActionLink.unsupported(snap, "dates")) }
            if name == "startDate" { out.startDate = day } else { out.dueDate = day }
        }
        if let text = a.string("estimate") {
            guard d.projectStore.has(.estimate, in: snap) else { return (out, ActionLink.unsupported(snap, "estimates")) }
            let t = text.trimmingCharacters(in: .whitespaces)
            out.estimate = t.lowercased() == "none" ? "" : t
        }
        return (out, nil)
    }

    var specs: [ActionSpec] {
        let link = link
        return [
            ActionSpec(id: "item.setStatus", title: "Set status", help: "Sets the status of an item. Give the status name or id, "
                           + "or a category word: todo, progress, review, blocked or done. A parent with open sub-items does not close without `force`.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "status": ("string", "The status name, for example In Progress."),
                                               "force": ("boolean", "True closes a parent that has open sub-items."),
                                               "subItems": ("boolean", "True sets the open sub-items at all levels to the same status.")], required: ["key", "status"])),
            ActionSpec(id: "item.setPriority", title: "Set priority", help: "Sets the priority of an item. Give the priority name or id.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "priority": ("string", "The priority name, for example high.")], required: ["key", "priority"]),
                       capability: .priority),
            ActionSpec(id: "item.setLabels", title: "Set labels", help: "Sets the labels of an item. Give `labels` (ids or names) to set all of them, "
                           + "or give `add` and `remove` to change some. An empty `labels` list removes all labels.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "labels": ("array", "The label ids or names. They replace the labels of the item."),
                                               "add": ("array", "The label ids or names to add."), "remove": ("array", "The label ids or names to remove.")], required: ["key"]),
                       capability: .labels),
            ActionSpec(id: "item.update", title: "Update item", help: "Changes the title, the parent or other fields of an item, then adds relations. The parent `none` removes the parent.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "title": ("string", "The new title."),
                                               "parent": ("string", "The key of the new parent item. `none` or an empty text removes the parent."),
                                               "startDate": Self.startArg, "dueDate": Self.dueArg, "estimate": Self.estimateArg,
                                               "patch": ("object", "The change: ItemPatch. `title`, `parent`, `startDate`, `dueDate` and `estimate` replace the same fields of it."),
                                               "relations": ("array", "The relations to add: [ItemRelation].")],
                                              required: ["key"], objects: ["relations"])),
            ActionSpec(id: "item.edit", title: "Edit item", help: "Sets the title, the Markdown description, the dates and the estimate of an item in one write. Only the given fields change.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "title": ("string", "The title. Empty keeps it."), "body": ("string", "The Markdown description."),
                                               "startDate": Self.startArg, "dueDate": Self.dueArg, "estimate": Self.estimateArg],
                                              required: ["key"])),
            ActionSpec(id: "item.comment", title: "Comment", help: "Adds a Markdown comment to an item.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "body": ("string", "The Markdown comment.")], required: ["key", "body"])),
            ActionSpec(id: "item.assignMe", title: "Assign to me", help: "Assigns the item to the developer.", kind: .change,
                       input: ActionSpec.args(["key": Self.key], required: ["key"])),
            ActionSpec(id: "item.favorite", title: "Favorite", help: "Adds the item to Favorites, or removes it. Favorites show first in each list.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "on": ("boolean", "False removes the item from Favorites. Default true.")], required: ["key"])),
            ActionSpec(id: "item.assign", title: "Assign", help: "Sets the assignees of an item. Give person ids or names from project.people, or `me`.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "people": ("array", "Person ids, names or `me`. An empty list removes all assignees.")],
                                              required: ["key", "people"])),
            ActionSpec(id: "item.start", title: "Start", help: "Sets the item to the first in-progress state and assigns it to the developer. It does not start an agent.",
                       kind: .change, input: ActionSpec.args(["key": Self.key], required: ["key"])),
            ActionSpec(id: "item.reopen", title: "Reopen", help: "Moves a done item back to in progress.", kind: .change,
                       input: ActionSpec.args(["key": Self.key], required: ["key"])),
            ActionSpec(id: "item.closeSubItems", title: "Close sub-items", help: "Sets the open sub-items of an item to done, each with a comment. `keys` limits the list: keys or item ids.",
                       kind: .outward, input: ActionSpec.args(["key": Self.key, "keys": ("array", "The sub-item keys to close. Empty: all open sub-items.")], required: ["key"])),
            ActionSpec(id: "item.create", title: "New item", help: "Makes a work item in a project. Returns its key, id and url.", kind: .change,
                       input: ActionSpec.args(["project": Self.project, "title": ("string", "The title."), "body": ("string", "The Markdown description."),
                                               "status": ("string", "A status name, id or category word."), "priority": ("string", "A priority name."),
                                               "parent": ("string", "The key of the parent item."),
                                               "labels": ("array", "Label names. See project.labels."),
                                               "epic": ("string", "The epic id or title in the project."),
                                               "startDate": Self.startArg, "dueDate": Self.dueArg, "estimate": Self.estimateArg,
                                               "worktree": Self.worktreeArg, "machine": Self.machineArg, "branch": Self.branchArg,
                                               "shareParentGroup": Self.shareArg],
                                              required: ["project", "title"])) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else { done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return }
                    var options: [String: String] = [:]
                    if let s = a.string("status") {
                        guard let o = snap.status(named: s) else { done(.notAllowed("No status \(s). Use: \(snap.statusOptions.names).")); return }
                        options[ProjectSnapshot.statusFieldId] = o.id
                    }
                    if let p = a.string("priority") {
                        guard snap.hasPriority else { done(.notAllowed("\(ENV.trackerName(snap.summary.ref.account)) has no priority.")); return }
                        let list = snap.fields.first { $0.id == ProjectSnapshot.priorityFieldId }?.options ?? []
                        guard let o = list.find(p) else { done(.notAllowed("No priority \(p). Use: \(list.names).")); return }
                        options[ProjectSnapshot.priorityFieldId] = o.id
                    }
                    var parent: Item?
                    if let p = a.string("parent"), !p.isEmpty {
                        guard d.projectStore.has(.subItems, in: snap) else { done(ActionLink.unsupported(snap, "sub-items")); return }
                        guard let found = d.projectStore.item(key: p) else { done(.notAllowed("OverSire has no loaded item \(p).")); return }
                        parent = found.item
                    }
                    var epic: Epic?
                    if let text = a.string("epic") {
                        guard d.has(.epics) else { done(.notAllowed("\(snap.summary.identifier) has no epics.")); return }
                        switch d.projectStore.lookUpEpic(text, project: snap.summary.ref.storeKey) {
                        case .refused(let why): done(.notAllowed(why)); return
                        case .found(_, let e): epic = e
                        }
                    }
                    let names = a.list("labels")
                    if !names.isEmpty, !d.projectStore.has(.labels, in: snap) { done(ActionLink.unsupported(snap, "labels")); return }
                    let (when, refusal) = Self.schedule(a, d, snap)
                    if let refusal { done(refusal); return }
                    let make = { (labelIds: [String], labelNames: [String]) in
                        let new = NewItem(projectKey: snap.summary.ref.storeKey, title: a.string("title") ?? "", body: a.string("body") ?? "",
                                          fieldOptions: options, labels: labelIds, parent: parent?.id, epic: epic?.id,
                                          startDate: when.startDate.flatMap { $0.isEmpty ? nil : $0 }, dueDate: when.dueDate.flatMap { $0.isEmpty ? nil : $0 },
                                          estimate: when.estimate.flatMap { $0.isEmpty ? nil : $0 }, labelNames: labelNames)
                        d.projectStore.create(new, by: a.caller.actor) { r in
                            switch r {
                            case .failure(let e): done(.failed(e.message))
                            case .success(let m):
                                let note = parent.map { " under \($0.key)" } ?? ""
                                var data: [String: JSONValue] = ["key": .string(m.ref.key), "id": .string(m.ref.id), "url": .string(m.ref.url.absoluteString)]
                                var tail = ""
                                if let epic { tail = m.epicError.map { ". It is not in \(epic.title): \($0)" } ?? " in \(epic.title)" }
                                switch d.binder.bind(key: m.ref.key, title: a.string("title") ?? "", parent: parent?.key, project: snap.summary,
                                                     Self.bindRequest(a), source: .create, actor: a.caller.actor) {
                                case .success(let b): data["worktree"] = b.json
                                case .failure(let e): tail += ". No worktree binding: \(e.message.dropLast())"
                                }
                                done(.ok(summary: "\(m.ref.key) is made\(note)\(tail).", data: .object(data)))
                            }
                        }
                    }
                    guard !names.isEmpty else { make([], []); return }
                    d.projectStore.labels(projectKey: snap.summary.ref.storeKey) { r in
                        switch r {
                        case .failure(let e): done(.failed(e.message))
                        case .success(let all):
                            var ids: [String] = [], found: [String] = []
                            for n in names {
                                guard let l = all.find(n) else { done(.notAllowed("No label \(n). Use: \(all.names).")); return }
                                if !ids.contains(l.id) { ids.append(l.id); found.append(l.name) }
                            }
                            make(ids, found)
                        }
                    }
                }
            },
            ActionSpec(id: "item.bindWorktree", title: "Bind worktree", help: "Sets the fixed worktree folder of an item. The daemon finds its review through it.",
                       kind: .change, input: ActionSpec.args(["key": Self.key, "worktree": Self.worktreeArg, "machine": Self.machineArg, "branch": Self.branchArg,
                                                             "shareParentGroup": Self.shareArg], required: ["key"])) { a in
                await link.item(a) { d, f, done in
                    let parent = f.item.parentId.flatMap { pid in f.snap.items.first { $0.id == pid }?.key }
                    switch d.binder.bind(key: f.item.key, title: f.item.title, parent: parent, project: f.snap.summary, Self.bindRequest(a),
                                         source: .link, actor: a.caller.actor) {
                    case .success(let b): done(.ok(summary: "\(f.item.key) works in \(b.group) on \(b.machine).", data: .object(["key": .string(f.item.key), "worktree": b.json])))
                    case .failure(let e): done(.notAllowed("No worktree binding for \(f.item.key): \(e.message)"))
                    }
                }
            },
            ActionSpec(id: "item.relate", title: "Relate items", help: "Adds or removes a relation: blockedBy, blocks, relatesTo or duplicate. Both items must be in one tracker workspace.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "kind": ("string", "blockedBy, blocks, relatesTo or duplicate."),
                                               "other": ("string", "The key of the other item. It can be in a project that OverSire does not watch, in the same tracker workspace."),
                                               "remove": ("boolean", "True removes the relation.")], required: ["key", "kind", "other"]),
                       capability: .relations),
            ActionSpec(id: "item.attach", title: "Attach file", help: "Uploads a file to an item. The file is base64 text of at most \(Self.maxAttachBytes >> 20) MB. "
                           + "For an item that is not loaded yet, give `project`, `id` and `url` too.", kind: .change,
                       input: ActionSpec.args(["key": Self.key, "name": ("string", "The file name."), "data": ("string", "The file bytes as base64."),
                                               "mimeType": ("string", "The media type. Default application/octet-stream."),
                                               "project": Self.project, "id": ("string", "The work item id. For an item that is not loaded."),
                                               "url": ("string", "The item URL. For an item that is not loaded.")],
                                              required: ["key", "name", "data"]),
                       capability: .attachments),
            ActionSpec(id: "item.setAreas", title: "Set code areas", help: "Sets the code areas of an item. The queue does not start two items with the same area at a time.",
                       kind: .change, input: ActionSpec.args(["key": Self.key, "areas": ("array", "Area names: lower-case letters, digits and hyphens.")], required: ["key", "areas"])),
            ActionSpec(id: "item.markRead", title: "Mark as read", help: "Clears the unread mark of an item.", kind: .change,
                       input: ActionSpec.args(["key": Self.key], required: ["key"])),
            ActionSpec(id: "project.refresh", title: "Refresh project", help: "Loads a project again from the tracker.", kind: .change,
                       input: ActionSpec.args(["project": Self.project], required: ["project"])) { a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? "") else { done(.notAllowed("OverSire has no loaded project \(a.string("project") ?? "").")); return }
                    d.projectStore.refresh([snap.summary.ref.storeKey]) { done(ActionLink.stored(d, $0, "\(snap.summary.identifier) is loaded again.")) }
                }
            },
        ]
    }
}


extension ProjectStore {
    /// The tracker name of an item key or a project key. No match gives the names of all trackers.
    func trackerName(of key: String?) -> String {
        guard let key else { return ENV.trackerNames() }
        let snap = item(key: key)?.1 ?? snapshot(key)
        return snap.map { ENV.trackerName($0.summary.ref.account) } ?? ENV.trackerNames()
    }
}
