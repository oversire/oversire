import Foundation
import OverSireAssistant
import OverSireCore

// The vendor account actions (OVERSIRE-889). They call AccountDesk, as Settings › Accounts and sync does.
// The token comes in the args of `vendorAccount.add` and goes to the Keychain. No result and no row holds it.
struct VendorAccountActions {
    let link: ActionLink
    var desk: () -> AccountDesk = { ACCOUNT_DESK }

    var specs: [ActionSpec] { [list, check, add, remove] }

    /// Only a person on this Mac changes an account. An agent, a member Mac and the assistant do not.
    private static func person(_ a: ActionArgs) -> Bool {
        switch a.caller {
        case .user, .cli(agent: nil): return true
        default: return false
        }
    }

    private static let refusal = "Only a person changes a vendor account. Ask the user to run it."

    private var list: ActionSpec {
        let desk = desk
        return ActionSpec(id: "vendorAccount.list", title: "Vendor accounts",
                          help: "Lists the Plane, Big Timer and GitHub accounts with the last check and the projects. It checks nothing and shows no secret.",
                          kind: .read) { _ in
            let rows = await desk().rows()
            return .ok(summary: "\(rows.count) vendor account\(rows.count == 1 ? "" : "s").", data: JSONValue(encoding: rows))
        }
    }

    private var check: ActionSpec {
        let desk = desk
        return ActionSpec(id: "vendorAccount.check", title: "Check a vendor account",
                          help: "Tests the token of an account with the vendor and tells who it is.", kind: .read,
                          input: ActionSpec.args(["account": ("string", "The account: <provider>:<id> or <id>, for example plane:acme.")], required: ["account"])) { a in
            let name = a.string("account") ?? ""
            switch await desk().check(name) {
            case .success(let row): return .ok(summary: "Account \(row.id) is ok\(row.user.map { ". Connected as \($0)" } ?? "").", data: JSONValue(encoding: row))
            case .failure(.probe(let e)): return .failed("Account \(name) failed: \(e.message).")
            case .failure(let e): return .notAllowed(e.message)
            }
        }
    }

    private var add: ActionSpec {
        let desk = desk
        return ActionSpec(id: "vendorAccount.add", title: "Add a vendor account",
                          help: "Tests a token and saves a Plane or Big Timer account. With replace, it changes an account that exists. A person runs it on the home Mac.",
                          kind: .settings, input: ActionSpec.args([
                              "provider": ("string", "plane or bigtimer."),
                              "values": ("object", "The fields that are not secret, for example workspace, host or server."),
                              "token": ("string", "The API token. It is a secret: send it in the args, never in a command line."),
                              "replace": ("boolean", "Change the account that has this id. Default: false."),
                          ], required: ["provider", "token"])) { a in
            guard Self.person(a) else { return .notAllowed(Self.refusal) }
            let provider = (a.string("provider") ?? "").trimmingCharacters(in: .whitespaces)
            guard !provider.isEmpty else { return .notAllowed("Give the provider, for example plane.") }
            var values: [String: String] = [:]
            for (k, v) in a["values"]?.object ?? [:] {
                guard let s = v.string else { return .notAllowed("The value of \(k) must be text.") }
                values[k] = s
            }
            let d = desk()
            let id = ProviderID(rawValue: provider.lowercased())
            let token = (a.string("token") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = VendorAccountDraft(provider: id, values: values, secrets: [d.secretField(id) ?? "token": token], replace: a.bool("replace") ?? false)
            switch await d.add(draft, actor: a.caller.actor) {
            case .success(let row):
                return .ok(summary: "Account \(row.id) \(draft.replace ? "saved" : "added")\(row.user.map { ". Connected as \($0)" } ?? "").", data: JSONValue(encoding: row))
            case .failure(.probe(let e)): return .failed("\(e.message). Nothing was saved.")
            case .failure(let e): return .notAllowed(e.message)
            }
        }
    }

    private var remove: ActionSpec {
        let desk = desk
        return ActionSpec(id: "vendorAccount.remove", title: "Remove a vendor account",
                          help: "Removes a Plane or Big Timer account, its secrets in the Keychain and its picked projects. A person runs it on the home Mac.",
                          kind: .settings,
                          input: ActionSpec.args(["account": ("string", "The account: <provider>:<id> or <id>, for example plane:acme.")], required: ["account"])) { a in
            guard Self.person(a) else { return .notAllowed(Self.refusal) }
            switch await desk().remove(a.string("account") ?? "", actor: a.caller.actor) {
            case .success(let row): return .ok(summary: "Account \(row.id) removed.", data: JSONValue(encoding: row))
            case .failure(let e): return .notAllowed(e.message)
            }
        }
    }
}
