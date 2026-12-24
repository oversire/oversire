import OverSireCore

// The vendor account actions of the home daemon (OVERSIRE-1283). They have no body: the catalog sends each one to the daemon.
struct VendorAccountActions {
    var specs: [ActionSpec] {
        let account = ActionSpec.args(["account": ("string", "The account: <provider>:<id> or <id>, for example plane:acme.")], required: ["account"])
        return [ActionSpec(id: "vendorAccount.list", title: "Vendor accounts",
                           help: "Lists the Plane, Big Timer and GitHub accounts with the last check and the projects. It checks nothing and shows no secret.",
                           kind: .read),
                ActionSpec(id: "vendorAccount.check", title: "Check a vendor account",
                           help: "Tests the token of an account with the vendor and tells who it is.", kind: .read, input: account),
                ActionSpec(id: "vendorAccount.add", title: "Add a vendor account",
                           help: "Tests a token and saves a Plane or Big Timer account on the home machine. A person runs it.",
                           kind: .settings, input: ActionSpec.args([
                               "provider": ("string", "plane or bigtimer."),
                               "values": ("object", "The fields that are not secret, for example workspace, host or server."),
                               "token": ("string", "The API token. It is a secret: send it in the args, never in a command line."),
                               "replace": ("boolean", "Change the account that has this id. Default: false."),
                               "replacing": ("string", "The account that this call changes, as <provider>:<id>."),
                           ], required: ["provider", "values"])),
                ActionSpec(id: "vendorAccount.remove", title: "Remove a vendor account",
                           help: "Removes a Plane or Big Timer account, its token and its picked projects from the home machine. A person runs it.",
                           kind: .settings, input: account)]
    }
}
