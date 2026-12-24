import OverSireCore

// The cloud actions of the home daemon (OVERSIRE-1279). They have no body: the catalog sends each one to the daemon.
struct CloudActions {
    var specs: [ActionSpec] {
        [ActionSpec(id: "cloud.login", title: "Connect this Mac to the cloud",
                    help: "Connects the home machine to OverSire Cloud with a pairing code from the console, or with a device token. A person runs it.",
                    kind: .settings, input: ActionSpec.args([
                        "url": ("string", "The URL of the cloud. Default: the URL that the home machine holds."),
                        "credential": ("string", "The pairing code or the device token. It is a secret: send it in the args, never in a command line."),
                    ], required: ["credential"])),
         ActionSpec(id: "cloud.logout", title: "Disconnect this Mac from the cloud",
                    help: "Deletes the device token of the home machine, which then polls. The webhooks and the other machines stay. A person runs it.",
                    kind: .settings),
         ActionSpec(id: "cloud.setEnabled", title: "Turn the live updates on or off",
                    help: "Turns the live updates from OverSire Cloud on or off. Off: the home machine polls. A person runs it.",
                    kind: .settings, input: ActionSpec.args(["on": ("boolean", "On or off.")], required: ["on"])),
         ActionSpec(id: "cloud.status", title: "Cloud status",
                    help: "Reads the OverSire Cloud state that the home machine holds: on or off, the connection, and the hub health and devices. It does not call the cloud.",
                    kind: .read)]
    }
}
