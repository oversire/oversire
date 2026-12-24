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
                                              required: ["project", "title"])),
            ActionSpec(id: "item.bindWorktree", title: "Bind worktree", help: "Sets the fixed worktree folder of an item. The daemon finds its review through it.",
                       kind: .change, input: ActionSpec.args(["key": Self.key, "worktree": Self.worktreeArg, "machine": Self.machineArg, "branch": Self.branchArg,
                                                             "shareParentGroup": Self.shareArg], required: ["key"])),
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
