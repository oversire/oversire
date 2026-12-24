import Foundation
import OverSireCore
import OverSireAI

// The intake actions. The daemon runs them, but the app starts `intake.triageAll`.
struct IntakeActions {
    let link: ActionLink

    var specs: [ActionSpec] {
        [
            triage("intake.accept", "Accept", "Accepts an intake item: it becomes a work item.", .change),
            triage("intake.decline", "Decline", "Declines an intake item.", .change),
            triage("intake.snooze", "Snooze", "Hides an intake item until a day at 9:00.", .change,
                   extra: ["days": ("integer", "Days from today. Default 1."),
                           "until": ("string", "A day as YYYY-MM-DD (9:00 local time), or an ISO 8601 time, in place of days.")]),
            triage("intake.merge", "Mark as duplicate", "Marks an intake item as a duplicate of a work item.", .change,
                   extra: ["of": ("string", "The key or id of the work item that it duplicates. An intake key also works.")], required: ["of"]),
            triage("intake.delete", "Delete", "Deletes an intake item and its work item. This cannot be undone.", .outward),
            triage("intake.edit", "Edit", "Writes the description, the priority, other fields or relations of an intake item. The item stays in the intake.", .change,
                   extra: ["body": ("string", "The new description, in Markdown."), "priority": ("string", "The priority: urgent, high, medium, low or none."),
                           "patch": ("object", "The change: ItemPatch. `body` and `priority` replace the same fields of it."),
                           "relations": ("array", "The relations to add: [ItemRelation]."),
                           "parent": ("string", "The key of the parent item, or none to remove the parent."),
                           "kind": ("string", "With other: the relation to add: blockedBy, blocks, relatesTo or duplicate."),
                           "other": ("string", "With kind: the key of the other item.")],
                   objects: ["relations"]),
            ActionSpec(id: "intake.create", title: "New intake item", help: "Makes an intake item in a project. Returns the key, the work item id, the url and the intake item.", kind: .change,
                       input: ActionSpec.args(["project": ItemActions.project, "title": ("string", "The title."), "body": ("string", "The Markdown description."),
                                               "priority": ("string", "A priority name.")], required: ["project", "title"]),
                       capability: .intakeCreate),
            ActionSpec(id: "intake.triageAll", title: "Triage all with AI", help: "Starts an Enhance session for each pending intake item of a project.", kind: .change,
                       input: ActionSpec.args(["project": ItemActions.project], required: ["project"]), capability: .intake) { [link] a in
                await link.run { d, done in
                    guard let snap = d.projectStore.snapshot(a.string("project") ?? ""), let items = snap.intake else {
                        done(.notAllowed("\(a.string("project") ?? "The project") has no intake.")); return
                    }
                    guard !items.isEmpty else { done(.ok(summary: "The intake of \(snap.summary.identifier) is empty.")); return }
                    items.forEach { d.enhanceAgent.start(projectKey: snap.summary.ref.storeKey, target: .intake($0)) }
                    done(.ok(summary: "Enhance starts for \(items.count) intake item\(items.count == 1 ? "" : "s")."))
                }
            },
        ]
    }

    private func triage(_ id: String, _ title: String, _ help: String, _ kind: ActionKind, extra: [String: (String, String)] = [:],
                        required: [String] = [], objects: [String] = []) -> ActionSpec {
        var props = extra
        props["project"] = ItemActions.project
        props["id"] = ("string", "The intake item id, the work item id or the key, for example OVERSIRE-12.")
        props["comment"] = ("string", "A comment for the work item, in Markdown. It goes first. When it fails, the item stays as it is.")
        return ActionSpec(id: id, title: title, help: help, kind: kind, input: ActionSpec.args(props, required: ["project", "id"] + required, objects: objects),
                          capability: .intake)
    }
}

extension IntakeAction {
    /// The catalog action of a triage. nil for `.pending`: only the undo of Groom uses it.
    /// A simple edit keeps `body` and `priority`. Other edits send `patch` and `relations`.
    func action(project: String, id: String) -> (id: String, args: [String: JSONValue])? {
        var args: [String: JSONValue] = ["project": .string(project), "id": .string(id)]
        switch self {
        case .accept: return ("intake.accept", args)
        case .decline: return ("intake.decline", args)
        case .delete: return ("intake.delete", args)
        case .pending: return nil
        case .snooze(let t): args["until"] = .string(isoFmt.string(from: t)); return ("intake.snooze", args)
        case .duplicate(let of): args["of"] = .string(of); return ("intake.merge", args)
        case .update(let e):
            let p = e.patch
            if e.relations.isEmpty, p == ItemPatch(priority: p.priority, bodyMarkdown: p.bodyMarkdown) {
                if let b = p.bodyMarkdown { args["body"] = .string(b) }
                if let x = p.priority { args["priority"] = .string(x) }
            } else {
                if !p.isEmpty, let v = try? MirrorCodec.body(p) { args["patch"] = v }
                if !e.relations.isEmpty, let v = try? JSONValue.encoded(e.relations) { args["relations"] = v }
            }
            return ("intake.edit", args)
        }
    }
}

extension JSONValue {
    /// Any value as JSON, also an array. `MirrorCodec.body` takes objects only.
    static func encoded<T: Encodable>(_ value: T) throws -> JSONValue {
        JSONValue(any: try JSONSerialization.jsonObject(with: MirrorCodec.encoder().encode(value)))
    }
}
