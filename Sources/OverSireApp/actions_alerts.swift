import OverSireCore

// The cloud alert actions of the home daemon (OVERSIRE-1280). They have no body: the catalog sends each one to the daemon.
struct AlertActions {
    private static let requests = "permission, question, plan, turnQuestion or verifyQueue."

    var specs: [ActionSpec] {
        [ActionSpec(id: "alerts.show", title: "Cloud alerts",
                    help: "Reads the cloud alert settings, the channels with masked URLs, the reporter and a status line.", kind: .read),
         ActionSpec(id: "alerts.history", title: "Cloud alert history",
                    help: "Reads the alerts of the last days (1 to 7, default 7), newest first, with the reason for each alert that did not go out.",
                    kind: .read, input: ActionSpec.args(["days": ("integer", "1 to 7. Default 7.")])),
         ActionSpec(id: "alerts.set", title: "Change the cloud alerts",
                    help: "Changes the cloud alert settings. Give only the fields to change. requests: " + Self.requests,
                    kind: .settings, input: ActionSpec.args([
                        "enabled": ("boolean", "Send the alerts."),
                        "delayMin": ("integer", "The minutes that a request waits before the alert: 1 to 1440."),
                        "requests": ("array", "The kinds of request: " + Self.requests),
                        "includeText": ("boolean", "Put the question text or the command in the alert."),
                    ])),
         ActionSpec(id: "alerts.channelAdd", title: "Add an alert channel",
                    help: "Adds a channel, for example a Discord webhook. The cloud seals the URL. The first channel also turns the alerts on.",
                    kind: .settings, input: ActionSpec.args([
                        "kind": ("string", "The kind of channel, for example discord."),
                        "name": ("string", "The name of the channel, for example #agent-alerts."),
                        "url": ("string", "The webhook URL. It is a secret: send it in the args, never in a command line."),
                    ], required: ["kind", "name", "url"])),
         ActionSpec(id: "alerts.channelTest", title: "Test an alert channel",
                    help: "Sends a test message to a channel (id), or to a URL before the add (kind and url). The cloud does not keep the URL.",
                    kind: .outward, input: ActionSpec.args([
                        "id": ("string", "The channel id."),
                        "kind": ("string", "The kind of channel, with url."),
                        "url": ("string", "The webhook URL, with kind. It is a secret."),
                    ])),
         ActionSpec(id: "alerts.channelRemove", title: "Remove an alert channel", help: "Removes a channel. The cloud deletes its sealed URL.",
                    kind: .settings, input: ActionSpec.args(["id": ("string", "The channel id.")], required: ["id"]))]
    }
}
