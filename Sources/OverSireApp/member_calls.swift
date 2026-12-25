import Foundation
import OverSireCore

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
                       help: "Reads comments, the timeline, options, intake details, labels, links, project settings, attachments, intake keys, images, relations or the Groom changes of the tracker, the files of a pull request, and a run of a selected repo with its commit message, jobs, failures or job log, for a client app.",
                       kind: .read,
                       input: ActionSpec.args(["what": ("string", "comments, timeline, options, intakeDetail, intakeDetails, labels, links, item, projectSettings, attachments, attachmentLink, intakeKeys, images, groomChanged, relations, changeFiles, run, commitMessage, jobs, failures or jobLog."),
                                               "project": ("string", "The store key of the project."), "item": ("string", "The key or id of the item."),
                                               "items": ("array", "The item keys, for relations."), "fresh": ("boolean", "For relations: read again after a change."),
                                               "intake": ("object", "The intake item, for intakeDetail."),
                                               "intakeItems": ("array", "The intake items, for intakeDetails."),
                                               "ref": ("object", "The item ref, for attachments and attachmentLink."),
                                               "attachment": ("object", "The file, for attachmentLink."),
                                               "markdown": ("string", "The text with asset ids, for images."),
                                               "repo": ("string", "The repo of a change or a run."), "number": ("integer", "The number of the change, for changeFiles."), "sha": ("string", "The commit, for commitMessage."),
                                               "runId": ("string", "The run id, for run, jobs and failures."), "jobId": ("string", "The job id, for jobLog."),
                                               "jobs": ("array", "The jobs of the run, for failures.")], required: ["what"],
                                              objects: ["intakeItems", "jobs"])),
            ActionSpec(id: "app.refresh", title: "Refresh the app", help: "Loads all data again from the providers, for a client app.", kind: .change),
            ActionSpec(id: "people.list", title: "People", help: "Lists the people of a project, or of all projects: tracker members, code host collaborators and the owner of the group machines. Use the ids with item.assign.",
                       kind: .read, input: ActionSpec.args(["project": ItemActions.project])),
        ]
    }
}
