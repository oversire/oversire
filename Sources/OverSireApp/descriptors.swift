import Foundation
import OverSireCore

// The names and the form fields of the vendors. The daemon has their code.

extension ProviderID {
    static let plane: ProviderID = "plane"
    static let bigtimer: ProviderID = "bigtimer"   // Do not change after release.
    static let github: ProviderID = "github"
    static let githubActions: ProviderID = "github-actions"
}

extension ProviderDescriptor {
    static let all = [
        ProviderDescriptor(
            id: .plane, layer: .tracker, displayName: "Plane", symbol: "paperplane",
            fields: [ConfigField(key: "workspace", label: "Workspace", kind: .text, help: "The slug in the Plane URL."),
                     ConfigField(key: "host", label: "Host", kind: .url, required: false, help: PlaneWorkspace.cloudHost),
                     ConfigField(key: "token", label: "API token", kind: .secret)],
            auth: [.token], docsURL: URL(string: "https://developers.plane.so/api-reference/introduction"),
            epicFields: [.goal, .startDate, .targetDate, .lead], epicNoun: "module"),
        ProviderDescriptor(
            id: .bigtimer, layer: .tracker, displayName: "Big Timer", symbol: "timer",
            fields: [ConfigField(key: "server", label: "Server URL", kind: .url, help: "The address of the Big Timer server."),
                     ConfigField(key: "token", label: "API token", kind: .secret, help: "A btk_ token with write scope.")],
            auth: [.token], epicFields: [.goal, .startDate, .targetDate, .lead], epicNoun: "epic"),
        ProviderDescriptor(
            id: .github, layer: .codeHost, displayName: "GitHub", symbol: "chevron.left.forwardslash.chevron.right",
            fields: githubFields(reposRequired: false),
            auth: [.cli("gh"), .token], docsURL: URL(string: "https://cli.github.com/manual/gh_auth_login")),
        ProviderDescriptor(
            id: .githubActions, layer: .ci, displayName: "GitHub Actions", symbol: "play.circle",
            fields: githubFields(reposRequired: true),
            auth: [.cli("gh"), .token], docsURL: URL(string: "https://cli.github.com/manual/gh_auth_login")),
    ]

    private static func githubFields(reposRequired: Bool) -> [ConfigField] {
        [ConfigField(key: "owner", label: "Owner", kind: .text, help: "A user or an org."),
         ConfigField(key: "repos", label: "Repos", kind: .text, required: reposRequired, help: "owner/repo, comma separated"),
         ConfigField(key: "token", label: "Token", kind: .secret, required: false, help: "Empty uses gh auth.")]
    }
}
