import Foundation
import OverSireCore

// The clicks of a client (app-call.json MemberCall). The home daemon sends each call on the WebSocket of the source app.
// The source app runs the action as the member, sends the data to the mirror, and then posts the result (OVERSIRE-528).

struct MemberCalls {
    /// The name of this Mac in the machine group.
    var machine: @Sendable () -> String = { EVENTS.machine() }

    /// Actions that run on the Mac where you click. A client never sends them.
    /// They change this Mac, read the mirror that this Mac holds, or read the daemons directly.
    static let local: Set<String> = [
        "machine.list", "machine.mode",
        "session.list", "session.history", "session.tail", "session.reveal", "item.favorite", "item.markRead",
        "pr.get", "pr.list", "run.get", "run.list",
        "app.loginItem", "app.setLoginItem",
        // They hold a token or change the Keychain of this Mac.
        "vendorAccount.add", "vendorAccount.remove",
    ]

    /// The refusal of a local action. Older homes send the same text.
    static func localRefusal(_ action: String) -> String { "\(action) runs only on the Mac where you click it." }

    /// Runs the call. Then it sends the changes to the mirror, so the client finds them when it pulls.
    func handle(_ c: MemberCall, actions: any ActionCatalog, flush: () async -> Void) async -> AppCallResult {
        if Self.local.contains(c.action) {
            return AppCallResult(id: c.id, status: .notAllowed, summary: Self.localRefusal(c.action))
        }
        let caller: ActionCaller
        if let cli = c.cli {
            caller = c.from.machine == machine() ? .cli(agent: cli.agent) : .remoteCLI(machine: c.from.machine, agent: cli.agent)
        } else {
            caller = .member(machine: c.from.machine, name: c.from.name)
        }
        let r = await actions.runFrame(c.action, ActionArgs(c.args, caller: caller))
        let out: AppCallResult
        switch r {
        case .ok(let summary, let data): out = AppCallResult(id: c.id, status: .ok, summary: summary, data: data)
        case .failed(let m): out = AppCallResult(id: c.id, status: .failed, summary: m)
        case .notAllowed(let m): out = AppCallResult(id: c.id, status: .notAllowed, summary: m)
        }
        if out.status == .notAllowed { log.info("member call refused id=\(c.id, privacy: .public) from=\(c.from.machine, privacy: .public)") }
        await flush()
        return out
    }
}

/// The body of an answer to `mirror.read`: one object with the rows.
struct MirrorRows<T: Codable & Sendable>: Codable, Sendable {
    var rows: T
}

/// The answer to `mirror.read` with `projectSettings`: the settings and the fields that the tracker can change.
struct ProjectSettingsRead: Codable, Sendable {
    var settings: ProjectSettings
    var editable: Set<ProjectSettingsField>
}

/// The reads of a live tracker and the refresh of a client. The daemon runs both.
struct MemberActions {
    var specs: [ActionSpec] {
        [
            ActionSpec(id: "mirror.read", title: "Read from the tracker",
                       help: "Reads comments, the timeline, options, intake details, labels, links, project settings, attachments, intake keys, images, relations or the Groom changes of the tracker, and the commit message, jobs, failures or job log of a run of a selected repo, for a client app.",
                       kind: .read,
                       input: ActionSpec.args(["what": ("string", "comments, timeline, options, intakeDetail, intakeDetails, labels, links, item, projectSettings, attachments, attachmentLink, intakeKeys, images, groomChanged, relations, commitMessage, jobs, failures or jobLog."),
                                               "project": ("string", "The store key of the project."), "item": ("string", "The key or id of the item."),
                                               "items": ("array", "The item keys, for relations."), "fresh": ("boolean", "For relations: read again after a change."),
                                               "intake": ("object", "The intake item, for intakeDetail."),
                                               "intakeItems": ("array", "The intake items, for intakeDetails."),
                                               "ref": ("object", "The item ref, for attachments and attachmentLink."),
                                               "attachment": ("object", "The file, for attachmentLink."),
                                               "markdown": ("string", "The text with asset ids, for images."),
                                               "repo": ("string", "The repo, for commitMessage, jobs, failures and jobLog."), "sha": ("string", "The commit, for commitMessage."),
                                               "runId": ("string", "The run id, for jobs and failures."), "jobId": ("string", "The job id, for jobLog."),
                                               "jobs": ("array", "The jobs of the run, for failures.")], required: ["what"],
                                              objects: ["intakeItems", "jobs"])),
            ActionSpec(id: "app.refresh", title: "Refresh the app", help: "Loads all data again from the providers, for a client app.", kind: .change),
            ActionSpec(id: "people.list", title: "People", help: "Lists the people of a project, or of all projects: tracker members, code host collaborators and the owner of the group machines. Use the ids with item.assign.",
                       kind: .read, input: ActionSpec.args(["project": ItemActions.project])),
        ]
    }
}
